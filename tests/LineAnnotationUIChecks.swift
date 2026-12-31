import AppKit
import SwiftUI

/// Send events to the fixture's own AppKit queue. No screen capture or global input.
@main struct LineAnnotationUIChecks {
    @MainActor static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        let suite = "LibreShot.Line.UI.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = OverlayViewModel(settings: SettingsService(defaults: defaults))
        let size = CGSize(width: 680, height: 520)
        model.selectionRect = CGRect(x: 50, y: 54, width: 580, height: 306)
        model.state = .editing
        let host = DrawingHostingView(rootView: AnyView(OverlayView(viewModel: model).background(Color.white)
            .frame(width: size.width, height: size.height).environment(\.colorScheme, .light)))
        let window = OverlayWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled, .closable],
                                   backing: .buffered, defer: false)
        window.title = "LibreShot · 直线标注自动测试"
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.center()
        window.bindEditingActions(to: model)
        window.makeKeyAndOrderFront(nil)
        app.activate(ignoringOtherApps: true)
        defer { window.close() }

        func drain(_ seconds: TimeInterval) {
            let end = Date().addingTimeInterval(seconds)
            while Date() < end {
                if let event = app.nextEvent(matching: .any, until: Date().addingTimeInterval(0.01),
                                             inMode: .default, dequeue: true) {
                    app.sendEvent(event)
                }
                RunLoop.current.run(until: Date().addingTimeInterval(0.005))
            }
        }
        func send(_ type: NSEvent.EventType, _ point: CGPoint, _ flags: NSEvent.ModifierFlags = []) {
            let event = NSEvent.mouseEvent(with: type, location: CGPoint(x: point.x, y: size.height - point.y),
                modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
            app.postEvent(event, atStart: false)
        }
        func drag(_ from: CGPoint, _ to: CGPoint, _ flags: NSEvent.ModifierFlags = []) {
            send(.leftMouseDown, from, flags)
            drain(0.05)
            send(.leftMouseDragged, CGPoint(x: (from.x + to.x) / 2, y: (from.y + to.y) / 2), flags)
            drain(0.06)
            send(.leftMouseDragged, to, flags)
            drain(0.08)
            if flags.contains(.shift) { precondition(model.currentAnnotation?.endPoint.y == from.y) }
            send(.leftMouseUp, to, flags)
            drain(0.2)
        }
        drain(0.25)
        let layout = ToolbarLayout(items: model.visibleToolbarItems, availableWidth: size.width - 20)
        let frame = layout.frame(selection: model.selectionRect, screenSize: size)
        let column = CGFloat(layout.rows[0].firstIndex(of: .line)!)
        let first = frame.minX + ToolbarLayout.padding + ToolbarLayout.buttonSize / 2
        let button = CGPoint(x: first + column * (ToolbarLayout.buttonSize + layout.horizontalSpacing), y: frame.midY)
        send(.leftMouseDown, button)
        send(.leftMouseUp, button)
        drain(0.2)
        precondition(model.selectedTool == .line)
        let start = CGPoint(x: 120, y: 120), end = CGPoint(x: 410, y: 150)
        drag(start, end)
        precondition(model.annotations.count == 1 && model.annotations[0].endPoint == end)
        let adjusted = CGPoint(x: 475, y: 175)
        drag(end, adjusted)
        precondition(model.annotations.count == 1 && model.annotations[0].startPoint == start && model.annotations[0].endPoint == adjusted)
        drag(CGPoint(x: 120, y: 260), CGPoint(x: 475, y: 280), .shift)
        precondition(model.annotations.count == 2 && model.annotations[1].endPoint == CGPoint(x: 475, y: 260))
        if let path = ProcessInfo.processInfo.environment["LIBRESHOT_QA_OUTPUT"] {
            try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
            let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
            host.cacheDisplay(in: host.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path + "/line-overlay.png"))
        }
        print("PASS: native toolbar click, free drawing, endpoint drag and Shift through preview and release")
    }
}
