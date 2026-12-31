import SwiftUI
import ServiceManagement

struct GeneralSettingsView: View {
    @ObservedObject var settings: SettingsService
    @State private var saveFailed = false

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                section("保存与外观", help: "双击、回车或点击「完成」时按这里的选择处理。手动保存始终使用指定目录，另存为可选择其他位置。\n\n圆角截图的四角为透明像素。工具栏里的圆角切换只影响当前截图。") {
                    row("完成截图后", "doc.on.doc.fill", .blue) {
                        Picker("完成截图后", selection: $settings.autoSaveEnabled) {
                            Text("仅复制").tag(false)
                            Text("复制并保存").tag(true)
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 176)
                    }
                    separator
                    row("保存位置", "folder.fill", .blue) {
                        folder
                        Button("更改…", action: selectFolder)
                            .controlSize(.small)
                            .fixedSize()
                            .accessibilityLabel("更改保存位置")
                    }
                    separator
                    row("默认截图样式", "rectangle.dashed", .indigo) {
                        Picker("默认截图样式", selection: $settings.useRoundedCorners) {
                            Text("直角").tag(false)
                            Text("圆角").tag(true)
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 116, alignment: .trailing)
                    }
                }

                section("截图与贴图") {
                    switchRow("框选时显示十字辅助线", "scope", .teal, $settings.showSelectionGuides)
                    separator
                    switchRow("完成截图时播放音效", "speaker.wave.2.fill", .orange, $settings.playSound)
                    separator
                    switchRow("长截图完成后进入标注", "arrow.up.and.down.text.horizontal", .teal,
                              $settings.editLongCaptureAfterFinish)
                    separator
                    row("双击贴图时", "pin.fill", .orange) {
                        Picker("双击贴图时", selection: $settings.pinDoubleClickAction) {
                            ForEach(PinDoubleClickAction.allCases) { Text($0.title).tag($0) }
                        }
                        .frame(width: 116, alignment: .trailing)
                    }
                }

                section("启动与显示", help: "关闭程序坞图标后，只在菜单栏显示。开启后可用 ⌘Tab 切换，也可在程序坞右键退出。\n\n右键点击菜单栏图标始终显示截图菜单。") {
                    switchRow("登录时自动启动", "power", .gray, $settings.launchAtLogin)
                        .onChange(of: settings.launchAtLogin, perform: toggleLaunchAtLogin)
                    separator
                    switchRow("在程序坞显示图标", "dock.rectangle", .gray, $settings.showInDock)
                    separator
                    row("左键点击菜单栏图标", "menubar.rectangle", .gray) {
                        Picker("左键点击菜单栏图标", selection: $settings.menuBarLeftClickAction) {
                            ForEach(MenuBarLeftClickAction.allCases) { Text($0.title).tag($0) }
                        }
                        .frame(width: 116, alignment: .trailing)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
        }
        .settingsPageBackground()
        .alert("无法更改保存位置", isPresented: $saveFailed) {
            Button("好", role: .cancel) {}
        } message: {
            Text("未能保存文件夹访问权限，原保存位置保持不变。请重新选择可写入的文件夹。")
        }
    }

    private var folder: some View {
        let url = settings.saveDirectory
        return HStack(spacing: 6) {
            if let url {
                let parent = url.deletingLastPathComponent()
                if parent != url && parent.path != "/" {
                    Text(FileManager.default.displayName(atPath: parent.path))
                        .foregroundStyle(.secondary)
                        .truncationMode(.middle)
                        .frame(minWidth: 72, alignment: .trailing)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                Text(FileManager.default.displayName(atPath: url.path))
                    .truncationMode(.middle)
                    .layoutPriority(1)
            } else {
                Text("图片（默认）").foregroundStyle(.secondary)
            }
        }
        .font(.callout)
        .lineLimit(1)
        .help(url?.path ?? "图片（默认）")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(url?.path ?? "图片（默认）")
    }

    private func section<Content: View>(_ title: String, help: String? = nil,
                                        @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                if let help { GeneralHelp(title: title, text: help) }
            }
            .frame(minHeight: 17)
            VStack(spacing: 0, content: content)
                .padding(.horizontal, 11)
                .settingsCard()
        }
    }

    private var separator: some View {
        Color.primary.opacity(0.10).frame(height: 0.5).padding(.leading, 30)
    }

    private func switchRow(_ title: String, _ icon: String, _ tint: Color,
                           _ value: Binding<Bool>) -> some View {
        row(title, icon, tint) {
            Toggle(title, isOn: value).toggleStyle(.switch).controlSize(.mini)
        }
    }

    private func row<Control: View>(_ title: String, _ icon: String, _ tint: Color,
                                    @ViewBuilder control: () -> Control) -> some View {
        HStack(spacing: 9) {
            SettingsIcon(symbol: icon, tint: tint, compact: true)
            Text(title).fixedSize(horizontal: true, vertical: false)
            Spacer(minLength: 0)
            control().labelsHidden()
        }
        .frame(minHeight: 31.5)
    }

    private func selectFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "选择"

        panel.begin { response in
            if response == .OK, let url = panel.url, !settings.saveSaveDirectory(url) {
                saveFailed = true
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

private struct GeneralHelp: View {
    let title: String
    let text: String
    @State private var presented = false

    var body: some View {
        Button { presented.toggle() } label: {
            Image(systemName: "questionmark.circle").foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title)帮助")
        .help("\(title)帮助")
        .popover(isPresented: $presented) {
            Text(text).font(.callout).fixedSize(horizontal: false, vertical: true).padding(16).frame(width: 300)
        }
    }
}
