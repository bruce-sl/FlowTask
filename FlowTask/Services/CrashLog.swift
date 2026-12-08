import Foundation

/// 把「App 跑到哪一步了」同步落盘，并在崩溃时尽量留下现场。
///
/// 为什么需要：这个工程在真机上闪退，但手上只有 Windows，拿不到 `.ips` 崩溃日志；
/// CI 只编译不运行，模拟器也不会复现。唯一可靠的办法是让 App 自己把脚印写到磁盘上。
///
/// 两个文件（`Application Support/FlowTaskRuntime/`）：
/// - `runtime.log`：最近若干条步骤（breadcrumb），每次覆盖写、定长裁剪，跑久了也不会撑爆；
/// - `crash.log`：只在崩溃时写。ObjC 异常能拿到名字、原因和调用栈；
///   Swift runtime trap（数组越界 / `fatalError`）只能拿到信号名，
///   所以要靠 `runtime.log` 的最后几行来定位到底走到了哪一步。
///
/// 写文件默认**批量**：步骤先攒在内存里，0.35 秒内的多次调用合并成一次写入。
///
/// 以前每记一步都 `open + write + fsync + close`，一次点击路径上有五六步，
/// 光磁盘同步就能吃掉几十毫秒 —— 用户感知就是「点一下日期卡一下」。
/// 现在只在崩溃回调、退到后台这类关键时刻强制落盘，正常路径不再碰磁盘。
enum CrashLog {
    private static let folder = URL.applicationSupportDirectory
        .appending(path: "FlowTaskRuntime", directoryHint: .isDirectory)
    static var runtimeURL: URL { folder.appending(path: "runtime.log") }
    static var crashURL: URL { folder.appending(path: "crash.log") }

    /// 保留的步骤条数：够覆盖一次交互，又不至于让日志膨胀。
    private static let maxLines = 500
    private static let lock = NSLock()
    private static var installed = false
    private static var lineCount = 0
    /// 还没落盘的行
    private static var pendingLines: [String] = []
    private static var flushScheduled = false

    // MARK: - 安装

    static func install() {
        guard !installed else { return }
        installed = true
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        trimAtLaunch()

        // ObjC 异常（SwiftData / CoreData / HealthKit / UIKit 里最常见的一类）：
        // 这里能拿到可读的名字、原因和符号化后的调用栈。
        //
        // 必须传一个 C 函数指针，不能传闭包 —— 闭包会捕获上下文，编译器直接拒绝。
        NSSetUncaughtExceptionHandler(flowTaskExceptionHandler)

        // 打开一个常驻 fd：信号处理函数里不能再 fopen，只能往已有的 fd 上 write。
        gCrashFD = open(crashURL.path, O_WRONLY | O_CREAT | O_APPEND, 0o644)
        for sig in [SIGABRT, SIGILL, SIGSEGV, SIGBUS, SIGFPE, SIGTRAP] {
            signal(sig, flowTaskSignalHandler)
        }

        append("==== 启动 \(stamp()) ====")
    }

    // MARK: - 步骤

    /// 合并窗口。
    ///
    /// 以前是每步都 `open + write + fsync`，一次点击五六个步骤就能吃掉几十毫秒；
    /// 后来改成 2 秒合并，但那个窗口对「刚启动就崩」的现场太长了 ——
    /// 崩在窗口内时最后几步还在内存里，等于什么都没留下。
    /// 现在 0.8 秒，并且写到 12 行就主动落盘一次：正常交互下磁盘压力仍然很小，
    /// 崩溃现场却基本完整。
    private static let flushDelay: TimeInterval = 0.8
    /// 攒到这么多行就先落一次盘。
    private static let flushThreshold = 12
    /// 内存队列上限：万一 flush 被拖住，也不会无限涨。
    private static let maxPendingLines = 300

    /// 记一步。只进内存队列，短窗口内合并成一次写盘。
    static func step(_ text: String) {
        append("[\(clock())] \(text)")
    }

    /// 记一步，并且**立刻落盘**。
    ///
    /// 给「崩在这里就什么都查不到」的那几步用：启动序列的每个阶段、页签切换、
    /// 任务完成 / 删除 / 改期的第一笔、同步的每个阶段。
    /// 一次 fsync 是毫秒级，这些位置一秒最多几次，不影响手感。
    static func mark(_ text: String) {
        step("★ " + text)
        flush()
    }

