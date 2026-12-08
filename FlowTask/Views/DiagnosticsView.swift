import SwiftUI
import UIKit

/// 诊断页：把「上一次崩溃」和「崩溃前最后几十步」原样摆出来。
///
/// 之所以做成可复制 / 可分享：这个工程在真机上闪退时，开发这边拿不到 `.ips`。
/// 让用户把这段文字发过来，比反复描述「点一下就闪退」有用得多。
struct DiagnosticsView: View {
    @Environment(\.modelContext) private var context
    @EnvironmentObject private var notificationService: NotificationService

    @State private var crashText: String?
    @State private var steps: String = ""
    @State private var copied = false
    @State private var audit: ReminderAudit?

    var body: some View {
        Form {
            reminderSection

            Section {
                if let crashText {
                    Text(crashText)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                } else {
                    Text("没有崩溃记录。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("上一次崩溃")
            } footer: {
                Text("ObjC 异常能记录名称、原因和调用栈；Swift 运行时崩溃（越界、fatalError）只会留下信号名，这时请看下面的「最后几步」。")
            }

            Section {
                Text(steps)
                    .font(.system(.caption2, design: .monospaced))
                    .textSelection(.enabled)
            } header: {
                Text("崩溃前最后几步")
            }

            Section {
                Button {
                    UIPasteboard.general.string = fullText
                    copied = true
                } label: {
                    Label(copied ? "已复制" : "复制全部", systemImage: copied ? "checkmark.circle.fill" : "doc.on.doc")
                }

                ShareLink(item: fullText) {
                    Label("分享 / 发送到电脑", systemImage: "square.and.arrow.up")
                }

                Button(role: .destructive) {
                    CrashLog.clear()
                    reload()
                } label: {
                    Label("清除诊断记录", systemImage: "trash")
                }
            } footer: {
                Text("日志同时会复制到「文件 → 我的 iPhone → FlowTask」里，也可以从那里取。")
            }
        }
        .navigationTitle("运行诊断")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            reload()
            reloadAudit()
        }
    }

    private func reloadAudit() {
        notificationService.audit(context: context) { result in
            audit = result
        }
    }

    /// 「到点不提醒」的唯一可查证据：
    /// 左边是 App 认为自己排了什么，右边是系统队列里到底有没有这条。
    @ViewBuilder
    private var reminderSection: some View {
        Section {
            if let audit {
                LabeledContent("系统待发通知", value: "\(audit.pendingCount) 条")
                LabeledContent("App 应排提醒", value: "\(audit.wantedCount) 条")

                if audit.overflow > 0 {
                    Label(
                        "超出上限 \(audit.overflow) 条：这些排不进系统队列，不会响（紧急任务已优先保留）",
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .font(.caption)
                    .foregroundStyle(.red)
                }

                LabeledContent("全屏闹钟权限", value: audit.alarmStateText)
                // 闹钟是每台设备各自排的：共享清单里的任务在 A 的手机上响，不代表 B 也排上了。
                // 这一行就是给那件事对账的 —— 紧急任务几条、本机真的挂了几条。
                LabeledContent(
                    "全屏闹钟",
                    value: "已排 \(audit.urgentArmed) 条 / 紧急 \(audit.urgentTotal) 条"
                )

                if let error = audit.lastError {
                    Text("最近一次排程失败：\(error)")
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                ForEach(audit.items) { item in
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title)
                                .font(.subheadline)
                                .lineLimit(1)
                            Text("\(item.fireDate.chineseMonthDay) \(item.fireDate.shortTime)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 4)
                        if item.isUrgent {
                            Image(systemName: "exclamationmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.red)
                            // 有通知 ≠ 有闹钟：紧急任务还要在本机挂上一条全屏闹钟才算齐。
                            Image(systemName: item.alarmArmed ? "alarm.fill" : "alarm")
                                .font(.caption)
                                .foregroundStyle(item.alarmArmed ? .green : .red)
                        }
                        Image(systemName: item.pending ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(item.pending ? .green : .red)
                    }
                }
            } else {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("正在核对系统队列…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            HStack {
                Text("提醒排程")
                Spacer(minLength: 8)
                Button("刷新") { reloadAudit() }
                    .font(.caption)
                    .textCase(nil)
            }
        } footer: {
            Text("系统每个 App 最多保留 \(NotificationBudget.maxPending) 条待发本地通知，多出的会被静默丢弃。✓/✗ = 系统通知队列里有没有这条；紧急任务后面还有一个闹钟图标，表示这台手机自己有没有挂上全屏闹钟 —— 共享清单里的紧急任务，每台设备都要各自排一次。")
        }
    }

    private var fullText: String {
        """
        FlowTask 运行诊断
        \(crashText ?? "(没有崩溃记录)")
        --- 最后几步 ---
        \(steps)
        """
    }

    private func reload() {
        crashText = CrashLog.lastCrash()
        steps = CrashLog.recentLines(80)
        copied = false
    }
}
