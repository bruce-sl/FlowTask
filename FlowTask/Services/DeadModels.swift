import Foundation

/// 「已经删掉、但可能还有视图握着」的模型登记簿。
///
/// ## 为什么需要
///
/// SwiftData 里对一个**已删除**的模型读任何属性（`task.title`、`task.dueDate`…）
/// 不会返回默认值，而是直接 `_assertionFailure` —— 进程当场 SIGTRAP，日志里只剩一行
/// `CRASH-SIGNAL 5`，栈上全是 `SwiftData` 看不懂的地址。
///
/// `context.delete` 之后到 `@Query` 真正刷新之间有一个窗口：这期间视图可能还会
/// 求值一次 body（列表做增删动画、`@Query` 变更通知、`state` 变化都会触发），
/// 只要那一次 body 碰巧读到了被删的那几条，就是一次闪退。同步里 `mirrorDeletions`
/// 一次删掉十几条（系统侧被删的提醒事项）、用户在日历页删任务，都会撞上这个窗口。
///
/// ## 做法
///
/// 删除**之前**先 `bury()`：登记 `ObjectIdentifier`（只是指针，不读任何属性，绝对安全）。
/// 之后所有「遍历任务」的地方先问一句 `isDead()`，命中就跳过 ——
/// 被删的模型从此不会再被任何视图读过。
///
/// 同时把对象**强引用**住：地址不被复用，`ObjectIdentifier` 就不会误伤同名新对象；
/// 超过 5 秒的登记会自动清掉（行退场动画最长也就 0.4 秒），内存不会涨。
enum DeadModels {
    private static let lock = NSLock()
    private static var entries: [ObjectIdentifier: (object: AnyObject, at: Date)] = [:]
    /// 清账阈值：超过这个数量的旧登记顺手扫一遍。
    private static let sweepThreshold = 32

    /// 登记一个「马上要被删掉」的对象。**必须在 `context.delete` 之前调用。**
    static func bury(_ object: AnyObject) {
        lock.lock()
        entries[ObjectIdentifier(object)] = (object, Date())
        let needsSweep = entries.count > sweepThreshold
        lock.unlock()
        if needsSweep { sweep(olderThan: 5) }
    }

    /// 这个对象是不是已经被删了（或马上要被删）。只比指针，不碰任何属性。
    static func isDead(_ object: AnyObject) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return entries[ObjectIdentifier(object)] != nil
    }

    /// 登记簿是不是空的。空的时候各处可以走快路径，不产生任何开销。
    static var isEmpty: Bool {
        lock.lock()
        defer { lock.unlock() }
        return entries.isEmpty
    }

    /// 清掉超过 `age` 秒的登记。退场动画最多 0.4 秒，5 秒足够宽松；
    /// 清完之后这些对象也早已不在 `@Query` 的结果里了。
    static func sweep(olderThan age: TimeInterval = 5) {
        lock.lock()
        let cutoff = Date().addingTimeInterval(-age)
        entries = entries.filter { $0.value.at > cutoff }
        lock.unlock()
    }
}

extension Array where Element: AnyObject {
    /// 去掉已经 bury 过的元素。遍历任务列表前先用一次，后面就可以放心读属性。
    func excludingDead() -> [Element] {
        guard !isEmpty, !DeadModels.isEmpty else { return self }
        return filter { !DeadModels.isDead($0) }
    }
}
