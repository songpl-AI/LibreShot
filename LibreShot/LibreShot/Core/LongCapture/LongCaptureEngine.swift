import AppKit
import OSLog
import CryptoKit

/// Owns the accepted-frame baseline and completion validation on the capture queue.
/// An unmatched final frame must not turn into a successful one-screen "long" image.
enum LongCaptureConnectionState {
    case empty
    case atFrontier
    case revisiting
    case pendingUpperMargin
    case unresolved(LongCaptureError)
}

final class LongCaptureFrameAccumulator {
    private let deduplicator = LongCaptureFrameDeduplicator()
    private var stitcher: LongCaptureStitcher
    private let limits: LongCaptureLimits
    private var fixedIndex: LongCaptureMotionEvidence.NavigationIndex?
    private let diagnosticTrace: LongCaptureTrace
    private(set) var connection: LongCaptureConnectionState = .empty
    private var hasUnmatchedFrame: Bool {
        if case .unresolved = connection { return true }
        return false
    }
    // Returning to a known position proves connectivity here, but says nothing
    // about the extent reached during an unmatched jump. Never retain gap frames.
    var requiresRangeConfirmation: Bool {
        !hasUnmatchedFrame && (stitcher.hasUnverifiedViews || pendingUpperPixels > 0)
    }
    var pendingUpperPixels: Int { stitcher.pendingUpperPixels }
    private var frameSequence = 0
    private var previousTimestamp: CFTimeInterval?
    /// Per-frame matcher traces are opt-in because formatting/logging on the
    /// serial ScreenCaptureKit output queue can perturb capture timing.
    private let traceEnabled = ProcessInfo.processInfo.environment["LIBRESHOT_LONG_CAPTURE_TRACE"] == "1"
    private let logger = Logger(subsystem: "com.allensong.LibreShot", category: "LongCapture")

    init(trace: LongCaptureTrace = LongCaptureTrace(), limits: LongCaptureLimits = LongCaptureLimits()) {
        diagnosticTrace = trace
        self.limits = limits
        stitcher = LongCaptureStitcher(trace: trace, limits: limits)
    }

    /// Commit the frozen selection before input is returned to the source app.
    /// This is a real preview image, not a fabricated stream observation.
    func seed(image: CGImage) throws -> LongCaptureProgress {
        guard case .empty = connection else { throw LongCaptureError.noStableFrame }
        let image = LongCaptureMotionEvidence.removingScrollbar(from: image, maximumBytes: limits.maximumFrameBytes)
        let result = stitcher.append(image: image)
        guard result.accepted else {
            connection = .unresolved(stitcher.lastFailure ?? .noStableFrame)
            throw stitcher.lastFailure ?? LongCaptureError.noStableFrame
        }
        deduplicator.markAccepted(image: image)
        connection = .atFrontier
        diagnosticTrace.event("event=initial-preview-committed width=\(image.width) height=\(image.height)")
        return LongCaptureProgress(acceptedFrameCount: stitcher.acceptedFrameCount,
                                   appendedPixelHeight: stitcher.totalPixelHeight)
    }

    /// Keep the seed intact until two views prove a fixed overlay. Stage the
    /// replacement separately so an ambiguous seam or failed write cannot
    /// modify the original image, clear a gap or move the deduplication baseline.
    private func append(_ frame: LongCaptureFrame, settled: Bool) -> LongCaptureAppendResult {
        if fixedIndex == nil, stitcher.acceptedFrameCount == 1, !requiresRangeConfirmation,
           !hasUnmatchedFrame, let seed = deduplicator.acceptedImage,
           seed.width == frame.image.width, seed.height == frame.image.height,
           let index = LongCaptureMotionEvidence.navigationIndex(in: seed),
           LongCaptureMotionEvidence.navigationIndex(in: frame.image) == index {
            let first = LongCaptureMotionEvidence.removingScrollbar(from: seed, maximumBytes: limits.maximumFrameBytes,
                                                                    fixedIndex: index)
            let next = LongCaptureMotionEvidence.removingScrollbar(from: frame.image, maximumBytes: limits.maximumFrameBytes,
                                                                   fixedIndex: index)
            let candidate = LongCaptureStitcher(trace: diagnosticTrace, limits: limits)
            if first !== seed, next !== frame.image, candidate.append(image: first).accepted {
                let motion = candidate.append(image: next, settled: settled)
                if motion.accepted, index.conflictsWithTranslation(motion.appendedPixelHeight, height: first.height) {
                    fixedIndex = index
                    stitcher = candidate
                    deduplicator.markAccepted(image: motion.isRevisit ? first : next)
                    return motion
                }
            }
        }
        let result = stitcher.append(frame: frame, settled: settled)
        // Revisits must not move the forward matching baseline.
        if result.accepted, !result.isRevisit, result.appendedPixelHeight > 0 { deduplicator.markAccepted(frame) }
        return result
    }

