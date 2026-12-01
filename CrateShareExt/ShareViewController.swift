import UIKit
import UniformTypeIdentifiers

/// "共享到 Crate" 扩展（NSExtensionPrincipalClass）。
///
/// 流程：每个 NSExtensionItem 附件 → 取音频文件表示（优先 UTType.audio，
/// 失败则按序尝试已知音频 UTI 集合，含 org.xiph.flac）→ 写临时文件 →
/// `PendingImports.add(fileURL:)`（best-effort，单项失败不中断其他项）。
///
/// 系统完成 toast 的文案不可自定义（completeRequest 只展示系统默认文案）——
/// 扩展 UI 内的状态文案由本类控制。v1 不做后台完成：主 App 下次 launch/foreground 消费队列。
public class ShareViewController: UIViewController {

    private let statusLabel = UILabel()

    public override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.text = "正在加入 Crate 导入队列…"
        statusLabel.font = .systemFont(ofSize: 16, weight: .medium)
        statusLabel.textColor = .label
        statusLabel.textAlignment = .center
        view.addSubview(statusLabel)
        NSLayoutConstraint.activate([
            statusLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            statusLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            statusLabel.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 24),
            statusLabel.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -24),
        ])

        importAttachments()
    }

    private func importAttachments() {
        guard let extensionContext else {
            // 系统在生产环境总会注入 extension context，此分支实际不可达；
            // completeRequest 离不开 context，此处无调用可做——分支保留是有意的，不是疏漏（Fix round 1 注释）。
            statusLabel.text = "无法访问共享内容"
            return
        }
        let items = extensionContext.inputItems.compactMap { $0 as? NSExtensionItem }
        var added = 0
        for item in items {
            for attachment in item.attachments ?? [] {
                if Self.addAttachment(attachment) {
                    added += 1
                }
            }
        }
        // 钉死文案（有可导入音频时）；共享面板按 NSExtensionActivationRule 只显示音频文件，
        // 理论上 added 恒 > 0，0 是兜底分支（如容器写入失败）。
        statusLabel.text = added > 0 ? "已加入 Crate 导入队列" : "未找到可导入的音频文件"
        // 本扩展不返回 items（单向导入队列），returningItems 传 nil。
        extensionContext.completeRequest(returningItems: nil)
    }

    /// 单个附件：取音频文件表示 → 写临时文件 → PendingImports.add。best-effort：失败返回 false。
    private static func addAttachment(_ provider: NSItemProvider) -> Bool {
        guard let fileURL = fileURL(for: provider) else { return false }
        do {
            try PendingImports.add(fileURL: fileURL)
            // 副本已进 App Group 容器 → 清理本次附件的临时文件与（已空的）临时目录
            //（Fix round 1：旧实现从不删临时副本，共享一个 200MB FLAC 会在 temp 留 200MB 重复直到系统回收）。
            let fileManager = FileManager.default
            try? fileManager.removeItem(at: fileURL)
            let tempDir = fileURL.deletingLastPathComponent()
            if (try? fileManager.contentsOfDirectory(atPath: tempDir.path))?.isEmpty == true {
                try? fileManager.removeItem(at: tempDir)
            }
            return true
        } catch {
            return false
        }
    }

    /// 优先 `UTType.audio`；失败则按序尝试已知音频 UTI（含 org.xiph.flac）。
    /// 注：NSItemProvider 无 supportedTypeIdentifiers API——对已知集合逐个
    /// `hasItemConformingToTypeIdentifier` 实现同等筛选。
    private static func fileURL(for provider: NSItemProvider) -> URL? {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CrateShare-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            return nil
        }

        if provider.hasItemConformingToTypeIdentifier(UTType.audio.identifier),
           let url = fileRepresentation(of: provider, typeIdentifier: UTType.audio.identifier, into: directory) {
            return url
        }
        for identifier in knownAudioTypeIdentifiers where provider.hasItemConformingToTypeIdentifier(identifier) {
            if let url = fileRepresentation(of: provider, typeIdentifier: identifier, into: directory) {
                return url
            }
        }
        return nil
    }

    /// loadFileRepresentation 的同步包装：回调内必须立即复制（系统给的临时 URL 不能跨出回调）。
    /// 扩展进程无长任务，semaphore 等待在可接受范围内。
    private static func fileRepresentation(
        of provider: NSItemProvider,
        typeIdentifier: String,
        into directory: URL
    ) -> URL? {
        let fileManager = FileManager.default
        let lock = NSLock()
        var written: URL?
        let done = DispatchSemaphore(value: 0)
        provider.loadFileRepresentation(forTypeIdentifier: typeIdentifier) { tempURL, error in
            defer { done.signal() }
            guard let tempURL, error == nil else { return }
            let destination = directory.appendingPathComponent(UUID().uuidString + "-" + tempURL.lastPathComponent)
            do {
                try fileManager.copyItem(at: tempURL, to: destination)
                lock.lock()
                written = destination
                lock.unlock()
            } catch {
                // best-effort：该类型加载失败，由调用方尝试下一个 UTI
            }
        }
        done.wait()
        return written
    }

    /// 已知音频 UTI（有序——回退尝试顺序）。含 org.xiph.flac（iOS 无系统 FLAC UTI——
    /// 本扩展 Info.plist 的 UTImportedTypeDeclarations 声明了它，否则共享面板会过滤掉 .flac）。
    private static let knownAudioTypeIdentifiers: [String] = [
        "public.mp3",
        "public.aac-audio",
        "com.apple.m4a-audio",
        "public.wav",
        "com.apple.coreaudio-format",
        "com.apple.alac-audio",
        "org.xiph.flac",
        "public.audio",
    ]
}
