import SwiftUI
import ServiceManagement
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

struct ToolbarSettingsView: View {
    @ObservedObject var settings: SettingsService
    @State private var selectedItem: ToolbarItem = .select
    @State private var dropTarget: ToolbarItem?
    @State private var shortcutRestoreError: String?

    private static let dragPrefix = "LibreShot.toolbarItem."

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                toolbarOptions

                VStack(alignment: .leading, spacing: 7) {
                    Text("工具顺序")
                        .font(.headline)
                    Text("按从左到右、从上到下排列。拖动排序，点击工具可设置显隐和快捷键。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 46), spacing: 6)], spacing: 6) {
                        ForEach(settings.toolbarConfiguration.orderedItems) { item in
                            toolbarTile(item)
                        }
                    }
                }

                toolDetails

                if let shortcutRestoreError {
                    Text(shortcutRestoreError)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
                HStack {
                    Text("已显示 \(settings.toolbarConfiguration.visibleItems.count) 个按钮")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("恢复快捷键") {
                        settings.restoreDefaultEditorShortcuts()
                        shortcutRestoreError = settings.editorShortcuts.count == EditorShortcut.defaults.count
                            ? nil : "与全局截图冲突的默认快捷键未恢复，请单独设置。"
                    }
                    .help("恢复编辑快捷键")
                    Button("恢复默认") { settings.restoreDefaultToolbar() }
                        .help("恢复工具栏默认配置")
                }
            }
            .padding(16)
        }
    }

    private var toolbarOptions: some View {
        VStack(spacing: 0) {
            optionRow("浮动工具栏位置") {
                Picker("浮动工具栏位置", selection: $settings.toolbarAlignment) {
                    ForEach(ToolbarAlignment.allCases, id: \.self) { alignment in
                        Text(alignment.title).tag(alignment)
                    }
                }
            }
            Divider()
            optionRow("截图后的默认工具") {
                Picker("截图后的默认工具", selection: Binding(
                    get: { settings.defaultEditorTool },
                    set: { settings.setDefaultEditorTool($0) }
                )) {
                    Text(ToolbarItem.select.title).tag(ToolbarItem.select)
                    ForEach(settings.toolbarConfiguration.visibleItems.filter { $0.annotationType != nil }) { item in
                        Text(item.title).tag(item)
                    }
                }
                .help("隐藏默认工具时回到选择／移动")
            }
        }
        .padding(.horizontal, 12)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
    }

    private func optionRow<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack {
            Text(title)
            Spacer()
            content()
                .labelsHidden()
                .frame(width: 140, alignment: .trailing)
        }
        .padding(.vertical, 8)
    }

    private var toolDetails: some View {
        let item = selectedItem
        let order = settings.toolbarConfiguration.orderedItems
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(item.title)
                    .font(.headline)
                Spacer()
                Toggle("在工具栏显示", isOn: Binding(
                    get: { settings.toolbarConfiguration.isVisible(item) },
                    set: { settings.setToolbarItem(item, visible: $0) }
                ))
                .toggleStyle(.checkbox)
                .disabled(item.isRequired)
                .help(item.isRequired ? "完成和取消始终显示" : "从下一次截图开始生效")
            }
            HStack {
                Text("快捷键")
                    .foregroundStyle(.secondary)
                if item == .cancel {
                    Text("Esc")
                        .font(.system(.body, design: .monospaced))
                        .help("取消截图使用 Esc")
                } else {
                    ToolbarShortcutRecorder(settings: settings, item: item)
                        .id(item)
                }
                Spacer()
                Button { move(item, towardsStart: true) } label: {
                    Image(systemName: "chevron.left")
                }
                .disabled(item == order.first)
                .accessibilityLabel("前移\(item.title)")
                .help("前移")
                Button { move(item, towardsStart: false) } label: {
                    Image(systemName: "chevron.right")
                }
                .disabled(item == order.last)
                .accessibilityLabel("后移\(item.title)")
                .help("后移")
            }
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
    }

    private func toolbarTile(_ item: ToolbarItem) -> some View {
        let visible = settings.toolbarConfiguration.isVisible(item)
        let selected = selectedItem == item
        let targeted = dropTarget == item
        return Button { selectedItem = item } label: {
            VStack(spacing: 3) {
                Group {
                    if item == .mosaic || item == .blur {
                        EffectToolIcon(tool: item).frame(width: 16, height: 16)
                    } else {
                        Image(systemName: item.iconName).font(.system(size: 15))
                    }
                }
                .frame(height: 18)
                Text(item.title)
                    .font(.system(size: 10))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .frame(height: 26, alignment: .top)
            }
            .padding(.horizontal, 2)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(visible ? Color.primary : Color.secondary)
        .background {
            RoundedRectangle(cornerRadius: 7)
                .fill(selected || targeted ? Color.accentColor.opacity(0.14) : Color(nsColor: .controlBackgroundColor))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 7)
                .strokeBorder(selected || targeted ? Color.accentColor : Color(nsColor: .separatorColor),
                              lineWidth: targeted ? 2 : 1)
        }
        .overlay(alignment: .topTrailing) {
            if !visible {
                Image(systemName: "eye.slash")
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
                    .padding(3)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .help("\(item.title) · \(visible ? "已显示" : "已隐藏")")
        .draggable(Self.dragPrefix + item.rawValue)
        .dropDestination(for: String.self) { values, _ in
            guard values.count == 1, let value = values.first, value.hasPrefix(Self.dragPrefix),
                  let source = ToolbarItem(rawValue: String(value.dropFirst(Self.dragPrefix.count))),
                  source != item else { return false }
            let order = settings.toolbarConfiguration.orderedItems
            guard let from = order.firstIndex(of: source), let to = order.firstIndex(of: item) else { return false }
            settings.moveToolbarItems(fromOffsets: IndexSet(integer: from), toOffset: to > from ? to + 1 : to)
            selectedItem = source
            dropTarget = nil
            return true
        } isTargeted: { isTargeted in
            if isTargeted {
                dropTarget = item
            } else if dropTarget == item {
                dropTarget = nil
            }
        }
        .accessibilityLabel(item.title)
        .accessibilityValue(visible ? "已显示" : "已隐藏")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityAction(named: Text("前移")) { move(item, towardsStart: true) }
        .accessibilityAction(named: Text("后移")) { move(item, towardsStart: false) }
    }

    private func move(_ item: ToolbarItem, towardsStart: Bool) {
        guard let index = settings.toolbarConfiguration.orderedItems.firstIndex(of: item) else { return }
        settings.moveToolbarItems(fromOffsets: IndexSet(integer: index), toOffset: towardsStart ? index - 1 : index + 2)
    }
}

// MARK: - Helper Components

struct SettingsRow<Content: View>: View {
    let label: String
    let content: Content
    
    init(_ label: String, @ViewBuilder content: () -> Content) {
        self.label = label
        self.content = content()
    }
    
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label)
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(.secondary)
                .frame(width: 80, alignment: .trailing)
            
            content
        }
        .padding(.vertical, 4)
    }
}