    func process(frame: LongCaptureFrame, settled: Bool = false) -> LongCaptureProgress? {
        let processingStart = CFAbsoluteTimeGetCurrent()
        let frame = LongCaptureFrame(
            image: LongCaptureMotionEvidence.removingScrollbar(from: frame.image, maximumBytes: limits.maximumFrameBytes,
                                                              fixedIndex: fixedIndex),
            timestamp: frame.timestamp)
        frameSequence += 1
        let sequence = frameSequence
        let timestampDelta = previousTimestamp.map { frame.timestamp - $0 }
        previousTimestamp = frame.timestamp
        let wasUnmatched = hasUnmatchedFrame
        let wasPending = pendingUpperPixels > 0
        switch deduplicator.process(frame: frame) {
        case .ignore:
            // Returning to the last accepted position clears the retry warning.
            connection = .atFrontier
            stitcher.restoreFrontier()
            guard wasUnmatched || wasPending else {
                if traceEnabled {
                    let elapsed = (CFAbsoluteTimeGetCurrent() - processingStart) * 1000
                    logger.notice("Long capture frame=\(sequence) ts=\(String(format: "%.3f", frame.timestamp), privacy: .public) delta=\(timestampDelta.map { String(format: "%.3f", $0) } ?? "-", privacy: .public) decision=ignore accepted=\(self.stitcher.acceptedFrameCount) height=\(self.stitcher.totalPixelHeight) elapsedMs=\(String(format: "%.2f", elapsed), privacy: .public) reason=deduplicated")
                }
                return nil
            }
            if traceEnabled {
                let elapsed = (CFAbsoluteTimeGetCurrent() - processingStart) * 1000
                logger.notice("Long capture frame=\(sequence) ts=\(String(format: "%.3f", frame.timestamp), privacy: .public) delta=\(timestampDelta.map { String(format: "%.3f", $0) } ?? "-", privacy: .public) decision=ignore accepted=\(self.stitcher.acceptedFrameCount) height=\(self.stitcher.totalPixelHeight) elapsedMs=\(String(format: "%.2f", elapsed), privacy: .public) reason=retry-frontier")
            }
        case .accept:
            let result = append(frame, settled: settled)
            if pendingUpperPixels > 0 {
                connection = .pendingUpperMargin
            } else if result.accepted {
                connection = result.isRevisit ? .revisiting : .atFrontier
            } else {
                connection = .unresolved(stitcher.lastFailure ?? .incompleteCapture)
            }
            if traceEnabled {
                let elapsed = (CFAbsoluteTimeGetCurrent() - processingStart) * 1000
                logger.notice("Long capture frame=\(sequence) ts=\(String(format: "%.3f", frame.timestamp), privacy: .public) delta=\(timestampDelta.map { String(format: "%.3f", $0) } ?? "-", privacy: .public) accepted=\(result.accepted) appended=\(result.appendedPixelHeight) totalAccepted=\(self.stitcher.acceptedFrameCount) height=\(self.stitcher.totalPixelHeight) elapsedMs=\(String(format: "%.2f", elapsed), privacy: .public) match={\(self.stitcher.lastAppendDiagnostics.traceSummary, privacy: .public)}")
            }
        }
        if hasUnmatchedFrame != wasUnmatched {
            // Record the transition, not just the eventual Finish attempt.
            // These diagnostics contain dimensions and scores only, no pixels.
            let reason = hasUnmatchedFrame ? stitcher.lastAppendDiagnostics.summary : "recovered"
            let delta = timestampDelta.map { String(format: "%.0f", $0 * 1000) } ?? "first"
            logger.notice("Long capture unmatched=\(self.hasUnmatchedFrame) sequence=\(sequence) deltaMs=\(delta, privacy: .public) accepted=\(self.stitcher.acceptedFrameCount) height=\(self.stitcher.totalPixelHeight) frame=\(frame.image.width)x\(frame.image.height) match={\(reason, privacy: .public)}")
        }
        let warning: String?
        if !hasUnmatchedFrame { warning = nil }
        else if stitcher.lastFailure == .incompleteCapture {
            warning = independentScrollWarning ?? LongCaptureError.incompleteCapture.localizedDescription
        } else { warning = stitcher.lastFailure?.localizedDescription }
        return LongCaptureProgress(acceptedFrameCount: stitcher.acceptedFrameCount,
                                   appendedPixelHeight: stitcher.totalPixelHeight, warning: warning,
                                   pendingUpperPixels: pendingUpperPixels,
                                   notice: stitcher.lastFailure == .incompleteCapture ? nil : warning)
    }

    var independentScrollWarning: String? {
        guard hasUnmatchedFrame, stitcher.lastAppendDiagnostics.outcome == "independent-scroll" else { return nil }
        return "多栏独立滚动，请只选其中一栏"
    }

    func renderFinalImage(allowUnverifiedRange: Bool = false) throws -> NSImage {
        let renderStart = diagnosticTrace.startTime()
        var outcome = "no-stable-frame"
        diagnosticTrace.event("event=render-validation-start accepted=\(stitcher.acceptedFrameCount) height=\(stitcher.totalPixelHeight) unmatched=\(hasUnmatchedFrame)")
        defer {
            diagnosticTrace.event("event=render-validation-ended outcome=\(outcome) elapsedMs=\(diagnosticTrace.elapsed(since: renderStart))")
        }
        guard !hasUnmatchedFrame else {
            outcome = "incomplete-capture"
            logger.error("Long capture final incomplete accepted=\(self.stitcher.acceptedFrameCount), height=\(self.stitcher.totalPixelHeight), lastMatch={\(self.stitcher.lastAppendDiagnostics.summary, privacy: .public)}")
            throw stitcher.lastFailure ?? LongCaptureError.incompleteCapture
        }
        guard !requiresRangeConfirmation || allowUnverifiedRange else {
            outcome = "unverified-range"
            throw LongCaptureError.incompleteCapture
        }
        let image = try stitcher.renderValidatedImage(allowPendingUpperMargin: allowUnverifiedRange)
        outcome = "success"
        return image
    }
}

enum LongCaptureFrameDecision {
    case ignore
    case accept(LongCaptureFrame)
}

final class LongCaptureFrameDeduplicator {
    fileprivate private(set) var acceptedImage: CGImage?

    func process(frame: LongCaptureFrame) -> LongCaptureFrameDecision {
        // Repeated Finder rows may differ only in a few number glyphs. A thumbnail
        // tolerance can discard real motion and leave the next frame without overlap.
        if let acceptedImage, Self.samePixels(acceptedImage, frame.image) { return .ignore }
        return .accept(frame)
    }

    /// Failed matches remain retryable and never become the deduplication baseline.
    func markAccepted(_ frame: LongCaptureFrame) {
        markAccepted(image: frame.image)
    }

    func markAccepted(image: CGImage) { acceptedImage = image }

    /// Only for the quiet timer. A flashing control must not prevent a
    /// settled body from reaching the stricter final seam validation.
    nonisolated static func samePosition(_ a: CGImage, _ b: CGImage) -> Bool {
        if samePixels(a, b) { return true }
        return compareRows(a, b, inset: min(320, a.height / 4))
    }

    nonisolated static func samePixels(_ a: CGImage, _ b: CGImage) -> Bool {
        compareRows(a, b, inset: 0)
    }

    private nonisolated static func compareRows(_ a: CGImage, _ b: CGImage, inset: Int) -> Bool {
        guard a.width == b.width, a.height == b.height,
              a.bitsPerComponent == b.bitsPerComponent, a.bitsPerPixel == b.bitsPerPixel,
              a.bitmapInfo == b.bitmapInfo, a.decode == nil, b.decode == nil,
              let ac = a.colorSpace, let bc = b.colorSpace, CFEqual(ac, bc),
              let ad = a.dataProvider?.data, let bd = b.dataProvider?.data,
              let ap = CFDataGetBytePtr(ad), let bp = CFDataGetBytePtr(bd) else { return false }
        defer { withExtendedLifetime(ad) {}; withExtendedLifetime(bd) {} }
        let rowBytes = (a.width * a.bitsPerPixel + 7) / 8
        guard rowBytes > 0, a.bytesPerRow >= rowBytes, b.bytesPerRow >= rowBytes,
              CFDataGetLength(ad) >= (a.height - 1) * a.bytesPerRow + rowBytes,
              CFDataGetLength(bd) >= (b.height - 1) * b.bytesPerRow + rowBytes else { return false }
        // Padding is not image content and may differ between capture buffers.
        var distinct = Set<Int>()
        var firstChange = a.height
        for y in inset..<(a.height - inset) {
            let row = ap + y * a.bytesPerRow
            if memcmp(row, bp + y * b.bytesPerRow, rowBytes) != 0 {
                firstChange = min(firstChange, y)
                guard inset > 0, y - firstChange < inset else { return false }
                continue
            }
            if inset > 0, distinct.count < 16 {
                var hash = Hasher()
                hash.combine(bytes: UnsafeRawBufferPointer(start: row, count: rowBytes))
                distinct.insert(hash.finalize())
            }
        }
        return inset == 0 || distinct.count >= 16
    }
}

