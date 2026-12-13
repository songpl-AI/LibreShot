import Cocoa
import Combine
import SwiftUI

/// Stay on the active space without asking macOS to animate into another app's fullscreen space.
private let captureOverlayCollectionBehavior: NSWindow.CollectionBehavior = [
    .canJoinAllSpaces, .fullScreenAuxiliary
]

class OverlayWindowController: NSWindowController {
    private var cursorPushed = false
    private let viewModel = OverlayViewModel()
    private let previewCaptureService = CaptureService()
    var previewImageLoader: ((CGDirectDisplayID?) async throws -> NSImage)?
    private var currentCaptureMode: CaptureMode = .normal
    private var previousFrontmostApplication: NSRunningApplication?
    private var longCaptureGuideOverlay: LongCaptureGuideOverlay?
    private var longCaptureSession: LongCaptureSession?
    private var longCaptureStartTask: Task<Void, Never>?
    private var longCaptureFinishTask: Task<Void, Never>?
    private var longCaptureSubscriptions: Set<AnyCancellable> = []
    private var longCaptureActionInFlight = false
    // Every show() owns one generation. Async start/finish/cancel callbacks
    // must prove that they still belong to the visible session before they
    // touch the window or release the controller.
    private var captureGeneration = UUID()
    private var previewErrorHandler: ((Error) -> Void)?
    private var previewRequestID = UUID()
    private var previewTask: Task<Void, Never>?
    // Captured before finishOverlaySession() resets the view model. The
    // application callback runs synchronously after cleanup and reads this
    // value to decide whether a direct sourceRect capture is safe.
    private var captureRequiresExistingPreviewForCallback = false
    
    private func pushCrosshairCursor() {
        if !cursorPushed {
            NSCursor.crosshair.push()
            cursorPushed = true
        }
    }
    
    private func popCrosshairCursor() {
        if cursorPushed {
            NSCursor.pop()
            cursorPushed = false
        }
    }
    