// MARK: - General Settings

struct GeneralSettingsView: View {
    @ObservedObject var settings: SettingsService

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                GroupBox {
                    VStack(alignment: .leading, spacing: 12) {
                        // 1. Launch at Login
                        SettingsRow("启动:") {
                            Toggle("登录时自动启动", isOn: $settings.launchAtLogin)
                                .onChange(of: settings.launchAtLogin) { newValue in
                                    toggleLaunchAtLogin(newValue)
                                }
                        }

                        Divider()

                        SettingsRow("菜单栏左键:") {
                            Picker("菜单栏左键", selection: $settings.menuBarLeftClickAction) {
                                ForEach(MenuBarLeftClickAction.allCases) { Text($0.title).tag($0) }
                            }.labelsHidden()
                        }
                        Text("右键始终显示截图菜单。")
                            .font(.caption).foregroundStyle(.secondary).padding(.leading, 88)
                        Divider()

                        SettingsRow("程序坞:") {
                            Toggle("在程序坞中显示图标", isOn: $settings.showInDock)
                        }
                        Text("关闭后只在菜单栏显示。开启后可用 ⌘Tab 切换，也可在程序坞右键退出。")
                            .font(.caption).foregroundStyle(.secondary).padding(.leading, 88)
                        Divider()
                        SettingsRow("框选辅助:") {
                            Toggle("显示十字辅助线", isOn: $settings.showSelectionGuides)
                        }
                        Divider()

                        SettingsRow("截图音效:") {
                            Toggle("完成截图时播放音效", isOn: $settings.playSound)
                        }
                        Divider()

                        SettingsRow("双击贴图") {
                            Picker("双击贴图时", selection: $settings.pinDoubleClickAction) {
                                ForEach(PinDoubleClickAction.allCases) { action in
                                    Text(action.title).tag(action)
                                }
                            }
                            .labelsHidden()
                        }
                        Divider()

                        SettingsRow("长截图:") {
                            Toggle("完成后进入标注编辑", isOn: $settings.editLongCaptureAfterFinish)
                        }
                        Divider()

                        // 2. Corner Radius
                        SettingsRow("截图样式:") {
                            Picker("", selection: $settings.useRoundedCorners) {
                                Text("直角").tag(false)
                                Text("圆角").tag(true)
                            }
                            .pickerStyle(.radioGroup)
                            .horizontalRadioGroupLayout()
                            .help("圆角输出为透明 PNG；在白色背景上查看白色截图时可能不明显。")
                        }
                    }
                    .padding(8)
                } label: {
                    Text("基本设置")
                        .font(.headline)
                }