/// A document advances only after a unique motion candidate, an independent
/// original-pixel seam check, and a successful strip transaction. The latest
/// observation is never promoted to the frontier merely because it repeats.
final class LongCaptureStitcher {
    private struct Revisit {
        let image: CGImage
        let documentOffset: Int
        let body: LongCaptureSeamVerifier.MovingBody
        var needsDocumentMatch = false
    }

    /// Only geometry is provisional. Never keep an extra stream buffer or
    /// change the document's fixed bars until a prefix has been committed.
    private struct UpperMargin {
        let growth: Int
        let header: Int
        let footer: Int
    }

    private let overlapMatcher = LongCaptureOverlapMatcher()
    private let document: LongCaptureDocumentStore
    private var upperImage: CGImage?
    private var pendingUpperMargin: UpperMargin?
    var pendingUpperPixels: Int { pendingUpperMargin?.growth ?? 0 }
    private var frontierImage: CGImage?
    private var revisit: Revisit?
    private var footerImage: CGImage?
    private var fixedFooterHeight: Int?
    private var viewportEdges: (top: Int, bottom: Int)?
    // Stable row coordinates relative to the selection, even after prepends.
    private var documentOrigin = 0
    // One alternative per row, bounded independently of document size.
    private let maximumRedrawRows = 4096
    private var observedRedraws: [Int: SHA256.Digest] = [:]
    private var initialFrameHeight = 0
    private(set) var totalPixelHeight = 0
    private(set) var acceptedFrameCount = 0
    private(set) var lastAppendDiagnostics = LongCaptureAppendDiagnostics()
    private(set) var lastFailure: LongCaptureError?
    // A digest is only used to retire a warning after a genuine, independently
    // verified extension. It never approves a seam or replaces pixel checks.
    private var unverifiedViews = Set<SHA256.Digest>()
    private var needsExplicitConfirmation = false
    var hasUnverifiedViews: Bool { needsExplicitConfirmation || !unverifiedViews.isEmpty }

    private func rememberUnverifiedView(_ image: CGImage) {
        guard !needsExplicitConfirmation else { return }
        guard let digest = Self.viewDigest(image) else {
            needsExplicitConfirmation = true
            return
        }
        unverifiedViews.insert(digest)
        if unverifiedViews.count > 16 {
            unverifiedViews.removeAll()
            needsExplicitConfirmation = true
        }
    }

    private static func viewDigest(_ image: CGImage) -> SHA256.Digest? {
        guard image.bitsPerPixel == 32, image.width <= Int.max / 4,
              image.bytesPerRow >= image.width * 4,
              let data = image.dataProvider?.data, let start = CFDataGetBytePtr(data),
              image.height <= CFDataGetLength(data) / image.bytesPerRow else { return nil }
        defer { withExtendedLifetime(data) {} }
        var hash = SHA256()
        for row in 0..<image.height {
            hash.update(bufferPointer: UnsafeRawBufferPointer(start: start + row * image.bytesPerRow,
                                                              count: image.width * 4))
        }
        return hash.finalize()
    }

    private let diagnosticTrace: LongCaptureTrace

    init(trace: LongCaptureTrace = LongCaptureTrace(), limits: LongCaptureLimits = LongCaptureLimits()) {
        diagnosticTrace = trace
        document = LongCaptureDocumentStore(limits: limits)
    }

    /// Exact return to the committed frontier is evidence of recovery; replaying
    /// an unmatched observation, including with a new timestamp, is not.
    func restoreFrontier() {
        revisit = nil
        pendingUpperMargin = nil
        lastFailure = nil
    }

    private func result(accepted: Bool, appendedPixelHeight: Int, outcome: String,
                        isRevisit: Bool = false, error: LongCaptureError? = nil,
                        margin: UpperMargin? = nil) -> LongCaptureAppendResult {
        pendingUpperMargin = margin
        lastFailure = accepted ? nil : (error ?? .incompleteCapture)
        lastAppendDiagnostics.outcome = outcome
        lastAppendDiagnostics.totalHeightAfter = totalPixelHeight
        lastAppendDiagnostics.segmentCount = document.count
        return LongCaptureAppendResult(accepted: accepted, appendedPixelHeight: appendedPixelHeight, isRevisit: isRevisit)
    }

    func append(frame: LongCaptureFrame, settled: Bool = false) -> LongCaptureAppendResult {
        let result = append(image: frame.image, settled: settled)
        if result.accepted, result.appendedPixelHeight > 0, !unverifiedViews.isEmpty,
           let digest = Self.viewDigest(frame.image) {
            unverifiedViews.remove(digest)
        }
        return result
    }