    convenience init() {
        // Create a borderless, transparent window that covers the screen
        let screenRect = NSScreen.main?.frame ?? .zero
        let window = OverlayWindow(
            contentRect: screenRect,
            styleMask: [.borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        
        window.backgroundColor = .clear
        window.isOpaque = false
        window.hasShadow = false
        window.level = .screenSaver
        window.ignoresMouseEvents = false
        window.acceptsMouseMovedEvents = true
        window.collectionBehavior = captureOverlayCollectionBehavior
        
        self.init(window: window)
        
        attachContentViewIfNeeded()
    }

    private func attachContentViewIfNeeded() {
        guard let window, window.contentViewController == nil else { return }
        let overlayView = OverlayView(viewModel: self.viewModel)
        let hostingController = NSHostingController(rootView: overlayView)
        hostingController.sizingOptions = [.minSize, .intrinsicContentSize, .maxSize]
        // Keep the controller type for callers that inspect its root model, but
        // use the first-click-aware host for the actual full-screen canvas.
        let drawingHost = DrawingHostingView(rootView: AnyView(overlayView))
        drawingHost.sizingOptions = []
        drawingHost.autoresizingMask = [.width, .height]
        hostingController.view = drawingHost
        window.contentViewController = hostingController
    }

    override func windowDidLoad() {
        super.windowDidLoad()
    }

    
    // Store the screen where the window is shown
    private var targetScreen: NSScreen?

    // MARK: Pointer following across displays

    /// Poll interval for the pointer's display. Cheap (no event tap, no Input
    /// Monitoring permission) and fast enough to feel immediate.
    private static let pointerFollowInterval: TimeInterval = 0.1
    /// The pointer must stay on the new display for this long before the
    /// overlay moves, so grazing the seam does not thrash preview captures.
    private static let pointerFollowSettleDelay: TimeInterval = 0.08
    private var pointerFollowTimer: Timer?
    private var pointerFollowScreen: NSScreen?
    private var pointerFollowCandidate: NSScreen?
    private var pointerFollowCandidateSince: TimeInterval = 0
    /// A display switch whose preview capture is still in flight. The overlay
    /// only moves once that capture succeeds.
    private var pendingAdoption: (screen: NSScreen, startedAt: TimeInterval)?
    /// A display that just failed to capture; retry only after a pause so a
    /// broken display does not thrash ScreenCaptureKit every poll.
    private var failedAdoptionScreenID: CGDirectDisplayID?
    private var failedAdoptionAt: TimeInterval = 0
    private static let adoptionRetryDelay: TimeInterval = 2
    /// Test seam: the pointer location used by the follow poll.
    var pointerLocationProvider: () -> CGPoint = { NSEvent.mouseLocation }
    
    func show(
        captureMode: CaptureMode = .normal,
        onCapture: @escaping (CGRect, [Annotation], CaptureAction, CaptureExportSource?, Bool) -> Void,
        onLongCapture: ((NSImage) -> Void)? = nil,
        onLongCaptureError: ((Error) -> Void)? = nil,
        onPreviewError: ((Error) -> Void)? = nil,
        onCancel: @escaping () -> Void
    ) {
        guard let overlayWindow = window as? OverlayWindow else { return }
        guard longCaptureSession == nil, longCaptureStartTask == nil else {
            print("Capture session already active, ignoring show request")
            return
        }
        attachContentViewIfNeeded()
        previewTask?.cancel()
        captureRequiresExistingPreviewForCallback = false
        currentCaptureMode = captureMode
        previewErrorHandler = onPreviewError
        let requestID = UUID()
        previewRequestID = requestID
        
        // 1. Reset State
        cleanupLongCaptureState()
        let generation = UUID()
        captureGeneration = generation
        viewModel.reset()
        viewModel.captureMode = captureMode
        viewModel.longCaptureStatusText = captureMode == .longScreenshot ? "框选目标区域，松开后直接滚动" : "拖动选择截图区域"
        
        // 2. Setup Callbacks
        let cancelAction: () -> Void = { [weak self] in
            guard let self else { return }
            self.cancelOverlayFlow(onCancel: onCancel)
        }
        
        viewModel.onCapture = { [weak self] rect, annotations, action, image in
            guard let self else { return }
            // The caller reads the display ID while submitting the final image.
            self.captureRequiresExistingPreviewForCallback = self.viewModel.captureRequiresExistingPreview
            let roundedCorners = self.viewModel.useRoundedCorners
            self.finishOverlaySession(preservingTargetScreen: true)
            onCapture(rect, annotations, action, image, roundedCorners)
            self.targetScreen = nil
        }
        viewModel.onLongCaptureStart = { [weak self] rect in
            self?.startLongCapture(with: rect, generation: generation,
                                   onFinish: onLongCapture, onError: onLongCaptureError, onCancel: onCancel)
        }
        viewModel.onCancel = cancelAction
        
        // Escape always cancels the capture, just like the toolbar's Cancel button.
        overlayWindow.onEscapeKey = cancelAction
        overlayWindow.onRightClickCancel = captureMode == .normal ? cancelAction : nil
        overlayWindow.bindEditingActions(to: viewModel)
        
        // 3. Determine Screen
        if let frontmostApplication = NSWorkspace.shared.frontmostApplication,
           frontmostApplication != NSRunningApplication.current {
            previousFrontmostApplication = frontmostApplication
        }
        let mouseLoc = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouseLoc) } ?? NSScreen.main
        targetScreen = screen
        
        // 4. Update Window Frame
        if let target = screen {
            // Disable animation for instant appearance
            NSAnimationContext.beginGrouping()
            NSAnimationContext.current.duration = 0
            overlayWindow.setFrame(target.frame, display: true)
            // Force layout update after frame change to sync view bounds
            overlayWindow.contentView?.needsLayout = true
            overlayWindow.layoutIfNeeded()
            NSAnimationContext.endGrouping()
        }
        
        viewModel.updatePreviewImage(nil)
        
        // A normal screenshot freezes open menus before the overlay takes focus.
        let previewImageLoader = self.previewImageLoader
        let requestedDisplayID = getCurrentDisplayID()
        let requestedWidth = targetScreen?.frame.width
        previewTask = Task { [weak self] in
            guard let self else { return }
            defer { if self.previewRequestID == requestID { self.previewTask = nil } }
            do {
                // Wait a tiny bit for any previous events to settle
                try await Task.sleep(nanoseconds: 10 * 1_000_000)
                guard self.previewRequestID == requestID else { return }
                
                let image: NSImage
                if let previewImageLoader {
                    image = try await previewImageLoader(requestedDisplayID)
                } else {
                    // With the long selector on screen, ScreenCaptureKit composites
                    // the underlying windows exactly as it will under the scroll guides.
                    // Keep focus on the target until the frozen preview is ready.
                    let prepareLongSelector = captureMode == .longScreenshot && CGPreflightScreenCaptureAccess()
                    if prepareLongSelector {
                        overlayWindow.orderFront(nil)
                        overlayWindow.displayIfNeeded()
                    }
                    image = try await previewCaptureService.captureDisplayImage(
                        displayID: requestedDisplayID, excludingWindowIDs: self.overlayWindowNumbersToExclude,
                        requireWindowExclusion: prepareLongSelector
                    )
                }
                try Task.checkCancellation()
                let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
                
                let scale = Self.previewScale(pixelWidth: cgImage?.width,
                                              targetWidth: requestedWidth ?? image.size.width)
                
                await MainActor.run {
                    guard self.previewRequestID == requestID else { return }
                    self.viewModel.updatePreviewImage(cgImage, scale: scale)
                    
                    // Now that we have the screenshot (including menus), we can show the window and take focus
                    overlayWindow.orderFront(nil) // Show window first
                    self.pushCrosshairCursor()
                    NSApp.activate(ignoringOtherApps: true) // Then activate app
                    overlayWindow.makeKeyAndOrderFront(nil) // Then make key
                    self.startFollowingPointer()
                }
            } catch {
                await MainActor.run {
                    guard self.previewRequestID == requestID else { return }
                    self.failPreview(error)
                }
            }
        }
    }
    
