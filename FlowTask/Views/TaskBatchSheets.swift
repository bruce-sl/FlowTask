import SwiftUI
import SwiftData

// MARK: - 批量操作：日期与时间

/// 多选后统一改期。日期与时间放在同一个选择器里，
/// 原本有时间的任务保留原来的时分（走 TaskActions.move 的逻辑）。
struct BatchTaskDateSheet: View {
    @Environment(\.dismiss) private var dismiss

    let count: Int
    let onApply: (Date?) -> Void

    @State private var date = Date()

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DatePicker(
                        "日期与时间",
                        selection: $date,
                        displayedComponents: [.date, .hourAndMinute]
                    )
                    .datePickerStyle(.graphical)
                    .labelsHidden()
                }

                Section {
                    Button("清除日期", role: .destructive) {
                        onApply(nil)
                        dismiss()
                    }
                    Text("清除后这些任务会回到「未排期」，不再有提醒。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section {
                    Text("会把选中的 \(count) 个任务改到同一天；原本已设置时间的，分秒保持不变。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .appPageBackground()
            .navigationTitle("日期与时间")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("应用") {
                        onApply(date)
                        dismiss()
                    }
                }
            }
        }
    }
}

// MARK: - 批量操作：移到清单

/// 「清单」列出的是 **系统提醒事项里真实存在的清单**（EventKit），
/// 和任务详情里选择的写入清单是同一份数据；不再用 App 内部的 TaskList，
/// 免得每选一个就凭空在「我的清单」里多出一个清单。
struct BatchTaskListSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var syncService: SyncService

    let count: Int
    /// (系统清单名, 颜色, 清单标识)
    let onPick: (String, String, String?) -> Void

    private var options: [ExternalCalendarOption] {
        syncService.availableLists(for: .reminder)
    }

    var body: some View {
        NavigationStack {
            List {
                if options.isEmpty {
                    Section {
                        ContentUnavailableView {
                            Label("没有可用的提醒事项清单", systemImage: "checklist")
                        } description: {
                            Text("请先在「设置 → 隐私与安全性 → 提醒事项」中允许 FlowTask 访问，或到系统「提醒事项」里新建一个清单。")
                        }
                    }
                } else {
                    Section("提醒事项清单") {
                        ForEach(options) { option in
                            Button {
                                onPick(option.title, option.colorHex, option.identifier)
                                dismiss()
                            } label: {
                                row(title: option.title, hex: option.colorHex)
                            }
                        }
                    }

                    Section {
                        Text("选中后会把任务移动到该系统清单；App 里还没有同名清单时会自动建一个，「我的清单」与提醒事项同步都会跟着更新。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .appPageBackground()
            .navigationTitle("移动 \(count) 个任务")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }

    /// 和系统提醒事项一致的「彩色圆点 + 清单名」行。
    private func row(title: String, hex: String) -> some View {
        HStack(spacing: 12) {
            Circle()
                .fill(Color(hex: hex))
                .frame(width: 12, height: 12)
            Text(title)
                .foregroundStyle(.primary)
            Spacer()
        }
        .contentShape(Rectangle())
    }
}

// MARK: - 批量操作：添加标签

struct BatchTaskTagSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Tag.name) private var tags: [Tag]

    let count: Int
    let onPick: (Tag) -> Void

    var body: some View {
        NavigationStack {
            List {
                if tags.isEmpty {
                    ContentUnavailableView(
                        "还没有标签",
                        systemImage: "number",
                        description: Text("先在任务详情里创建标签，这里就能批量加上。")
                    )
                } else {
                    ForEach(tags) { tag in
                        Button {
                            onPick(tag)
                            dismiss()
                        } label: {
                            HStack(spacing: 10) {
                                Circle()
                                    .fill(Color(hex: tag.colorHex))
                                    .frame(width: 10, height: 10)
                                Text(tag.name)
                                    .foregroundStyle(.primary)
                                Spacer()
                            }
                            .contentShape(Rectangle())
                        }
                    }
                }
            }
            .appPageBackground()
            .navigationTitle("给 \(count) 个任务加标签")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }
}