    func append(image: CGImage, settled: Bool = false) -> LongCaptureAppendResult {
        lastAppendDiagnostics = LongCaptureAppendDiagnostics()
        lastAppendDiagnostics.frameWidth = image.width
        lastAppendDiagnostics.frameHeight = image.height
        lastAppendDiagnostics.cachedFooterHeight = fixedFooterHeight
        lastAppendDiagnostics.totalHeightBefore = totalPixelHeight
        guard image.width > 0, image.width <= document.limits.maximumFrameBytes / 4,
              image.height > 0,
              image.height <= document.limits.maximumFrameBytes / (image.width * 4) else {
            return result(accepted: false, appendedPixelHeight: 0, outcome: "frame-limit", error: .resourceLimit)
        }
        if document.count == 0 {
            guard document.permits(width: image.width, height: image.height) else {
                return result(accepted: false, appendedPixelHeight: 0, outcome: "output-limit", error: .resourceLimit)
            }
            guard let first = LongCaptureDocumentStore.detached(image, maximumBytes: document.limits.maximumFrameBytes) else {
                return result(accepted: false, appendedPixelHeight: 0, outcome: "initial-copy-failed", error: .rendererFailed)
            }
            do { try document.append(first, at: 0) }
            catch { return storageFailure(error) }
            totalPixelHeight = image.height
            initialFrameHeight = image.height
            acceptedFrameCount = 1
            lastAppendDiagnostics.segmentYOffset = 0
            lastAppendDiagnostics.segmentWidth = first.width
            lastAppendDiagnostics.segmentHeight = first.height
            upperImage = LongCaptureImageSampling.copyPixels(of: image, maximumBytes: document.limits.maximumFrameBytes)
            frontierImage = image
            return result(accepted: true, appendedPixelHeight: image.height, outcome: "initial-frame")
        }
        guard let frontierImage else {
            return result(accepted: false, appendedPixelHeight: 0, outcome: "missing-previous-frame")
        }
        guard frontierImage.width == image.width, frontierImage.height == image.height else {
            return result(accepted: false, appendedPixelHeight: 0, outcome: "dimension-mismatch")
        }
        let frontierOffset = totalPixelHeight - initialFrameHeight
        let pair = LongCaptureMotionEvidence(previous: revisit?.image ?? frontierImage, current: image)
        let tracking = acceptedFrameCount > 1 && pendingUpperMargin == nil
        if let motion = pair.viewportMotion(edges: viewportEdges, tracking: tracking),
           (fixedFooterHeight ?? 0) == 0 || (motion.repaint != nil && motion.top + motion.bottom == 0) {
            let origin = revisit?.documentOffset ?? frontierOffset
            if revisit?.needsDocumentMatch == true {
                // A covered but obscured position is a motion reference only.
                // Validate the actual next image, never the obscured pixels.
                return trackViewport(image, from: origin, motion: motion, settled: settled)
            }
            let position = documentOrigin + origin + motion.shift
            if motion.shift == 0 {
                if let rows = motion.repaint { rememberRedraw(image, rows: rows, at: position) }
                // A verified redraw does not move a revisit to the bottom,
                // replace its clean baseline or clear an uncovered excursion.
                lastAppendDiagnostics.stationaryRedraw = true
                return result(accepted: true, appendedPixelHeight: 0, outcome: "same-position",
                              isRevisit: revisit != nil)
            }
            guard let aligned = pair.restoringOverlap(motion) else {
                return result(accepted: false, appendedPixelHeight: 0, outcome: "overlap-copy-failed",
                              error: .rendererFailed)
            }
            let appended: LongCaptureAppendResult
            if viewportEdges != nil || motion.top > 0 || motion.bottom > 0 {
                appended = trackViewport(aligned, from: origin, motion: motion, settled: settled)
            } else {
                appended = appendMotion(aligned, frontierImage: frontierImage, frontierOffset: frontierOffset,
                                        settled: settled)
            }
            if appended.accepted, let rows = motion.repaint {
                rememberRedraw(image, rows: rows, at: position)
            }
            return appended
        }
        if viewportEdges != nil {
            if let revisit, !revisit.needsDocumentMatch, LongCaptureFrameDeduplicator.samePixels(revisit.image, image) {
                return result(accepted: true, appendedPixelHeight: 0, outcome: "revisit-duplicate", isRevisit: true)
            }
            // A long, still provisional blank can leave too few rows for the
            // whole-viewport matcher. Follow the last known overlap only from
            // the committed top, then verify every surviving body row.
            if let margin = pendingUpperMargin, (revisit?.documentOffset ?? frontierOffset) == 0,
               let growth = continuedGrowth(from: revisit?.image ?? frontierImage, to: image, margin: margin),
               growth > 0, growth + margin.header + margin.footer + 32 <= image.height,
               firstDifference(image, offset: -growth,
                   rows: (growth + margin.header)..<(image.height - margin.footer), revisit: false) == -1 {
                let motion = LongCaptureMotionEvidence.ViewportMotion(shift: -growth,
                    top: margin.header, bottom: margin.footer)
                return trackViewport(image, from: 0, motion: motion, settled: settled)
            }
            if pair.hasWidespreadChange { rememberUnverifiedView(image) }
            return result(accepted: false, appendedPixelHeight: 0, outcome: "viewport-unmatched")
        }
        return appendMotion(image, frontierImage: frontierImage, frontierOffset: frontierOffset,
                            settled: settled, evidence: revisit == nil ? pair : nil)
    }

