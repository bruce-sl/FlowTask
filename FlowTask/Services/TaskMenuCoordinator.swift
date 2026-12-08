import SwiftUI
import SwiftData

/// 全 App 统一的任务菜单 / 详情入口。
///
/// 之前各页面各自维护 `menuTask` / `editingTask`：
/// - 任务列表用系统 `.contextMenu`，周视图用自定义液态玻璃浮层，样式不一致；
/// - 周视图的菜单挂在 `WeekGridPage.overlay` 里，会被分页容器的 `.clipped()` 裁切，
///   遮罩与动画叠加还会闪烁（用户反馈「菜单显示有 bug」）。
///
/// 现在统一放在 RootView 顶层：所有页面长按任务 → 同一个液态玻璃菜单；
/// 点按任务 → 同一个详情页。菜单显示在最顶层，不受任何页面裁剪 / 手势影响，
/// 并且菜单显示时周视图会禁用切周手势。
final class TaskMenuCoordinator: ObservableObject {
    @Published var menuTask: TaskItem?
    @Published var editingTask: TaskItem?
    /// 待确认删除的任务：非空时 RootView 顶层弹出「确定删除」确认框。
    /// 删除是唯一不可撤销的操作，菜单里的「删除」只负责把它放进来，
    /// 真正 `context.delete` 由确认框里的「删除」按钮执行。
    @Published var pendingDeleteTask: TaskItem?
    /// 长按卡片在全局坐标系里的位置：有值时菜单锚定在卡片旁（参考滴答清单式弹层），
    /// 没有值时（任务列表 / 搜索结果等）退回居中显示。
    @Published var menuAnchor: CGRect? = nil

    /// 长按任务：弹出统一快捷菜单
    func present(_ task: TaskItem, anchor: CGRect? = nil) {
        guard menuTask?.uuid != task.uuid else { return }
        if let anchor, !anchor.isEmpty {
            menuAnchor = anchor
        } else {
            menuAnchor = nil
        }
        menuTask = task
    }

    /// 关闭菜单
    func close() {
        menuTask = nil
        menuAnchor = nil
    }

    /// 点按任务 / 菜单里的「编辑」：打开统一详情页
    func edit(_ task: TaskItem) {
        menuTask = nil
        editingTask = task
    }

    /// 菜单里点了「删除」：先收起菜单，稍等系统菜单的收起动画再弹确认框。
    /// 不等待的话，确认框会和正在淡出的菜单叠在一起，像是「点删除没反应」。
    func requestDelete(_ task: TaskItem) {
        menuTask = nil
        menuAnchor = nil
        let target = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { [weak self] in
            self?.pendingDeleteTask = target
        }
    }

    /// 取消删除：什么都不做，任务保留
    func cancelDelete() {
        pendingDeleteTask = nil
    }

    /// 确认删除：先收起确认框，真正的 `context.delete` 由确认框自己执行（它持有 modelContext）
    func confirmDelete() {
        pendingDeleteTask = nil
    }
}
