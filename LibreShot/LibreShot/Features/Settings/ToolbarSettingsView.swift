import SwiftUI

struct ToolbarSettingsView: View {
    @ObservedObject var settings: SettingsService
    @State private var selectedItem: ToolbarItem?
    @State private var pendingRestore: Restore?
    @State private var message: String?

    private let shortcutWidth: CGFloat = 164
    private let switchWidth: CGFloat = 64
    private var order: [ToolbarItem] { settings.toolbarConfiguration.orderedItems }
    private var visible: [ToolbarItem] { settings.toolbarConfiguration.visibleItems }

    var body: some View {
        ScrollViewReader { proxy in
            VStack(spacing: 0) {
                options
                HStack(spacing: 8) {
                    Text("工具栏预览").font(.headline)
                    Text("已显示 \(visible.count) / \(order.count)").foregroundStyle(.secondary)
                    Spacer()
                    Text("点击图标定位工具").foregroundStyle(.secondary)
                }
                .font(.system(size: 11))
                .frame(height: 30)
                preview { item in
                    select(item)
                    withAnimation(.easeInOut(duration: 0.18)) {
                        proxy.scrollTo(item.id, anchor: .center)
                    }
                }
                HStack(spacing: 0) {
                    Text("拖动排序")
                    Spacer()
                    Text("快捷键").frame(width: shortcutWidth)
                    Text("显示").frame(width: switchWidth)
                }
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .frame(height: 27)

                List {
                    ForEach(order) { item in
                        row(item)
                            .id(item.id)
                            .listRowInsets(EdgeInsets())
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                            .contextMenu {
                                Button("上移") { move(item, earlier: true) }.disabled(item == order.first)
                                Button("下移") { move(item, earlier: false) }.disabled(item == order.last)
                            }
                            .accessibilityAction(named: "上移") { move(item, earlier: true) }
                            .accessibilityAction(named: "下移") { move(item, earlier: false) }
                    }
                    .onMove { source, destination in
                        if let index = source.first { select(order[index]) }
                        settings.moveToolbarItems(fromOffsets: source, toOffset: destination)
                    }
                }
                .listStyle(.plain)
                .environment(\.defaultMinListRowHeight, 35)
                .scrollContentBackground(.hidden)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .settingsCard()
                footer
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
            .settingsPageBackground()
        }
        .alert(item: $pendingRestore) { choice in
            Alert(title: Text(choice.title + "？"), message: Text(choice.explanation),
                  primaryButton: .destructive(Text("恢复")) { restore(choice) },
                  secondaryButton: .cancel(Text("取消")))
        }
    }

    private var options: some View {
        HStack {
            Text("工具栏对齐")
            Picker("工具栏对齐", selection: $settings.toolbarAlignment) {
                Text("左").tag(ToolbarAlignment.left)
                Text("居中").tag(ToolbarAlignment.center)
                Text("右").tag(ToolbarAlignment.right)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(width: 136)
            Spacer()
            Text("默认工具")
            Picker("截图后的默认工具", selection: Binding(
                get: { settings.defaultEditorTool },
                set: { settings.setDefaultEditorTool($0) }
            )) {
                Text(ToolbarItem.select.title).tag(ToolbarItem.select)
                ForEach(visible.filter { $0.annotationType != nil }) { item in
                    Text(item.title).tag(item)
                }
            }
            .labelsHidden()
            .frame(width: 124, alignment: .trailing)
            .help("隐藏默认工具时回到选择／移动")
        }
        .padding(.horizontal, 11)
        .frame(height: 40)
        .settingsCard()
    }

    private var previewAlignment: Alignment {
        switch settings.toolbarAlignment {
        case .left: return .leading
        case .center: return .center
        case .right: return .trailing
        }
    }

    private func preview(locate: @escaping (ToolbarItem) -> Void) -> some View {
        let items = visible
        return GeometryReader { geo in
            let width = min(27, geo.size.width / CGFloat(max(1, items.count)))
            HStack(spacing: 0) {
                ForEach(items) { item in
                    Button { locate(item) } label: {
                        glyph(item, size: 13)
                            .frame(width: width - 2, height: 25)
                            .background(selectedItem == item ? Color.accentColor.opacity(0.13) : .clear,
                                        in: RoundedRectangle(cornerRadius: 5))
                            .frame(width: width, height: geo.size.height)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("定位到\(item.title)")
                    .accessibilityLabel("定位到\(item.title)")
                    .accessibilityAddTraits(selectedItem == item ? .isSelected : [])
                }
            }
            .frame(maxWidth: .infinity, alignment: previewAlignment)
        }
        .padding(.horizontal, 8)
        .frame(height: 37)
        .settingsCard()
    }

    private func glyph(_ item: ToolbarItem, size: CGFloat) -> some View {
        Group {
            switch item {
            case .text:
                Text("T").font(.system(size: size + 1, weight: .medium, design: .serif))
            case .corners:
                RoundedRectangle(cornerRadius: 4.5).stroke(lineWidth: 1.4).frame(width: size + 1, height: size - 2)
            case .mosaic, .blur:
                EffectToolIcon(tool: item).scaleEffect((size + 1) / 18)
            default:
                Image(systemName: item.iconName).font(.system(size: size, weight: .medium))
            }
        }
        .foregroundStyle(selectedItem == item ? Color.accentColor : .primary)
        .accessibilityHidden(true)
    }

    private func row(_ item: ToolbarItem) -> some View {
        let isVisible = settings.toolbarConfiguration.isVisible(item)
        let selected = selectedItem == item
        return HStack(spacing: 0) {
            HStack(spacing: 9) {
                VStack(spacing: 2) {
                    ForEach(0..<3, id: \.self) { _ in
                        HStack(spacing: 2.5) {
                            Circle().frame(width: 2, height: 2)
                            Circle().frame(width: 2, height: 2)
                        }
                    }
                }
                .foregroundStyle(.tertiary)
                .frame(width: 17)
                .accessibilityHidden(true)
                glyph(item, size: 14).frame(width: 22)
                Text(item.title).fontWeight(selected ? .medium : .regular)
                if settings.defaultEditorTool == item {
                    Text("默认").font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5).padding(.vertical, 2)
                        .background(Color.secondary.opacity(0.11), in: RoundedRectangle(cornerRadius: 4))
                }
                Spacer(minLength: 0)
            }
            .frame(height: 35)
            .contentShape(Rectangle())
            .onTapGesture { select(item) }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityAction { select(item) }
            .help("拖动调整顺序，或右键上移、下移")

            shortcut(item).frame(width: shortcutWidth)
            Group {
                if item.isRequired {
                    Label("固定", systemImage: "lock.fill")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                        .help("\(item.title)始终显示")
                        .accessibilityLabel("\(item.title)始终显示")
                } else {
                    Toggle("在工具栏显示\(item.title)", isOn: Binding(
                        get: { settings.toolbarConfiguration.isVisible(item) },
                        set: { enabled in
                            select(item)
                            settings.setToolbarItem(item, visible: enabled)
                        }
                    ))
                    .toggleStyle(.switch).controlSize(.mini).labelsHidden()
                    .help(isVisible ? "隐藏\(item.title)" : "显示\(item.title)")
                }
            }
            .frame(width: switchWidth)
        }
        .frame(height: 35)
        .background(selected ? Color.accentColor.opacity(0.09) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(alignment: .bottom) {
            if item != order.last {
                Color.primary.opacity(0.10).frame(height: 0.5).padding(.leading, 30)
            }
        }
    }

    @ViewBuilder private func shortcut(_ item: ToolbarItem) -> some View {
        if item == .cancel {
            ShortcutKeycaps(keys: ["Esc"]).help("取消截图使用 Esc")
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("取消截图快捷键 Esc")
        } else {
            let binding = settings.editorShortcuts[item.rawValue]
            ShortcutRecorder(
                keyCode: .constant(binding?.keyCode ?? -1),
                modifiers: .constant(binding?.modifiers ?? 0),
                onShortcutRecorded: { key, flags in
                    let shortcut = EditorShortcut(keyCode: key, modifiers: flags)
                    if let error = settings.setEditorShortcut(shortcut, for: item) {
                        message = "\(item.title) · \(shortcut.title) \(error)，已保留原设置"
                    }
                },
                onClear: { select(item); message = settings.setEditorShortcut(nil, for: item) },
                unmodifiedKeys: .all, recordingWidth: 116, actionTitle: item.title,
                showAddLabel: selectedItem == item, onBegin: { select(item) }
            )
            .padding(.leading, 24) // Balance the trailing clear button so the keys align with Esc.
        }
    }

    private func select(_ item: ToolbarItem) {
        selectedItem = item
        message = nil
    }

    private func move(_ item: ToolbarItem, earlier: Bool) {
        guard let index = order.firstIndex(of: item), order.indices.contains(index + (earlier ? -1 : 1)) else { return }
        select(item)
        settings.moveToolbarItems(fromOffsets: IndexSet(integer: index), toOffset: earlier ? index - 1 : index + 2)
    }

    private var footer: some View {
        HStack {
            if let message {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Label("下次截图时生效", systemImage: "info.circle")
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Menu("恢复默认") {
                Button(Restore.layout.title + "…") { pendingRestore = .layout }
                Button(Restore.shortcuts.title + "…") { pendingRestore = .shortcuts }
            }
            .menuStyle(.borderlessButton)
            .controlSize(.small)
            .fixedSize()
        }
        .font(.system(size: 11))
        .frame(minHeight: 29)
        .padding(.horizontal, 2)
    }

    private enum Restore: String, Identifiable {
        case layout, shortcuts
        var id: String { rawValue }
        var title: String { self == .layout ? "恢复工具栏布局" : "恢复编辑快捷键" }
        var explanation: String {
            switch self {
            case .layout: return "将显示全部工具，恢复默认顺序、居中对齐和选择／移动工具。快捷键保持不变。"
            case .shortcuts: return "将重置所有工具快捷键，并关闭截图时的空格键动作。全局截图快捷键和工具栏布局保持不变。"
            }
        }
    }

    private func restore(_ choice: Restore) {
        message = nil
        switch choice {
        case .layout:
            settings.restoreDefaultToolbar()
            selectedItem = nil
        case .shortcuts:
            settings.restoreDefaultEditorShortcuts()
            if settings.editorShortcuts.count != EditorShortcut.defaults.count {
                message = "与全局截图冲突的快捷键未恢复，请单独设置。"
            }
        }
    }
}