    private func appendMotion(_ image: CGImage, frontierImage: CGImage, frontierOffset: Int,
                              settled: Bool, evidence existing: LongCaptureMotionEvidence? = nil) -> LongCaptureAppendResult {
        let evidence = existing ?? LongCaptureMotionEvidence(previous: frontierImage, current: image)
        var requiredAppendHeight: Int?
        if let revisit {
            if LongCaptureFrameDeduplicator.samePixels(frontierImage, image) {
                restoreFrontier()
                return result(accepted: true, appendedPixelHeight: 0, outcome: "retry-frontier")
            }
            if LongCaptureFrameDeduplicator.samePixels(revisit.image, image) {
                return result(accepted: true, appendedPixelHeight: 0, outcome: "revisit-duplicate", isRevisit: true)
            }
            if let motion = verifiedRevisitMotion(from: revisit.image, to: image) {
                let offset = revisit.documentOffset + motion.shift
                if offset <= frontierOffset {
                    let body = revisit.body.including(motion.body)
                    if offset < 0 {
                        return extendTop(image, by: -offset, fromTop: revisit.documentOffset == 0,
                                         body: motion.body, footer: fixedFooterHeight ?? 0, settled: settled)
                    }
                    guard matchesDocument(image, at: offset, body: body) else {
                        return result(accepted: false, appendedPixelHeight: 0, outcome: "revisit-document-mismatch")
                    }
                    if offset == frontierOffset {
                        restoreFrontier()
                        return result(accepted: true, appendedPixelHeight: 0, outcome: "retry-frontier")
                    }
                    self.revisit = Revisit(image: image, documentOffset: offset, body: body)
                    return result(accepted: true, appendedPixelHeight: 0, outcome: "covered-revisit", isRevisit: true)
                }
                // Both observations must agree on where new content begins.
                requiredAppendHeight = offset - frontierOffset
            }
        }
        let (forward, reverse, forwardDiagnostics, reverseDiagnostics) = matchDirections(
            from: frontierImage, to: image, evidence: evidence, footer: fixedFooterHeight ?? 0)
        lastAppendDiagnostics.forward = forwardDiagnostics
        lastAppendDiagnostics.reverse = reverseDiagnostics
        // With no proposed translation the frames remain disconnected. Searching
        // for a second motion in every column cannot reconnect a missing screen.
        defer {
            if lastFailure == .incompleteCapture, forward != nil || reverse != nil, evidence.hasConflictingScroll {
                lastAppendDiagnostics.outcome = "independent-scroll"
            }
        }
        if let requiredAppendHeight, forward.map({ image.height - $0.overlapHeight }) != requiredAppendHeight {
            return result(accepted: false, appendedPixelHeight: 0, outcome: "revisit-frontier-mismatch")
        }
        if forward == nil, reverse == nil {
            if let continuation = continueUpperMargin(image, settled: settled) { return continuation }
            let stationary = overlapMatcher.isStationaryRedraw(previous: frontierImage, current: image)
            lastAppendDiagnostics.stationary = overlapMatcher.lastStationaryDiagnostics
            diagnosticTrace.event("event=stationary-proof accepted=\(stationary) details={\(overlapMatcher.lastStationaryDiagnostics.traceSummary)}")
            if stationary {
                restoreFrontier()
                lastAppendDiagnostics.stationaryRedraw = true
                return result(accepted: true, appendedPixelHeight: 0, outcome: "stationary-redraw")
            }
        }
        if let forward, let reverse, abs(forward.confidence - reverse.confidence) < 0.025 {
            return result(accepted: false, appendedPixelHeight: 0, outcome: "ambiguous-direction")
        }
        if let reverse, reverse.confidence > (forward?.confidence ?? -.infinity) {
            let distance = image.height - reverse.overlapHeight
            guard requiredAppendHeight == nil,
                  hasMatchingFooter(frontierImage, image) else {
                return result(accepted: false, appendedPixelHeight: 0, outcome: "reverse-outside-frontier")
            }
            var footer = fixedFooterHeight ?? 0
            let start = lastAppendDiagnostics.reverse?.rowTop
            var proof = evidence.movingBody(match: reverse, reversed: true, footerHeight: footer,
                bodyStart: start)
            if proof == nil, fixedFooterHeight == nil, reverse.footerHeight > 0,
               LongCaptureSeamVerifier.sameSuffix(previous: frontierImage, current: image, height: reverse.footerHeight) {
                footer = reverse.footerHeight
                proof = evidence.movingBody(match: reverse, reversed: true, footerHeight: footer, bodyStart: start)
            }
            guard let body = proof else {
                return result(accepted: false, appendedPixelHeight: 0, outcome: "reverse-seam-rejected")
            }
            let offset = frontierOffset - distance
            if offset < 0 {
                return extendTop(image, by: -offset, fromTop: frontierOffset == 0, body: body,
                                 footer: footer, settled: settled)
            }
            // A shallow revisit can already finish on evidence from the frontier.
            // Tracking it farther requires independent proof against the document.
            if matchesDocument(image, at: offset, body: body) {
                revisit = Revisit(image: image, documentOffset: offset, body: body)
            } else {
                revisit = nil
            }
            return result(accepted: true, appendedPixelHeight: 0, outcome: "reverse-revisit", isRevisit: true)
        }
        guard let match = forward else {
            // Only a widespread change with no plausible displacement should
            // prompt after recovery. A local repaint stays retryable as usual.
            if !needsExplicitConfirmation, forwardDiagnostics.height > 0,
               forwardDiagnostics.changingRows * 3 >= forwardDiagnostics.height,
               forwardDiagnostics.changingColumns * 3 >= forwardDiagnostics.width,
               !evidence.resemblesSubpixelBounce {
                rememberUnverifiedView(image)
            }
            return result(accepted: false, appendedPixelHeight: 0, outcome: "forward-unmatched")
        }
        let appendHeight = image.height - match.overlapHeight
        guard appendHeight >= 1 else {
            return result(accepted: false, appendedPixelHeight: 0, outcome: "empty-forward-append")
        }
        // A stable blank suffix is only a proposal. First verify the complete
        // moving body: if it connects, no pixels need to be trimmed at all.
        // Once a real fixed bar is committed, every subsequent frame must prove
        // that same geometry; a changing bar may not be hidden in the output.
        let footerHeight: Int
        if let fixedFooterHeight, fixedFooterHeight > 0 {
            guard (match.footerHeight == 0 || match.footerHeight == fixedFooterHeight),
                  LongCaptureSeamVerifier.sameSuffix(previous: frontierImage, current: image,
                                                     height: fixedFooterHeight),
                  evidence.movingBody(match: match, footerHeight: fixedFooterHeight, bodyStart: forwardDiagnostics.rowTop) != nil else {
                return result(accepted: false, appendedPixelHeight: 0, outcome: "footer-geometry-changed")
            }
            footerHeight = fixedFooterHeight
        } else if evidence.movingBody(match: match, footerHeight: 0, allowRedraw: match.footerHeight == 0,
                                      bodyStart: forwardDiagnostics.rowTop) != nil {
            footerHeight = 0
        } else {
            guard fixedFooterHeight == nil, match.footerHeight > 0,
                  LongCaptureSeamVerifier.sameSuffix(previous: frontierImage, current: image,
                                                     height: match.footerHeight),
                  evidence.movingBody(match: match, footerHeight: match.footerHeight, bodyStart: forwardDiagnostics.rowTop) != nil else {
                return result(accepted: false, appendedPixelHeight: 0, outcome: "original-pixel-seam-rejected")
            }
            footerHeight = match.footerHeight
        }
        let (nextHeight, overflow) = totalPixelHeight.addingReportingOverflow(appendHeight)
        guard !overflow, document.permits(width: image.width, height: nextHeight) else {
            return result(accepted: false, appendedPixelHeight: 0, outcome: "output-limit", error: .resourceLimit)
        }
        let cropRect = CGRect(x: 0, y: match.overlapHeight - footerHeight,
                              width: image.width, height: appendHeight)
        lastAppendDiagnostics.effectiveFooterHeight = footerHeight
        lastAppendDiagnostics.cropRect = cropRect.integral
        guard let crop = image.cropping(to: cropRect),
              let appended = LongCaptureDocumentStore.detached(crop, maximumBytes: document.limits.maximumFrameBytes) else {
            return result(accepted: false, appendedPixelHeight: 0, outcome: "append-copy-failed", error: .rendererFailed)
        }
        var nextFooter: CGImage?
        var initialTrim: CGImage?
        if footerHeight > 0 {
            let rect = CGRect(x: 0, y: image.height - footerHeight,
                              width: image.width, height: footerHeight)
            lastAppendDiagnostics.footerCropRect = rect
            guard let cropped = image.cropping(to: rect),
                  let detached = LongCaptureDocumentStore.detached(cropped, maximumBytes: document.limits.maximumFrameBytes) else {
                return result(accepted: false, appendedPixelHeight: 0, outcome: "footer-copy-failed", error: .rendererFailed)
            }
            nextFooter = detached
            if fixedFooterHeight == nil {
                guard document.count == 1, let first = document.image(at: 0), first.height > footerHeight else {
                    return result(accepted: false, appendedPixelHeight: 0, outcome: "footer-trim-unavailable")
                }
                let rect = CGRect(x: 0, y: 0, width: first.width, height: first.height - footerHeight)
                lastAppendDiagnostics.initialTrimCropRect = rect
                guard let cropped = first.cropping(to: rect),
                      let detached = LongCaptureDocumentStore.detached(cropped, maximumBytes: document.limits.maximumFrameBytes) else {
                    return result(accepted: false, appendedPixelHeight: 0, outcome: "initial-trim-copy-failed", error: .rendererFailed)
                }
                initialTrim = detached
            }
        }
        let placement = totalPixelHeight - footerHeight
        do {
            if let initialTrim {
                try document.replace(with: [LongCaptureSegment(image: initialTrim, yOffset: 0),
                                             LongCaptureSegment(image: appended, yOffset: placement)])
            } else {
                try document.append(appended, at: placement)
            }
        } catch { return storageFailure(error) }
        // Every potential allocation and disk failure precedes this commit.
        footerImage = nextFooter
        fixedFooterHeight = footerHeight
        self.frontierImage = image
        revisit = nil
        totalPixelHeight = nextHeight
        acceptedFrameCount += 1
        lastAppendDiagnostics.segmentYOffset = placement
        lastAppendDiagnostics.segmentWidth = appended.width
        lastAppendDiagnostics.segmentHeight = appended.height
        diagnosticTrace.event("event=document-commit segments=\(document.count) residentBytes=\(document.residentBytes) spilledBytes=\(document.spilledBytes) height=\(totalPixelHeight)")
        return result(accepted: true, appendedPixelHeight: appendHeight, outcome: "forward-append")
    }

