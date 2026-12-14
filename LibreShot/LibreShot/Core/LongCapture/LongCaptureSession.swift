import AppKit
import Combine
import SwiftUI

/// A finish attempt stops and drains frame delivery before it returns or throws.
nonisolated protocol LongCaptureFrameSource: AnyObject, Sendable {
    var isRunning: Bool { get }
    func start(region: LongCaptureRegion, onFrame: @escaping (LongCaptureFrame) -> Void) async throws
    func pause()
    func resume()
    func finishFrame() async throws -> LongCaptureFrame?
    func stop() async
}

final class LongCaptureSession: ObservableObject {
    enum FinishResult {
        case completed(NSImage)
        case resumedCapture
    }

    @Published private(set) var status: LongCaptureStatus = .idle
    @Published private(set) var progress = LongCaptureProgress(acceptedFrameCount: 0, appendedPixelHeight: 0)
    
    private let region: LongCaptureRegion
    private let captureService: any LongCaptureFrameSource
    private var frames: LongCaptureFrameAccumulator?
    private let diagnosticTrace: LongCaptureTrace
    private var isStarted = false
    private let progressLock = NSLock()
    private var latestProgress: LongCaptureProgress?
    private var progressPublicationQueued = false
    // Owned by the output queue until finish drains it. UI delivery is coalesced separately.
    private var lastObservedProgress: LongCaptureProgress?
    private var awaitingRangeConfirmation = false
    #if DEBUG
    private var lastReportedFrameCount = 0
    #endif
    
    init(region: LongCaptureRegion, initialImage: CGImage, frameSource: (any LongCaptureFrameSource)? = nil) throws {
        self.region = region
        let trace = LongCaptureTrace()
        diagnosticTrace = trace
        captureService = frameSource ?? LongCaptureStreamService(trace: trace)
        let accumulator = LongCaptureFrameAccumulator(trace: trace)
        progress = try accumulator.seed(image: initialImage)
        frames = accumulator
    }
    
    func start() async throws {
        try Task.checkCancellation()
        guard !isStarted else { return }
        #if DEBUG
        MemoryTrace.mark("long_stream_starting")
        #endif
        isStarted = true
        await MainActor.run {
            self.status = .capturing
        }
        do {
            try await startStream()
        } catch {
            await MainActor.run {
                self.isStarted = false
                self.status = error is CancellationError ? .cancelled : .failed(error.localizedDescription)
            }
            throw error
        }
        #if DEBUG
        MemoryTrace.mark("long_stream_started")
        #endif
    }
    
    func pause() async {
        captureService.pause()
        await MainActor.run {
            self.status = .paused
        }
    }
    
    func resume() async {
        captureService.resume()
        await MainActor.run {
            self.status = .capturing
        }
    }
    
    func finish(restartFromHere: Bool = false) async throws -> FinishResult {
        let finishStart = diagnosticTrace.startTime()
        // Frame state still belongs to outputQueue until stop has drained it.
        diagnosticTrace.event("event=finish-requested selectionRect=\(LongCaptureTrace.rect(region.selectionRect))")
        #if DEBUG
        MemoryTrace.mark("long_finish_started")
        #endif
        await MainActor.run {
            self.status = .finishing
        }
        let image: NSImage
        do {
            let finalFrame = try await captureService.finishFrame()
            try Task.checkCancellation()
            #if DEBUG
            MemoryTrace.mark("long_stream_stopped")
            #endif
            guard let frames else { throw LongCaptureError.noStableFrame }
            // Only the dedicated restart button may replace a document. A
            // repeated Return always tries to finish the original selection.
            if restartFromHere {
                guard let finalFrame else { throw LongCaptureError.unstableFinish }
                let replacement = LongCaptureFrameAccumulator(trace: diagnosticTrace)
                let baseline = try replacement.seed(image: finalFrame.image)
                self.frames = replacement
                awaitingRangeConfirmation = false
                lastObservedProgress = baseline
                try await resumeCapture()
                return .resumedCapture
            }
            if let finalFrame {
                let finalProgress = frames.process(frame: finalFrame, settled: true)
                if let finalProgress { record(finalProgress) }
                diagnosticTrace.event("event=finish-final-observation ts=\(finalFrame.timestamp) unmatched=\(finalProgress?.warning != nil) height=\(finalProgress?.appendedPixelHeight ?? 0)")
            }
            image = try frames.renderFinalImage(allowUnverifiedRange: awaitingRangeConfirmation)
            try Task.checkCancellation()
        } catch {
            diagnosticTrace.event("event=finish-ended outcome=\(LongCaptureTrace.errorLabel(error)) elapsedMs=\(diagnosticTrace.elapsed(since: finishStart))")
            var terminalError = error
            if let frames, let warning = Self.retryWarning(for: error, independentScroll: frames.independentScrollWarning), !Task.isCancelled {
                do {
                    if case LongCaptureError.incompleteCapture = error, frames.requiresRangeConfirmation {
                        awaitingRangeConfirmation = true
                        let pixels = frames.pendingUpperPixels
                        let message = pixels > 0
                            ? "再按完成将略过顶部 \(pixels) px"
                            : "可能漏截，再按完成仅保存已接部分"
                        try await resumeCapture(notice: message)
                    } else {
                        awaitingRangeConfirmation = false
                        try await resumeCapture(notice: warning,
                            offersRestart: error as? LongCaptureError == .incompleteCapture && frames.independentScrollWarning == nil)
                    }
                    return .resumedCapture
                } catch {
                    terminalError = error
                    diagnosticTrace.event("event=finish-recovery-failed outcome=\(LongCaptureTrace.errorLabel(error))")
                }
            }
            await captureService.stop()
            frames = nil
            let status: LongCaptureStatus = terminalError is CancellationError || Task.isCancelled
                ? .cancelled : .failed(terminalError.localizedDescription)
            await MainActor.run { self.status = status }
            throw terminalError
        }
        // stop() has drained the output queue. Drop raw frames, stored strips and
        // session temporary files before handing the sole output bitmap to UI.
        frames = nil
        #if DEBUG
        MemoryTrace.mark("long_image_rendered")
        #endif
        if image.size.width > 0 {
            image.size = NSSize(width: region.selectionRect.width,
                                height: image.size.height * region.selectionRect.width / image.size.width)
        }
        diagnosticTrace.event("event=finish-ended outcome=success logicalSize=\(image.size.width)x\(image.size.height) elapsedMs=\(diagnosticTrace.elapsed(since: finishStart))")
        await MainActor.run {
            self.status = .completed
        }
        #if DEBUG
        MemoryTrace.mark("long_finish_completed")
        #endif
        return .completed(image)
    }

