import CarPlay
import UIKit

/// T14（R2 钉死）：CarPlay 模板场景 delegate。
///
/// 注册机制（R1，SDK 实证）：Info.plist UIApplicationSceneManifest → UISceneConfigurations →
/// CPTemplateApplicationSceneSessionRoleApplication → 本类（project.yml info properties 生成；
/// `$(PRODUCT_MODULE_NAME)` 展开先例 = ShareExt NSExtensionPrincipalClass）。
/// SDK 依据：CarPlay.framework/Headers/CPTemplateApplicationScene.h——role 常量、
/// CPTemplateApplicationScene 类、CPTemplateApplicationSceneDelegate 协议（didConnect/didDisconnect
/// 用 iOS 14+ 无窗口变体——非导航 app 的正确变体，头注 "other apps should use the variant
/// that does not provide a window"）。
///
/// 硬门禁（R1）：SwiftUI WindowGroup 主场景不受 manifest 影响——模拟器 launch 验证见 T14 报告。
///
/// T16（R1 接线）：didConnect 尾部预取 `prefetchService.prefetch(upNext, limit: .carConnect)`——
/// 只预取不起播（spec 7.5 builder 决定）；PrefetchLimits.carConnect 常量自此兑现（T14 注释待接线）。
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {

    /// R5：app 所有的 coordinator 强引用（经 AppModel.shared 取用）；零所有权转移、零环
    /// （PlayerCoordinator 绝不反向持有本类）。断连即释放。
    private var coordinator: PlayerCoordinator?

    func templateApplicationScene(_ templateApplicationScene: CPTemplateApplicationScene,
                                  didConnect interfaceController: CPInterfaceController) {
        // UIKit 保证场景 delegate 回调主线程投递；AppModel / PlayerCoordinator 为 @MainActor。
        MainActor.assumeIsolated {
            // R5：每次连接新建 rootTemplate（歌单/专辑列表可能已变）。
            guard let appModel = AppModel.shared else {
                // AppModel 未就绪（理论上不发生：@StateObject 与 app 同生命周期）——空态兜底，绝不 crash。
                let empty = CPListTemplate(title: "Crate", sections: [])
                empty.emptyViewTitleVariants = ["Crate 未就绪"]
                interfaceController.setRootTemplate(empty, animated: true)
                return
            }
            let coordinator = appModel.player
            self.coordinator = coordinator
            let root = CarPlayTemplates.root(
                coordinator: coordinator,
                context: appModel.mainContext,
                interfaceController: interfaceController
            )
            interfaceController.setRootTemplate(root, animated: true)
            // T16（R1 接线，spec 7.5）：车机连接 = 只预取不起播——upNext 前 PrefetchLimits.carConnect 首；
            // best-effort 零 surface（T13 R3）；upNext 空 / fetch miss → PrefetchService log 返回自然 no-op。
            appModel.prefetchService.prefetch(
                trackIDs: appModel.player.state.upNext,
                limit: PrefetchLimits.carConnect
            )
        }
    }

    func templateApplicationScene(_ templateApplicationScene: CPTemplateApplicationScene,
                                  didDisconnect interfaceController: CPInterfaceController) {
        // R5：释放强引用（模板由 CarPlay 拥有，场景销毁时系统回收；coordinator 归 app，不断播放）。
        coordinator = nil
    }
}