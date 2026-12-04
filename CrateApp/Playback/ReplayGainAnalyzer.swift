import AVFoundation
import CoreData
import Foundation
import os

/// ReplayGain 分析 + 排队回填（T12，R1/R3/R4 签名钉死）。
///
/// 测量/策略分离：`analyze` 只测量（返回实测 RMS dB）；
/// 增益策略（目标/钳位/乘子）全部归 `GainMath`（纯数学，可单测）。
///
/// `queueMissing`：对"在设备上且未分析"的曲目串行回填——
/// 单 activeTask 重入 guard + inProgressID 单槽 + failedIDs 集合，每轮 re-fetch；
/// fetch/save 在主线程（MainActor），analyze 为 nonisolated async（解码离主线程）。
enum ReplayGainAnalyzer {

    private nonisolated static let logger = Logger(
        subsystem: "com.example.crate",
        category: "ReplayGainAnalyzer"
    )

    /// activeTask 重入 guard 槽（只在 @MainActor 上下文读写）。
    private static var activeTask: Task<Void, Never>?

    // MARK: - 测量（R3：纯测量，策略归 GainMath）

    /// 实测 RMS dB = 20·log10(rms)（R1 钉死）。
    ///
    /// - 文件不可读（AVAudioFile init 失败等）→ throw（错误绝不静默）；
    /// - 静音文件（rms == 0 / 零采样）→ -Double.infinity；
    /// - async：nonisolated async → 函数体在通用执行器运行（Swift 5.9 语义），
    ///   调用方（MainActor）不被整文件解码阻塞。
    static func analyze(fileURL: URL) async throws -> Double {
        try analyzeSync(fileURL: fileURL)
    }