    // MARK: - Pointer following across displays

    /// Area capture follows the pointer across displays: trigger anywhere, move
    /// the mouse to the screen you actually want, and the overlay plus its
    /// frozen preview move with it. A selection that has already started keeps
    /// its display (see `followPointerIfNeeded`), so this never disturbs an
    /// in-progress capture.
    private func startFollowingPointer() {
        stopFollowingPointer()
        guard currentCaptureMode == .normal, NSScreen.screens.count > 1 else { return }
        pointerFollowScreen = targetScreen
        pointerFollowCandidate = nil
        let timer = Timer(timeInterval: Self.pointerFollowInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.followPointerIfNeeded() }
        }
        RunLoop.main.add(timer, forMode: .common)
        pointerFollowTimer = timer
    }

    private func stopFollowingPointer() {
        pointerFollowTimer?.invalidate()
        pointerFollowTimer = nil
        pointerFollowScreen = nil
        pointerFollowCandidate = nil
    }

    /// One poll. Internal so the regression check can drive it without a timer.
    func followPointerIfNeeded(now: TimeInterval = Date.timeIntervalSinceReferenceDate) {
        guard pointerFollowTimer != nil || pointerFollowScreen != nil else { return }
        guard currentCaptureMode == .normal,
              longCaptureSession == nil,
              longCaptureStartTask == nil,
              let window,
              window.isVisible,
              viewModel.state == .idle,
              !viewModel.isEditingText,
              pendingAdoption == nil else {
            pointerFollowCandidate = nil
            return
        }
        let location = pointerLocationProvider()
        guard let candidate = NSScreen.screens.first(where: { $0.frame.contains(location) }),
              candidate !== pointerFollowScreen else {
            pointerFollowCandidate = nil
            return
        }
        if let id = Self.displayID(of: candidate), id == failedAdoptionScreenID,
           now - failedAdoptionAt < Self.adoptionRetryDelay {
            return
        }
        if pointerFollowCandidate !== candidate {
            pointerFollowCandidate = candidate
            pointerFollowCandidateSince = now
            return
        }
        guard now - pointerFollowCandidateSince >= Self.pointerFollowSettleDelay else { return }
        pointerFollowCandidate = nil
        beginAdoptingPointerScreen(candidate, now: now)
    }

    /// Captures the new display first and only then moves the overlay, so a
    /// failed capture leaves the overlay — and its frozen preview — on the
    /// current display instead of showing a blank canvas on the new one.
    private func beginAdoptingPointerScreen(_ screen: NSScreen, now: TimeInterval) {
        guard pendingAdoption == nil else { return }
        pendingAdoption = (screen, now)
        let displayID = Self.displayID(of: screen)
        let exclusion = overlayWindowNumbersToExclude
        let loader = previewImageLoader
        Task { [weak self] in
            guard let self else { return }
            do {
                let image: NSImage
                if let loader {
                    image = try await loader(displayID)
                } else {
                    image = try await self.previewCaptureService.captureDisplayImage(
                        displayID: displayID,
                        excludingWindowIDs: exclusion
                    )
                }
                let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
                let scale = Self.previewScale(pixelWidth: cgImage?.width, targetWidth: screen.frame.width)
                await MainActor.run {
                    guard let pending = self.pendingAdoption, pending.screen === screen else { return }
                    self.pendingAdoption = nil
                    // The user may have started a selection while we captured.
                    guard self.viewModel.state == .idle, !self.viewModel.isEditingText else { return }
                    self.failedAdoptionScreenID = nil
                    self.applyPointerScreen(screen, image: cgImage, scale: scale)
                }
            } catch {
                await MainActor.run {
                    guard let pending = self.pendingAdoption, pending.screen === screen else { return }
                    self.pendingAdoption = nil
                    self.failedAdoptionScreenID = displayID
                    self.failedAdoptionAt = pending.startedAt
                }
            }
        }
    }

    /// Moves the overlay and swaps in the already-captured preview in one step.
    private func applyPointerScreen(_ screen: NSScreen, image: CGImage?, scale: CGFloat) {
        guard let window else { return }
        pointerFollowScreen = screen
        targetScreen = screen
        NSAnimationContext.beginGrouping()
        NSAnimationContext.current.duration = 0
        window.setFrame(screen.frame, display: true)
        window.contentView?.needsLayout = true
        window.layoutIfNeeded()
        NSAnimationContext.endGrouping()
        viewModel.updatePreviewImage(image, scale: scale)
    }

    // The overlay window can still report the previous screen while a new preview loads.
    static func previewScale(pixelWidth: Int?, targetWidth: CGFloat) -> CGFloat {
        guard let pixelWidth, pixelWidth > 0, targetWidth.isFinite, targetWidth > 0 else { return 1 }
        return CGFloat(pixelWidth) / targetWidth
    }

    private static func displayID(of screen: NSScreen) -> CGDirectDisplayID? {
        screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }

    /// Our own overlay window, excluded from every re-capture that happens while
    /// it is already on screen (following the pointer, or re-triggering a session).
    private var overlayWindowNumbersToExclude: Set<CGWindowID> {
        guard let window, window.isVisible else { return [] }
        return [CGWindowID(window.windowNumber)]
    }

    // Helper to get the display ID of the current target screen
    func getCurrentDisplayID() -> CGDirectDisplayID? {
        guard let screen = targetScreen else { return nil }
        return screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }

    /// Whether the just-submitted capture must use the frozen preview image.
    /// This remains separate from the existing four-argument callback so
    /// existing test and editor clients keep their callback API unchanged.
    func captureRequiresExistingPreview() -> Bool {
        captureRequiresExistingPreviewForCallback
    }
    
    private func makeLongCaptureRegion(from rect: CGRect) -> LongCaptureRegion? {
        guard let screen = targetScreen, let displayID = getCurrentDisplayID() else { return nil }
        var globalRect = rect
        globalRect.origin.x = screen.frame.minX + rect.minX
        globalRect.origin.y = screen.frame.maxY - rect.minY - rect.height
        return LongCaptureRegion(
            selectionRect: rect,
            screenRect: globalRect,
            screenFrame: screen.frame,
            displayID: displayID
        )
    }
    
    private func startLongCapture(
        with rect: CGRect,
        generation: UUID,
        onFinish: ((NSImage) -> Void)?,
        onError: ((Error) -> Void)?,
        onCancel: @escaping () -> Void
    ) {
        guard captureGeneration == generation, longCaptureSession == nil, longCaptureStartTask == nil,
              let region = makeLongCaptureRegion(from: rect) else { return }
        guard let preview = viewModel.previewImage,
              let frozen = LongCaptureInitialFrameSource.selection(from: preview, region: region) else {
            finishOverlaySession()
            onCancel()
            onError?(LongCaptureError.noStableFrame)
            return
        }

        // A normal screenshot freezes menus before ordering the overlay front.
        // Refresh just the selection with the overlay excluded while it still
        // intercepts input. A direct long screenshot already prepared its preview.
        let geometry = LongCaptureStreamGeometry(region: region, displayPixelWidth: preview.width,
                                                  displayPixelHeight: preview.height)
        let refresh = currentCaptureMode == .normal && previewImageLoader == nil
        viewModel.longCaptureStatusText = "正在准备长截图"
        longCaptureStartTask = Task { @MainActor [weak self] in
            guard let self, self.captureGeneration == generation, !Task.isCancelled else { return }
            var initial = frozen
            if refresh, let geometry,
               let image = try? await self.previewCaptureService.captureDisplayImage(
                    displayID: region.displayID, sourceRect: geometry.sourceRect,
                    excludingWindowIDs: self.overlayWindowNumbersToExclude, requireWindowExclusion: true),
               let candidate = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                initial = LongCaptureMotionEvidence(previous: frozen, current: candidate).initialSelectionBeforeScrolling()
            }
            guard !Task.isCancelled, self.captureGeneration == generation else { return }
            await self.beginLongCapture(region: region, initialImage: initial, generation: generation,
                                        onFinish: onFinish, onError: onError, onCancel: onCancel)
        }
    }

    private func beginLongCapture(region: LongCaptureRegion, initialImage: CGImage, generation: UUID,
                                  onFinish: ((NSImage) -> Void)?, onError: ((Error) -> Void)?,
                                  onCancel: @escaping () -> Void) async {
        guard let overlayWindow = window as? OverlayWindow else { return }
        let session: LongCaptureSession
        do {
            session = try LongCaptureSession(region: region, initialImage: initialImage)
        } catch {
            finishOverlaySession()
            onCancel()
            onError?(error)
            return
        }
        longCaptureSession = session
        longCaptureActionInFlight = false
        // Keep the input-intercepting selector up until the excluded-app
        // stream has started. Otherwise a first flick can move the source
        // several screens during SCShareableContent lookup and stream setup.
        do {
            try await session.start()
        } catch {
            guard captureGeneration == generation, longCaptureSession === session,
                  !longCaptureActionInFlight, !Task.isCancelled else { return }
            finishOverlaySession()
            onCancel()
            onError?(error)
            return
        }
        guard captureGeneration == generation, longCaptureSession === session,
              !longCaptureActionInFlight, !Task.isCancelled else { return }
        bindLongCaptureSession(session, generation: generation)
        updateLongCaptureStatus(progress: session.progress, status: session.status)
        longCaptureGuideOverlay?.close()
        longCaptureGuideOverlay = LongCaptureGuideOverlay(
            viewModel: viewModel,
            region: region,
            onFinish: { [weak self] restart in
                self?.finishLongCapture(generation: generation, onFinish: onFinish, onError: onError,
                                        onCancel: onCancel, restartFromHere: restart)
            },
            onCancel: { [weak self] in
                self?.cancelOverlayFlow(generation: generation, onCancel: onCancel)
            }
        )
        longCaptureGuideOverlay?.show()
        overlayWindow.orderOut(nil)
        // Only the detached selected baseline is needed by the live capture.
        // Release the full-display preview before the SCK surfaces are created.
        viewModel.updatePreviewImage(nil)
        AnnotationColorPanel.close()
        overlayWindow.contentViewController = nil
        overlayWindow.contentView = nil
        installLongCaptureKeyMonitors(generation: generation, onFinish: onFinish, onError: onError, onCancel: onCancel)
        popCrosshairCursor()
        reactivatePreviousApplication()
    }

    private func finishLongCapture(
        generation: UUID,
        onFinish: ((NSImage) -> Void)?,
        onError: ((Error) -> Void)?,
        onCancel: @escaping () -> Void,
        restartFromHere: Bool = false
    ) {
        guard let session = longCaptureSession, longCaptureGuideOverlay != nil,
              captureGeneration == generation,
              !restartFromHere || session.progress.offersRestart,
              !longCaptureActionInFlight else { return }
        longCaptureActionInFlight = true
        viewModel.longCaptureStatusText = "正在生成长截图"
        window?.ignoresMouseEvents = false
        if let overlayWindow = window as? OverlayWindow {
            overlayWindow.clearEditingActions()
        }
        
        longCaptureFinishTask = Task { [weak self] in
            guard let self else { return }
            do {
                let result = try await session.finish(restartFromHere: restartFromHere)
                await MainActor.run {
                    guard self.captureGeneration == generation, self.longCaptureSession === session else { return }
                    self.longCaptureFinishTask = nil
                    switch result {
                    case .completed(let image):
                        NSApp.activate(ignoringOtherApps: true)
                        self.finishOverlaySession()
                        onFinish?(image)
                    case .resumedCapture:
                        self.longCaptureActionInFlight = false
                    }
                }
            } catch {
                await MainActor.run {
                    guard self.captureGeneration == generation, self.longCaptureSession === session else { return }
                    self.longCaptureFinishTask = nil
                    self.finishOverlaySession()
                    onCancel()
                    onError?(error)
                }
            }
        }
    }
    
    private func cancelOverlayFlow(generation: UUID? = nil, onCancel: @escaping () -> Void) {
        if let generation, captureGeneration != generation { return }
        guard !longCaptureActionInFlight else { return }
        if let session = longCaptureSession {
            let sessionGeneration = captureGeneration
            longCaptureActionInFlight = true
            Task { [weak self] in
                await session.cancel()
                await MainActor.run {
                    guard let self,
                          self.captureGeneration == sessionGeneration,
                          self.longCaptureSession === session else { return }
                    self.finishOverlaySession()
                    onCancel()
                }
            }
            return
        }
        
        let previousApplication = currentCaptureMode == .normal ? previousFrontmostApplication : nil
        finishOverlaySession()
        previousApplication?.activate(options: [.activateIgnoringOtherApps])
        onCancel()
    }
    
    private func bindLongCaptureSession(_ session: LongCaptureSession, generation: UUID) {
        longCaptureSubscriptions.removeAll()
        session.$progress
            .combineLatest(session.$status)
            .receive(on: RunLoop.main)
            .sink { [weak self] progress, status in
                guard let self,
                      self.captureGeneration == generation,
                      self.longCaptureSession === session else { return }
                self.updateLongCaptureStatus(progress: progress, status: status)
            }
            .store(in: &longCaptureSubscriptions)
    }
    
    private func updateLongCaptureStatus(progress: LongCaptureProgress, status: LongCaptureStatus) {
        let offersRestart = status == .capturing && progress.offersRestart
        if viewModel.longCaptureOffersRestart != offersRestart {
            viewModel.longCaptureOffersRestart = offersRestart
        }
        switch status {
        case .idle:
            viewModel.longCaptureStatusText = "正在准备长截图"
        case .capturing:
            if viewModel.longCaptureStatusText != progress.statusText {
                viewModel.longCaptureStatusText = progress.statusText
            }
        case .paused:
            viewModel.longCaptureStatusText = "已暂停，按回车完成，按 Esc 取消"
        case .finishing:
            viewModel.longCaptureStatusText = "正在生成长截图"
        case .completed:
            viewModel.longCaptureStatusText = "长截图已完成"
        case .cancelled:
            viewModel.longCaptureStatusText = "已取消长截图"
        case .failed(let message):
            viewModel.longCaptureStatusText = message
        }
    }
    
    override func close() {
        guard longCaptureSession != nil || longCaptureStartTask != nil else {
            finishOverlaySession()
            super.close()
            return
        }

        // NSWindowController.close() is synchronous, while ScreenCaptureKit
        // teardown is async. Keep the controller alive until the stream has
        // stopped and its output queue has drained.
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.cancelAndWait()
            self.closeWindowAfterCleanup()
        }
    }

    private func closeWindowAfterCleanup() {
        super.close()
    }

    /// Cancel the active long-capture stream and wait until ScreenCaptureKit
    /// has stopped delivering frames before releasing the session.
    @MainActor
    func cancelAndWait() async {
        let generation = captureGeneration
        // Invalidate callbacks before awaiting teardown. A cancelled start or
        // finish task may otherwise arrive on the main actor during this wait
        // and clear a replacement session.
        captureGeneration = UUID()
        let startTask = longCaptureStartTask
        let finishTask = longCaptureFinishTask
        let session = longCaptureSession
        startTask?.cancel()
        finishTask?.cancel()
        if let startTask { await startTask.value }
        if let finishTask { await finishTask.value }
        if let session { await session.cancel() }
        if let session {
            guard longCaptureSession === session else { return }
        } else {
            guard longCaptureSession == nil else { return }
        }
        guard captureGeneration != generation else { return }
        finishOverlaySession()
    }

    private func finishOverlaySession(preservingTargetScreen: Bool = false) {
        stopFollowingPointer()
        captureGeneration = UUID()
        previewRequestID = UUID()
        previewTask?.cancel()
        previewTask = nil
        #if DEBUG
        let hadLongSession = longCaptureSession != nil
        #endif
        cleanupLongCaptureState()
        popCrosshairCursor()
        AnnotationColorPanel.close()
        window?.orderOut(nil)
        window?.contentViewController = nil
        window?.contentView = nil
        (window as? OverlayWindow)?.onEscapeKey = nil
        (window as? OverlayWindow)?.onRightClickCancel = nil
        viewModel.reset()
        viewModel.onCapture = nil
        viewModel.onCancel = nil
        viewModel.onLongCaptureStart = nil
        previewErrorHandler = nil
        previewImageLoader = nil
        if !preservingTargetScreen { targetScreen = nil }
        currentCaptureMode = .normal
        #if DEBUG
        if hadLongSession { MemoryTrace.markAfterRelease("long_session_released") }
        #endif
    }

    private func failPreview(_ error: Error) {
        // A blank screenSaver-level window would cover the system authorization prompt.
        let errorHandler = previewErrorHandler
        finishOverlaySession()
        errorHandler?(error)
    }
    
    private func installLongCaptureKeyMonitors(
        generation: UUID,
        onFinish: ((NSImage) -> Void)?,
        onError: ((Error) -> Void)?,
        onCancel: @escaping () -> Void
    ) {
        removeLongCaptureKeyMonitors()
        _ = HotkeyService.shared.registerLongCaptureHotkeys(
            onFinish: { [weak self] in
                self?.finishLongCapture(generation: generation, onFinish: onFinish, onError: onError, onCancel: onCancel)
            },
            onCancel: { [weak self] in
                self?.cancelOverlayFlow(generation: generation, onCancel: onCancel)
            }
        )
    }
    
    private func handleLongCaptureKeyEvent(
        _ event: NSEvent,
        onFinish: ((NSImage) -> Void)?,
        onError: ((Error) -> Void)?,
        onCancel: @escaping () -> Void
    ) -> Bool {
        switch event.keyCode {
        case 53:
            cancelOverlayFlow(onCancel: onCancel)
            return true
        case 36, 76:
            finishLongCapture(generation: captureGeneration, onFinish: onFinish, onError: onError, onCancel: onCancel)
            return true
        default:
            return false
        }
    }
    
    private func removeLongCaptureKeyMonitors() {
        HotkeyService.shared.unregisterLongCaptureHotkeys()
    }
    
    private func reactivatePreviousApplication() {
        guard let previousFrontmostApplication,
              previousFrontmostApplication != NSRunningApplication.current else {
            return
        }
        previousFrontmostApplication.activate(options: [.activateIgnoringOtherApps])
    }
    
    private func cleanupLongCaptureState() {
        longCaptureStartTask?.cancel()
        longCaptureStartTask = nil
        longCaptureFinishTask?.cancel()
        longCaptureFinishTask = nil
        longCaptureSession = nil
        longCaptureSubscriptions.removeAll()
        longCaptureGuideOverlay?.close()
        longCaptureGuideOverlay = nil
        removeLongCaptureKeyMonitors()
        longCaptureActionInFlight = false
        if let overlayWindow = window as? OverlayWindow {
            overlayWindow.ignoresMouseEvents = false
            overlayWindow.clearEditingActions()
        }
        previousFrontmostApplication = nil
    }
    
    // Public method to reset capture session (for re-triggering while active)
    func resetCapture() {
        // Long capture detaches the main SwiftUI tree while ScreenCaptureKit
        // owns an active stream. Reusing that controller for a normal region
        // capture would recreate an empty screenSaver-level window and leave
        // the old stream running. The app-level shortcut gate also ignores
        // this input; keep this method safe for any remaining callers.
        guard currentCaptureMode == .normal,
              longCaptureSession == nil,
              longCaptureStartTask == nil else {
            print("Long capture is active, ignoring reset request")
            return
        }
        attachContentViewIfNeeded()
        let requestID = UUID()
        previewRequestID = requestID
        previewTask?.cancel()
        captureRequiresExistingPreviewForCallback = false
        // 1. Reset View Model (clears selection, annotations, preview)
        cleanupLongCaptureState()
        viewModel.reset()
        viewModel.captureMode = currentCaptureMode
        viewModel.longCaptureStatusText = currentCaptureMode == .longScreenshot ? "框选目标区域，松开后直接滚动" : "拖动选择截图区域"
        
        (window as? OverlayWindow)?.bindEditingActions(to: viewModel)

        // 2. Re-determine screen based on current mouse location
        let mouseLoc = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouseLoc) } ?? NSScreen.main
        targetScreen = screen
        
        // 3. Update Window Frame
        if let target = screen, let window = window {
            NSAnimationContext.beginGrouping()
            NSAnimationContext.current.duration = 0
            window.setFrame(target.frame, display: true)
            window.contentView?.needsLayout = true
            window.layoutIfNeeded()
            NSAnimationContext.endGrouping()
        }
        
        // 4. Capture new preview image
        viewModel.updatePreviewImage(nil)
        
        // Hide window temporarily to avoid capturing itself if needed, or just stay visible
        // Since we are overlay, capturing screen usually ignores us if we use excludingWindows, 
        // but here we want to capture everything.
        // For reset, we are already active, so menus are likely already closed.
        // So we can just capture.
        
        let previewImageLoader = self.previewImageLoader
        let requestedDisplayID = getCurrentDisplayID()
        let requestedWidth = targetScreen?.frame.width
        previewTask = Task { [weak self] in
            guard let self else { return }
            defer { if self.previewRequestID == requestID { self.previewTask = nil } }
            do {
                try Task.checkCancellation()
                let image: NSImage
                if let previewImageLoader {
                    image = try await previewImageLoader(requestedDisplayID)
                } else {
                    image = try await previewCaptureService.captureDisplayImage(displayID: requestedDisplayID)
                }
                try Task.checkCancellation()
                let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
                
                let scale = Self.previewScale(pixelWidth: cgImage?.width,
                                              targetWidth: requestedWidth ?? image.size.width)
                
                await MainActor.run {
                    guard self.previewRequestID == requestID else { return }
                    self.viewModel.updatePreviewImage(cgImage, scale: scale)
                    self.pushCrosshairCursor()
                    NSApp.activate(ignoringOtherApps: true)
                    self.window?.makeKeyAndOrderFront(nil)
                }
            } catch {
                await MainActor.run {
                    guard self.previewRequestID == requestID else { return }
                    self.failPreview(error)
                }
            }
        }
    }
    
    deinit {
        print("OverlayWindowController deinit - Memory Released")
    }
}