    /// After p provisional rows, the old page occupied the last H-p body rows.
    /// Compare only that window to measure the next signed displacement.
    /// This lets us cross a long blank without guessing from scroll events or
    /// weakening the normal matcher's overlap requirement for arbitrary jumps.
    private func continuedGrowth(from upperImage: CGImage, to image: CGImage, margin: UpperMargin) -> Int? {
        let remaining = image.height - margin.header - margin.footer - margin.growth
        let oldRect = CGRect(x: 0, y: margin.header, width: image.width, height: remaining)
        let newRect = oldRect.offsetBy(dx: 0, dy: CGFloat(margin.growth))
        guard remaining >= 32, let previous = upperImage.cropping(to: oldRect),
              let current = image.cropping(to: newRect) else { return nil }
        if LongCaptureFrameDeduplicator.samePixels(previous, current) { return margin.growth }
        guard let motion = verifiedRevisitMotion(from: previous, to: current, footerHeight: 0) else { return nil }
        return margin.growth - motion.shift
    }

    private func continueUpperMargin(_ image: CGImage, settled: Bool) -> LongCaptureAppendResult? {
        guard let margin = pendingUpperMargin, let upperImage,
              hasMatchingFooter(upperImage, image, height: margin.footer),
              let growth = continuedGrowth(from: upperImage, to: image, margin: margin) else { return nil }
        // Require the entire surviving seam against the real committed edge.
        // A blank screen, a conflicting pane or a repaint cannot bridge a gap.
        guard growth > 0, let body = LongCaptureSeamVerifier.movingBody(
            previous: image, current: upperImage, shift: growth, footerHeight: margin.footer,
            allowRedraw: false, bodyStart: margin.header) else { return nil }
        return extendTop(image, by: growth, fromTop: true, body: body, footer: margin.footer, settled: settled)
    }

    /// Both stitching paths must defer a featureless edge. The caller has
    /// already verified the seam; a settled frame after genuine upward growth
    /// can confirm paragraph spacing, but cannot repair a previous gap.
    private func deferBlankTop(_ margin: UpperMargin, settled: Bool,
                               verified: () -> Bool) -> LongCaptureAppendResult? {
        guard lastFailure == nil, !hasUnverifiedViews else {
            return result(accepted: false, appendedPixelHeight: 0, outcome: "unresolved-before-margin",
                          error: lastFailure)
        }
        if settled, documentOrigin < 0, verified() { return nil }
        return result(accepted: true, appendedPixelHeight: 0, outcome: "pending-upper-margin",
                      isRevisit: true, margin: margin)
    }

    private func extendTop(_ image: CGImage, by growth: Int, fromTop: Bool,
                           body: LongCaptureSeamVerifier.MovingBody,
                           footer: Int, settled: Bool) -> LongCaptureAppendResult {
        let (height, overflow) = totalPixelHeight.addingReportingOverflow(growth)
        guard !overflow, document.permits(width: image.width, height: height) else {
            return result(accepted: false, appendedPixelHeight: 0, outcome: "output-limit", error: .resourceLimit)
        }
        // A crossing from inside the document must agree with the actual top
        // viewport, just as crossing the lower edge must agree with the bottom.
        // Keep the original capture pixels/profile for the seam proof.
        let upperBody: LongCaptureSeamVerifier.MovingBody
        if fromTop {
            upperBody = body
        } else {
            guard let upperImage, let motion = verifiedRevisitMotion(from: upperImage, to: image),
                  motion.shift == -growth else {
                return result(accepted: false, appendedPixelHeight: 0, outcome: "upper-frontier-mismatch")
            }
            upperBody = motion.body
        }
        let header = upperBody.firstRow
        let seam = growth + header
        func detachedRows(_ start: Int, _ count: Int) -> CGImage? {
            let rect = CGRect(x: 0, y: start, width: image.width, height: count)
            return image.cropping(to: rect).flatMap {
                LongCaptureDocumentStore.detached($0, maximumBytes: document.limits.maximumFrameBytes)
            }
        }
        guard let prefix = detachedRows(0, seam) else {
            return result(accepted: false, appendedPixelHeight: 0, outcome: "prefix-copy-failed", error: .rendererFailed)
        }
        // A translated viewport with only a flat newly exposed margin is also
        // produced by macOS rubber-banding. Wait for identifiable page content.
        if !LongCaptureSeamVerifier.hasVisibleContent(prefix, from: header, columns: upperBody.columns),
           let pending = deferBlankTop(.init(growth: growth, header: header, footer: footer), settled: settled, verified: {
               guard let upperImage, hasMatchingFooter(upperImage, image, height: footer) else { return false }
               return LongCaptureSeamVerifier.movingBody(previous: image, current: upperImage, shift: growth,
                   footerHeight: footer, allowRedraw: false, bodyStart: header) != nil
           }) {
            return pending
        }
        let footerTrim = fixedFooterHeight == nil ? footer : 0
        var nextFooter = footerImage
        if footerTrim > 0 {
            guard let copy = detachedRows(image.height - footer, footer) else {
                return result(accepted: false, appendedPixelHeight: 0, outcome: "footer-copy-failed", error: .rendererFailed)
            }
            nextFooter = copy
        }
        do { try document.prepend(prefix, replacingTop: header, trimmingFooter: footerTrim) }
        catch { return storageFailure(error) }
        fixedFooterHeight = footer
        footerImage = nextFooter
        documentOrigin -= growth
        totalPixelHeight = height
        acceptedFrameCount += 1
        upperImage = LongCaptureImageSampling.copyPixels(of: image, maximumBytes: document.limits.maximumFrameBytes)
        revisit = Revisit(image: image, documentOffset: 0, body: upperBody)
        return result(accepted: true, appendedPixelHeight: growth, outcome: "upper-extend", isRevisit: true)
    }