    private static func analyzeSync(fileURL: URL) throws -> Double {
        let file = try AVAudioFile(forReading: fileURL)
        let format = file.processingFormat
        // 本 SDK（26.2）：该 init 可失败（探针核实，R11⑦）。
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 65536) else {
            throw AnalyzeError.bufferAllocationFailed
        }
        // 分块平方和/计数（全通道，R3）——分块界定内存。
        var sumOfSquares = 0.0
        var sampleCount = 0.0
        while true {
            try file.read(into: buffer, frameCount: 65536)
            guard buffer.frameLength > 0 else { break }   // 读完
            try accumulate(buffer: buffer, sumOfSquares: &sumOfSquares, sampleCount: &sampleCount)
            if buffer.frameLength < 65536 { break }       // 末尾部分块 = EOF
        }
        guard sampleCount > 0 else { return -Double.infinity }
        let rms = sqrt(sumOfSquares / sampleCount)
        guard rms > 0 else { return -Double.infinity }    // 静音文件
        return 20 * log10(rms)
    }

    /// 累加本块全部通道的平方和：float32 原值；int16 PCM 除 32768 线性化（R3）。
    private static func accumulate(
        buffer: AVAudioPCMBuffer,
        sumOfSquares: inout Double,
        sampleCount: inout Double
    ) throws {
        let frameLength = Int(buffer.frameLength)
        let channels = Int(buffer.format.channelCount)
        if let planar = buffer.floatChannelData {
            for ch in 0..<channels {
                let samples = planar[ch]
                for i in 0..<frameLength {
                    let v = Double(samples[i])
                    sumOfSquares += v * v
                }
                sampleCount += Double(frameLength)
            }
        } else if let planar = buffer.int16ChannelData {
            for ch in 0..<channels {
                let samples = planar[ch]
                for i in 0..<frameLength {
                    let v = Double(samples[i]) / 32768
                    sumOfSquares += v * v
                }
                sampleCount += Double(frameLength)
            }
        } else {
            // 本 SDK（26.2）无 interleaved float/int16 accessor（探针核实，R11⑦）——
            // interleaved PCM 显式报不支持（错误绝不静默）；常见曲库格式不受影响
            //（压缩音频 → float32 planar processingFormat；mono PCM 单通道无区别）。
            throw AnalyzeError.unsupportedSampleFormat
        }
    }

    private enum AnalyzeError: LocalizedError {
        case bufferAllocationFailed
        case unsupportedSampleFormat

        var errorDescription: String? {
            switch self {
            case .bufferAllocationFailed:
                return "音频缓冲区分配失败"
            case .unsupportedSampleFormat:
                return "不支持的采样格式（interleaved PCM；支持 float32/int16 planar）"
            }
        }
    }

    // MARK: - 排队回填（R4 钉死）

    /// 扫描曲库中"在设备上且未分析"的曲目，排队串行分析（R4 钉死）。
    ///
    /// - predicate：`replayGainDB == nil AND localState == 'onDevice' AND id != nil`；
    /// - 重入：单 `activeTask`（运行中再次调用 → no-op）；
    /// - 终止：inProgressID 单槽 + failedIDs——本 run 处理过的每个 id 都进 failedIDs
    ///  （成功/失败/跳过一律，本轮不再重取同一 id，保证循环必终结；见 report 设计注记）；
    /// - 主线程边界：spawn 的 task 继承 @MainActor（fetch/save 主线程）；
    ///   analyze 为 nonisolated async，解码本体离主线程；
    /// - save 失败 → Logger.error + onStorageError（surface 给用户，错误绝不静默）。
    @MainActor
    static func queueMissing(
        context: NSManagedObjectContext,
        root: URL?,
        onStorageError: ((String) -> Void)? = nil
    ) {
        guard let root else { return }           // 曲库未就绪 → 不排队（避免空转）
        guard activeTask == nil else { return }  // 重入 guard
        let task = Task(priority: .utility) {
            defer { activeTask = nil }
            var inProgressID: String?
            var failedIDs = Set<String>()
            while let trackID = nextMissing(
                context: context,
                inProgressID: inProgressID,
                excludedIDs: failedIDs
            ) {
                inProgressID = trackID
                failedIDs.insert(trackID)
                // 1) 解析文件（track 已删 / 文件缺失 → 跳过，不写回）。
                guard let track = fetchTrack(id: trackID, in: context),
                      FileManager.default.fileExists(
                          atPath: root.appendingPathComponent(track.relativePath).path
                      )
                else {
                    Self.logger.error("ReplayGain：曲目 \(trackID) 文件缺失，跳过分析")
                    inProgressID = nil
                    continue
                }
                // 2) 分析（离主线程）。
                let measuredDB: Double
                do {
                    measuredDB = try await analyze(
                        fileURL: root.appendingPathComponent(track.relativePath)
                    )
                } catch {
                    Self.logger.error(
                        "ReplayGain：曲目 \(trackID) 分析失败：\(error.localizedDescription)"
                    )
                    inProgressID = nil
                    continue
                }
                // 3) 主线程 re-fetch（分析期间 track 可能已删除 → 不写回）。
                guard let track = fetchTrack(id: trackID, in: context) else {
                    inProgressID = nil
                    continue
                }
                track.replayGainDB = NSNumber(
                    value: GainMath.gain(forMeasuredRMSdB: Float(measuredDB))
                )
                do {
                    try context.save()
                } catch {
                    // 错误绝不静默：日志 + surface（AppModel → storageError alert）。
                    Self.logger.error(
                        "ReplayGain：曲目 \(trackID) 写回保存失败：\(error.localizedDescription)"
                    )
                    onStorageError?("ReplayGain 保存失败：\(error.localizedDescription)")
                }
                inProgressID = nil
            }
        }
        activeTask = task
    }

    /// 每轮 re-fetch（R4）：待分析列表扣除 inProgressID / failedIDs；
    /// id 排序确定性取序（防饿死）。fetch 失败 → nil（记日志，结束本轮回填）。
    private static func nextMissing(
        context: NSManagedObjectContext,
        inProgressID: String?,
        excludedIDs: Set<String>
    ) -> String? {
        let excluded = excludedIDs.union(inProgressID.map { [$0] } ?? [])
        let request = NSFetchRequest<Track>(entityName: "Track")
        if excluded.isEmpty {
            request.predicate = NSPredicate(
                format: "replayGainDB == nil AND localState == 'onDevice' AND id != nil"
            )
        } else {
            request.predicate = NSPredicate(
                format: "replayGainDB == nil AND localState == 'onDevice' AND id != nil AND !(id IN %@)",
                excluded
            )
        }
        request.sortDescriptors = [NSSortDescriptor(key: "id", ascending: true)]
        request.fetchLimit = 1
        guard let results = try? context.fetch(request) else {
            Self.logger.error("ReplayGain：fetch 待分析列表失败，结束本轮回填")
            return nil
        }
        return results.first?.id
    }

    /// 按 id 取单条 track（读路径 `try?`，T7 先例；fetch miss → nil）。
    private static func fetchTrack(id: String, in context: NSManagedObjectContext) -> Track? {
        let request = NSFetchRequest<Track>(entityName: "Track")
        request.predicate = NSPredicate(format: "id == %@", id)
        request.fetchLimit = 1
        return (try? context.fetch(request))?.first
    }
}
