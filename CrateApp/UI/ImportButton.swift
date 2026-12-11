import SwiftUI
import UniformTypeIdentifiers

/// 可复用"导入"按钮：UIDocumentPicker 多选（音频 + 文件夹，`asCopy: true`）。
///
/// 关键约束：`asCopy: true` 交出的是**临时 URL**，绝不能跨 async 边界（回调返回后系统即回收）——
/// 所以在 documentPicker 的 `didPick`（同步上下文）里先把选中内容复制进 app-temp staging 目录
/// （文件夹递归、结构保留），再把 staging URLs 交给异步导入闭包。
///
/// Task 7 用浏览 UI 替换 RootView 时直接复用本组件（只依赖 onPick 闭包，不碰 AppModel 内部）。
struct ImportButton: View {
    /// 异步导入缝：接收 staging URLs。
    let onPick: ([URL]) async -> Void

    @State private var presentPicker = false

    var body: some View {
        Button {
            presentPicker = true
        } label: {
            Label("导入", systemImage: "square.and.arrow.down")
        }
        // Task 2：导入按钮标识（UI 测试选择器）。
        .a11y(A11yID.importButton)
        // 透明宿主 VC 挂在按钮背后，负责从 window 内 present document picker。
        .background(
            DocumentPickerRepresentable(isPresenting: $presentPicker) { stagedURLs in
                Task { @MainActor in
                    await onPick(stagedURLs)
                }
            }
        )
    }
}

// MARK: - 宿主 VC（present 锚点）

private struct DocumentPickerRepresentable: UIViewControllerRepresentable {
    @Binding var isPresenting: Bool
    let onPicked: ([URL]) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIViewController(context: Context) -> DocumentPickerHostViewController {
        let host = DocumentPickerHostViewController()
        host.delegate = context.coordinator
        return host
    }

    func updateUIViewController(_ uiViewController: DocumentPickerHostViewController, context: Context) {
        guard isPresenting else { return }
        // 延迟复位，避免 "modifying state during view update"。
        DispatchQueue.main.async {
            isPresenting = false
        }
        uiViewController.presentDocumentPicker()
    }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        private var parent: DocumentPickerRepresentable

        init(_ parent: DocumentPickerRepresentable) {
            self.parent = parent
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPick URLs: [URL]) {
            // 同步 staging：picker 临时 URL 不能跨 async 边界。
            let staged = Self.stage(urls: URLs)
            parent.onPicked(staged)
        }

        func documentPickerDidCancel(_ controller: UIDocumentPickerViewController) {}

        /// 每个选中项复制进新建的 app-temp staging 目录（文件夹递归，结构保留）。
        /// 返回 staging 顶层 URLs（与选中项一一对应）。
        static func stage(urls: [URL]) -> [URL] {
            let fileManager = FileManager.default
            let staging = fileManager.temporaryDirectory
                .appendingPathComponent("Crate-PickerStaging-\(UUID().uuidString)", isDirectory: true)
            do {
                try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
            } catch {
                return []
            }
            var staged: [URL] = []
            var usedNames = Set<String>()
            for url in urls {
                // 同名碰撞（文件夹与散文件同名等边界情况）→ UUID 前缀兜底，绝不互相覆盖。
                var name = url.lastPathComponent
                if usedNames.contains(name) {
                    name = UUID().uuidString + "-" + name
                }
                usedNames.insert(name)
                let destination = staging.appendingPathComponent(name)
                if (try? fileManager.copyItem(at: url, to: destination)) != nil {
                    staged.append(destination)
                }
            }
            return staged
        }
    }
}

private final class DocumentPickerHostViewController: UIViewController {
    weak var delegate: UIDocumentPickerDelegate?

    override func loadView() {
        view = UIView()
        view.backgroundColor = .clear
    }

    func presentDocumentPicker() {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.audio, .folder], asCopy: true)
        picker.allowsMultipleSelection = true
        picker.delegate = delegate
        present(picker, animated: true)
    }
}
