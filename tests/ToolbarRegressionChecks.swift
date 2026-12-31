import AppKit
import Carbon
import SwiftUI
import ScreenCaptureKit
import Translation

@main
struct ToolbarRegressionChecks {
    @MainActor
    static func main() {
        if CommandLine.arguments.contains("--selection-bounds-only") {
            checkInitialSelectionBounds()
            return
        }
        if CommandLine.arguments.contains("--global-shortcut-only") {
            checkGlobalShortcutRecording()
            return
        }
        let cornersOnly = CommandLine.arguments.contains("--capture-corners-only")
        if !cornersOnly {
            checkGlobalShortcutRecording()
            checkInitialSelectionBounds()
            checkEscapeCancellation()
            checkAutomaticAnnotationSelection()
            checkCapturePreviewPreservation()
        }
        // The Swift async CLI entry point can exit successfully while AppKit is
        // waiting for the OCR child. Keep the event loop alive through the last check.
        let app = NSApplication.shared
        Task { @MainActor in
            do {
                try await checkCaptureCorners()
                if !cornersOnly { try await checkRemainingFeatures() }
                print("PASS: toolbar checks completed")
                exit(EXIT_SUCCESS)
            } catch {
                print("FAIL: \(error)")
                exit(EXIT_FAILURE)
            }
        }
        app.run()
        preconditionFailure("Toolbar checks stopped early")
    }

