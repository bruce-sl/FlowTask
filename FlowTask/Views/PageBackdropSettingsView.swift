import SwiftUI
import PhotosUI
import UIKit

// MARK: - 页面底图设置

/// 设置 → 外观与底色 → 页面底图。
///
/// 两条路：相册里挑一张自己的图，或者用内置的几个可爱图案（星空 / 小雏菊 / 云朵 / 圆点）。
/// 图片只存在本机（Application Support），不上传、不同步。
struct PageBackdropSettingsView: View {
    @AppStorage(PageBackdropStore.enabledKey) private var enabled = false
    @AppStorage(PageBackdropStore.photoKey) private var usesPhoto = false
    @AppStorage(PageBackdropStore.presetKey) private var presetRaw = BackdropPreset.none.rawValue
    @AppStorage(PageBackdropStore.dimKey) private var dim = 0.40
    @AppStorage(AppBackground.storageKey) private var backgroundRaw = ""
    @Environment(\.colorScheme) private var colorScheme

    @ObservedObject private var store = PageBackdropStore.shared
    @State private var pickedItem: PhotosPickerItem?
    @State private var showPicker = false
    @State private var working = false
    @State private var errorText: String?

    private var preset: BackdropPreset { BackdropPreset(rawValue: presetRaw) ?? .none }
    private var background: AppBackground { AppBackground.resolved(raw: backgroundRaw, scheme: colorScheme) }

    private let presetColumns = Array(repeating: GridItem(.flexible(), spacing: 12), count: 2)

    var body: some View {
        Form {
            Section {
                Toggle("使用自定义底图", isOn: $enabled)
            } footer: {
                Text("打开后，任务、周视图、日历、纪念日、设置的整页背景都会铺上你选的底图。卡片和列表行仍然是实色（不透明），所以字不会被底图吃掉；底图太花就把下面的「底色覆盖」拉高一点。")
            }

            if enabled {
                Section("预览") {
                    preview
                        .listRowInsets(EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12))
                }

                Section {
                    if let image = store.image {
                        HStack(spacing: 12) {
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 54, height: 54)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
                                }
                                .overlay {
                                    if usesPhoto && enabled {
                                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                                            .strokeBorder(Color.accentColor, lineWidth: 2)
                                    }
                                }

                            VStack(alignment: .leading, spacing: 3) {
                                Text("相册图片")
                                    .font(.system(size: 16, weight: usesPhoto ? .semibold : .regular))
                                Text(usesPhoto ? "正在使用" : "已保存，点一下用它")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }

                            Spacer(minLength: 0)

                            if working {
                                ProgressView()
                            }
                        }
                        .contentShape(Rectangle())
                        .onTapGesture {
                            usesPhoto = true
                            presetRaw = BackdropPreset.none.rawValue
                        }

                        Button("从相册重新选一张") { showPicker = true }
                        Button("移除这张图片", role: .destructive) {
                            store.removeImage()
                            usesPhoto = false
                        }
                    } else {
                        Button {
                            showPicker = true
                        } label: {
                            Label("从相册选择图片", systemImage: "photo.on.rectangle")
                        }
                    }
                } header: {
                    Text("自己的图片")
                } footer: {
                    Text("图片只保存在这台手机上（会等比缩到最长边 1600 像素），不会上传到任何服务器，也不会跟着 iCloud 同步。")
                }

                Section {
                    LazyVGrid(columns: presetColumns, spacing: 12) {
                        ForEach(BackdropPreset.allCases) { item in
                            presetTile(item)
                        }
                    }
                    .padding(.vertical, 4)
                } header: {
                    Text("内置图案")
                } footer: {
                    Text("图案是 App 现画的（不占安装包体积），会跟着页面底色深浅自动调浓淡。选「无」就只用页面底色。")
                }

                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("底色覆盖")
                            Spacer()
                            Text("\(Int((dim * 100).rounded()))%")
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        Slider(value: $dim, in: 0...0.8, step: 0.05)
                    }
                } footer: {
                    Text("覆盖层用的是当前页面底色本身，不是黑色 —— 浅色主题下等于蒙一层白、深色下蒙一层暗，两边文字都看得清。字被图压住的时候往右拉。")
                }
            }
        }
        .appPageBackground()
        .navigationTitle("页面底图")
        .task { store.loadIfNeeded() }
        .navigationBarTitleDisplayMode(.inline)
        .photosPicker(isPresented: $showPicker, selection: $pickedItem, matching: .images)
        .onChange(of: pickedItem) { _, item in
            load(item)
        }
        .alert("这张图存不下来", isPresented: Binding(
            get: { errorText != nil },
            set: { if !$0 { errorText = nil } }
        )) {
            Button("好", role: .cancel) { errorText = nil }
        } message: {
            Text(errorText ?? "")
        }
    }

    // MARK: 预览

    /// 一小片真页面：底图 + 一张示例卡片 + 两行字，直接看对比度够不够。
    private var preview: some View {
        ZStack {
            PageBackdropCanvas(background: background)

            VStack(alignment: .leading, spacing: 10) {
                Text("今天")
                    .font(.system(size: 22, weight: .bold, design: .rounded))
                    .foregroundStyle(.primary)

                VStack(alignment: .leading, spacing: 6) {
                    Text("09:00 · 天街签到")
                        .font(.system(size: 14, weight: .medium))
                    Text("20:00 · 买郁金香种子")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(background.surface(for: colorScheme),
                            in: RoundedRectangle(cornerRadius: 14, style: .continuous))

                Spacer(minLength: 0)
            }
            .padding(16)
        }
        .frame(height: 210)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
        }
    }

    // MARK: 图案方块

    private func presetTile(_ item: BackdropPreset) -> some View {
        let selected = !usesPhoto && preset == item
        return Button {
            presetRaw = item.rawValue
            usesPhoto = false
        } label: {
            VStack(spacing: 6) {
                ZStack {
                    PageBackdropCanvas(
                        background: background,
                        presetOverride: item
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                    if item == .none {
                        Image(systemName: "slash")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(height: 76)
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(
                            selected ? Color.accentColor : Color.primary.opacity(0.10),
                            lineWidth: selected ? 2 : 1
                        )
                }

                Text(item.title)
                    .font(.system(size: 12, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Color.primary : Color.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.title)
    }

    // MARK: 读相册

    private func load(_ item: PhotosPickerItem?) {
        guard let item else { working = false; return }
        Task {
            let data = try? await item.loadTransferable(type: Data.self)
            await MainActor.run {
                working = false
                pickedItem = nil
                guard let data else {
                    errorText = "读不到这张图，换一张试试。"
                    return
                }
                if store.save(data) {
                    usesPhoto = true
                    presetRaw = BackdropPreset.none.rawValue
                } else {
                    errorText = "这张图的格式可能不受支持，换一张（JPG / PNG / HEIC 都可以）。"
                }
            }
        }
    }
}