                GroupBox {
                    VStack(alignment: .leading, spacing: 12) {
                        // 3. Save Location
                        HStack(alignment: .top) {
                            Text("保存位置:")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundColor(.secondary)
                                .frame(width: 80, alignment: .trailing)
                                .padding(.top, 4)

                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Image(systemName: "folder.fill")
                                        .foregroundColor(.blue)
                                        .font(.system(size: 14))
                                    Text(settings.saveDirectory?.path ?? "图片 (默认)")
                                        .font(.system(size: 13))
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                        .foregroundColor(settings.saveDirectory == nil ? .secondary : .primary)
                                }
                                .padding(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    RoundedRectangle(cornerRadius: 6)
                                        .fill(Color(NSColor.controlBackgroundColor))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6)
                                        .stroke(Color(NSColor.separatorColor), lineWidth: 1)
                                )

                                Button("更改保存位置...") {
                                    selectFolder()
                                }
                                .controlSize(.small)
                            }
                        }
                        .padding(8)

                        Divider()

                        SettingsRow("自动保存:") {
                            Toggle("完成截图时自动保存", isOn: $settings.autoSaveEnabled)
                                .help("开启后，双击、Enter 或完成按钮复制并保存到指定目录；关闭后仅复制。手动保存始终写入指定目录，另存为可选择位置。")
                        }
                        .padding(8)
                    }
                } label: {
                    Text("存储")
                        .font(.headline)
                }

            }
            .padding()
        }
    }

    private func selectFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "选择"

        panel.begin { response in
            if response == .OK, let url = panel.url {
                settings.saveSaveDirectory(url)
            }
        }
    }

    private func toggleLaunchAtLogin(_ enabled: Bool) {
        if #available(macOS 13.0, *) {
            do {
                if enabled {
                    try SMAppService.mainApp.register()
                } else {
                    try SMAppService.mainApp.unregister()
                }
            } catch {
                print("Failed to update launch at login: \(error)")
            }
        } else {
            print("Launch at login requires macOS 13+")
        }
    }
}

// MARK: - Shortcut Settings

struct ShortcutSettingsView: View {
    @ObservedObject var settings: SettingsService
    @Environment(\.colorScheme) private var scheme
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
        .background {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.black.opacity(scheme == .dark ? 0.08 : 0.035))
        }
    }

    private var separator: some View { Divider().padding(.leading, 36) }

    private func group<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return VStack(spacing: 0, content: content)
            .padding(.horizontal, 12)
            .background(scheme == .dark ? Color.white.opacity(0.065) : Color(nsColor: .controlBackgroundColor), in: shape)
            .overlay(shape.strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.7))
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
            ShortcutIcon(symbol: symbol, tint: tint)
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

private struct ShortcutIcon: View {
    let symbol: String
    let tint: Color

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(.white)
            .frame(width: 26, height: 26)
            .background(tint.gradient, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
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
            ShortcutIcon(symbol: symbol, tint: tint)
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

private struct ToolbarShortcutRecorder: View {
    @ObservedObject var settings: SettingsService
    let item: ToolbarItem
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            ShortcutRecorder(
                keyCode: .constant(settings.editorShortcuts[item.rawValue]?.keyCode ?? -1),
                modifiers: .constant(settings.editorShortcuts[item.rawValue]?.modifiers ?? 0),
                onShortcutRecorded: { key, modifiers in
                    error = settings.setEditorShortcut(.init(keyCode: key, modifiers: modifiers), for: item)
                },
                onClear: { error = settings.setEditorShortcut(nil, for: item) },
                unmodifiedKeys: .all,
                recordingWidth: 116,
                actionTitle: item.title
            )
            if let error { Text(error).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
        }
        .onChange(of: settings.editorShortcuts) { _ in error = nil }
    }
}
