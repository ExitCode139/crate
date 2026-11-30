import SwiftUI

/// .ready 页占位（Task 7 换浏览 UI，并复用 toolbar 里的 ImportButton）。
/// T6 导入表面：toolbar"导入"按钮 + 顶部进度胶囊 + 失败 alert（中文文案）。
struct RootView: View {
    @ObservedObject var appModel: AppModel

    var body: some View {
        // .toolbar 需要导航上下文，NavigationStack 一并占位（Task 7 浏览 UI 的壳子）。
        NavigationStack {
            Text("Crate")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        ImportButton { stagedURLs in
                            await appModel.importPickedFiles(stagingURLs: stagedURLs)
                        }
                    }
                }
        }
        .overlay(alignment: .top) {
            if let (done, total) = appModel.importProgress {
                HStack(spacing: 8) {
                    ProgressView()
                    // total == 0 是预枚举完成前的过渡态（"导入中…"），之后为 (已完成, 总数)。
                    Text(total > 0 ? "导入中 \(done)/\(total)" : "导入中…")
                        .font(.footnote)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(.regularMaterial, in: Capsule())
                .padding(.top, 8)
            }
        }
        .alert("导入失败", isPresented: importErrorShown) {
            Button("好", role: .cancel) { }
        } message: {
            Text(appModel.importError ?? "")
        }
    }

    private var importErrorShown: Binding<Bool> {
        Binding(
            get: { appModel.importError != nil },
            set: { if !$0 { appModel.importError = nil } }
        )
    }
}