private final class LongCaptureGuideOverlay {
    private let viewModel: OverlayViewModel
    private let region: LongCaptureRegion
    private let onFinish: (Bool) -> Void
    private let onCancel: () -> Void
    private var dimmingWindows: [NSWindow] = []
    private var borderWindows: [NSWindow] = []
    private var statusWindow: NSWindow?
    
    init(
        viewModel: OverlayViewModel,
        region: LongCaptureRegion,
        onFinish: @escaping (Bool) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.viewModel = viewModel
        self.region = region
        self.onFinish = onFinish
        self.onCancel = onCancel
    }
    
    func show() {
        close()
        dimmingWindows = makeDimmingWindows(for: region.screenRect, in: region.screenFrame)
        dimmingWindows.forEach { $0.orderFrontRegardless() }
        borderWindows = makeBorderWindows(for: region.screenRect)
        borderWindows.forEach { $0.orderFrontRegardless() }
        let statusWindow = makeStatusWindow()
        statusWindow.orderFrontRegardless()
        self.statusWindow = statusWindow
    }
    
    func close() {
        dimmingWindows.forEach { window in
            window.orderOut(nil)
            window.contentViewController = nil
        }
        dimmingWindows.removeAll()
        borderWindows.forEach { window in
            window.orderOut(nil)
            window.contentViewController = nil
        }
        borderWindows.removeAll()
        statusWindow?.orderOut(nil)
        statusWindow?.contentViewController = nil
        statusWindow = nil
    }
    
