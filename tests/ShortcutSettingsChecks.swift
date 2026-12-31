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
        window.title = "LibreShot · 快捷键自动测试"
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
        func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
            if let control = view as? T { return control }
            for child in view.subviews {
                if let value = find(type, in: child) { return value }
            }
            return nil
        }

        drain(0.35)
        let tabs = find(NSSegmentedControl.self, in: host.superview!)!
        precondition(tabs.segmentCount == 4)
        let bar = tabs.convert(tabs.bounds, to: nil)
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

        // Select Line, then bind a single letter in the editor-only recorder.
        hit(306, 183)
        hit(130, 339)
        press(kVK_ANSI_D, "d")
        let lineKey = settings.editorShortcuts[ToolbarItem.line.rawValue]
        precondition(lineKey?.keyCode == kVK_ANSI_D && lineKey?.modifiers == 0)
        precondition(settings.shortcutKey == original)
        print("PASS: tool shortcuts can still use single letters without changing capture shortcuts")
    }
}
