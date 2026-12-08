import Foundation
import EventKit

/// EventKit 至今没有公开「旗标 / 紧急」属性（iOS 26.2 的 Urgent 基于 AlarmKit，
/// 只暴露给系统提醒事项 App）。这里用逐级 KVC 尝试读取系统内部状态：
/// - 每一级都先做 `responds(to:)` 检查，只有确实存在 getter 才调用 `value(forKey:)`，
///   因此不会走到 `valueForUndefinedKey:` 抛出 Swift 无法捕获的 NSException。
/// - 任一环节缺失 / 类型不符就返回 nil，调用方自动降级到备注标记，绝不崩溃。
/// 读取失败是预期行为（Apple 未承诺内部结构），不会影响同步主流程。
extension EKReminder {

    private func ft_read(_ keys: [String]) -> Any? {
        var current: NSObject = self
        for key in keys {
            let selector = NSSelectorFromString(key)
            guard current.responds(to: selector) else { return nil }
            guard let next = current.value(forKey: key) else { return nil }
            guard let object = next as? NSObject else { return next }
            current = object
        }
        return current
    }

    /// 系统提醒事项里手动打上的旗标；nil 表示读不到（用备注标记兜底）。
    var ft_flagged: Bool? {
        let paths: [[String]] = [
            ["backingObject", "_reminder", "flaggedContext", "flagged"],
            ["backingObject", "_reminder", "flagged"],
            ["backingObject", "_reminder", "isFlagged"],
            ["flaggedContext", "flagged"]
        ]
        for path in paths {
            if let number = ft_read(path) as? NSNumber { return number.boolValue }
        }
        return nil
    }

    /// iOS 26.2+ 提醒事项的「紧急」标记；nil 表示读不到。
    var ft_urgent: Bool? {
        let paths: [[String]] = [
            ["backingObject", "_reminder", "urgentContext", "urgent"],
            ["backingObject", "_reminder", "isUrgent"],
            ["backingObject", "_reminder", "urgent"],
            ["urgentContext", "urgent"]
        ]
        for path in paths {
            if let number = ft_read(path) as? NSNumber { return number.boolValue }
        }
        return nil
    }
}
