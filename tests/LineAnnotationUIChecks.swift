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
        let first = frame.minX + ToolbarLayout.padding + ToolbarLayout.buttonSize / 2
        func choose(_ item: ToolbarItem) {
            let column = CGFloat(layout.rows[0].firstIndex(of: item)!)
            let button = CGPoint(x: first + column * (ToolbarLayout.buttonSize + layout.horizontalSpacing), y: frame.midY)
            send(.leftMouseDown, button)
            send(.leftMouseUp, button)
            drain(0.2)
            precondition(model.selectedTool == item.annotationType)
        }
        choose(.line)
        let start = CGPoint(x: 120, y: 120), end = CGPoint(x: 410, y: 150)
        drag(start, end)
        precondition(model.annotations.count == 1 && model.annotations[0].endPoint == end)
        let adjusted = CGPoint(x: 475, y: 175)
        drag(end, adjusted)
        precondition(model.annotations.count == 1 && model.annotations[0].startPoint == start && model.annotations[0].endPoint == adjusted)
        drag(CGPoint(x: 120, y: 260), CGPoint(x: 475, y: 280), .shift)
        precondition(model.annotations.count == 2 && model.annotations[1].endPoint == CGPoint(x: 475, y: 260))
        choose(.arrow)
        drag(CGPoint(x: 120, y: 212), CGPoint(x: 475, y: 224), .shift)
        precondition(model.annotations.count == 3 && model.annotations[2].type == .arrow &&
                     model.annotations[2].endPoint == CGPoint(x: 475, y: 212))
        if let path = ProcessInfo.processInfo.environment["LIBRESHOT_QA_OUTPUT"] {
            try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
            let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
            host.cacheDisplay(in: host.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path + "/line-overlay.png"))
        }
        for item in [ToolbarItem.line, .arrow] {
            choose(item)
            let a = CGPoint(x: 300, y: 300), b = CGPoint(x: 312, y: 300)
            drag(a, b)
            drag(CGPoint(x: 306, y: 300), CGPoint(x: 306, y: 320))
            precondition(model.annotations.last?.type == item.annotationType &&
                         model.annotations.last?.startPoint == CGPoint(x: 300, y: 320) &&
                         model.annotations.last?.endPoint == CGPoint(x: 312, y: 320))
            model.undoLastAnnotation()
            model.undoLastAnnotation()
        }
        print("PASS: native toolbar, free drawing, endpoint drag, short strokes and Shift through preview and release")
        let bitmap = CGContext(data: nil, width: 1360, height: 1040, bitsPerComponent: 8, bytesPerRow: 0,
                               space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        model.previewImage = bitmap.makeImage()
        model.previewScale = 2
        let before = model.selectionRect
        for (step, offset) in [0.5, 5.5, 10.5].enumerated() {
            let flags: NSEvent.ModifierFlags = step == 0 ? [.numericPad, .function] : [.numericPad, .function, .shift]
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: "\u{f703}", charactersIgnoringModifiers: "\u{f703}", isARepeat: step == 2, keyCode: 124)!
            app.postEvent(event, atStart: false)
            drain(0.08)
            precondition(model.selectionRect == before.offsetBy(dx: offset, dy: 0))
            precondition(model.annotations[0].startPoint.x == start.x + offset)
        }
        print("PASS: native arrow, Shift-arrow and key repeat move the 2x selection and drawings once per event")
    }
}
