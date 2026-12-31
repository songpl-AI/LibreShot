import SwiftUI
import CoreGraphics

struct SettingsView: View {
    @ObservedObject var settings = SettingsService.shared
    @State private var selectedTab: Int = 0
    
    var body: some View {
        TabView(selection: $selectedTab) {
            GeneralSettingsView(settings: settings)
                .tabItem {
                    Label("通用", systemImage: "gear")
                }
                .tag(0)
            
            ShortcutSettingsView(settings: settings, showToolShortcuts: { selectedTab = 2 })
                .tabItem {
                    Label("快捷键", systemImage: "keyboard")
                }
                .tag(1)
            
            ToolbarSettingsView(settings: settings)
                .tabItem {
                    Label("工具栏", systemImage: "slider.horizontal.3")
                }
                .tag(2)

            AboutSettingsView()
                .tabItem {
                    Label("关于", systemImage: "info.circle")
                }
                .tag(3)
        }
        .frame(width: 560, height: 430)
        .padding()
    }
}

// MARK: - Shared settings appearance

private struct SettingsBackground: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    let isCard: Bool

    func body(content: Content) -> some View {
        if isCard {
            let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
            content
                .background(scheme == .dark ? Color.white.opacity(0.065) : Color(nsColor: .controlBackgroundColor), in: shape)
                .overlay(shape.strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.7))
        } else {
            content.background {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.black.opacity(scheme == .dark ? 0.08 : 0.035))
            }
        }
    }
}

extension View {
    func settingsPageBackground() -> some View { modifier(SettingsBackground(isCard: false)) }
    func settingsCard() -> some View { modifier(SettingsBackground(isCard: true)) }
}

// MARK: - Shortcut Settings

struct ShortcutSettingsView: View {
    @ObservedObject var settings: SettingsService
    var showToolShortcuts: (() -> Void)?
    @State private var conflict: (action: String, keys: String)?
    @State private var optionPermissionMissing = false
    @State private var showHelp = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 6) {
                        Text("启动截图").font(.headline)
                        Spacer()
                        Text("点击按键修改，Esc 取消").font(.system(size: 11)).foregroundStyle(.secondary)
                        Button { showHelp.toggle() } label: {
                            Image(systemName: "questionmark.circle").foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("快捷键使用帮助")
                        .help("功能键和常用操作")
                        .popover(isPresented: $showHelp, arrowEdge: .bottom) { shortcutHelp }
                    }
                    if let error = settings.hotkeyRegistrationError { warning(error) }
                    group {
                        captureRow("区域截图", detail: "框选屏幕上的区域", symbol: "viewfinder", tint: .blue,
                                   key: $settings.shortcutKey, modifiers: $settings.shortcutModifiers,
                                   save: settings.saveShortcut)
                        separator
                        captureRow("全屏截图", detail: "截取指针所在的屏幕", symbol: "display", tint: .indigo,
                                   key: $settings.fullScreenShortcutKey, modifiers: $settings.fullScreenShortcutModifiers,
                                   save: settings.saveFullScreenShortcut)
                        separator
                        captureRow("长截图", detail: "滚动截取长页面", symbol: "arrow.up.and.down.text.horizontal", tint: .teal,
                                   key: $settings.longScreenshotShortcutKey, modifiers: $settings.longScreenshotShortcutModifiers,
                                   save: settings.saveLongScreenshotShortcut)
                        separator
                        action("双击 Option 启动区域截图", symbol: "option", tint: .purple) {
                            Toggle("双击 Option 启动区域截图", isOn: $settings.doubleOptionEnabled)
                                .labelsHidden().toggleStyle(.switch).controlSize(.small)
                                .onChange(of: settings.doubleOptionEnabled) { enabled in
                                    let active = HotkeyService.shared.enableDoubleOption(enabled, requestPermission: enabled)
                                    optionPermissionMissing = enabled && !active
                                }
                        }
                        if settings.doubleOptionEnabled && (optionPermissionMissing || !CGPreflightListenEventAccess()) {
                            warning("请在系统设置的「隐私与安全性 → 输入监控」中允许 LibreShot，然后重新打开应用。")
                                .padding(.leading, 36).padding(.bottom, 10)
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        Text("截图时").font(.headline)
                        Spacer()
                        if let showToolShortcuts {
                            Button(action: showToolShortcuts) {
                                HStack(spacing: 4) {
                                    Text("设置工具快捷键")
                                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
                                }
                                .font(.callout).foregroundStyle(Color.accentColor)
                            }
                            .buttonStyle(.plain)
                            .help("前往工具栏，选择工具即可修改快捷键")
                        }
                    }
                    group {
                        action("双击选区空白处完成截图", symbol: "cursorarrow.click", tint: .orange) {
                            Toggle("双击选区空白处完成截图", isOn: $settings.doubleClickCompletesCapture)
                                .labelsHidden().toggleStyle(.switch).controlSize(.small)
                        }
                        .help("按自动保存设置完成截图。双击文字或序号仍可编辑。")
                        separator
                        action("按下空格键", symbol: "space", tint: .gray) {
                            Picker("按下空格键", selection: $settings.editorSpaceAction) {
                                ForEach(EditorSpaceAction.allCases, id: \.self) { action in
                                    Text(action.title).tag(action)
                                }
                            }
                            .labelsHidden().pickerStyle(.segmented).frame(width: 215)
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 16)
        }
        .settingsPageBackground()
    }

    private var separator: some View { Divider().padding(.leading, 36) }

    private func group<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0, content: content)
            .padding(.horizontal, 12)
            .settingsCard()
    }

    private func captureRow(_ title: String, detail: String, symbol: String, tint: Color,
                            key: Binding<Int>, modifiers: Binding<Int>, save: @escaping (Int, Int) -> Bool) -> some View {
        let apply: (Int, Int) -> Void = { code, flags in
            conflict = save(code, flags) ? nil : (title, ShortcutUtils.string(for: code, modifiers: flags))
        }
        return VStack(alignment: .leading, spacing: 0) {
            ShortcutRow(title: title, description: detail, keyCode: key, modifiers: modifiers,
                        onSave: apply, onClear: { apply(-1, 0) }, symbol: symbol, tint: tint)
            if let conflict, conflict.action == title, let error = settings.shortcutError {
                warning("\(conflict.keys) \(error)，已保留原设置")
                    .padding(.leading, 36).padding(.bottom, 8)
            }
        }
    }

    private func warning(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(.callout).foregroundStyle(.red)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func action<Control: View>(_ title: String, symbol: String, tint: Color,
                                      @ViewBuilder control: () -> Control) -> some View {
        HStack(spacing: 10) {
            SettingsIcon(symbol: symbol, tint: tint)
            Text(title)
            Spacer(minLength: 4)
            control()
        }
        .frame(minHeight: 48)
    }

    private var shortcutHelp: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("录入快捷键").font(.headline)
            Text("点击按键后输入组合键，按 Esc 取消。F1–F19 可单独使用。如果上排按键控制亮度或音量，请配合 Fn 使用。")
                .fixedSize(horizontal: false, vertical: true)
            Divider()
            Text("截图时的常用操作").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 8) {
                GridRow { Text("方向键"); Text("移动选区 1 像素") }
                GridRow { Text("Shift + 方向键"); Text("移动选区 10 像素") }
                GridRow { Text("Shift + 拖动"); Text("直线或箭头按 45° 对齐") }
                GridRow { Text("Delete"); Text("删除选中的标注") }
                if let undo = settings.editorShortcuts[ToolbarItem.undo.rawValue] {
                    GridRow { Text(undo.title); Text("撤销上一步") }
                }
            }
            Text("方向键若已绑定工具，优先使用工具快捷键。")
                .font(.caption).foregroundStyle(.secondary)
        }
        .font(.callout).padding(16).frame(width: 318)
    }
}