    private func makeDimmingWindows(for rect: CGRect, in screenFrame: CGRect) -> [NSWindow] {
        let frames = [
            CGRect(
                x: screenFrame.minX,
                y: rect.maxY,
                width: screenFrame.width,
                height: max(0, screenFrame.maxY - rect.maxY)
            ),
            CGRect(
                x: screenFrame.minX,
                y: screenFrame.minY,
                width: screenFrame.width,
                height: max(0, rect.minY - screenFrame.minY)
            ),
            CGRect(
                x: screenFrame.minX,
                y: rect.minY,
                width: max(0, rect.minX - screenFrame.minX),
                height: rect.height
            ),
            CGRect(
                x: rect.maxX,
                y: rect.minY,
                width: max(0, screenFrame.maxX - rect.maxX),
                height: rect.height
            )
        ]
        return frames
            .filter { $0.width > 0 && $0.height > 0 }
            .map(makeDimmingWindow(frame:))
    }
    
    private func makeDimmingWindow(frame: CGRect) -> NSWindow {
        let window = LongCaptureBorderWindow(
            contentRect: frame.integral,
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        window.backgroundColor = NSColor.black.withAlphaComponent(0.28)
        window.isOpaque = false
        window.hasShadow = false
        window.level = .screenSaver
        window.ignoresMouseEvents = true
        // SCK excludes our application from the long-capture stream. Keep the
        // guide UI readable so remote desktops can display it to the user.
        window.sharingType = .readOnly
        window.collectionBehavior = captureOverlayCollectionBehavior
        return window
    }
    
    private func makeBorderWindows(for rect: CGRect) -> [NSWindow] {
        let thickness: CGFloat = 2
        let frames = [
            CGRect(x: rect.minX, y: rect.maxY - thickness, width: rect.width, height: thickness),
            CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: thickness),
            CGRect(x: rect.minX, y: rect.minY, width: thickness, height: rect.height),
            CGRect(x: rect.maxX - thickness, y: rect.minY, width: thickness, height: rect.height)
        ]
        return frames
            .filter { $0.width > 0 && $0.height > 0 }
            .map(makeBorderWindow(frame:))
    }
    