    /// Keep both outer edges in the document, but place each new cut inside
    /// the verified overlap. On reversal, newly uncovered rows must agree
    /// with the stored document, not just the adjacent viewport.
    private func trackViewport(_ image: CGImage, from origin: Int,
                               motion: LongCaptureMotionEvidence.ViewportMotion, settled: Bool) -> LongCaptureAppendResult {
        let offset = origin + motion.shift
        let h = image.height
        let end = totalPixelHeight - h
        let top = max(viewportEdges?.top ?? 0, motion.top)
        let bottom = max(viewportEdges?.bottom ?? 0, motion.bottom)
        // On a revisit, newly exposed rows are outside the adjacent pair's
        // overlap. A compositor shadow can reach several pixels farther over
        // them. Keep a small guard only along a proven edge, never accumulate
        // it across frames or trim these pixels from the finished document.
        func inset(_ depth: Int) -> Int { depth == 0 ? 0 : depth + 8 }
        let first = max(0, -offset) + inset(top)
        let last = h - max(0, offset - end) - inset(bottom)
        let covered = (0...end).contains(offset)
        guard last - first >= 32, covered || revisit?.needsDocumentMatch != true,
              let mismatch = firstDifference(image, offset: offset, rows: first..<last, revisit: covered) else {
            return result(accepted: false, appendedPixelHeight: 0, outcome: "viewport-document-mismatch")
        }
        if mismatch != -1 {
            // Losing the adjacent position here turns even a brief overlay
            // into an unrecoverable jump once the user moves another screen.
            // Carry only a known in-bounds position. It cannot finish or grow
            // the document until a whole viewport matches again.
            if covered, viewportEdges != nil, motion.shift != 0 {
                revisit = Revisit(image: image, documentOffset: offset,
                                  body: .init(firstRow: top, columns: Array(0..<image.width)),
                                  needsDocumentMatch: true)
            }
            return result(accepted: false, appendedPixelHeight: 0, outcome: "viewport-document-mismatch")
        }
        let growth = max(0, -offset, offset - end)
        if growth > 0 {
            guard document.permits(width: image.width, height: totalPixelHeight + growth) else {
                return result(accepted: false, appendedPixelHeight: 0, outcome: "output-limit", error: .resourceLimit)
            }
            let upward = offset < 0
            let cut = first + (last - first) / 2
            let rect = CGRect(x: 0, y: upward ? 0 : cut, width: image.width, height: upward ? cut : h - cut)
            guard let crop = image.cropping(to: rect),
                  let strip = LongCaptureDocumentStore.detached(crop, maximumBytes: document.limits.maximumFrameBytes) else {
                return result(accepted: false, appendedPixelHeight: 0, outcome: "viewport-copy-failed", error: .rendererFailed)
            }
            if upward {
                // A fixed header precedes the exposed rows. A shadow instead
                // overlays those rows: counting the body below it would turn
                // a white bounce into a permanent extension of the document.
                let fixed = top > 0 && firstDifference(strip, offset: 0, rows: 0..<top, revisit: false) == -1
                let start = fixed ? top : 0
                if !LongCaptureSeamVerifier.hasVisibleContent(strip, from: start, to: start + growth,
                        columns: Array(0..<image.width), shaded: top > 0 && !fixed),
                   let pending = deferBlankTop(.init(growth: growth, header: top, footer: bottom),
                                              settled: settled, verified: {
                       firstDifference(image, offset: offset, rows: (growth + top)..<(h - bottom), revisit: false) == -1
                   }) {
                    if pending.accepted { viewportEdges = (top, bottom) }
                    return pending
                }
            }
            do {
                let replaced = strip.height - growth
                if upward { try document.prepend(strip, replacingTop: replaced, trimmingFooter: 0) }
                else { try document.append(strip, replacingBottom: replaced) }
            } catch { return storageFailure(error) }
            if upward { documentOrigin -= growth }
            totalPixelHeight += growth
            acceptedFrameCount += 1
        }
        viewportEdges = (top, bottom)
        let atBottom = offset >= end
        if atBottom && growth > 0 { frontierImage = image }
        upperImage = nil
        revisit = atBottom ? nil : Revisit(image: image, documentOffset: max(0, offset),
                                           body: .init(firstRow: top, columns: Array(0..<image.width)))
        return result(accepted: true, appendedPixelHeight: growth, outcome: "viewport-connected",
                      isRevisit: !atBottom || growth == 0)
    }

    private func matchDirections(from previous: CGImage, to image: CGImage,
                                 evidence: LongCaptureMotionEvidence, footer: Int)
        -> (LongCaptureOverlapMatch?, LongCaptureOverlapMatch?, LongCaptureMatchDiagnostics, LongCaptureMatchDiagnostics) {
        if footer == 0, let shift = evidence.exactVerticalShift() {
            let overlap = image.height - abs(shift)
            let match = LongCaptureOverlapMatch(overlapHeight: overlap, confidence: 1)
            let details = LongCaptureMatchDiagnostics(outcome: "matched", width: image.width, height: image.height,
                rowTop: 0, rowBottom: image.height - 1, candidateCount: 1, contenderCount: 1,
                bestShift: abs(shift), bestError: 0, overlapHeight: overlap, confidence: 1,
                previousWidth: image.width, previousHeight: image.height,
                currentWidth: image.width, currentHeight: image.height, footerHeight: 0)
            let opposite = LongCaptureMatchDiagnostics(outcome: "no-exact-overlap")
            return shift > 0 ? (match, nil, details, opposite) : (nil, match, opposite, details)
        }
        // Fixed bars, hover redraws and color drift still need the full
        // contrast search followed by an independent moving-body check.
        let forward = overlapMatcher.match(previous: previous, current: image)
        let forwardDiagnostics = overlapMatcher.lastDiagnostics
        let reverse = overlapMatcher.match(previous: image, current: previous)
        return (forward, reverse, forwardDiagnostics, overlapMatcher.lastDiagnostics)
    }

