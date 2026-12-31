import AppKit
import Carbon
import SwiftUI

/// Exercise the actual tabs with local events and a disposable preferences domain.
@main struct ShortcutSettingsChecks {
    @MainActor static func main() throws {
        let keys = ShortcutUtils.keycaps(for: kVK_F19, modifiers: cmdKey | shiftKey)
        precondition(keys == ["⌘", "⇧", "F19"])
        precondition(keys.joined() == ShortcutUtils.string(for: kVK_F19, modifiers: cmdKey | shiftKey))
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        let suite = "LibreShot.Shortcuts.UI.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsService(defaults: defaults)
        settings.doubleOptionEnabled = false
        let host = NSHostingView(rootView: SettingsView(settings: settings).background(Color(nsColor: .windowBackgroundColor)))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 450, height: 250),
                              styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        window.title = "LibreShot · 设置自动测试"
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = host
        window.center()
        window.makeKeyAndOrderFront(nil)
        app.activate(ignoringOtherApps: true)
        defer { window.close() }

        func drain(_ seconds: TimeInterval = 0.12) {
            let end = Date().addingTimeInterval(seconds)
            while Date() < end {
                if let event = app.nextEvent(matching: .any, until: Date().addingTimeInterval(0.01),
                                             inMode: .default, dequeue: true) {
                    app.sendEvent(event)
                }
                RunLoop.current.run(until: Date().addingTimeInterval(0.005))
            }
        }
        func snapshot(_ name: String) throws {
            guard let directory = ProcessInfo.processInfo.environment["LIBRESHOT_QA_OUTPUT"] else { return }
            let url = URL(fileURLWithPath: directory)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
            host.cacheDisplay(in: host.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])!.write(to: url.appendingPathComponent(name + ".png"))
        }
        func click(at point: CGPoint) {
            for type: NSEvent.EventType in [.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
                app.postEvent(event, atStart: false)
            }
            drain()
        }
        func press(_ code: Int, _ text: String, _ flags: NSEvent.ModifierFlags = []) {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: text, charactersIgnoringModifiers: text,
                isARepeat: false, keyCode: UInt16(code))!
            app.postEvent(event, atStart: false)
            drain()
        }
        func find<T: NSView>(_ type: T.Type, in view: NSView, matching: (T) -> Bool = { _ in true }) -> T? {
            if let control = view as? T, matching(control) { return control }
            for child in view.subviews {
                if let value = find(type, in: child, matching: matching) { return value }
            }
            return nil
        }

        drain(0.35)
        let tabs = find(NSSegmentedControl.self, in: host.superview!) { $0.segmentCount == 4 }!
        let bar = tabs.convert(tabs.bounds, to: nil)
        let general = find(NSScrollView.self, in: host)!
        let height = general.documentView!.bounds.height
        try snapshot("general-light")
        precondition(height <= general.contentSize.height + 1,
                     "All ten General settings must fit the first page, got \(height) points")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("图片/Screenshots", isDirectory: true)
        let longFolder = folder.appendingPathComponent(String(repeating: "截图资料", count: 10))
            .appendingPathComponent(String(repeating: "Long Folder ", count: 10) + "2026", isDirectory: true)
        try FileManager.default.createDirectory(at: longFolder, withIntermediateDirectories: true)
        precondition(settings.saveSaveDirectory(longFolder))
        drain()
        precondition(general.documentView!.bounds.height <= general.contentSize.height + 1)
        try snapshot("general-long-path")
        precondition(settings.saveSaveDirectory(folder))
        let contents = general.convert(general.bounds, to: nil)
        func generalClick(_ x: CGFloat, _ y: CGFloat) {
            click(at: CGPoint(x: contents.minX + x, y: contents.maxY - y))
        }
        generalClick(487, 50)
        precondition(settings.autoSaveEnabled)
        try snapshot("general-folder")
        generalClick(412, 50)
        precondition(!settings.autoSaveEnabled)
        generalClick(513, 114)
        precondition(settings.useRoundedCorners)
        generalClick(522, 179)
        generalClick(522, 211)
        generalClick(522, 243)
        let preferences = SettingsService(defaults: defaults)
        precondition(preferences.saveDirectory?.resolvingSymlinksInPath() == folder.resolvingSymlinksInPath())
        precondition(!preferences.showSelectionGuides && !preferences.playSound && !preferences.editLongCaptureAfterFinish)
        precondition(!preferences.autoSaveEnabled && preferences.useRoundedCorners)
        window.appearance = NSAppearance(named: .darkAqua)
        drain(0.3)
        try snapshot("general-dark")
        window.appearance = NSAppearance(named: .aqua)
        drain(0.3)
        print("PASS: General fits \(height)/\(general.contentSize.height) pt, persists folder, behavior, shape, guides, sound and long capture choices")
        click(at: CGPoint(x: bar.midX - bar.width / 8, y: bar.midY))
        drain(0.3)
        precondition(tabs.selectedSegment == 1)
        let scroll = find(NSScrollView.self, in: host)!
        let page = scroll.convert(scroll.bounds, to: nil)
        func hit(_ x: CGFloat, _ y: CGFloat) {
            click(at: CGPoint(x: page.minX + x, y: page.maxY - y))
        }
        precondition(page.height >= 380, "The last action should be visible without scrolling")
        try snapshot("shortcuts-light")
        window.appearance = NSAppearance(named: .darkAqua)
        drain(0.35)
        try snapshot("shortcuts-dark")
        window.appearance = NSAppearance(named: .aqua)
        drain(0.35)
        let original = settings.shortcutKey
        hit(470, 65)
        try snapshot("shortcuts-recording")
        press(kVK_ANSI_A, "a")
        precondition(settings.shortcutKey == original)
        press(kVK_Escape, "\u{1b}")
        press(kVK_F19, "\u{f716}")
        precondition(settings.shortcutKey == original, "Esc must exit recording")
        hit(470, 65)
        press(kVK_ANSI_A, "a", [.command, .shift])
        precondition(settings.shortcutError?.contains("全屏截图") == true && settings.shortcutKey == original)
        try snapshot("shortcuts-conflict")
        hit(470, 65)
        press(kVK_ANSI_S, "s", [.command])
        precondition(settings.shortcutError?.contains("保存") == true && settings.shortcutKey == original)
        hit(470, 65)
        press(kVK_F19, "\u{f716}")
        precondition(settings.shortcutError == nil && settings.shortcutKey == kVK_F19 && settings.shortcutModifiers == 0)
        hit(523, 65)
        precondition(settings.shortcutKey == -1, "Clear must affect only the active row")
        hit(470, 65)
        press(kVK_ANSI_X, "x", [.command, .shift])
        precondition(settings.shortcutKey == original && settings.shortcutModifiers == cmdKey | shiftKey)
        hit(470, 118)
        hit(470, 171)
        press(kVK_F1, "\u{f704}")
        precondition(settings.fullScreenShortcutKey == kVK_ANSI_A && settings.longScreenshotShortcutKey == kVK_F1)
        hit(470, 118)
        press(kVK_F19, "\u{f716}", [.command, .control, .option, .shift])
        precondition(settings.fullScreenShortcutKey == kVK_F19)
        try snapshot("shortcuts-keys")
        print("PASS: shortcut tabs, keycaps, Esc, conflict handling, clear, recording transfer and F1/F19")

        hit(470, 65)
        hit(510, 308)
        press(kVK_F18, "\u{f715}")
        precondition(!settings.doubleClickCompletesCapture)
        precondition(settings.shortcutKey == original, "A click elsewhere must leave the old shortcut untouched")
        hit(410, 357)
        precondition(settings.editorSpaceAction == .complete)
        hit(480, 357)
        let saved = SettingsService(defaults: defaults)
        precondition(saved.editorSpaceAction == .saveAndCopy && !saved.doubleClickCompletesCapture)
        precondition(saved.fullScreenShortcutKey == kVK_F19 && saved.longScreenshotShortcutKey == kVK_F1)
        precondition(saved.fullScreenShortcutModifiers == cmdKey | shiftKey | optionKey | controlKey)
        precondition(!saved.doubleOptionEnabled)
        hit(470, 65)
        hit(490, 272)
        drain(0.3)
        precondition(tabs.selectedSegment == 2, "The tool shortcut link should open Toolbar")
        press(kVK_F18, "\u{f715}")
        precondition(settings.shortcutKey == original, "Leaving the tab must cancel recording")
        print("PASS: double-click, Space, persisted bindings, outside clicks and toolbar navigation")

        try snapshot("toolbar-light")
        hit(126, 31)
        precondition(settings.toolbarAlignment == .left, "The left segment should change toolbar alignment")
        hit(173, 31)
        precondition(settings.toolbarAlignment == .center)

        let table = find(NSTableView.self, in: host)!
        func rowPoint(_ item: ToolbarItem, _ x: CGFloat) -> CGPoint {
            let i = settings.toolbarConfiguration.orderedItems.firstIndex(of: item)!
            let row = table.rect(ofRow: i)
            precondition(table.visibleRect.contains(CGPoint(x: row.midX, y: row.midY)),
                         "\(item) is not visible after jumping from the preview")
            return CGPoint(x: page.minX + x, y: table.convert(row, to: nil).midY)
        }
        func locate(_ item: ToolbarItem) {
            let tools = settings.toolbarConfiguration.visibleItems
            let index = tools.firstIndex(of: item)!
            let width = min(27, (page.width - 48) / CGFloat(tools.count))
            let origin = (page.width - CGFloat(tools.count) * width) / 2
            hit(origin + width * (CGFloat(index) + 0.5), 99)
            drain(0.35)
            _ = rowPoint(item, 390)
        }
        precondition(table.numberOfRows == 20)
        locate(.line)
        try snapshot("toolbar-line")
        click(at: rowPoint(.line, 390))
        press(kVK_ANSI_D, "d")
        let lineKey = settings.editorShortcuts[ToolbarItem.line.rawValue]
        precondition(lineKey?.keyCode == kVK_ANSI_D && lineKey?.modifiers == 0)
        precondition(settings.shortcutKey == original)
        print("PASS: tool shortcuts can still use single letters without changing capture shortcuts")

        click(at: rowPoint(.arrow, 390))
        press(kVK_ANSI_D, "d")
        precondition(settings.editorShortcuts[ToolbarItem.arrow.rawValue] == nil)
        precondition(settings.editorShortcuts[ToolbarItem.line.rawValue] == lineKey)
        try snapshot("toolbar-conflict")
        click(at: rowPoint(.line, 457))
        precondition(settings.editorShortcuts[ToolbarItem.line.rawValue] == nil, "Clear only the selected tool")
        click(at: rowPoint(.line, 390))
        press(kVK_ANSI_D, "d")
        settings.setDefaultEditorTool(.line)
        drain()
        click(at: rowPoint(.line, 504))
        precondition(!settings.toolbarConfiguration.isVisible(.line) && settings.defaultEditorTool == .select)
        precondition(settings.editorShortcuts[ToolbarItem.line.rawValue] == lineKey)
        click(at: rowPoint(.line, 504))
        precondition(settings.toolbarConfiguration.isVisible(.line))
        locate(.translate)
        click(at: rowPoint(.translate, 504))
        locate(.saveAs)
        click(at: rowPoint(.saveAs, 504))
        locate(.save)
        precondition(table.numberOfRows == 20 && settings.toolbarConfiguration.visibleItems.count == 18)
        precondition(settings.toolbarConfiguration.hiddenItems == Set(["translate", "saveAs"]))
        try snapshot("toolbar-save")
        locate(.complete)
        try snapshot("toolbar-bottom")
        for item in [ToolbarItem.cancel, .complete] {
            click(at: rowPoint(item, 504))
            precondition(settings.toolbarConfiguration.isVisible(item))
        }
        locate(.line)
        window.appearance = NSAppearance(named: .darkAqua)
        drain(0.35)
        try snapshot("toolbar-dark")
        window.appearance = NSAppearance(named: .aqua)
        drain(0.35)
        print("PASS: inline key conflicts and clearing, default fallback, hidden and required tools, first and last preview rows")

        // Drive the native grip using only events addressed to this test window.
        func drag(_ x: CGFloat, from start: CGFloat, to finish: CGFloat) {
            let types: [NSEvent.EventType] = [.leftMouseDown] + Array(repeating: .leftMouseDragged, count: 8) + [.leftMouseUp]
            for (index, type) in types.enumerated() {
                let y = start + (finish - start) * CGFloat(min(8, index)) / 8
                let event = NSEvent.mouseEvent(with: type, location: CGPoint(x: page.minX + x, y: page.maxY - y),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime + Double(index) * 0.05,
                    windowNumber: window.windowNumber, context: nil, eventNumber: index + 1, clickCount: 1, pressure: 1)!
                app.postEvent(event, atStart: false)
            }
            drain(0.6)
        }

        locate(.select)
        if !app.isActive || !window.isKeyWindow {
            window.makeKeyAndOrderFront(nil)
            app.activate(ignoringOtherApps: true)
            drain(0.35)
        }
        let pen = rowPoint(.pen, 33)
        let insert = table.convert(table.rect(ofRow: 3), to: nil).minY
        print("Drag fixture active=\(app.isActive), key=\(window.isKeyWindow), viewport=\(table.visibleRect)")
        drag(33, from: page.maxY - pen.y, to: page.maxY - insert)
        precondition(settings.toolbarConfiguration.orderedItems[3] == .pen, "The drag grip should move Pen to row 4")
        let afterDrag = SettingsService(defaults: defaults)
        precondition(afterDrag.toolbarConfiguration.orderedItems == settings.toolbarConfiguration.orderedItems)
        precondition(afterDrag.toolbarConfiguration.hiddenItems == settings.toolbarConfiguration.hiddenItems)
        precondition(afterDrag.editorShortcuts[ToolbarItem.line.rawValue] == lineKey)
        precondition(afterDrag.editorSpaceAction == .saveAndCopy && afterDrag.shortcutKey == original)
        try snapshot("toolbar-reordered")
        print("PASS: native drag from row 2 to row 4 persists order, hidden items and tool bindings")

        // Exercise the actual menu and its confirmation sheets in this app only.
        func reset(_ name: String, confirm: Bool) {
            let token = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification,
                                                                 object: nil, queue: .main) { event in
                guard let menu = event.object as? NSMenu else { return }
                RunLoop.main.perform(inModes: [.eventTracking, .default]) {
                    let target = menu.items.firstIndex { $0.title == name + "…" }
                    menu.cancelTracking()
                    if let target { menu.performActionForItem(at: target) }
                }
            }
            defer { NotificationCenter.default.removeObserver(token) }
            hit(505, 404)
            drain(0.45)
            guard let content = window.attachedSheet?.contentView,
                  let button = find(NSButton.self, in: content, matching: { $0.title == (confirm ? "恢复" : "取消") }) else {
                preconditionFailure("Expected a confirmation sheet for \(name)")
            }
            button.performClick(nil)
            drain(0.4)
            precondition(window.attachedSheet == nil)
        }
        reset("恢复工具栏布局", confirm: false)
        precondition(settings.toolbarConfiguration.orderedItems == afterDrag.toolbarConfiguration.orderedItems)
        precondition(settings.toolbarConfiguration.visibleItems.count == 18)
        reset("恢复编辑快捷键", confirm: true)
        precondition(settings.editorShortcuts == EditorShortcut.defaults && settings.editorSpaceAction == .disabled)
        precondition(settings.toolbarConfiguration.orderedItems == afterDrag.toolbarConfiguration.orderedItems)
        precondition(settings.toolbarConfiguration.visibleItems.count == 18 && settings.shortcutKey == original)
        settings.editorSpaceAction = .complete
        precondition(settings.setEditorShortcut(lineKey, for: .line) == nil)
        settings.setDefaultEditorTool(.arrow)
        settings.toolbarAlignment = .right
        drain()
        reset("恢复工具栏布局", confirm: true)
        let restored = SettingsService(defaults: defaults)
        precondition(restored.toolbarConfiguration.visibleItems == ToolbarItem.defaultOrder)
        precondition(restored.defaultEditorTool == .select && restored.toolbarAlignment == .center)
        precondition(restored.editorShortcuts[ToolbarItem.line.rawValue] == lineKey && restored.editorSpaceAction == .complete)
        precondition(restored.fullScreenShortcutKey == kVK_F19 && restored.longScreenshotShortcutKey == kVK_F1)
        print("PASS: reset confirmation, cancellation, layout and editor shortcut resets keep their own scope")
    }
}