    @MainActor
    private static func checkRemainingFeatures() async throws {
        try await checkOCRAndTranslation()
        if #available(macOS 26.0, *) { await checkTranslationLifecycle() }
        try await ImageTranslationChecks.run()
        let displayConfiguration = CaptureService.displayConfiguration(width: 3024, height: 1964)
        precondition(!displayConfiguration.showsCursor, "Captured pixels must exclude the system cursor in both frozen previews and exported screenshots")
        precondition(displayConfiguration.width == 3024 && displayConfiguration.height == 1964)
        precondition(!displayConfiguration.scalesToFit && !displayConfiguration.capturesAudio)
        print("PASS: screen capture excludes cursor while retaining physical resolution")

        let sourceRect = CGRect(x: 120, y: 80, width: 640, height: 360)
        let regionConfiguration = CaptureService.displayConfiguration(width: 1280, height: 720, sourceRect: sourceRect)
        precondition(regionConfiguration.sourceRect == sourceRect,
                     "Direct region capture must preserve the display-local source rectangle")
        precondition(regionConfiguration.width == 1280 && regionConfiguration.height == 720,
                     "Direct region capture must use the requested physical output dimensions")
        print("PASS: direct region capture preserves sourceRect and physical output dimensions")

        precondition(CaptureServiceError.permissionDenied.localizedDescription.contains("屏幕录制权限"),
                     "Screen capture permission failures must explain how to authorize LibreShot")
        let systemFailure = NSError(domain: "LibreShot.Test.ScreenContent", code: 42,
                                    userInfo: [NSLocalizedDescriptionKey: "Screen content fixture failure"])
        do {
            _ = try await ScreenCaptureAccess.content(
                preflight: { false }, request: { false },
                load: { throw systemFailure }, requestGate: ScreenCaptureRequestGate()
            )
            preconditionFailure("The first system permission request must not load content")
        } catch let error as CaptureServiceError {
            precondition(!error.shouldPresentAlert,
                         "The first system authorization dialog must not be covered by an app error alert")
        }
        for (hasAccess, grantsAccess) in [(false, false), (false, true), (true, false)] {
            var requests = 0
            var loads = 0
            do {
                _ = try await ScreenCaptureAccess.content(
                    preflight: { hasAccess },
                    request: { requests += 1; return grantsAccess },
                    load: { loads += 1; throw systemFailure },
                    requestGate: ScreenCaptureRequestGate()
                )
                preconditionFailure("The fixture must throw")
            } catch CaptureServiceError.permissionRequestPending {
                precondition(!hasAccess && !grantsAccess && loads == 0)
            } catch CaptureServiceError.screenContentUnavailable(let underlying) {
                precondition((hasAccess || grantsAccess) && loads == 1)
                precondition((underlying as NSError) === systemFailure)
                let message = CaptureServiceError.screenContentUnavailable(underlying: underlying).localizedDescription
                precondition(message.contains("42") && message.contains(systemFailure.domain))
                precondition(!message.contains("尚未获得屏幕录制权限"))
            }
            precondition(requests == (hasAccess ? 0 : 1))
        }
        var repeatedRequests = 0
        let requestGate = ScreenCaptureRequestGate()
        for attempt in 0..<2 {
            do {
                _ = try await ScreenCaptureAccess.content(
                    preflight: { false },
                    request: { repeatedRequests += 1; return false },
                    load: { throw systemFailure },
                    requestGate: requestGate
                )
                preconditionFailure("Denied access must stop before loading screen content")
            } catch CaptureServiceError.permissionRequestPending {
                precondition(attempt == 0)
            } catch CaptureServiceError.permissionDenied {
                precondition(attempt == 1)
            }
        }
        precondition(repeatedRequests == 1, "A denied permission should not trigger a system request on every screenshot")
        precondition(requestGate.claimPermissionAlert())
        precondition(!requestGate.claimPermissionAlert(), "A denied permission should not show the app alert on every screenshot")
        do {
            _ = try await ScreenCaptureAccess.content(
                preflight: { true }, request: { preconditionFailure("Already authorized") },
                load: { throw systemFailure }, requestGate: requestGate
            )
        } catch CaptureServiceError.screenContentUnavailable { }
        precondition(!requestGate.claimRequest(), "Preflight alone must not reset the system request gate when loading content fails")
        precondition(!requestGate.claimPermissionAlert(), "A preflight result alone must not reset the app alert after screen content fails")
        requestGate.markContentLoaded()
        precondition(requestGate.claimPermissionAlert(), "Successful screen content resets the permission explanation")
        let declined = NSError(domain: SCStreamErrorDomain, code: SCStreamError.Code.userDeclined.rawValue)
        let denialMessage = CaptureServiceError.screenContentUnavailable(underlying: declined).localizedDescription
        precondition(denialMessage.contains("屏幕录制权限") && denialMessage.contains("-3801"))
        precondition(CaptureServiceError.permissionDenied.isPermissionFailure)
        precondition(CaptureServiceError.permissionRequestPending.isPermissionFailure)
        precondition(CaptureServiceError.screenContentUnavailable(underlying: declined).isPermissionFailure)
        precondition(!CaptureServiceError.screenContentUnavailable(underlying: systemFailure).isPermissionFailure)
        print("PASS: Chinese permission guidance, newly granted access continues, system error identity preserved")

        let suite = "LibreShot.ToolbarChecks.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsService(defaults: defaults)
        precondition(settings.toolbarConfiguration.visibleItems == ToolbarItem.defaultOrder)
        checkSelectionResizing(settings: settings)

        if let output = ProcessInfo.processInfo.environment["LIBRESHOT_CHECK_SELECTION"] {
            try FileManager.default.createDirectory(atPath: output, withIntermediateDirectories: true)
            let selection = OverlayViewModel(settings: settings)
            selection.startSelection(at: CGPoint(x: 100, y: 100))
            selection.updateSelection(to: CGPoint(x: 400, y: 300), within: CGRect(x: 0, y: 0, width: 640, height: 480))
            selection.endSelection()
            precondition(selection.selectedTool == nil)
            let initial = try render(OverlayView(viewModel: selection).background(Color.black),
                                     size: CGSize(width: 640, height: 480), path: output + "/initial.png")
            selection.selectTool(nil) // Select/Move is already the default; Esc cancels the entire capture.
            let selectionMode = try render(OverlayView(viewModel: selection).background(Color.black),
                                         size: CGSize(width: 640, height: 480), path: output + "/selection-mode.png")
            let scale = CGFloat(initial.pixelsWide) / 640
            // Sample inside each circular handle, away from the one-pixel selection border.
            for point in [CGPoint(x: 101, y: 101), CGPoint(x: 399, y: 101),
                          CGPoint(x: 101, y: 299), CGPoint(x: 399, y: 299)] {
                let x = Int(point.x * scale), y = Int(point.y * scale)
                let control = selectionMode.colorAt(x: x, y: y)!.usingColorSpace(.deviceRGB)!
                let actual = initial.colorAt(x: x, y: y)!.usingColorSpace(.deviceRGB)!
                precondition(max(actual.redComponent, actual.greenComponent, actual.blueComponent) > 0.7 &&
                             abs(actual.redComponent - control.redComponent) < 0.03 &&
                             abs(actual.blueComponent - control.blueComponent) < 0.03,
                             "Accent resize handles must appear immediately, before Esc")
                let rim = initial.colorAt(x: Int((point.x < 200 ? 103 : 397) * scale),
                                          y: Int((point.y < 200 ? 100 : 300) * scale))!.usingColorSpace(.deviceRGB)!
                precondition(min(rim.redComponent, rim.greenComponent, rim.blueComponent) > 0.7,
                             "Selection handles need a contrasting white rim")
            }
            print("PASS: actual overlay renders all four corner handles immediately after selection, before Esc")
        }

        // Required actions survive hiding everything, including malformed stored preferences.
        ToolbarItem.defaultOrder.forEach { settings.setToolbarItem($0, visible: false) }
        precondition(settings.toolbarConfiguration.visibleItems == [.cancel, .complete])
        let reloaded = SettingsService(defaults: defaults)
        precondition(reloaded.toolbarConfiguration.visibleItems == [.cancel, .complete])
        defaults.set(ToolbarItem.defaultOrder.map(\.rawValue) + ["future-tool"], forKey: "hiddenToolbarItems")
        precondition(SettingsService(defaults: defaults).toolbarConfiguration.visibleItems == [.cancel, .complete])
        reloaded.restoreDefaultToolbar()
        precondition(SettingsService(defaults: defaults).toolbarConfiguration.visibleItems == ToolbarItem.defaultOrder)
        print("PASS: visibility, required actions, persistence, unknown IDs, restore defaults")

        // Old preferences need no migration; partial/corrupt orders still include each tool once.
        let repairedOrder = ToolbarConfiguration(itemOrder: ["save", "unknown", "save", "complete"])
        precondition(repairedOrder.orderedItems == [.save, .complete] + ToolbarItem.defaultOrder.filter { $0 != .save && $0 != .complete })
        defaults.set(["save", "unknown", "save", "complete"], forKey: "toolbarItemOrder")
        precondition(SettingsService(defaults: defaults).toolbarConfiguration.orderedItems == repairedOrder.orderedItems)
        defaults.set("invalid-array", forKey: "toolbarItemOrder")
        precondition(SettingsService(defaults: defaults).toolbarConfiguration.orderedItems == ToolbarItem.defaultOrder)
        settings.restoreDefaultToolbar()
        settings.moveToolbarItems(fromOffsets: IndexSet(integer: ToolbarItem.defaultOrder.firstIndex(of: .save)!), toOffset: 0)
        precondition(settings.toolbarConfiguration.orderedItems == [.save] + ToolbarItem.defaultOrder.filter { $0 != .save })
        settings.setToolbarItem(.save, visible: false)
        precondition(!settings.toolbarConfiguration.visibleItems.contains(.save))
        settings.setToolbarItem(.save, visible: true)
        precondition(settings.toolbarConfiguration.visibleItems.first == .save)
        let movedReload = SettingsService(defaults: defaults)
        precondition(movedReload.toolbarConfiguration.orderedItems == settings.toolbarConfiguration.orderedItems)
        movedReload.moveToolbarItems(fromOffsets: IndexSet(integer: 0), toOffset: ToolbarItem.defaultOrder.count)
        precondition(movedReload.toolbarConfiguration.orderedItems.last == .save)
        movedReload.moveToolbarItems(fromOffsets: IndexSet(integer: ToolbarItem.defaultOrder.count - 1), toOffset: ToolbarItem.defaultOrder.firstIndex(of: .save)!)
        precondition(movedReload.toolbarConfiguration.orderedItems == ToolbarItem.defaultOrder)
        movedReload.moveToolbarItems(fromOffsets: IndexSet([ToolbarItem.defaultOrder.firstIndex(of: .cancel)!, ToolbarItem.defaultOrder.firstIndex(of: .complete)!]), toOffset: 0)
        ToolbarItem.defaultOrder.forEach { movedReload.setToolbarItem($0, visible: false) }
        precondition(movedReload.toolbarConfiguration.visibleItems == [.cancel, .complete])
        movedReload.moveToolbarItems(fromOffsets: IndexSet(integer: 1), toOffset: 0)
        precondition(movedReload.toolbarConfiguration.visibleItems == [.complete, .cancel])
        let beforeInvalidMove = movedReload.toolbarConfiguration.orderedItems
        for (source, destination) in [(IndexSet(integer: 99), 0), (IndexSet(integer: 0), -1), (IndexSet(integer: 0), ToolbarItem.defaultOrder.count + 1), (IndexSet(), 0)] {
            movedReload.moveToolbarItems(fromOffsets: source, toOffset: destination)
            precondition(movedReload.toolbarConfiguration.orderedItems == beforeInvalidMove)
        }
        movedReload.restoreDefaultToolbar()
        precondition(SettingsService(defaults: defaults).toolbarConfiguration.orderedItems == ToolbarItem.defaultOrder)
        precondition(SettingsService(defaults: defaults).toolbarConfiguration.visibleItems == ToolbarItem.defaultOrder)
        print("PASS: reorder up/down/multiple, persistence, hidden positions, required actions, malformed orders, reset")

        settings.restoreDefaultToolbar()
        let model = OverlayViewModel(settings: settings)
        settings.setToolbarItem(.rectangle, visible: false)
        settings.moveToolbarItems(fromOffsets: IndexSet(integer: ToolbarItem.defaultOrder.firstIndex(of: .complete)!), toOffset: 0)
        precondition(model.visibleToolbarItems.first == .select)
        let overlayBounds = CGRect(x: 0, y: 0, width: 640, height: 480)
        model.startSelection(at: CGPoint(x: 10, y: 10))
        model.updateSelection(to: CGPoint(x: 200, y: 200), within: overlayBounds)
        model.endSelection()
        precondition(model.selectedTool == nil) // Active session keeps its toolbar snapshot and starts in Select/Move.
        model.reset()
        precondition(model.visibleToolbarItems.first == .complete)
        model.startSelection(at: CGPoint(x: 10, y: 10))
        model.updateSelection(to: CGPoint(x: 200, y: 200), within: overlayBounds)
        model.endSelection()
        precondition(model.selectedTool == nil)
        precondition(!model.visibleToolbarItems.contains(.rectangle))
        model.captureMode = .longScreenshot
        precondition(!model.visibleToolbarItems.contains(.longCapture))
        model.captureMode = .normal
        print("PASS: capture-session snapshot, hidden default tool, long-capture availability")

        // Finalizing must include text that has not yet been committed by clicking the canvas.
        for action in [CaptureAction.copy, .save, .saveAs, .pin, .ocr, .saveAndCopy] {
            model.reset()
            model.state = .editing
            model.selectionRect = CGRect(x: 0, y: 0, width: 200, height: 200)
            model.selectTool(.text)
            model.startTextInput(at: CGPoint(x: 20, y: 20))
            model.editingTextContent = "最后一段文字\nFinal line"
            var received = false
            model.onCapture = { _, annotations, actualAction, _ in
                precondition(actualAction == action)
                precondition(annotations.count == 1 && annotations[0].text == "最后一段文字\nFinal line")
                received = true
            }
            switch action {
            case .copy: model.confirmCopy()
            case .save: model.confirmSave()
            case .saveAs: model.confirmSaveAs()
            case .pin: model.confirmPin()
            case .ocr: model.confirmOCR()
            case .saveAndCopy: model.confirmSaveAndCopy()
            case .translate: model.confirmImageTranslation()
            }
            precondition(received && !model.isEditingText)
        }
        print("PASS: uncommitted text included in copy/save/save-as/pin/OCR/save-and-copy")

        // Check full, minimal, and wrapped toolbars at all screen corners.
        for width: CGFloat in [320, 640, 1280, 2560] {
            let screen = CGSize(width: width, height: 720)
            for items in [ToolbarItem.defaultOrder, [.cancel, .complete], [.text, .undo, .cancel, .complete], repairedOrder.orderedItems] {
                let layout = ToolbarLayout(items: items, availableWidth: width - 20)
                precondition(layout.rows.flatMap { $0 } == items)
                precondition(layout.size.width <= width - 20)
                precondition(layout.size.height == CGFloat(layout.rows.count) * ToolbarLayout.buttonSize
                             + CGFloat(layout.rows.count - 1) * ToolbarLayout.spacing + ToolbarLayout.padding * 2)
                for x in [CGFloat(0), width / 2, width - 20] {
                    for y: CGFloat in [0, 350, 700] {
                        let center = layout.position(selection: CGRect(x: x, y: y, width: 20, height: 20), screenSize: screen)
                        let bounds = CGRect(x: center.x - layout.size.width / 2, y: center.y - layout.size.height / 2,
                                            width: layout.size.width, height: layout.size.height)
                        precondition(bounds.minX >= 10 && bounds.maxX <= width - 10)
                        precondition(bounds.minY >= 10 && bounds.maxY <= screen.height - 10)
                        for item in items {
                            let tip = layout.tooltipFrame(for: item, tooltipSize: CGSize(width: 280, height: 28),
                                                          toolbarCenter: center, screenSize: screen)
                            precondition(tip.minX >= 10 && tip.maxX <= screen.width - 10)
                            precondition(tip.minY >= 10 && tip.maxY <= screen.height - 10)
                            precondition(!tip.intersects(bounds), "Tooltip must not cover toolbar buttons")
                        }
                    }
                }
            }
        }
        print("PASS: screen-edge positioning, wrapped rows and tooltip bounds (144 configurations, including custom order)")

        if ProcessInfo.processInfo.environment["LIBRESHOT_CHECK_PERFORMANCE"] == "1" {
            let payload = try PropertyListSerialization.data(fromPropertyList: [
                "toolbarItemOrder": settings.toolbarConfiguration.orderedItems.map(\.rawValue)
            ], format: .binary, options: 0)
            var checksum = 0
            let start = CFAbsoluteTimeGetCurrent()
            for _ in 0..<100_000 {
                let layout = ToolbarLayout(items: model.visibleToolbarItems, availableWidth: 1200)
                checksum += layout.rows[0].count
            }
            let elapsed = CFAbsoluteTimeGetCurrent() - start
            precondition(checksum > 0)
            print(String(format: "MEASURE: order preference binary plist = %d bytes; visible tools + layout = %.3f microseconds/call (100,000 iterations, checksum %d)", payload.count, elapsed * 10, checksum))
        }

        _ = NSApplication.shared
        for item in ToolbarItem.defaultOrder {
            precondition(NSImage(systemSymbolName: item.iconName, accessibilityDescription: nil) != nil,
                         "Missing icon: \(item.iconName)")
        }
        print("PASS: all toolbar symbols exist on this macOS version")

        // Use an isolated pasteboard and temporary directory; never touch the user's clipboard.
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        settings.saveSaveDirectory(directory)
        precondition(settings.saveDirectory?.standardizedFileURL == directory.standardizedFileURL)
        let service = CaptureService(settings: settings, pasteboard: pasteboard)
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 16, pixelsHigh: 16,
                                      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                      isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        bitmap.setColor(.red, atX: 4, y: 4)
        let image = NSImage(size: CGSize(width: 16, height: 16))
        image.addRepresentation(bitmap)
        settings.autoSaveEnabled = true
        let saved = try await service.completeCapture(image)!
        precondition(NSImage(contentsOf: saved) != nil)
        precondition(pasteboard.data(forType: .png) != nil)
        settings.autoSaveEnabled = false
        let copiedOnly = try await service.completeCapture(image)
        precondition(copiedOnly == nil)
        let savedFiles = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        precondition(savedFiles.count == 1)
        precondition(pasteboard.data(forType: .png) != nil)
        // A regular file cannot contain screenshot files: force a real write failure.
        settings.saveSaveDirectory(saved)
        settings.autoSaveEnabled = true
        pasteboard.clearContents()
        var failed = false
        do { _ = try await service.completeCapture(image) }
        catch { failed = true }
        precondition(failed && pasteboard.data(forType: .png) != nil)
        print("PASS: automatic save on/off, real PNG output, failed save retains clipboard image")

        if let output = ProcessInfo.processInfo.environment["LIBRESHOT_QA_OUTPUT"] {
            try FileManager.default.createDirectory(atPath: output, withIntermediateDirectories: true)
            settings.restoreDefaultToolbar()
            try render(ToolbarSettingsView(settings: settings).frame(width: 560, height: 390),
                       size: CGSize(width: 560, height: 390), path: output + "/toolbar-settings.png")
            settings.setToolbarItem(.pen, visible: false)
            settings.setToolbarItem(.blur, visible: false)
            settings.setToolbarItem(.save, visible: false)
            settings.setToolbarItem(.saveAs, visible: false)
            settings.moveToolbarItems(fromOffsets: IndexSet(integer: ToolbarItem.defaultOrder.firstIndex(of: .complete)!), toOffset: 0)
            model.reset()
            let layout = ToolbarLayout(items: model.visibleToolbarItems, availableWidth: 900)
            try render(EditorToolbarView(viewModel: model, layout: layout).padding(16),
                       size: CGSize(width: layout.size.width + 32, height: layout.size.height + 32), path: output + "/toolbar-custom.png")
            let compact = ToolbarLayout(items: ToolbarItem.defaultOrder, availableWidth: 496)
            try render(EditorToolbarView(viewModel: model, layout: compact).padding(16),
                       size: CGSize(width: compact.size.width + 32, height: compact.size.height + 32), path: output + "/toolbar-wrapped.png")
            print("PASS: rendered native SwiftUI settings and toolbar previews")
        }
    }