    private static func append(_ text: String) {
        lock.lock()
        pendingLines.append(text)
        if pendingLines.count > maxPendingLines {
            pendingLines.removeFirst(pendingLines.count - maxPendingLines)
        }
        let shouldFlushNow = !flushScheduled || pendingLines.count >= flushThreshold
        let shouldSchedule = !flushScheduled
        flushScheduled = true
        lock.unlock()

        if shouldSchedule {
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + flushDelay) {
                flush()
            }
        }
        // 队列积到阈值就自己落一次：崩溃时最多丢掉十几行，不会把整段现场吞掉。
        if shouldFlushNow && !shouldSchedule {
            flush()
        }
    }

    /// 把攒着的行一次写进 `runtime.log`。可重入；崩溃回调里会强制调一次。
    static func flush() {
        lock.lock()
        let lines = pendingLines
        pendingLines.removeAll(keepingCapacity: true)
        flushScheduled = false
        lock.unlock()

        guard !lines.isEmpty else { return }
        let payload = lines.joined(separator: "\n") + "\n"
        guard let data = payload.data(using: .utf8) else { return }

        if let handle = try? FileHandle(forWritingTo: runtimeURL) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
            try? handle.synchronize()
        } else {
            try? data.write(to: runtimeURL)
        }

        lock.lock()
        lineCount += lines.count
        let shouldTrim = lineCount % 200 == 0 || lineCount > maxLines * 2
        lock.unlock()
        if shouldTrim { trimRuntimeLog() }
    }

    /// 撤销启动时裁剪，只留最近 `maxLines` 行。
    private static func trimRuntimeLog() {
        guard let text = try? String(contentsOf: runtimeURL, encoding: .utf8) else { return }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.count > maxLines else { return }
        let kept = lines.suffix(maxLines).joined(separator: "\n")
        try? kept.data(using: .utf8)?.write(to: runtimeURL)
        lineCount = maxLines
    }

    private static func trimAtLaunch() {
        trimRuntimeLog()
        // 每次启动在日志里开一个新段落，方便对齐「这一次运行」。
        append("")
    }

    // MARK: - 读取

    static func recentLines(_ count: Int) -> String {
        // 先把手里的队列落盘，否则最后几步（最关键的几步）还在内存里。
        flush()
        guard let text = try? String(contentsOf: runtimeURL, encoding: .utf8) else { return "(无)" }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        return lines.suffix(count).joined(separator: "\n")
    }

    /// 上一次运行留下的崩溃记录（没有就返回 nil）。
    static func lastCrash() -> String? {
        guard let text = try? String(contentsOf: crashURL, encoding: .utf8),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }

    /// 把两份日志复制一份到 Documents，配合 `UIFileSharingEnabled`
    /// 就能在「文件」App 里直接取出来发给别人。
    static func copyToDocuments() {
        flush()
        let documents = URL.documentsDirectory
        try? FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        for url in [runtimeURL, crashURL] {
            let target = documents.appending(path: url.lastPathComponent)
            try? FileManager.default.removeItem(at: target)
            try? FileManager.default.copyItem(at: url, to: target)
        }
    }

    /// 清空两份日志（用户在设置里点「清除诊断」时用）。
    static func clear() {
        lock.lock()
        pendingLines.removeAll()
        try? FileManager.default.removeItem(at: runtimeURL)
        try? FileManager.default.removeItem(at: crashURL)
        lineCount = 0
        lock.unlock()
    }

    /// ObjC 异常落盘。由全局函数 `flowTaskExceptionHandler` 转发进来（C 函数指针不能捕获上下文）。
    fileprivate static func handleException(_ exception: NSException) {
        let stack = exception.callStackSymbols.prefix(40).joined(separator: "\n")
        writeCrash("""
        ==== 崩溃（ObjC 异常）====
        时间: \(stamp())
        名称: \(exception.name.rawValue)
        原因: \(exception.reason ?? "(无)")
        调用栈:
        \(stack)
        崩溃前最后几步:
        \(recentLines(30))
        """)
    }

    static func writeCrash(_ text: String) {
        guard let data = (text + "\n").data(using: .utf8) else { return }
        if let handle = try? FileHandle(forWritingTo: crashURL) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
            try? handle.synchronize()
        } else {
            try? data.write(to: crashURL)
        }
    }

    private static func stamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.string(from: Date())
    }

    private static func clock() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter.string(from: Date())
    }
}

// MARK: - 信号处理

/// 常驻的文件描述符：信号处理函数里只能做信号安全的系统调用，不能再打开文件。
private var gCrashFD: Int32 = -1

private func flowTaskSignalHandler(_ sig: Int32) {
    if gCrashFD >= 0 {
        var buffer = [CChar](repeating: 0, count: 32)
        var index = 0
        for byte in "CRASH-SIGNAL ".utf8 {
            buffer[index] = CChar(bitPattern: byte)
            index += 1
        }
        if sig >= 10 {
            buffer[index] = CChar(48 + sig / 10)
            index += 1
        }
        buffer[index] = CChar(48 + sig % 10)
        index += 1
        buffer[index] = 10
        index += 1
        _ = write(gCrashFD, buffer, index)
        fsync(gCrashFD)
    }
    // 恢复默认处理再重新抛，系统那边照旧记录崩溃（否则设备上看不到崩溃报告）。
    signal(sig, SIG_DFL)
    raise(sig)
}

/// ObjC 异常的统一入口：`NSSetUncaughtExceptionHandler` 只接受 C 函数指针。
private func flowTaskExceptionHandler(_ exception: NSException) {
    CrashLog.handleException(exception)
}
