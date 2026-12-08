import Foundation
import QuartzCore

/// 主线程耗时探针。
///
/// 为什么要有这个东西：手上只有 Windows，拿不到 Instruments，CI 只编译不运行，
/// 所以「哪里卡」一直靠猜。这个探针在**真机**上把耗时的活儿量出来，超过阈值就写进
/// 运行诊断的日志（`CrashLog`），用户导出一次诊断就等于给我们做了一次采样。
///
/// 用法：
/// ```swift
/// Perf.measure("同步：推送待同步任务") { pushLocalChanges(context: context) }
/// ```
/// 只在超过 `threshold`（默认 80ms，一帧 16.7ms 的 5 倍）时记一行，
/// 所以正常情况下不会写盘、也不会刷屏。
enum Perf {
    /// 超过这个时长才记一笔。
    static var threshold: Double = 0.08

    @inline(__always)
    @discardableResult
    static func measure<T>(_ name: String, threshold: Double? = nil, _ work: () -> T) -> T {
        let barrier = Double(threshold ?? Perf.threshold)
        let start = CACurrentMediaTime()
        let result = work()
        let cost = CACurrentMediaTime() - start
        if cost >= barrier {
            CrashLog.step(String(format: "慢 %.0fms：%@", cost * 1000, name))
        }
        return result
    }

    /// 只记一笔「开始」，配合 `end` 用来量跨异步边界的耗时（比如 EventKit 的回调）。
    static func begin() -> CFTimeInterval { CACurrentMediaTime() }

    static func end(_ name: String, since start: CFTimeInterval, threshold: Double? = nil) {
        let cost = CACurrentMediaTime() - start
        if cost >= (threshold ?? Perf.threshold) {
            CrashLog.step(String(format: "慢 %.0fms：%@", cost * 1000, name))
        }
    }
}