    private func startStream() async throws {
        try await captureService.start(region: region) { [weak self] frame in
            self?.handle(frame: frame)
        }
    }

    private static func retryWarning(for error: Error, independentScroll: String?) -> String? {
        switch error {
        case LongCaptureError.incompleteCapture:
            return independentScroll ?? "长图不完整"
        case LongCaptureError.unstableFinish:
            return "请等画面稳定后再完成"
        default:
            return nil
        }
    }

    private func resumeCapture(notice: String? = nil, offersRestart: Bool = false) async throws {
        // finishFrame has drained the old stream. Publish the latest confirmed
        // height and skip queued progress from that stream before reopening it.
        let previousProgress = lastObservedProgress
        await MainActor.run {
            self.progressLock.withLock { self.latestProgress = nil }
            var retryProgress = previousProgress ?? self.progress
            retryProgress.notice = notice
            retryProgress.offersRestart = offersRestart
            self.progress = retryProgress
            self.status = .capturing
        }
        try Task.checkCancellation()
        try await startStream()
        try Task.checkCancellation()
        diagnosticTrace.event("event=finish-recovery-resumed")
    }
    
    func cancel() async {
        let cancelStart = diagnosticTrace.startTime()
        diagnosticTrace.event("event=cancel-requested")
        await captureService.stop()
        frames = nil
        diagnosticTrace.event("event=cancel-ended elapsedMs=\(diagnosticTrace.elapsed(since: cancelStart))")
        await MainActor.run {
            self.status = .cancelled
        }
    }
    
    private func record(_ progress: LongCaptureProgress) {
        if progress.warning != nil || progress.appendedPixelHeight != lastObservedProgress?.appendedPixelHeight
            || progress.pendingUpperPixels != lastObservedProgress?.pendingUpperPixels {
            awaitingRangeConfirmation = false
        }
        lastObservedProgress = progress
    }

    private func handle(frame: LongCaptureFrame) {
        guard captureService.isRunning else { return }
        guard let progress = frames?.process(frame: frame), progress != lastObservedProgress else { return }
        record(progress)
        #if DEBUG
        if progress.acceptedFrameCount > lastReportedFrameCount {
            lastReportedFrameCount = progress.acceptedFrameCount
            if progress.acceptedFrameCount == 1 { MemoryTrace.mark("long_first_frame") }
            if progress.acceptedFrameCount == 10 { MemoryTrace.mark("long_tenth_frame") }
        }
        #endif
        publish(progress)
    }

    private func publish(_ progress: LongCaptureProgress) {
        progressLock.lock()
        latestProgress = progress
        let shouldSchedule = !progressPublicationQueued
        progressPublicationQueued = true
        progressLock.unlock()
        guard shouldSchedule else { return }
        // At most one UI publication waits for MainActor, even when capture is
        // producing frames while the editor/menu temporarily blocks the UI.
        Task { @MainActor [weak self] in
            guard let self, let progress = self.takeLatestProgress(), self.status == .capturing else { return }
            self.progress = progress
        }
    }

    private func takeLatestProgress() -> LongCaptureProgress? {
        progressLock.lock()
        defer { progressLock.unlock() }
        progressPublicationQueued = false
        defer { latestProgress = nil }
        return latestProgress
    }
}
