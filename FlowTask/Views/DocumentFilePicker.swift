import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 自己包一层 `UIDocumentPickerViewController`，替掉 SwiftUI 的 `.fileImporter`。
///
/// 为什么必须换：
/// 1. SwiftUI 的 `fileImporter` 走的是「原地打开」语义，对**包（package）**——也就是
///    Days Matter 备份出来的 `.dmbaks`（看着像文件，其实是带目录结构和图标缩略图的包）——
///    在列表里是禁选状态。点上去没有任何反应，既没有回调也没有提示，用户只会觉得「坏了」。
/// 2. 这里用 `asCopy: true`（导入语义）：系统先把选中的东西拷进本 App 的临时目录再交给我们。
///    对包来说拷贝是整包搬，后续用 `FileManager` 遍历包内文件就不会被沙盒挡在外面。
/// 3. 类型也放宽到 `.item` + `.folder`：前者覆盖所有普通文件（含未声明扩展名的动态类型），
///    后者让「点进去选里面的文件」也能走通。
struct DocumentFilePicker: UIViewControllerRepresentable {
    let contentTypes: [UTType]
    let onPick: (URL) -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick, onCancel: onCancel)
    }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        // 类型列表为空时给个兜底，否则 picker 一个文件都不让选。
        let types = contentTypes.isEmpty ? [UTType.item] : contentTypes
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
        picker.delegate = context.coordinator
        picker.allowsMultipleSelection = false
        // 把扩展名露出来，用户能确认自己点的到底是 .dmbaks 还是别的。
        picker.shouldShowFileExtensions = true
        return picker
    }

    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        private let onPick: (URL) -> Void
        private let onCancel: () -> Void

        init(onPick: @escaping (URL) -> Void, onCancel: @escaping () -> Void) {
            self.onPick = onPick
            self.onCancel = onCancel
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            guard let url = urls.first else {
                onCancel()
                return
            }
            onPick(url)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onCancel()
        }
    }
}