    private func verifiedRevisitMotion(from previous: CGImage, to image: CGImage, footerHeight: Int? = nil)
        -> (shift: Int, body: LongCaptureSeamVerifier.MovingBody)? {
        let footerHeight = footerHeight ?? fixedFooterHeight ?? 0
        guard hasMatchingFooter(previous, image, height: footerHeight) else { return nil }
        let evidence = LongCaptureMotionEvidence(previous: previous, current: image)
        let (forward, reverse, forwardDiagnostics, reverseDiagnostics) = matchDirections(
            from: previous, to: image, evidence: evidence, footer: footerHeight)
        if let forward, let reverse, abs(forward.confidence - reverse.confidence) < 0.025 { return nil }
        if let reverse, reverse.confidence > (forward?.confidence ?? -.infinity) {
            let shift = image.height - reverse.overlapHeight
            guard let body = evidence.movingBody(match: reverse, reversed: true,
                footerHeight: footerHeight, bodyStart: reverseDiagnostics.rowTop) else { return nil }
            return (-shift, body)
        }
        guard let forward else { return nil }
        let shift = image.height - forward.overlapHeight
        guard let body = evidence.movingBody(match: forward,
            footerHeight: footerHeight, bodyStart: forwardDiagnostics.rowTop) else { return nil }
        return (shift, body)
    }

    private func hasMatchingFooter(_ a: CGImage, _ b: CGImage, height: Int? = nil) -> Bool {
        let footer = height ?? fixedFooterHeight ?? 0
        return footer == 0 || LongCaptureSeamVerifier.sameSuffix(previous: a, current: b, height: footer)
    }

    /// Cache only exact alternate appearances already proven within an
    /// overlap. These cannot authorize growth or replace pixels in the store.
    private func rememberRedraw(_ image: CGImage, rows: IndexSet, at position: Int) {
        for range in rows.rangeView {
            let rect = CGRect(x: 0, y: range.lowerBound, width: image.width, height: range.count)
            guard let crop = image.cropping(to: rect),
                  let strip = LongCaptureDocumentStore.detached(crop, maximumBytes: document.limits.maximumFrameBytes),
                  let data = strip.dataProvider?.data, let base = CFDataGetBytePtr(data) else { continue }
            defer { withExtendedLifetime(data) {} }
            for (index, y) in range.enumerated() {
                let key = position + y
                guard observedRedraws.count < maximumRedrawRows || observedRedraws[key] != nil else { return }
                let bytes = UnsafeRawBufferPointer(start: base + index * strip.bytesPerRow, count: strip.width * 4)
                observedRedraws[key] = SHA256.hash(data: bytes)
            }
        }
    }

    private func firstDifference(_ image: CGImage, offset: Int, rows: Range<Int>,
                                 columns: [Int]? = nil, revisit: Bool) -> Int? {
        let start = offset + rows.lowerBound
        guard revisit, !observedRedraws.isEmpty else {
            return document.firstDifferentRow(from: image, documentStart: start, imageStart: rows.lowerBound,
                rowCount: rows.count, columns: columns, normalizeInput: true)
        }
        return document.firstDifferentRow(from: image, documentStart: start, imageStart: rows.lowerBound,
            rowCount: rows.count, columns: columns, normalizeInput: true) { a, b, range, y, _ in
                if memcmp(a + range.lowerBound, b + range.lowerBound, range.count) == 0 { return true }
                guard let prior = self.observedRedraws[self.documentOrigin + offset + y] else { return false }
                return SHA256.hash(data: UnsafeRawBufferPointer(start: a, count: image.width * 4)) == prior
            }
    }

    private func matchesDocument(_ image: CGImage, at offset: Int, body: LongCaptureSeamVerifier.MovingBody) -> Bool {
        let bodyEnd = image.height - (fixedFooterHeight ?? 0)
        guard offset >= 0, bodyEnd <= document.totalHeight - offset else { return false }
        let firstRow = body.firstRow, start = offset + firstRow, count = bodyEnd - firstRow
        guard count > 0 else { return false }
        let different = firstDifference(image, offset: offset, rows: firstRow..<bodyEnd,
                                        columns: body.columns, revisit: true)
        if different == -1 { return true }
        guard different != nil, body.allowsColorComparison else { return false }
        var comparison = LongCaptureColorComparison(width: image.width, height: bodyEnd, documentRevisit: true)
        let matched = document.firstDifferentRow(from: image, documentStart: start, imageStart: firstRow,
            rowCount: count, columns: body.columns, normalizeInput: true) { a, b, range, y, strides in
                comparison.compare(a, b, bytes: range, row: y, verticalStride: strides)
            }
        return matched == -1 && comparison.isValid
    }

    private func storageFailure(_ error: Error) -> LongCaptureAppendResult {
        let failure: LongCaptureError
        switch error {
        case LongCaptureDocumentStoreError.outputLimit, LongCaptureDocumentStoreError.frameLimit,
             LongCaptureDocumentStoreError.segmentLimit: failure = .resourceLimit
        case LongCaptureDocumentStoreError.storageFailure: failure = .storageFailed
        default: failure = .rendererFailed
        }
        return result(accepted: false, appendedPixelHeight: 0,
                      outcome: LongCaptureTrace.errorLabel(failure), error: failure)
    }

    func renderValidatedImage(allowPendingUpperMargin: Bool = false) throws -> NSImage {
        if let lastFailure { throw lastFailure }
        guard pendingUpperPixels == 0 || allowPendingUpperMargin else { throw LongCaptureError.incompleteCapture }
        guard document.count > 0 else { throw LongCaptureError.noStableFrame }
        let start = diagnosticTrace.startTime()
        diagnosticTrace.event("event=render-start output=\(document.width ?? 0)x\(totalPixelHeight) segmentCount=\(document.count) footerHeight=\(footerImage?.height ?? 0)")
        do {
            let image = try document.render(height: totalPixelHeight, footer: footerImage)
            diagnosticTrace.event("event=render-ended outcome=success elapsedMs=\(diagnosticTrace.elapsed(since: start)) residentBytes=\(document.residentBytes) spilledBytes=\(document.spilledBytes)")
            return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        } catch {
            _ = storageFailure(error)
            throw lastFailure ?? .rendererFailed
        }
    }

    /// Kept for the direct-engine checks; sessions use the throwing API.
    func renderFinalImage() -> NSImage? { try? renderValidatedImage() }
}
