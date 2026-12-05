import SwiftUI
import Intents
import UIKit

@main
struct CrateApp: App {
    // T15（R2）：最小 AppDelegate 投递器——仅 application(_:handlerFor:) 返回 intent handler。
    @UIApplicationDelegateAdaptor(CrateAppDelegate.self) private var appDelegate
    @StateObject private var appModel = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            Group {
                switch appModel.phase {
                case .onboarding:
                    OnboardingView()
                case .indexing:
                    IndexingView()
                case .ready:
                    RootView(appModel: appModel)
                }
            }
            // .task 在 view 出现时启动首次启动流程（start() 幂等，重复出现不会重跑）。
            .task {
                await appModel.start()
                // T15（R3）：启动 becomeCurrent（曲库计数刷新；失败只 log 绝不 crash——
                // refresh 无抛出路径，count fetch 失败兜底 0）。
                SiriMediaContext.refresh(on: appModel.mainContext)
            }
            // T6：每次回到前台消费 App Group 导入队列（start() 结尾的调用覆盖 launch 场景）。
            // handleForeground / runImport 均显式 @MainActor，@Published 写入在主 actor 串行发生；
            // 重复触发安全：进行中的导入被 handleForeground 的 importProgress 重入 guard 挡住，空队列 takeAll 返回 []。
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase == .active {
                    Task { await appModel.handleForeground() }
                }
            }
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

/// T15（R2）：最小 AppDelegate——**仅**实现 application(_:handlerFor:) 投递 intent handler。
/// 绝不实现 configurationForConnectingSceneSession（T14 Info.plist UIApplicationSceneManifest
/// 保持场景配置唯一 source of truth；硬门禁：模拟器 launch 验证见 T15 报告）。
final class CrateAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, handlerFor intent: INIntent) -> Any? {
        intent is INPlayMediaIntent ? PlayMediaIntentHandler() : nil
    }
}
