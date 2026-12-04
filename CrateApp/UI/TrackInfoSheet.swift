import PhotosUI
import SwiftUI

/// 歌曲信息 sheet（T7）：
/// - 可编辑：标题 / 艺术家 / 专辑 / 年份 / 流派（改完即 save，DidSave 通知刷新各 tab）；
/// - PhotosPicker 封面 → coverArtData；
/// - 只读：relativePath / fileSize（可读）/ 时长（m:ss）；
/// - missing 状态：显示"文件缺失"说明（裁决 1）。
struct TrackInfoSheet: View {
    let track: Track
    @ObservedObject var browser: LibraryBrowser

    @Environment(\.dismiss) private var dismiss
    @State private var selectedCoverItem: PhotosPickerItem?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 12) {
                        TrackCoverView(data: track.coverArtData, size: 64)
                        PhotosPicker(selection: $selectedCoverItem, matching: .images) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("更换封面")
                                    .font(.subheadline)
                                Text("从照片选择")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.bordered)
                    }
                }

                if track.localStateValue == .missing {
                    Section {
                        Label("文件缺失：本地曲库未找到该文件，文件恢复（iCloud 同步或重新导入）前无法播放。",
                              systemImage: "exclamationmark.triangle")
                            .font(.subheadline)
                            .foregroundStyle(.orange)
                    }
                }

                Section("信息") {
                    TextField("标题", text: stringBinding(\.title))
                    TextField("艺术家", text: stringBinding(\.artist))
                    TextField("专辑", text: stringBinding(\.album))
                    TextField("年份", text: yearBinding)
                        .keyboardType(.numberPad)
                    TextField("流派", text: stringBinding(\.genre))
                }

                Section("文件（只读）") {
                    LabeledContent("路径", value: track.relativePath)
                    LabeledContent("大小", value: track.formattedSize)
                    LabeledContent("时长", value: track.formattedDuration)
                    LabeledContent("ReplayGain", value: track.formattedReplayGain)
                }
            }
            .navigationTitle("歌曲信息")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .onChange(of: selectedCoverItem) { _, item in
                guard let item else { return }
                Task {
                    if let data = try? await item.loadTransferable(type: Data.self) {
                        track.coverArtData = data
                        save()
                    }
                    selectedCoverItem = nil
                }
            }
        }
    }

    /// 可选 String 属性 → TextField binding；空串存 nil（与"未设置"一致），每次修改即 save。
    private func stringBinding(_ keyPath: ReferenceWritableKeyPath<Track, String?>) -> Binding<String> {
        Binding(
            get: { track[keyPath: keyPath] ?? "" },
            set: {
                track[keyPath: keyPath] = $0.isEmpty ? nil : $0
                save()
            }
        )
    }

    /// 年份：文本 ↔ NSNumber（非数字输入 → nil）。
    private var yearBinding: Binding<String> {
        Binding(
            get: { track.year.map { String($0.intValue) } ?? "" },
            set: {
                track.year = Int($0).map(NSNumber.init)
                save()
            }
        )
    }

    /// 错误绝不静默（Fix round 1b，与 F3 同原则）：save 失败 → browser.saveError，
    /// 由 RootView 既有的"保存失败" alert surface 给用户（本 sheet 不重复挂 alert）。
    private func save() {
        do {
            try browser.context.save()
        } catch {
            browser.saveError = LibraryBrowser.saveFailedMessage
        }
    }
}
