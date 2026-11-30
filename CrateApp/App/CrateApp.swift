import SwiftUI

@main
struct CrateApp: App {
    @StateObject private var appModel = AppModel()

    var body: some Scene {
        WindowGroup {
            Group {
                switch appModel.phase {
                case .onboarding:
                    OnboardingView()
                case .indexing:
                    IndexingView()
                case .ready:
                    RootView()
                }
            }
            // .task 在 view 出现时启动首次启动流程（start() 幂等，重复出现不会重跑）。
            .task { await appModel.start() }
        }
    }
}

/// 未登录 iCloud 的引导页（文案钉死：Task 5 brief / Review Focus #5）。
private struct OnboardingView: View {
    var body: some View {
        VStack(spacing: 12) {
            Text("Crate 需要 iCloud 来同步你的曲库")
                .font(.headline)
            Text("请在 设置 → Apple 账户 中登录 iCloud 后，重新启动 Crate。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .padding()
    }
}

/// 首次索引进度页。indeterminate——Indexer 接口钉死无进度回调，只能显示"进行中"。
private struct IndexingView: View {
    var body: some View {
        VStack(spacing: 16) {
            ProgressView()
            Text("正在整理曲库…")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .padding()
    }
}