struct SettingsIcon: View {
    let symbol: String
    let tint: Color
    var compact = false

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: compact ? 12 : 14, weight: .medium))
            .foregroundStyle(.white)
            .frame(width: compact ? 21 : 26, height: compact ? 21 : 26)
            .background(tint.gradient, in: RoundedRectangle(cornerRadius: compact ? 5 : 6, style: .continuous))
            .accessibilityHidden(true)
    }
}

struct ShortcutRow: View {
    let title: String
    let description: String
    @Binding var keyCode: Int
    @Binding var modifiers: Int
    let onSave: (Int, Int) -> Void
    let onClear: () -> Void
    var symbol = "viewfinder"
    var tint = Color.blue

    var body: some View {
        HStack(spacing: 10) {
            SettingsIcon(symbol: symbol, tint: tint)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13, weight: .medium))
                Text(description).font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            ShortcutRecorder(keyCode: $keyCode, modifiers: $modifiers, onShortcutRecorded: onSave,
                             onClear: onClear, unmodifiedKeys: .functionKeys, actionTitle: title)
        }
        .frame(minHeight: 52)
    }
}

// MARK: - About Settings

struct AboutSettingsView: View {
    var body: some View {
        VStack(spacing: 20) {
            Spacer()
            
            Image(systemName: "scissors")
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 80, height: 80)
                .foregroundColor(.accentColor)
                .shadow(radius: 4)
            
            VStack(spacing: 6) {
                Text(Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "LibreShot")
                    .font(.title)
                    .fontWeight(.bold)
                
                Text("Version \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.2")")
                    .font(.body)
                    .foregroundColor(.secondary)
                    .monospacedDigit()
                if Bundle.main.object(forInfoDictionaryKey: "LibreShotBuildChannel") as? String == "local-preview" {
                    Text("本地试用版 · 未公证")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            
            Spacer()
            
            Link("检查更新…", destination: URL(string: "https://github.com/songpl-AI/LibreShot/releases")!)
                .help("打开 GitHub 发布页面，查看并下载最新版本")

            Text("© 2026 Allen. All rights reserved.")
                .font(.footnote)
                .foregroundColor(Color(nsColor: .tertiaryLabelColor))
                .padding(.bottom)
        }
        .padding()
    }
}
