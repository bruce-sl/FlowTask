import SwiftUI

// MARK: - App 图标

/// 换图标页：九种配色 × 有无小鹿角，点一下立刻换。
///
/// 图标是系统级的，换完主屏、App 资源库、设置里都会跟着变；
/// App 内的功能、数据、颜色都不受影响，所以这一页不需要「保存」按钮。
struct AppIconSettingsView: View {
    /// 首页那一行显示的当前图标名，切换成功后回写（首页不直接碰 UIApplication）
    @AppStorage("appIconTitle") private var cachedTitle = "樱粉"

    @State private var current = AppIconOption(palette: .blush, antlers: false)
    @State private var showAntlers = false
    @State private var working = false
    @State private var errorText: String?

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 14), count: 3)

    /// 原版四色（低饱和粉 / 紫 / 蓝 / 青），单独一栏，没有鹿角版本。
    private var retroPalettes: [AppIconPalette] {
        AppIconPalette.allCases.filter(\.isRetro)
    }

    var body: some View {
        Form {
            // 当前这套放大看一眼，顺便说明「换的是系统图标，不是 App 里的东西」
            Section {
                HStack(spacing: 16) {
                    Image(current.previewName)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 78, height: 78)
                        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.06), lineWidth: 1)
                        )
                        .shadow(color: .black.opacity(0.12), radius: 8, y: 4)

                    VStack(alignment: .leading, spacing: 6) {
                        Text(current.title)
                            .font(.system(size: 17, weight: .semibold))
                        Text(working ? "正在更换…" : "长按主屏图标可以看到新图标")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 0)

                    if working {
                        ProgressView()
                    }
                }
                .padding(.vertical, 4)
            }

            Section {
                Picker("图标样式", selection: $showAntlers) {
                    Text("纯心形").tag(false)
                    Text("小鹿角").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .onChange(of: showAntlers) { _, newValue in
                    // 切样式时直接换成同配色的另一套，不要求用户再点一次色块。
                    // 原版四色没有鹿角版本，这时回落到樱粉，不会落到一个不存在的资源上。
                    let palette = current.palette.supportsAntlers ? current.palette : .blush
                    let option = AppIconOption(palette: palette, antlers: newValue)
                    guard option.id != current.id else { return }
                    Task { await apply(option) }
                }
            } header: {
                Text("样式")
            } footer: {
                Text("「小鹿角」是在心形头顶加一对分叉的小角，角尖朝上，和心形连成一体。")
            }

            Section {
                LazyVGrid(columns: columns, spacing: 16) {
                    ForEach(AppIconPalette.allCases.filter { !$0.isRetro }) { palette in
                        swatch(AppIconOption(palette: palette, antlers: showAntlers))
                    }
                }
                .padding(.vertical, 6)
            } header: {
                Text("配色")
            } footer: {
                Text("前六种和「外观与底色」里的浅色底同名，只是图标用了更饱和的版本，白色心形才看得清；后面三套（星夜 / 奶黄星 / 晴空云）是参考粉彩插画加的：星夜撒了星星和一枚月牙，奶黄星点缀小雏菊，晴空云飘两朵云。")
            }

            Section {
                LazyVGrid(columns: columns, spacing: 16) {
                    ForEach(retroPalettes, id: \.self) { palette in
                        swatch(AppIconOption(palette: palette, antlers: false))
                    }
                }
                .padding(.vertical, 6)
            } header: {
                Text("原版配色")
            } footer: {
                Text("最新那版「蓝底 + 白色对勾」的图标原样保留，只把底色换成低饱和的粉 / 紫 / 蓝 / 青。这几套没有鹿角版本。")
            }

            Section {
                Button {
                    Task { await apply(AppIconOption(palette: .blush, antlers: false)) }
                } label: {
                    Label("恢复默认图标", systemImage: "arrow.counterclockwise")
                }
                .disabled(current.isPrimary || working)
            }

            Section {
                Label {
                    Text("切换时 iOS 会弹一次「您已更改 FlowTask 的图标」的提示，这是系统行为，App 关不掉；之后想换回来随时可以。图标只改变手机上的样子，App 里的任务、纪念日、设置都不受影响。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } icon: {
                    Image(systemName: "info.circle.fill")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .appPageBackground()
        .navigationTitle("App 图标")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            current = AppIcons.current
            showAntlers = current.antlers
        }
        .alert("换不了图标", isPresented: Binding(
            get: { errorText != nil },
            set: { if !$0 { errorText = nil } }
        )) {
            Button("好", role: .cancel) { errorText = nil }
        } message: {
            Text(errorText ?? "")
        }
    }

    // MARK: 一个色块

    private func swatch(_ option: AppIconOption) -> some View {
        let available = AppIcons.isAvailable(option)
        let selected = current.id == option.id

        return Button {
            guard !working else { return }
            // 先乐观选中：系统的换图标回调要等它自己那条提示走完才回来，
            // 干等着界面一点变化都没有，看着就像「点了没反应」。
            withAnimation(.easeOut(duration: 0.15)) {
                current = option
                if option.palette.supportsAntlers { showAntlers = option.antlers }
            }
            SoundLibrary.impact(.light)
            Task { await apply(option) }
        } label: {
            VStack(spacing: 7) {
                // 描边和图片都放在同一个 68×68 的盒子里。
                // 以前描边直接 .overlay 在 Image 上，Image 的固有比例没被 frame 约束住，
                // 描边会被拉成竖长条，看着像选中框歪了。
                ZStack {
                    Image(option.previewName)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 68, height: 68)
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .opacity(available ? 1 : 0.35)

                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(
                            selected ? Color.accentColor : Color.primary.opacity(0.08),
                            lineWidth: selected ? 2.5 : 1
                        )
                }
                .frame(width: 68, height: 68)
                .overlay(alignment: .bottomTrailing) {
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 18, weight: .bold))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, Color.accentColor)
                            .offset(x: 5, y: 5)
                            .transition(.scale.combined(with: .opacity))
                    }
                }

                Text(option.palette.title)
                    .font(.system(size: 12, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Color.primary : Color.secondary)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(working || !available)
        .accessibilityLabel(option.title)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    // MARK: 切换

    @MainActor
    private func apply(_ option: AppIconOption) async {
        guard !working else { return }
        working = true
        defer { working = false }

        do {
            // 系统偶尔不回调（换图标时它自己要弹一条提示）。加个超时，
            // 免得 working 一直卡在 true，之后所有色块都点不动。
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask { try await AppIcons.apply(option) }
                group.addTask {
                    try await Task.sleep(nanoseconds: 5_000_000_000)
                    throw AppIconError.system("系统没响应换图标的请求，再点一次试试。")
                }
                try await group.next()
                group.cancelAll()
            }
            current = AppIcons.current
            showAntlers = current.antlers
            cachedTitle = current.title
        } catch {
            errorText = error.localizedDescription
            // 失败时把系统真实状态读回来，避免界面停在一个其实没生效的选择上
            current = AppIcons.current
            showAntlers = current.antlers
        }
    }
}
