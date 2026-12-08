import SwiftUI

/// 启动恢复页。
///
/// 只要它出现，就说明「正常界面起不来」：要么数据库建不出来，要么连续两次崩在第一帧之前。
/// 所以这个页面**不碰 SwiftData、不碰 HealthKit / EventKit / 通知中心、不建任何服务**，
/// 只读启动守卫写在磁盘上的几个字符串 —— 因此它一定能显示出来。
///
/// 它的作用是把「打不开、也看不到原因、只能重装」变成「能打开、能看到断在哪一步、
/// 点一下就能把库备份走重建」。
struct StoreRecoveryView: View {
    var storeIssue: String?
    var backupFolderName: String?
    /// true = 连内存库都建不起来；false = 建得起来，这次是被恢复模式拦下来的。
    var containerUnavailable: Bool
    /// 点「继续进入 App」：库里没问题就直接进主界面（由 `FlowTaskApp` 切分支）。
    var onContinue: () -> Void

    @State private var notice: String?

    private var lastPhase: String { StartupGuard.lastPhase ?? "没有记录" }
    private var storeError: String { StartupGuard.lastStoreError ?? "没有记录" }
    private var bootCount: String { "连续异常启动 \(StartupGuard.abnormalBootCount) 次" }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(containerUnavailable
                         ? "这次连数据库都建不起来，所以先停在这个页面，保证 App 至少能打开。"
                         : "App 上次没能把界面显示出来，这次先停在这个页面，避免又一次闪退。")
                        .font(.callout)
                } header: {
                    Text("发生了什么")
                }

                Section {
                    row("中断在", lastPhase)
                    row("开库报错", storeError)
                    row("异常次数", bootCount)
                    if let name = backupFolderName {
                        row("旧库备份", name)
                    }
                } header: {
                    Text("诊断信息")
                } footer: {
                    Text("「中断在」是崩溃前最后记下的阶段。把这一行截图给开发者，就能直接定位问题。")
                }

                if let issue = storeIssue {
                    Section("上次的说明") {
                        Text(issue).font(.footnote)
                    }
                }

                Section {
                    if containerUnavailable {
                        Button {
                            StartupGuard.clearCrashMarks()
                            notice = "已清除崩溃记录。请从后台彻底关掉 App，再重新打开。"
                        } label: {
                            Label("清除记录后重试", systemImage: "arrow.clockwise")
                        }
                    } else {
                        Button {
                            onContinue()
                        } label: {
                            Label("继续进入 App", systemImage: "arrow.right.circle.fill")
                        }
                    }

                    Button(role: .destructive) {
                        let backup = PersistenceController.rebuildStore()
                        if let backup {
                            notice = "旧数据库已备份到「\(backup)」，本地库已重置。\n请从后台彻底关掉 App，再重新打开。"
                        } else {
                            notice = "崩溃记录已清除，本地没有找到可备份的数据库。\n请从后台彻底关掉 App，再重新打开。"
                        }
                    } label: {
                        Label("备份并重建本地数据库", systemImage: "externaldrive.badge.exclamationmark")
                    }
                } header: {
                    Text("处理")
                } footer: {
                    Text("重建只会把数据库挪进备份目录（不删除），任务与经期记录之后可以从中找回。")
                }

                if let text = notice {
                    Section {
                        Text(text).font(.footnote)
                    }
                }
            }
            .navigationTitle("启动恢复")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.footnote)
                .textSelection(.enabled)
        }
        .padding(.vertical, 1)
    }
}