    private func makeBorderWindow(frame: CGRect) -> NSWindow {
        let window = LongCaptureBorderWindow(
            contentRect: frame.integral,
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        window.backgroundColor = NSColor.white.withAlphaComponent(0.95)
        window.isOpaque = false
        window.hasShadow = true
        window.level = .screenSaver
        window.ignoresMouseEvents = true
        // SCK excludes our application from the long-capture stream. Keep the
        // guide UI readable so remote desktops can display it to the user.
        window.sharingType = .readOnly
        window.collectionBehavior = captureOverlayCollectionBehavior
        return window
    }
    
    private func makeStatusWindow() -> NSWindow {
        let statusSize = NSSize(width: 320, height: 42)
        let frame = statusFrame(size: statusSize)
        let window = LongCaptureStatusWindow(
            contentRect: frame.integral,
            styleMask: [.borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.backgroundColor = .clear
        window.isOpaque = false
        window.hasShadow = false
        window.level = .screenSaver
        // SCK excludes our application from the long-capture stream. Keep the
        // guide UI readable so remote desktops can display it to the user.
        window.sharingType = .readOnly
        window.collectionBehavior = captureOverlayCollectionBehavior
        window.contentViewController = NSHostingController(
            rootView: LongCaptureFloatingStatusView(
                viewModel: viewModel,
                onFinish: onFinish,
                onCancel: onCancel
            )
        )
        return window
    }
    
    private func statusFrame(size: NSSize) -> CGRect {
        let horizontalMargin: CGFloat = 12
        let verticalMargin: CGFloat = 12
        let preferredOriginY = region.screenRect.maxY + verticalMargin
        let hasSpaceAbove = preferredOriginY + size.height <= region.screenFrame.maxY - verticalMargin
        let originY = hasSpaceAbove
            ? preferredOriginY
            : max(region.screenRect.minY - size.height - verticalMargin, region.screenFrame.minY + verticalMargin)
        let originX = min(
            max(region.screenRect.midX - size.width / 2, region.screenFrame.minX + horizontalMargin),
            region.screenFrame.maxX - size.width - horizontalMargin
        )
        return CGRect(origin: CGPoint(x: originX, y: originY), size: size)
    }
}

private final class LongCaptureBorderWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class LongCaptureStatusWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

private struct LongCaptureFloatingStatusView: View {
    @ObservedObject var viewModel: OverlayViewModel
    let onFinish: (Bool) -> Void
    let onCancel: () -> Void
    
    var body: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(Color.blue)
                .frame(width: 8, height: 8)
            Text(viewModel.longCaptureStatusText)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(.white.opacity(0.92))
                .lineLimit(1)
            Spacer(minLength: 4)
            Button("取消") {
                onCancel()
            }
            .buttonStyle(LongCaptureStatusButtonStyle())
            if viewModel.longCaptureOffersRestart {
                Button("从这里重截") { onFinish(true) }
                    .buttonStyle(LongCaptureStatusButtonStyle())
                    .help("保留选区，放弃本次内容，从当前画面重新开始")
            }
            Button("完成") {
                onFinish(false)
            }
            .buttonStyle(LongCaptureStatusButtonStyle(primary: true))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frame(width: 320, height: 42)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(Color.black.opacity(0.78))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .stroke(Color.white.opacity(0.12), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.22), radius: 14, x: 0, y: 5)
    }
}

private struct LongCaptureStatusButtonStyle: ButtonStyle {
    var primary = false
    
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11, weight: .semibold))
            .foregroundColor(primary ? .black : .white.opacity(0.92))
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(
                Capsule(style: .continuous)
                    .fill(primary ? Color.white.opacity(configuration.isPressed ? 0.78 : 0.92) : Color.white.opacity(configuration.isPressed ? 0.10 : 0.16))
            )
    }
}
