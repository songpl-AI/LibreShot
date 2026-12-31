import AppKit
import SwiftUI

@main struct LineAnnotationChecks {
    @MainActor static func main() async throws {
        _ = NSApplication.shared
        let suite = "LibreShot.Line.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        checkToolbar(defaults)
        let settings = SettingsService(defaults: defaults)
        checkSegmentDrag(settings: settings)
        checkDrawing(settings: settings, defaults: defaults)
        for tool in [ToolbarItem.line, .arrow] {
            checkAlignment(settings: settings, tool: tool)
        }
        try await checkExport(settings: settings)
    }

    @MainActor private static func checkToolbar(_ defaults: UserDefaults) {
        let old = ["select", "pen", "arrow", "rectangle", "ellipse", "text", "number", "pin", "mosaic",
                   "blur", "undo", "ocr", "translate", "longCapture", "save", "saveAs", "cancel", "complete", "corners"]
        let upgraded = ToolbarConfiguration(hiddenItems: ["saveAs"], itemOrder: old)
        let line = ToolbarItem.line
        precondition(upgraded.visibleItems.contains(line) && line.title == "直线" && line.annotationType == .line)
        precondition(NSImage(systemSymbolName: line.iconName, accessibilityDescription: nil) != nil)
        for items in [ToolbarItem.defaultOrder, upgraded.orderedItems] {
            precondition(items.filter { $0 == line }.count == 1)
            precondition(items.firstIndex(of: line) == items.firstIndex(of: .arrow)!.advanced(by: 1))
        }
        precondition(upgraded.orderedItems.filter { $0 != line }.map(\.rawValue) == old && !upgraded.isVisible(.saveAs))
        defaults.set(old, forKey: "toolbarItemOrder")
        let settings = SettingsService(defaults: defaults)
        settings.moveToolbarItems(fromOffsets: IndexSet(integer: settings.toolbarConfiguration.orderedItems.firstIndex(of: line)!), toOffset: 0)
        settings.setDefaultEditorTool(line)
        precondition(settings.setEditorShortcut(EditorShortcut(keyCode: 37, modifiers: 0), for: line) == nil)
        let reloaded = SettingsService(defaults: defaults)
        precondition(reloaded.toolbarConfiguration.orderedItems.first == line && reloaded.initialAnnotationTool == .line)
        let model = OverlayViewModel(settings: reloaded)
        model.state = .editing
        model.selectionRect = CGRect(x: 20, y: 30, width: 400, height: 300)
        let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                   context: nil, characters: "l", charactersIgnoringModifiers: "l", isARepeat: false, keyCode: 37)!
        precondition(!model.performEditorShortcut(key, textResponder: true))
        precondition(model.performEditorShortcut(key, textResponder: false) && model.selectedTool == .line)
        reloaded.setToolbarItem(line, visible: false)
        let hidden = SettingsService(defaults: defaults)
        precondition(hidden.initialAnnotationTool == nil && !hidden.toolbarConfiguration.isVisible(line))
        hidden.restoreDefaultToolbar()
        print("PASS: toolbar upgrade, ordering, shortcut, text input priority and hidden default fallback")
    }

    @MainActor private static func checkSegmentDrag(settings: SettingsService) {
        for tool in [AnnotationType.line, .arrow] {
            for length: CGFloat in [5, 6, 12, 16, 18, 80] {
                for direction in [CGPoint(x: 1, y: 0), CGPoint(x: 0, y: -1), CGPoint(x: -0.6, y: 0.8)] {
                    let model = OverlayViewModel(settings: settings)
                    model.state = .editing
                    model.selectionRect = CGRect(x: 0, y: 0, width: 400, height: 300)
                    model.selectTool(tool)
                    let start = CGPoint(x: 150, y: 150)
                    let end = CGPoint(x: start.x + direction.x * length, y: start.y + direction.y * length)
                    model.handleDrawingDrag(from: start, to: end)
                    model.endDrawing()
                    let original = model.annotations[0]
                    let center = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
                    for point in [center, start, end] {
                        let target = CGPoint(x: point.x + 20, y: point.y + 15)
                        precondition(model.handleSelectedShapeDrag(from: point, to: target, within: model.selectionRect))
                        model.endSelectedShapeDrag()
                        let result = model.annotations[0]
                        precondition(result.startPoint == (point == end ? start : CGPoint(x: start.x + 20, y: start.y + 15)) &&
                                     result.endPoint == (point == start ? end : CGPoint(x: end.x + 20, y: end.y + 15)),
                                     "\(tool) length \(length) grabbed the wrong part at \(point)")
                        model.undoLastAnnotation()
                        precondition(model.annotations == [original])
                    }
                }
            }
        }
        print("PASS: 108 line and arrow drags keep the midpoint and both ends independently usable, with undo")
    }

    @MainActor private static func checkDrawing(settings: SettingsService, defaults: UserDefaults) {
        let line = ToolbarItem.line
        let tool = AnnotationType.line
        let model = OverlayViewModel(settings: settings)
        model.selectionRect = CGRect(x: 20, y: 30, width: 400, height: 300)
        model.state = .editing
        model.performToolbarItem(line)
        precondition(model.selectedTool == tool)
        let start = CGPoint(x: 80, y: 100)
        for dx in [0, 3] {
            model.handleDrawingDrag(from: start, to: CGPoint(x: start.x + CGFloat(dx), y: start.y))
            model.endDrawing()
        }
        guard model.annotations.isEmpty else {
            print("FAIL: clicks and hand jitter must not create a dot or extra undo step")
            exit(1)
        }
        model.setColor(.blue)
        model.setLineWidth(4)
        for end in [CGPoint(x: 86, y: 100), CGPoint(x: 80, y: 250), CGPoint(x: 240, y: 200)] {
            model.handleDrawingDrag(from: start, to: CGPoint(x: 130, y: 210))
            model.updateDrawing(to: end)
            model.endDrawing()
            let a = model.annotations.last!
            precondition(a.type == tool && a.startPoint == start && a.endPoint == end && a.points.isEmpty)
            precondition(a.lineWidth == 4 && AnnotationInk(a.color).matches(AnnotationInk(.blue)))
            precondition(a.containsSelectionPoint(end))
        }
        precondition(model.annotations.count == 3 && !model.annotations[2].containsSelectionPoint(CGPoint(x: 80, y: 190)))
        print("PASS: clicks leave no marks and free dragging produces only the short, vertical or diagonal segment")

        let edit = OverlayViewModel(settings: settings)
        edit.state = .editing
        edit.selectionRect = model.selectionRect
        edit.performToolbarItem(line)
        let tip = CGPoint(x: 86, y: 100)
        edit.handleDrawingDrag(from: start, to: tip)
        edit.endDrawing()
        let short = edit.annotations[0]
        func drag(_ from: CGPoint, _ to: CGPoint) {
            precondition(edit.handleSelectedShapeDrag(from: from, to: to, within: edit.selectionRect))
            edit.endSelectedShapeDrag()
        }
        let far = CGPoint(x: 200, y: 100)
        drag(tip, far)
        guard edit.annotations[0].startPoint == start && edit.annotations[0].endPoint == far else {
            print("FAIL: dragging the nearer handle of a short line must keep the far endpoint fixed")
            exit(1)
        }
        drag(start, CGPoint(x: 60, y: 100))
        precondition(edit.annotations[0].endPoint == far)
        drag(CGPoint(x: 140, y: 100), CGPoint(x: 160, y: 120))
        let moved = edit.annotations[0]
        precondition(moved.startPoint == CGPoint(x: 80, y: 120) && moved.endPoint == CGPoint(x: 220, y: 120))
        precondition(edit.deleteSelectedAnnotation() && edit.annotations.isEmpty)
        edit.undoLastAnnotation()
        precondition(edit.annotations == [moved])
        edit.undoLastAnnotation()
        precondition(edit.annotations[0].startPoint == CGPoint(x: 60, y: 100))
        edit.undoLastAnnotation()
        precondition(edit.annotations[0].startPoint == start && edit.annotations[0].endPoint == far)
        edit.undoLastAnnotation()
        precondition(edit.annotations == [short])
        edit.undoLastAnnotation()
        precondition(edit.annotations.isEmpty)
        print("PASS: both endpoints, whole-line movement, delete and per-gesture undo")

        let before = model.annotations
        let arrowStyle = settings.annotationStyle(for: .arrow)
        model.beginToolPropertyAdjustment()
        model.setLineWidth(6)
        model.setLineWidth(9)
        model.endToolPropertyAdjustment()
        model.setColor(.green)
        guard model.annotations.last?.lineWidth == 9 else {
            print("FAIL: the width slider must restyle the selected line")
            exit(1)
        }
        precondition(AnnotationInk(model.annotations.last!.color).matches(AnnotationInk(.green)))
        precondition(model.annotations.dropLast() == before.dropLast())
        model.undoLastAnnotation()
        precondition(model.annotations.last!.lineWidth == 9 && model.annotations.last!.color == before.last!.color)
        model.undoLastAnnotation()
        precondition(model.annotations == before)
        let restored = SettingsService(defaults: defaults)
        let style = restored.annotationStyle(for: tool)
        precondition(style.lineWidth == 9 && AnnotationInk(style.color).matches(AnnotationInk(.green)))
        precondition(restored.annotationStyle(for: .arrow) == arrowStyle)
        print("PASS: selected-line styling, grouped slider undo and separate persisted line and arrow styles")
    }

    @MainActor private static func checkAlignment(settings: SettingsService, tool: ToolbarItem) {
        let edit = OverlayViewModel(settings: settings)
        edit.state = .editing
        edit.selectionRect = CGRect(x: 20, y: 30, width: 400, height: 300)
        edit.performToolbarItem(tool)
        let far = CGPoint(x: 200, y: 100)
        let anchor = CGPoint(x: 100, y: 100)
        for (pointer, snapped) in [
            (CGPoint(x: 200, y: 109), CGPoint(x: 200, y: 100)),
            (CGPoint(x: 109, y: 200), CGPoint(x: 100, y: 200)),
            (CGPoint(x: 180, y: 160), CGPoint(x: 170, y: 170)),
            (CGPoint(x: 20, y: 40), CGPoint(x: 30, y: 30)),
            (CGPoint(x: 180, y: 40), CGPoint(x: 170, y: 30))
        ] {
            edit.handleDrawingDrag(from: anchor, to: pointer, constrainAngle: true)
            precondition(edit.currentAnnotation?.endPoint == snapped, "\(tool) should align during preview")
            edit.updateDrawing(to: pointer, constrainAngle: false)
            precondition(edit.currentAnnotation?.endPoint == pointer)
            edit.updateDrawing(to: pointer, constrainAngle: true)
            edit.endDrawing()
            precondition(edit.annotations.last?.type == tool.annotationType && edit.annotations.last?.endPoint == snapped)
            edit.undoLastAnnotation()
        }
        edit.handleDrawingDrag(from: anchor, to: far)
        edit.endDrawing()
        precondition(edit.handleSelectedShapeDrag(from: far, to: CGPoint(x: 180, y: 10),
                                                within: edit.selectionRect, constrainAngle: true))
        edit.endSelectedShapeDrag()
        precondition(edit.annotations[0].endPoint == CGPoint(x: 170, y: 30))
        precondition(edit.handleSelectedShapeDrag(from: anchor, to: CGPoint(x: 150, y: 225),
                                                within: edit.selectionRect, constrainAngle: true))
        edit.endSelectedShapeDrag()
        precondition(edit.annotations[0].startPoint == CGPoint(x: 170, y: 225))
        precondition(edit.annotations[0].endPoint == CGPoint(x: 170, y: 30))
        edit.undoLastAnnotation()
        edit.undoLastAnnotation()
        precondition(edit.annotations[0].startPoint == anchor && edit.annotations[0].endPoint == far)
        print("PASS: Shift alignment, free angle on release, either endpoint, edge clamping and undo for \(tool)")
    }

    @MainActor private static func checkExport(settings: SettingsService) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        precondition(settings.saveSaveDirectory(folder))
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let service = CaptureService(settings: settings, pasteboard: board, exportRoundedCorners: false)
        let crop = CGRect(x: 100, y: 60, width: 180, height: 380)
        func line(_ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat) -> Annotation {
            Annotation(type: .line, color: .red,
                       startPoint: CGPoint(x: x1 + crop.minX, y: y1 + crop.minY),
                       endPoint: CGPoint(x: x2 + crop.minX, y: y2 + crop.minY), lineWidth: 6)
        }
        let marks = [line(20, 20, 120, 20), line(150, -10, 150, 180), line(125, 365, 25, 265),
                     line(-1, 40, -1, 80), line(15, 381, 80, 381)]
        for scale in [1, 2] {
            let canvas = CGContext(data: nil, width: 180 * scale, height: 380 * scale, bitsPerComponent: 8,
                                   bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                   bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            canvas.setFillColor(CGColor(gray: 1, alpha: 1))
            canvas.fill(CGRect(x: 0, y: 0, width: canvas.width, height: canvas.height))
            let base = NSImage(cgImage: canvas.makeImage()!, size: crop.size)
            let output = service.compositeCropped(image: base, annotations: marks, cropRect: crop)
            let saved = try await service.copyAndSaveImageDirectly(output)
            let data = try Data(contentsOf: saved)
            precondition(data == board.data(forType: .png))
            let pin = PinnedImageDocument(baseImage: base, annotations: marks, origin: crop.origin, roundedCorners: false)
            let editor = ImageEditorWindowController(image: base, settings: settings, origin: .longCaptureDocument)
            defer { editor.close() }
            editor.model.loadAnnotationsForEditing(pin.annotations)
            for (route, png) in [("crop", data), ("pin", service.pngData(from: pin.rendered())!),
                                 ("long", service.pngData(from: editor.renderedImage(action: .copy))!)] {
                let bitmap = NSBitmapImageRep(data: png)!
                precondition(bitmap.pixelsWide == 180 * scale && bitmap.pixelsHigh == 380 * scale)
                func check(_ x: Int, _ y: Int, red: Bool) {
                    let c = bitmap.colorAt(x: x * scale, y: y * scale)!.usingColorSpace(.sRGB)!
                    let correct = red ? (c.greenComponent < 0.45 && c.blueComponent < 0.45)
                                      : (c.greenComponent > 0.95 && c.blueComponent > 0.95)
                    guard c.redComponent > 0.8 && correct && c.alphaComponent > 0.95 else {
                        print("FAIL: \(route) \(scale)x pixel \(x),\(y) expected \(red ? "red" : "white"), got \(c)")
                        exit(1)
                    }
                }
                // Both round caps, full shaft, no arrowhead, the expected width and clipped edge strokes.
                for (x, y) in [(18,20),(60,22),(119,20),(121,20),(150,0),(150,175),(75,315),(0,50),(40,379)] {
                    check(x, y, red: true)
                }
                for (x, y) in [(15,20),(60,24),(98,27),(125,20),(155,10),(40,310),(3,50),(40,376)] {
                    check(x, y, red: false)
                }
                print("PASS: \(route) \(scale)x line pixels, caps, width and crop edges")
            }
            print("PASS: \(scale)x saved PNG matches private clipboard")
        }
    }
}