    @MainActor
    private static func checkCaptureCorners() async throws {
        let suite = "LibreShot.CaptureCorners.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsService(defaults: defaults)
        precondition(!settings.useRoundedCorners && !OverlayViewModel(settings: settings).useRoundedCorners)
        precondition(!settings.autoSaveEnabled)
        for choice in [true, false] {
            settings.useRoundedCorners = choice
            let restored = SettingsService(defaults: defaults)
            precondition(restored.useRoundedCorners == choice)
            precondition(OverlayViewModel(settings: restored).useRoundedCorners == choice)
        }
        print("PASS: fresh installs use square corners and both saved styles survive reload")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        precondition(settings.saveSaveDirectory(directory))
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        settings.useRoundedCorners = true
        let context = CGContext(data: nil, width: 16, height: 12, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 16, height: 12))
        let image = NSImage(cgImage: context.makeImage()!, size: CGSize(width: 16, height: 12))
        let corners = OverlayViewModel(settings: settings)
        corners.state = .editing
        corners.selectionRect = CGRect(x: 5, y: 10, width: 16, height: 12)
        precondition(corners.isToolbarItemEnabled(.corners) && corners.selectionCornerRadius == 6)
        corners.performToolbarItem(.corners)
        precondition(corners.selectionCornerRadius == 0 && settings.useRoundedCorners)
        let squareExport = CaptureService(settings: settings, pasteboard: pasteboard,
                                          exportRoundedCorners: corners.useRoundedCorners)
        let squareFile = try await squareExport.copyAndSaveImageDirectly(image)
        let squareData = try Data(contentsOf: squareFile)
        precondition(pasteboard.data(forType: .png) == squareData)
        precondition(NSBitmapImageRep(data: squareData)?.colorAt(x: 0, y: 0)?.alphaComponent == 1)
        settings.useRoundedCorners = false
        corners.performToolbarItem(.corners)
        precondition(corners.selectionCornerRadius == 6 && !settings.useRoundedCorners)
        let roundedExport = CaptureService(settings: settings, pasteboard: pasteboard,
                                           exportRoundedCorners: corners.useRoundedCorners)
        roundedExport.copyToClipboard(image)
        let roundedPNG = pasteboard.data(forType: .png).flatMap(NSBitmapImageRep.init(data:))
        precondition(roundedPNG?.colorAt(x: 0, y: 0)?.alphaComponent == 0)
        corners.reset()
        precondition(!corners.useRoundedCorners && !corners.isToolbarItemEnabled(.corners))
        print("PASS: per-capture corners drive preview, saved PNG and clipboard without changing the defaults")
    }

    @MainActor
    static func checkCapturePreviewPreservation() {
        let suite = "LibreShot.CapturePreviewChecks.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = OverlayViewModel(settings: SettingsService(defaults: defaults))
        model.state = .editing
        model.selectionRect = CGRect(x: 0, y: 0, width: 100, height: 60)
        let context = CGContext(data: nil, width: 200, height: 120, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        model.updatePreviewImage(context.makeImage(), scale: 2)
        precondition(!model.captureRequiresExistingPreview,
                     "An ordinary region can use the direct sourceRect experiment")
        model.annotations = [Annotation(type: .rectangle, color: .red, startPoint: .zero, endPoint: CGPoint(x: 40, y: 40))]
        precondition(!model.captureRequiresExistingPreview,
                     "Vector annotations can be composited onto the direct region")
        for effect in [AnnotationType.mosaic, .blur] {
            model.annotations = [Annotation(type: effect, color: .red, startPoint: .zero, endPoint: CGPoint(x: 40, y: 40))]
            precondition(model.captureRequiresExistingPreview,
                         "Effect exports must preserve the frozen preview")
        }
        model.annotations = []
        model.currentAnnotation = Annotation(type: .mosaic, color: .red, startPoint: .zero, endPoint: CGPoint(x: 40, y: 40))
        precondition(model.captureRequiresExistingPreview)
        model.currentAnnotation = nil
        if #available(macOS 26.0, *) {
            model.confirmImageTranslation()
            precondition(model.translationSource != nil && model.captureRequiresExistingPreview,
                         "Entering inline translation must preserve the original frozen source")
            model.translatedSelection = context.makeImage()
            model.translationCanExport = true
            precondition(model.captureRequiresExistingPreview)
            model.toggleTranslationPreview()
            precondition(model.captureRequiresExistingPreview,
                         "Showing the original translation must still preserve the frozen source")
            model.clearImageTranslation()
        }
        model.reset()
        precondition(!model.captureRequiresExistingPreview,
                     "A new capture must not inherit the previous modified-preview requirement")
        print("PASS: direct capture preserves frozen pixels for mosaic, blur and inline translation while ordinary/vector captures remain eligible")
    }

    @MainActor
    private static func checkOCRAndTranslation() async throws {
        let image = NSImage(size: NSSize(width: 1000, height: 220))
        image.lockFocus()
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: 1000, height: 220).fill()
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 40), .foregroundColor: NSColor.black]
        ("Hello world 12345" as NSString).draw(at: CGPoint(x: 30, y: 140), withAttributes: attributes)
        ("截图测试 颜色文字" as NSString).draw(at: CGPoint(x: 30, y: 60), withAttributes: attributes)
        image.unlockFocus()
        let recognized = try await OCRService.shared.recognizeText(from: image)
        precondition(recognized.contains("Hello world") && recognized.contains("12345") && recognized.contains("截图测试"), recognized)
        print("PASS: system Vision OCR recognizes a generated English/Chinese image")

        if #available(macOS 26.0, *) {
            let source = Locale.Language(identifier: "en")
            let target = Locale.Language(identifier: "zh-Hans")
            let text = "Hello world. This is a screenshot test."
            let unchanged = try await TranslationService.translate(text, target: source)
            precondition(unchanged == text)
            let availability = await LanguageAvailability().status(from: source, to: target)
            if availability == .installed {
                let translated = try await TranslationService.translate(text, target: target)
                precondition(!translated.isEmpty && translated != text && translated.range(of: "[\\p{Han}]", options: .regularExpression) != nil)
                print("PASS: installed system language model translates English into Chinese")
            } else {
                print("NOT RUN: English-to-Chinese translation model is not installed; same-language path passed")
            }
        } else {
            print("NOT RUN: system translation requires macOS 26 or later")
        }
    }

    @MainActor
    private static func checkGlobalShortcutRecording() {
        _ = NSApplication.shared
        let suite = "LibreShot.GlobalShortcutChecks.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsService(defaults: defaults)
        var recordings: [(key: Int, modifiers: Int)] = []
        let row = ShortcutRow(title: "全屏截图", description: "全屏截图",
                              keyCode: .constant(-1), modifiers: .constant(0),
                              onSave: { key, modifiers in
                                  if settings.saveFullScreenShortcut(keyCode: key, modifiers: modifiers) {
                                      recordings.append((key, modifiers))
                                  }
                              }, onClear: {})
        let window = NSWindow(contentRect: CGRect(x: 100, y: 100, width: 420, height: 80),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: row.frame(width: 420, height: 80))
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        host.layoutSubtreeIfNeeded()
        defer { window.close() }

        func drainEvents() {
            let deadline = Date().addingTimeInterval(0.08)
            while let event = NSApp.nextEvent(matching: .any, until: deadline, inMode: .default, dequeue: true) {
                NSApp.sendEvent(event)
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.025))
        }

        func beginRecording() {
            let point = CGPoint(x: host.bounds.maxX - 82, y: host.bounds.midY)
            for type: NSEvent.EventType in [.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                               timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: window.windowNumber, context: nil,
                                               eventNumber: 0, clickCount: 1, pressure: 1)!
                NSApp.postEvent(event, atStart: false)
            }
            drainEvents()
        }

        func press(_ key: Int, flags: NSEvent.ModifierFlags = [], characters: String) {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                                        timestamp: ProcessInfo.processInfo.systemUptime,
                                        windowNumber: window.windowNumber, context: nil,
                                        characters: characters, charactersIgnoringModifiers: characters,
                                        isARepeat: false, keyCode: UInt16(key))!
            NSApp.postEvent(event, atStart: false)
            drainEvents()
        }

        drainEvents()
        beginRecording()
        press(kVK_F1, flags: [.command, .shift], characters: "\u{f704}")
        precondition(recordings.count == 1 && recordings[0].key == kVK_F1 &&
                     recordings[0].modifiers == (cmdKey | shiftKey),
                     "The global recorder must accept Command-Shift-F1 through the settings row")

        beginRecording()
        press(kVK_F1, characters: "\u{f704}")
        if recordings.count != 2 || recordings[1].key != kVK_F1 || recordings[1].modifiers != 0 {
            print("FAIL: the full-screen settings recorder dropped bare F1")
            exit(EXIT_FAILURE)
        }

        beginRecording()
        press(kVK_ANSI_A, characters: "a")
        press(kVK_ANSI_1, characters: "1")
        precondition(recordings.count == 2, "Bare letters and digits must not become global shortcuts")
        press(kVK_F19, characters: "\u{f716}")
        precondition(recordings.count == 3 && recordings[2].key == kVK_F19 && recordings[2].modifiers == 0,
                     "The global recorder must accept bare F19")
        let reloaded = SettingsService(defaults: defaults)
        precondition(reloaded.fullScreenShortcutKey == kVK_F19 && reloaded.fullScreenShortcutModifiers == 0,
                     "Restarting settings must preserve a saved unmodified function key")
        print("PASS: global shortcut row saves bare F1 and F19, rejects bare typing keys and preserves modified combinations")
    }

    @available(macOS 26.0, *)
    @MainActor
    private static func checkTranslationLifecycle() async {
        var recorderCancelled = false
        let recorderWindow = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 300, height: 100),
                                      styleMask: [.titled, .closable], backing: .buffered, defer: false)
        recorderWindow.isReleasedWhenClosed = false
        recorderWindow.makeKeyAndOrderFront(nil)
        let recorder = RecorderWindowManager.Coordinator(isRecording: .constant(true), onKeyRecorded: nil,
                                                         onCancel: { recorderCancelled = true })
        recorder.startMonitoring(in: recorderWindow)
        recorderWindow.close()
        try? await Task.sleep(for: .milliseconds(30))
        precondition(recorderCancelled, "Closing a retained settings window must cancel shortcut recording")
        recorder.stopMonitoring()
        recorderWindow.makeKeyAndOrderFront(nil)
        recorderCancelled = false
        recorder.startMonitoring(in: recorderWindow)
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: recorderWindow)
        try? await Task.sleep(for: .milliseconds(30))
        precondition(recorderCancelled, "Losing keyboard focus must cancel shortcut recording")
        var recordedKey: Int?
        recorder.onKeyRecorded = { key, _ in recordedKey = key }
        recorder.unmodifiedKeys = .all
        recorder.startMonitoring(in: recorderWindow)
        let otherWindow = NSWindow(contentRect: recorderWindow.frame, styleMask: [.titled], backing: .buffered, defer: false)
        otherWindow.isReleasedWhenClosed = false
        let foreignEvent = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                            windowNumber: otherWindow.windowNumber, context: nil, characters: "r",
                                            charactersIgnoringModifiers: "r", isARepeat: false, keyCode: 15)!
        precondition(recorder.handleKeyEvent(foreignEvent) === foreignEvent, "Another window's character must not be consumed")
        try? await Task.sleep(for: .milliseconds(30))
        precondition(recordedKey == nil, "Another window's character must not change a saved shortcut")
        recorder.startMonitoring(in: recorderWindow)
        let ownEvent = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                        windowNumber: recorderWindow.windowNumber, context: nil, characters: "r",
                                        charactersIgnoringModifiers: "r", isARepeat: false, keyCode: 15)!
        precondition(recorder.handleKeyEvent(ownEvent) == nil)
        try? await Task.sleep(for: .milliseconds(30))
        precondition(recordedKey == 15, "Recording still accepts the owning window's character")
        recorderWindow.close()
        otherWindow.close()
        print("PASS: shortcut recording stops on close/focus loss and ignores other windows")
        let model = OCRTranslationModel()
        precondition(model.configuration == nil && !model.isTranslating)
        model.start(text: "  \n")
        precondition(model.configuration == nil)
        model.targetLanguageID = "en"
        model.start(text: "Hello world. This is a screenshot test.")
        precondition(model.configuration == nil && model.translatedText.contains("Hello"))
        model.targetLanguageID = "zh-Hans"
        model.start(text: "Hello world. This is a screenshot test.")
        precondition(model.configuration?.source?.languageCode?.identifier == "en")
        precondition(model.configuration?.target == Locale.Language(identifier: "zh-Hans"))
        precondition(model.isTranslating)
        let firstConfiguration = model.configuration
        await model.run { _ in throw CancellationError() }
        precondition(model.configuration == nil && !model.isTranslating && model.errorMessage!.contains("取消"))
        model.start(text: "Hello world. This is a screenshot test.")
        precondition(model.configuration != firstConfiguration, "Same-language retry must invalidate the previous task configuration")
        await model.run { _ in throw NSError(domain: "TranslationCheck", code: 1, userInfo: [NSLocalizedDescriptionKey: "网络不可用"]) }
        precondition(model.errorMessage!.contains("网络不可用") && !model.isTranslating && model.configuration == nil)
        model.start(text: "Hello world. This is a screenshot test.")
        await model.run { _ in "你好，世界。" }
        precondition(model.translatedText == "你好，世界。" && model.errorMessage == nil && model.configuration == nil)

        // Closing a window and starting a new request must discard the old result.
        model.start(text: "Old request.")
        await model.run { _ in
            model.cancel()
            model.start(text: "New request.")
            return "旧结果"
        }
        precondition(model.translatedText.isEmpty && model.isTranslating)
        await model.run { text in
            precondition(text == "New request.")
            return "新结果"
        }
        precondition(model.translatedText == "新结果" && model.configuration == nil)
        let controller = OCRResultWindowController(text: "Hello world.")
        controller.showWindow(nil)
        precondition(controller.window?.contentView != nil)
        controller.close()
        precondition(controller.window?.contentView == nil, "Closing OCR must tear down the view that owns the translation task")
        print("PASS: translation is on demand; cancellation/failure can retry; success and close release request state; stale results are ignored")
    }

    @MainActor
    private static func checkAutomaticAnnotationSelection() {
        let suite = "LibreShot.AutoSelection.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsService(defaults: defaults)
        let crop = CGRect(x: 50, y: 50, width: 550, height: 450)
        func fixture(_ type: AnnotationType) -> (Annotation, CGPoint) {
            var a = Annotation(type: type, color: .blue)
            a.startPoint = CGPoint(x: 150, y: 150)
            a.endPoint = CGPoint(x: 350, y: 300)
            a.text = "Hello world"
            a.fontSize = 24
            switch type {
            case .rectangle, .ellipse: return (a, CGPoint(x: 250, y: 150))
            case .text, .number: return (a, a.startPoint)
            case .mosaic: return (a, CGPoint(x: 250, y: 225))
            case .arrow, .line: return (a, CGPoint(x: 250, y: 225))
            case .pen, .blur:
                a.points = [a.startPoint, CGPoint(x: 250, y: 300), CGPoint(x: 350, y: 150)]
                return (a, a.points[1])
            }
        }
        func model(_ tool: AnnotationType, _ a: Annotation) -> OverlayViewModel {
            let vm = OverlayViewModel(settings: settings)
            vm.state = .editing
            vm.selectionRect = crop
            vm.selectedTool = tool
            vm.annotations = [a]
            return vm
        }
        var selectionChecks = 0
        for target in AnnotationType.allCases where target != .pen {
            let (a, point) = fixture(target)
            for tool in AnnotationType.allCases {
                let vm = model(tool, a)
                // Click-to-select remains available outside effect painting mode.
                if tool == .blur { vm.setEffectDrawingMode(.rectangle, for: tool) }
                precondition(vm.handleAnnotationPressChanged(from: point, to: point))
                precondition(vm.currentAnnotation == nil && vm.annotations.count == 1 && vm.selectedTool == tool)
                precondition(vm.handleAnnotationPressEnded(from: point, to: CGPoint(x: point.x + 1, y: point.y + 1)))
                vm.clearAnnotationPress()
                precondition(vm.selectedAnnotationID == a.id && vm.selectedTool == a.type && vm.annotations.count == 1)
                vm.moveSelectedAnnotation(offset: CGSize(width: 12, height: 9))
                precondition(vm.annotations[0].startPoint == CGPoint(x: a.startPoint.x + 12, y: a.startPoint.y + 9))
                selectionChecks += 1
            }
        }
        let (rect, point) = fixture(.rectangle)
        for tool in AnnotationType.allCases {
            let vm = model(tool, rect)
            let end = CGPoint(x: point.x + 80, y: point.y + 40)
            // First callback may already have moved; keep the actual down position.
            if !vm.handleAnnotationPressChanged(from: point, to: end) { vm.handleDrawingDrag(from: point, to: end) }
            if !vm.handleAnnotationPressEnded(from: point, to: end) { vm.endDrawing() }
            vm.clearAnnotationPress()
            precondition(vm.selectedTool == tool)
            let staysUnselected = tool == .text || tool == .number || tool == .pen || vm.annotations.last?.isEffectBrush == true
            precondition(vm.selectedAnnotationID == (staysUnselected ? nil : vm.annotations.last?.id),
                         "A completed drawing is selected without changing the active tool")
            precondition(vm.annotations[0].startPoint == rect.startPoint)
            if tool == .text || tool == .number {
                precondition(vm.annotations.count == 1 && !vm.isEditingText)
            } else {
                precondition(vm.annotations.count == 2 && vm.annotations[1].type == tool)
                precondition(vm.annotations[1].startPoint == point && vm.annotations[1].endPoint == end)
            }
        }
        let vm = model(.pen, rect)
        _ = vm.handleAnnotationPressChanged(from: point, to: CGPoint(x: point.x + 20, y: point.y))
        _ = vm.handleAnnotationPressChanged(from: point, to: point)
        _ = vm.handleAnnotationPressEnded(from: point, to: point)
        vm.clearAnnotationPress()
        precondition(vm.selectedTool == .pen && vm.annotations.count == 2, "Moving away and back is still drawing")
        let (penStroke, penPoint) = fixture(.pen)
        let crossing = model(.pen, penStroke)
        let next = CGPoint(x: penPoint.x, y: penPoint.y + 50)
        if !crossing.handleAnnotationPressChanged(from: penPoint, to: next) {
            crossing.handleDrawingDrag(from: penPoint, to: next)
        }
        if !crossing.handleAnnotationPressEnded(from: penPoint, to: next) { crossing.endDrawing() }
        crossing.clearAnnotationPress()
        precondition(crossing.selectedAnnotationID == nil && crossing.annotations.count == 2
                     && crossing.annotations[0].points == penStroke.points && crossing.annotations[1].type == .pen,
                     "A second pen stroke starting on the first one draws instead of dragging")
        crossing.selectedTool = nil
        crossing.selectedAnnotationID = crossing.annotations[0].id
        precondition(!crossing.handleSelectedShapeDrag(from: penPoint, to: CGPoint(x: penPoint.x + 25, y: penPoint.y + 15), within: crop))
        precondition(crossing.annotations[0].points == penStroke.points, "A committed pen stroke cannot be dragged")
        precondition(!rect.containsSelectionPoint(CGPoint(x: 250, y: 220)), "Rectangle interior is not a stroke")
        let (ellipse, _) = fixture(.ellipse)
        precondition(!ellipse.containsSelectionPoint(CGPoint(x: 250, y: 225)))
        let (arrow, _) = fixture(.arrow)
        precondition(!arrow.containsSelectionPoint(CGPoint(x: 160, y: 285)))
        let (pen, _) = fixture(.pen)
        precondition(!pen.containsSelectionPoint(CGPoint(x: 250, y: 180)))
        let (label, labelPoint) = fixture(.text)
        let overlap = model(.number, rect)
        overlap.annotations = [rect, label]
        _ = overlap.handleAnnotationPressChanged(from: labelPoint, to: labelPoint)
        _ = overlap.handleAnnotationPressEnded(from: labelPoint, to: labelPoint)
        overlap.clearAnnotationPress()
        precondition(overlap.selectedAnnotationID == label.id && overlap.selectedFontSize == 24)
        overlap.startDrawing(at: labelPoint)
        precondition(overlap.isEditingText && overlap.editingTextAnnotationID == label.id, "Double-click still edits text")
        // A hollow rectangle on top must not cover visible text in its interior.
        var innerText = label
        innerText.startPoint = CGPoint(x: 200, y: 200)
        let hollowOverlap = model(.pen, rect)
        hollowOverlap.annotations = [innerText, rect]
        precondition(hollowOverlap.annotationID(at: innerText.startPoint) == innerText.id)
        let bounds = CGRect(x: 0, y: 0, width: 800, height: 600)
        for type in [AnnotationType.rectangle, .ellipse] {
            let (shape, _) = fixture(type)
            for handle in SelectionHandle.allCases {
                let resize = model(.arrow, shape)
                resize.selectedTool = nil
                resize.selectedAnnotationID = shape.id
                let original = CGRect(from: shape.startPoint, to: shape.endPoint)
                let grab = handle.position(in: original)
                precondition(resize.handleSelectedShapeDrag(from: grab, to: CGPoint(x: grab.x + 15, y: grab.y + 10), within: bounds))
                let changed = CGRect(from: resize.annotations[0].startPoint, to: resize.annotations[0].endPoint)
                precondition(changed != original && resize.selectionRect == crop && resize.annotations.count == 1)
                precondition(changed.width >= 12 && changed.height >= 12)
                resize.endSelectedShapeDrag()
                precondition(!resize.isTransformingShape)
            }
        }
        let move = model(.arrow, rect)
        move.selectedTool = nil
        move.selectedAnnotationID = rect.id
        let inside = CGPoint(x: 240, y: 230)
        precondition(move.handleSelectedShapeDrag(from: inside, to: CGPoint(x: inside.x + 20, y: inside.y + 15), within: bounds))
        // Absolute movement from pointer-down, independent of callbacks at zero translation.
        precondition(move.handleSelectedShapeDrag(from: inside, to: CGPoint(x: inside.x + 40, y: inside.y + 30), within: bounds))
        precondition(move.annotations[0].startPoint == CGPoint(x: rect.startPoint.x + 40, y: rect.startPoint.y + 30))
        precondition(move.selectionRect == crop)
        move.endSelectedShapeDrag()
        move.annotations = [rect, innerText]
        precondition(!move.handleSelectedShapeDrag(from: innerText.startPoint, to: innerText.startPoint, within: bounds))
        move.beginMoveSelection(at: CGPoint(x: crop.minX, y: crop.minY + 40))
        precondition(move.isMovingSelection)
        precondition(!move.handleSelectedShapeDrag(from: inside, to: inside, within: bounds), "Moving a crop must not turn into moving a shape")
        move.endMoveSelection()
        let corner = CGPoint(x: 150, y: 150)
        _ = move.handleSelectedShapeDrag(from: corner, to: CGPoint(x: 900, y: 900), within: bounds)
        precondition(move.selectedShapeRect?.size == CGSize(width: 12, height: 12))
        move.endSelectedShapeDrag()
        move.annotations = [rect]
        // White crop handles win when they overlap a blue annotation handle.
        move.selectionRect = CGRect(from: rect.startPoint, to: rect.endPoint)
        precondition(move.handleSelectionResizeDrag(from: corner, to: CGPoint(x: 130, y: 130), within: bounds))
        precondition(!move.handleSelectedShapeDrag(from: corner, to: CGPoint(x: 130, y: 130), within: bounds))
        precondition(move.annotations[0].startPoint == rect.startPoint)
        move.endResizeSelection()
        let blank = model(.text, rect)
        precondition(!blank.handleAnnotationPressChanged(from: CGPoint(x: 400, y: 400), to: point))
        precondition(!blank.handleAnnotationPressEnded(from: CGPoint(x: 400, y: 400), to: point), "Crossing an annotation must not arm selection")
        blank.clearAnnotationPress()
        blank.startTextInput(at: CGPoint(x: 400, y: 400))
        blank.editingTextContent = "未提交文字"
        precondition(!blank.handleAnnotationPressChanged(from: point, to: point))
        precondition(blank.isEditingText && blank.editingTextContent == "未提交文字")
        blank.clearAnnotationPress()
        blank.reset()
        precondition(!blank.handleAnnotationPressChanged(from: point, to: point))
        blank.clearAnnotationPress()
        print("PASS: \(selectionChecks) tool/annotation click combinations, direct drawing, drag-out-and-back, visible-stroke hit tests, overlap, text editing, shape movement/16 resize handles and crop priority")
    }

    @MainActor
    private static func checkEscapeCancellation() {
        _ = NSApplication.shared
        let window = OverlayWindow(contentRect: CGRect(x: 0, y: 0, width: 200, height: 100),
                                   styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        var cancellations = 0
        window.onEscapeKey = { cancellations += 1 }
        let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                      windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
                                      charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!
        window.sendEvent(escape)
        precondition(cancellations == 1, "One Escape must cancel the capture")

        let editor = NSTextView(frame: window.contentView!.bounds)
        editor.string = "Unfinished text"
        window.contentView = editor
        precondition(window.makeFirstResponder(editor))
        window.sendEvent(escape)
        precondition(cancellations == 2, "The text editor must not consume Escape before capture cancellation")
        precondition(editor.string == "Unfinished text")
        print("PASS: a single Escape cancels through the native window, including with the text editor focused")
    }

    @MainActor
    private static func checkInitialSelectionBounds() {
        let suite = "LibreShot.SelectionBounds.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = OverlayViewModel(settings: SettingsService(defaults: defaults))
        let bounds = CGRect(x: 0, y: 0, width: 600, height: 400)
        let start = CGPoint(x: 120, y: 100)
        model.startSelection(at: start)
        model.updateSelection(to: CGPoint(x: 900, y: 530), within: bounds)
        precondition(model.selectionRect == CGRect(x: 120, y: 100, width: 480, height: 300))
        model.updateSelection(to: CGPoint(x: 210, y: 170), within: bounds)
        precondition(model.selectionRect == CGRect(x: 120, y: 100, width: 90, height: 70))
        model.updateSelection(to: CGPoint(x: -90, y: -20), within: bounds)
        let expected = CGRect(x: 0, y: 0, width: 120, height: 100)
        precondition(model.selectionRect == expected)
        model.endSelection()
        precondition(model.state == .editing && model.selectionRect == expected)

        var actions: [CaptureAction] = []
        model.onCapture = { rect, _, action, _ in
            precondition(rect == expected)
            actions.append(action)
        }
        model.confirmSave()
        model.confirmCopy()
        model.confirmPin()
        precondition(actions == [.save, .copy, .pin])
        print("PASS: area selection stops at each screen edge, resumes on return, and exports the displayed region")
    }

    @MainActor
    private static func checkSelectionResizing(settings: SettingsService) {
        let model = OverlayViewModel(settings: settings)
        let original = CGRect(x: 100, y: 100, width: 300, height: 200)
        let bounds = CGRect(x: 0, y: 0, width: 640, height: 480)
        let cases: [(SelectionHandle, CGPoint, CGRect)] = [
            (.topLeft, CGPoint(x: 80, y: 80), CGRect(x: 80, y: 80, width: 320, height: 220)),
            (.top, CGPoint(x: 250, y: 80), CGRect(x: 100, y: 80, width: 300, height: 220)),
            (.topRight, CGPoint(x: 420, y: 80), CGRect(x: 100, y: 80, width: 320, height: 220)),
            (.right, CGPoint(x: 420, y: 200), CGRect(x: 100, y: 100, width: 320, height: 200)),
            (.bottomRight, CGPoint(x: 420, y: 320), CGRect(x: 100, y: 100, width: 320, height: 220)),
            (.bottom, CGPoint(x: 250, y: 320), CGRect(x: 100, y: 100, width: 300, height: 220)),
            (.bottomLeft, CGPoint(x: 80, y: 320), CGRect(x: 80, y: 100, width: 320, height: 220)),
            (.left, CGPoint(x: 80, y: 200), CGRect(x: 80, y: 100, width: 320, height: 200))
        ]
        for tool in [nil] + AnnotationType.allCases.map({ Optional($0) }) {
            for (handle, end, expected) in cases {
                model.reset()
                model.startSelection(at: original.origin)
                model.updateSelection(to: CGPoint(x: original.maxX, y: original.maxY), within: bounds)
                model.endSelection()
                model.selectTool(tool)
                precondition(model.canResizeSelection)
                let start = handle.position(in: original)
                // The first event may already have a translation; no zero-distance event is required.
                let middle = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
                precondition(model.handleSelectionResizeDrag(from: start, to: middle, within: bounds))
                precondition(model.activeSelectionHandle == handle)
                precondition(model.handleSelectionResizeDrag(from: start, to: end, within: bounds))
                precondition(model.selectionRect == expected)
                precondition(model.selectedTool == tool && model.annotations.isEmpty && model.currentAnnotation == nil)
                model.endResizeSelection()
                precondition(!model.isManipulatingSelection)
            }
        }
        model.selectionRect = original
        model.selectedTool = .rectangle
        let center = CGPoint(x: 250, y: 200)
        precondition(!model.handleSelectionResizeDrag(from: center, to: original.origin, within: bounds))
        model.startDrawing(at: center)
        model.updateDrawing(to: original.origin)
        precondition(!model.handleSelectionResizeDrag(from: center, to: original.origin, within: bounds))
        model.endDrawing()
        precondition(model.selectionRect == original && model.annotations.count == 1)

        model.annotations = [] // This scenario starts text, rather than selecting the rectangle at center.
        model.selectedTool = .text
        model.startTextInput(at: center)
        precondition(model.isEditingText)
        model.editingTextContent = "调整前的文字"
        precondition(model.handleSelectionResizeDrag(from: original.origin, to: CGPoint(x: 900, y: 900), within: bounds))
        precondition(model.selectionRect == CGRect(x: 380, y: 280, width: 20, height: 20))
        precondition(model.annotations.last?.text == "调整前的文字" && !model.isEditingText && model.selectedTool == .text)
        model.endResizeSelection()
        model.selectionRect = original
        precondition(model.handleSelectionResizeDrag(from: CGPoint(x: 400, y: 300), to: CGPoint(x: 900, y: 900), within: bounds))
        precondition(model.selectionRect == CGRect(x: 100, y: 100, width: 540, height: 380))
        model.endResizeSelection()
        for state in [OverlayState.idle, .selecting, .longCapturing] {
            model.state = state
            precondition(!model.canResizeSelection)
            precondition(!model.handleSelectionResizeDrag(from: original.origin, to: .zero, within: bounds))
        }
        model.state = .longCaptureReady
        model.selectionRect = original
        precondition(model.handleSelectionResizeDrag(from: original.origin, to: .zero, within: bounds))
        model.endResizeSelection()
        model.selectionRect = .zero
        precondition(!model.canResizeSelection)
        print("PASS: eight resize handles across all tools (72 cases), drag priority, annotation preservation, bounds, minimum size, capture states")
    }

    @MainActor
    @discardableResult
    private static func render<V: View>(_ view: V, size: CGSize, path: String) throws -> NSBitmapImageRep {
        let hosting = NSHostingView(rootView: view.environment(\.colorScheme, .light).background(Color.white))
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.backgroundColor = .windowBackgroundColor
        window.contentView = hosting
        window.orderFrontRegardless()
        hosting.frame = CGRect(origin: .zero, size: size)
        window.layoutIfNeeded()
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.25))
        let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds)!
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
        window.orderOut(nil)
        return bitmap
    }
}
