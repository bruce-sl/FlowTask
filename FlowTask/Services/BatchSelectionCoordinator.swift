import SwiftUI

/// 多选态的全局开关：任务页进入多选时把系统底部模块栏收起，
/// 让批量操作栏正好占用模块栏原来的位置。
///
/// 只放一个布尔值，不参与任何数据逻辑；页面退出（切 Tab / 关页面）时
/// 由 TaskListView 在 onDisappear 里复位，不会把模块栏永久藏起来。
final class BatchSelectionCoordinator: ObservableObject {
    @Published private(set) var isActive = false

    func setActive(_ active: Bool) {
        guard active != isActive else { return }
        isActive = active
    }
}
