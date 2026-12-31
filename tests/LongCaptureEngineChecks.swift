import AppKit
import Foundation

/// End-to-end quality checks over generated public pixels. This binary does not
/// launch the app, capture a display, access the clipboard, or read user images.
@main
struct LongCaptureEngineChecks {
    @MainActor static func main() {
        var results: [[String: Any]] = []
        func check(_ condition: Bool, _ label: String) {
            results.append(["name": label, "passed": condition])
            print("\(condition ? "PASS" : "FAIL"): \(label)")
        }
        func feed(_ accumulator: LongCaptureFrameAccumulator, _ image: CGImage, _ index: Int) -> LongCaptureProgress? {
            accumulator.process(frame: .init(image: image, timestamp: Double(index) / 10))
        }
        func exact(_ accumulator: LongCaptureFrameAccumulator, _ expected: CGImage, _ label: String) {
            do {
                guard let actual = try accumulator.renderFinalImage().cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                    check(false, "\(label): missing CGImage"); return
                }
                check(samePixels(actual, expected), label)
            } catch {
                check(false, "\(label): \(error.localizedDescription)")
            }
        }
        func incomplete(_ accumulator: LongCaptureFrameAccumulator, _ label: String) {
            do { _ = try accumulator.renderFinalImage(); check(false, label) }
            catch LongCaptureError.incompleteCapture { check(true, label) }
            catch { check(false, "\(label): unexpected \(error.localizedDescription)") }
        }
        func exactOrIncomplete(_ accumulator: LongCaptureFrameAccumulator, _ expected: CGImage, _ label: String) {
            do {
                guard let actual = try accumulator.renderFinalImage().cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                    check(false, "\(label): missing CGImage"); return
                }
                check(samePixels(actual, expected), "\(label): successful export must be exact")
            } catch LongCaptureError.incompleteCapture {
                check(true, "\(label): conservative incomplete capture")
            } catch {
                check(false, "\(label): unexpected \(error.localizedDescription)")
            }
        }

        // The same sequence exercises small and large translations in one
        // document, so a wrong seam cannot be hidden by restarting the matcher.
        let offsets = [0, 1, 3, 123, 243]
        let stitcher = LongCaptureStitcher()
        for (index, offset) in offsets.enumerated() {
            let result = stitcher.append(frame: .init(image: document(offset: offset), timestamp: Double(index) / 10))
            check(result.accepted, "stitcher accepts known cumulative offset \(offset)")
            check(stitcher.totalPixelHeight == 480 + offset, "stitcher height follows known offset \(offset)")
        }
        if let actual = stitcher.renderFinalImage()?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            check(samePixels(actual, document(offset: 0, height: 723)),
                  "stitcher renders every pixel exactly once after 1/2/120/120px motion")
        } else {
            check(false, "stitcher renders every pixel exactly once after 1/2/120/120px motion")
        }
        let connected = LongCaptureFrameAccumulator()
        for (index, offset) in offsets.enumerated() {
            let progress = feed(connected, document(offset: offset), index)
            check(progress?.warning == nil, "accumulator accepts known cumulative offset \(offset)")
        }
        _ = feed(connected, document(offset: 243), 6)
        exact(connected, document(offset: 0, height: 723),
              "accumulator and duplicate endpoint preserve exact 723px document")

        // The normal contrast search stops at 75% of a viewport. A fast
        // scroll can still leave a unique, pixel-identical band on both sides.
        for path in [[0, 392, 784], [784, 392, 0], [392, 0, 392, 784]] {
            let fast = LongCaptureFrameAccumulator()
            for (index, offset) in path.enumerated() {
                let p = feed(fast, document(offset: offset), index)
                check(p?.warning == nil, "fast vertical motion remains connected at \(offset) in \(path)")
            }
            exact(fast, document(offset: 0, height: 1264), "fast motion preserves all original rows in \(path)")
        }
        let deceptive = LongCaptureFrameAccumulator()
        _ = feed(deceptive, document(offset: 0), 0)
        var altered = Array(document(offset: 392).dataProvider!.data! as Data)
        for y in 0..<88 { altered[(y * 480 + 237) * 4] ^= 0xff }
        _ = feed(deceptive, image(altered, width: 480, height: 480), 1)
        incomplete(deceptive, "a conflicting narrow column cannot pass a short overlap")

        let revisit = LongCaptureFrameAccumulator()
        for (index, offset) in [0, 120, 240, 180, 120, 240, 360].enumerated() {
            let progress = feed(revisit, document(offset: offset), index)
            check(progress?.warning == nil, "reverse revisit sequence remains connected at offset \(offset)")
        }
        exact(revisit, document(offset: 0, height: 840),
              "reverse revisits then forward progress contain no repeated or missing rows")

        let deepRevisit = LongCaptureFrameAccumulator()
        do { _ = try deepRevisit.seed(image: document(offset: 0)) }
        catch { check(false, "deep revisit capture starts at the frozen selection: \(error)") }
        for (index, offset) in [120, 240, 360, 480, 600, 480, 360, 240, 120, 0].enumerated() {
            _ = feed(deepRevisit, document(offset: offset), index + 1)
        }
        exact(deepRevisit, document(offset: 0, height: 1080),
              "finishing after returning to the top preserves all captured pixels")

        let changedRevisit = LongCaptureFrameAccumulator()
        for (index, offset) in [0, 120, 240, 360, 480, 600, 480, 360, 240, 120].enumerated() {
            _ = feed(changedRevisit, document(offset: offset), index)
        }
        let top = document(offset: 0)
        var changedPixels = Array(top.dataProvider!.data! as Data)
        for y in 40..<50 {
            for x in 200..<240 {
                let pixel = (y * top.width + x) * 4
                changedPixels.replaceSubrange(pixel..<(pixel + 3), with: [255, 255, 255])
            }
        }
        let changedTop = image(changedPixels, width: top.width, height: top.height)
        _ = feed(changedRevisit, changedTop, 10)
        _ = feed(changedRevisit, changedTop, 11)
        incomplete(changedRevisit, "newly visible changed rows outside the adjacent overlap cannot be treated as a revisit")
        _ = feed(changedRevisit, top, 12)
        exact(changedRevisit, document(offset: 0, height: 1080),
              "the true recorded rows recover a deep revisit without changing the document")

        // A known compositor-like change: one uniform color pair at exactly the
        // same location, 126px tall, with distinctive stable structure above and
        // below in those columns. It must preserve the connected frontier.
        let local = LongCaptureFrameAccumulator()
        for (index, offset) in [0, 120, 240].enumerated() {
            _ = feed(local, document(offset: offset, flatPatch: true), index)
        }
        let redraw = oneLevelTallRedraw(document(offset: 240, flatPatch: true))
        let localProgress = feed(local, redraw, 3)
        check(localProgress?.warning == nil && localProgress?.appendedPixelHeight == 720,
              "126px tall same-position one-color redraw preserves connected frontier")
        exact(local, document(offset: 0, height: 720, flatPatch: true),
              "finishing on tall local redraw preserves previously connected pixels")
        _ = feed(local, document(offset: 360, flatPatch: true), 4)
        exact(local, document(offset: 0, height: 840, flatPatch: true),
              "forward motion after tall redraw resumes from the true frontier")

        for lowContrast in [false, true] {
            let sparse = LongCaptureFrameAccumulator()
            _ = feed(sparse, sparseWithSidebar(pointY: 300, lowContrast: lowContrast), 0)
            _ = feed(sparse, sparseWithSidebar(pointY: 299, lowContrast: lowContrast), 1)
            _ = feed(sparse, sparseWithSidebar(pointY: 299, lowContrast: lowContrast), 2)
            incomplete(sparse, "\(lowContrast ? "one-level" : "high-contrast") sparse motion beside fixed sidebar cannot be swallowed")
        }

        let gap = LongCaptureFrameAccumulator()
        _ = feed(gap, document(offset: 0), 0)
        _ = feed(gap, document(offset: 120), 1)
        for index in 2...3 {
            _ = feed(gap, document(offset: 1500), index)
        }
        incomplete(gap, "repeated real gap beyond viewport cannot export accepted prefix")
        _ = feed(gap, document(offset: 120), 4)
        _ = feed(gap, document(offset: 240), 5)
        incomplete(gap, "a recovered frontier cannot prove what was seen past the gap")
        let partial = try? gap.renderFinalImage(allowUnverifiedRange: true)
        check(partial?.cgImage(forProposedRect: nil, context: nil, hints: nil).map {
            samePixels($0, document(offset: 0, height: 720))
        } == true, "explicit partial export restores the exact connected rows")

        // The jump reached 1500. Covering only an intermediate position
        // must not clear the alert. Walking through 1500 with verified seams can.
        for (index, offset) in [420, 600, 780, 960, 1140, 1320].enumerated() {
            _ = feed(gap, document(offset: offset), index + 6)
        }
        incomplete(gap, "partial backfill cannot silently clear a previous gap")
        _ = feed(gap, document(offset: 1500), 12)
        exact(gap, document(offset: 0, height: 1980), "complete backfill recovers the full document without confirmation")

        let ambiguous = LongCaptureFrameAccumulator()
        _ = feed(ambiguous, periodic(offset: 0), 0)
        _ = feed(ambiguous, periodic(offset: 7), 1)
        _ = feed(ambiguous, periodic(offset: 7), 2)
        incomplete(ambiguous, "repeated ambiguous periodic content cannot fabricate a seam")

        // The compositor paints a translucent toolbar shadow *after* scrolling.
        // It matches neither at screen coordinates nor at document coordinates.
        for path in [[700, 698, 678, 510, 320, 180, 292, 460, 640, 780],
                     [200, 220, 370, 550, 708, 588, 420, 262, 120]] {
            let chat = LongCaptureFrameAccumulator(limits: .init(residentDocumentBytes: 0))
            var low = path[0], high = low
            for (index, offset) in path.enumerated() {
                low = min(low, offset)
                high = max(high, offset)
                let progress = feed(chat, shaded(offset), index)
                check(progress?.warning == nil && progress?.appendedPixelHeight == 480 + high - low,
                      "translucent edges keep the real extent at \(offset)")
            }
            exact(chat, shaded(low, height: 480 + high - low),
                  "replace the covered edges exactly once, including after a deep reversal")
            _ = feed(chat, shaded(path.last! + 96, changeRow: 220), path.count)
            incomplete(chat, "a different paragraph is not an edge effect")
        }
        let shadedSeed = shaded(0)
        let shadedRedraw = shaded(0, changeRow: 465)
        check(LongCaptureFrameDeduplicator.samePosition(shadedSeed, shadedRedraw)
              && !LongCaptureFrameDeduplicator.samePixels(shadedSeed, shadedRedraw),
              "edge animation can settle but the latest frame still needs validation")
        check(!LongCaptureFrameDeduplicator.samePosition(shadedSeed, shaded(1)),
              "a one-pixel body scroll resets the quiet window")
        // On a return to the initial viewport the composer shadow can
        // extend four rows farther than it did on the first pass. These
        // newly exposed rows are outside the adjacent pair's overlap.
        let returning = LongCaptureFrameAccumulator()
        _ = feed(returning, shaded(220), 0)
        _ = feed(returning, shaded(100), 1)
        _ = feed(returning, shaded(220, shadow: 46), 2)
        exact(returning, shaded(100, height: 600),
              "a four-pixel shadow change on return preserves the recorded bottom edge")
        let isolated = LongCaptureFrameAccumulator()
        _ = feed(isolated, shadedSeed, 0)
        _ = feed(isolated, shaded(20, changeRow: 90), 1)
        incomplete(isolated, "a separate changed line cannot enlarge the toolbar shadow")

        let disconnected = LongCaptureFrameAccumulator()
        _ = feed(disconnected, shaded(480), 0)
        _ = feed(disconnected, shaded(478), 1)
        _ = feed(disconnected, shaded(1300), 2)
        incomplete(disconnected, "translucent edges cannot bridge a real gap")

        _ = feed(disconnected, shaded(478), 3)
        incomplete(disconnected, "returning from a real gap cannot silently lose the excursion")

        // Reproduce the two failed Finish attempts from build 107 with
        // generated content. Only the action buttons change, never the page.
        let page = chatPage()
        let chat = LongCaptureFrameAccumulator()
        for i in 0...46 {
            _ = feed(chat, viewport(page, offset: 1162 * i / 46), i)
        }
        let last = viewport(page, offset: 1162)
        let controls = buttons(last, y: 54)
        for (i, frame) in [controls, last, controls, controls].enumerated() {
            let p = feed(chat, frame, 47 + i)
            check(p == nil || (p?.warning == nil && p?.appendedPixelHeight == 1901 && p?.acceptedFrameCount == 47),
                  "appearance, disappearance and repeated Finish preserve the recorded position (\(i))")
        }
        exact(chat, page, "1170x739 selection exports the complete 1901px page with no transient controls")

        // Continue from the committed pixels, including at the upper edge
        // and inside the captured range, not just the lower frontier.
        for path in [[0, 120], [240, 120], [0, 240, 120]] {
            let view = LongCaptureFrameAccumulator()
            for (i, offset) in path.enumerated() { _ = feed(view, document(offset: offset), i) }
            for span in [128, 129, 234] {
                let row = buttons(document(offset: 120), y: 200, span: span)
                let result = feed(view, row, path.count + span)
                check(result?.warning == nil && result?.appendedPixelHeight == 480 + path.max()! - path.min()!,
                      "a toolbar spanning \(span)px does not move position \(path)")
            }
            exact(view, document(offset: path.min()!, height: 480 + path.max()! - path.min()!),
                  "a stationary control at \(path) preserves all original pixels")
            _ = feed(view, document(offset: 121), 250)
            _ = feed(view, document(offset: 300), 251)
            exact(view, document(offset: path.min()!, height: 480 + 300 - path.min()!),
                  "a 1px scroll and subsequent extension after the controls disappear at \(path)")
        }
        let moving = LongCaptureFrameAccumulator()
        _ = feed(moving, document(offset: 0), 0)
        _ = feed(moving, document(offset: 100), 1)
        _ = feed(moving, buttons(document(offset: 101), y: 75), 2)
        exact(moving, document(offset: 0, height: 581),
              "a newly drawn control cannot hide the last 1px of real movement")
        let upMoving = LongCaptureFrameAccumulator()
        _ = feed(upMoving, document(offset: 220), 0)
        _ = feed(upMoving, document(offset: 100), 1)
        _ = feed(upMoving, buttons(document(offset: 0), y: 237), 2)
        exact(upMoving, document(offset: 0, height: 700),
              "a control appearing during upward motion does not replace the clean overlap")
        let edgeButtons = LongCaptureFrameAccumulator()
        _ = feed(edgeButtons, shaded(0), 0)
        _ = feed(edgeButtons, shaded(120), 1)
        _ = feed(edgeButtons, buttons(shaded(120), y: 190), 2)
        exact(edgeButtons, shaded(0, height: 600), "body redraw between translucent edges stays connected")

        // Sparse chat rows. The columns occupied by controls have no
        // landmarks in the middle half, but other columns move in sync.
        let sparseChat = LongCaptureFrameAccumulator()
        _ = feed(sparseChat, sparseChatView(offset: 300), 0)
        _ = feed(sparseChat, sparseChatView(offset: 180), 1)
        _ = feed(sparseChat, buttons(sparseChatView(offset: 0), y: 320), 2)
        exact(sparseChat, sparseChatView(offset: 0, height: 1039),
              "separated controls over empty columns do not veto strong scrolling landmarks")
        let floating = LongCaptureFrameAccumulator()
        _ = feed(floating, document(offset: 0), 0)
        _ = feed(floating, document(offset: 120), 1)
        _ = feed(floating, buttons(buttons(document(offset: 120), y: 32), y: 350), 2)
        exact(floating, document(offset: 0, height: 600), "two separated redraws do not erase clean rows between them")

        // A hover control can be visible when a new strip first enters,
        // disappear while in the overlap, then return from offscreen.
        for edges in [false, true] {
            func view(_ offset: Int, height: Int = 480) -> CGImage {
                edges ? shaded(offset, height: height) : document(offset: offset, height: height)
            }
            let returning = LongCaptureFrameAccumulator(limits: .init(residentDocumentBytes: 0))
            _ = feed(returning, view(600), 0)
            _ = feed(returning, buttons(view(480), y: 50), 1)
            for (index, offset) in [360, 240, 120, 0, 120, 240, 360, 480].enumerated() {
                let p = feed(returning, view(offset), index + 2)
                check(p?.warning == nil, "recognized button state on revisit at \(offset), edges=\(edges)")
            }
            exact(returning, buttons(view(0, height: 1080), y: 530),
                  "return through a known repaint preserves first capture, edges=\(edges)")
        }
        // The action labels of consecutive messages may all repeat. Their
        // order and spacing can identify the position when no single row can.
        let labels = LongCaptureFrameAccumulator()
        for (index, offset) in [420, 300, 180, 60, 140, 300].enumerated() {
            _ = feed(labels, repeatedRows(offset), index)
        }
        exact(labels, repeatedRows(60, height: 840),
              "a unique ordered sequence of repeated rows moves under a known shadow")
        let patterned = LongCaptureFrameAccumulator()
        for (index, offset) in [420, 300, 180, 60].enumerated() {
            _ = feed(patterned, repeatedRows(offset, periodic: true), index)
        }
        incomplete(patterned, "truly periodic rows under a shadow remain ambiguous")

        let blankWithButtons = LongCaptureFrameAccumulator()
        func withMargin(_ start: Int, height: Int = 480) -> CGImage {
            var bytes = Array(document(offset: start, height: height).dataProvider!.data! as Data)
            for i in 0..<(max(0, 32 - start) * 480 * 4) { bytes[i] = 255 }
            return image(bytes, width: 480, height: height)
        }
        _ = feed(blankWithButtons, withMargin(152), 0)
        _ = feed(blankWithButtons, withMargin(32), 1)
        _ = feed(blankWithButtons, withMargin(0), 2)
        _ = blankWithButtons.process(frame: .init(image: buttons(withMargin(0), y: 136), timestamp: 1),
                                     settled: true)
        exact(blankWithButtons, withMargin(0, height: 632),
              "the settled margin survives a concurrent toolbar repaint")

        let obscured = LongCaptureFrameAccumulator()
        for (i, pos) in [860, 740, 620, 500, 380, 260, 140, 20].enumerated() {
            _ = feed(obscured, shaded(pos), i)
        }
        _ = feed(obscured, buttons(shaded(220), y: 372), 9)
        incomplete(obscured, "unseen rows on a revisit cannot silently change the record")
        _ = feed(obscured, buttons(shaded(220), y: 372), 10)
        incomplete(obscured, "a duplicate obscured position remains unconfirmed")
        _ = feed(obscured, buttons(shaded(420), y: 172), 11)
        _ = feed(obscured, shaded(620), 12)
        exact(obscured, shaded(20, height: 1320),
              "a transient occlusion on return clears only after the full body matches recorded pixels")

        let firstHover = LongCaptureFrameAccumulator()
        _ = feed(firstHover, document(offset: 180), 0)
        _ = feed(firstHover, buttons(document(offset: 120), y: 210), 1)
        exact(firstHover, document(offset: 120, height: 540),
              "motion and a hover repaint can start in the same observation")

        let starting = LongCaptureFrameAccumulator()
        _ = feed(starting, shaded(120), 0)
        _ = feed(starting, buttons(shaded(0), y: 236), 1)
        exact(starting, shaded(0, height: 600), "initial motion can reveal chrome and repaint controls together")

        let commonText = LongCaptureFrameAccumulator()
        _ = feed(commonText, repeatedRows(500), 0)
        _ = feed(commonText, repeatedRows(420), 1)
        _ = feed(commonText, buttons(repeatedRows(245), y: 267), 2)
        exact(commonText, repeatedRows(245, height: 735),
              "identical labels plus a few unique rows anchor a repaint under a footer")

        let clipped = LongCaptureFrameAccumulator()
        _ = feed(clipped, shaded(200), 0)
        _ = feed(clipped, shaded(120), 1)
        _ = feed(clipped, buttons(shaded(0), y: 132), 2)
        exact(clipped, shaded(0, height: 680), "a control clipped by the old viewport does not break the interior cut")

        // A pattern that looks like the navigation index can be part of the page.
        // Even identical marker positions on two frames can mean a periodic list.
        for path in [[0, 0], [0, 48, 96], [0, 37, 94], [227, 109, 0, 109, 228]] {
            let list = LongCaptureFrameAccumulator()
            do { _ = try list.seed(image: statusList(path[0])) }
            catch { check(false, "status list seed: \(error)") }
            for (i, offset) in path.dropFirst().enumerated() {
                _ = feed(list, statusList(offset), i + 1)
            }
            exact(list, statusList(0, height: 480 + path.max()!),
                  "preserve all status marks that belong to the scrolling document \(path)")
        }
        let marks = LongCaptureFrameAccumulator()
        for (index, position) in [800, 798, 786, 696, 584, 472, 360, 480, 610, 720].enumerated() {
            _ = feed(marks, indexedView(offset: position, active: index % 10), index)
        }
        exact(marks, indexedView(offset: 360, height: 920),
              "a fixed navigation index and a translucent footer do not repeat or shift content")
        let malformed = indexedView(offset: 0, active: 1, extra: true)
        check(LongCaptureFrameDeduplicator.samePixels(malformed,
              LongCaptureMotionEvidence.removingScrollbar(from: malformed, maximumBytes: 2_000_000)),
              "marks beside real content are never cleared as an isolated index")

        let atFarEdge = LongCaptureFrameAccumulator()
        _ = feed(atFarEdge, document(offset: 220), 0)
        _ = feed(atFarEdge, document(offset: 100), 1)
        _ = feed(atFarEdge, buttons(document(offset: 0), y: 450), 2)
        exact(atFarEdge, document(offset: 0, height: 700),
              "a clipped control at the far end cannot veto an upward seam")
        let innerControls = buttons(document(offset: 120), y: 220)
        check(LongCaptureFrameDeduplicator.samePosition(document(offset: 120), innerControls)
              && !LongCaptureFrameDeduplicator.samePosition(document(offset: 121), innerControls),
              "a flashing control in the middle can settle but cannot mask a one-pixel scroll")

        let clippedPane = LongCaptureFrameAccumulator()
        _ = feed(clippedPane, document(offset: 0), 0)
        _ = feed(clippedPane, document(offset: 120), 1)
        var movingPatch = Array(document(offset: 120).dataProvider!.data! as Data)
        for y in 128..<208 {
            let start = (y * 480 + 100) * 4
            let next = start + 12 * 480 * 4
            movingPatch.replaceSubrange(start..<(start + 320), with: movingPatch[next..<(next + 320)])
        }
        _ = feed(clippedPane, image(movingPatch, width: 480, height: 480), 2)
        incomplete(clippedPane, "a clipped independent scroll cannot pose as a toolbar after prior motion")

        let excursion = LongCaptureFrameAccumulator()
        _ = feed(excursion, document(offset: 0), 0)
        _ = feed(excursion, document(offset: 120), 1)
        _ = feed(excursion, buttons(document(offset: 1200), y: 54), 2)
        incomplete(excursion, "controls cannot disguise a different screen")
        _ = feed(excursion, buttons(document(offset: 120), y: 54), 3)
        incomplete(excursion, "a redraw at a known position cannot erase an earlier gap")

        let stableFooter = LongCaptureFrameAccumulator()
        for (index, offset) in [0, 120, 240, 360].enumerated() {
            _ = feed(stableFooter, document(offset: offset, footer: 20), index)
        }
        exact(stableFooter, document(offset: 0, height: 840, footer: 20),
              "constant 20px footer appears exactly once without losing document pixels")

        // Dynamic footer safety is intentionally success-or-explicit-rejection.
        // A first implementation may refuse changed geometry. Any success must
        // match the complete known document plus only the final footer.
        for (label, footerHeights) in [
            ("footer grows 0 to20", [0, 0, 20, 20]),
            ("footer grows20 to40", [20, 20, 40, 40])
        ] {
            let dynamicFooter = LongCaptureFrameAccumulator()
            for (index, offset) in [0, 120, 240, 360].enumerated() {
                _ = feed(dynamicFooter, document(offset: offset, footer: footerHeights[index]), index)
            }
            exactOrIncomplete(dynamicFooter, document(offset: 0, height: 840, footer: footerHeights.last!),
                              "\(label) cannot silently export a wrong image")
        }

        let unfinished = LongCaptureFrameAccumulator()
        _ = feed(unfinished, document(offset: 0), 0)
        _ = feed(unfinished, document(offset: 120), 1)
        _ = feed(unfinished, document(offset: 120, seed: 99), 2)
        incomplete(unfinished, "stopping with final unrelated unmatched frame never exports connected prefix")

        let failed = results.filter { ($0["passed"] as? Bool) == false }.count
        let report: [String: Any] = [
            "suite": "LongCaptureEngineChecks",
            "assertions": results.count,
            "passed": results.count - failed,
            "failed": failed,
            "results": results,
            "scope": "generated public pixels; no desktop, clipboard, app, or private images",
            "dynamic_footer_policy": "exact export or incompleteCapture; wrong successful image fails",
        ]
        if let path = ProcessInfo.processInfo.environment["LIBRESHOT_ENGINE_QA_OUTPUT"] {
            do {
                try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
                    .write(to: URL(fileURLWithPath: path), options: .atomic)
            } catch {
                print("FAIL: write QA evidence: \(error)"); exit(1)
            }
        }
        print("RESULT: \(results.count - failed)/\(results.count) passed; \(failed) failures")
        if failed > 0 { exit(1) }
    }

    static func image(_ pixels: [UInt8], width: Int, height: Int) -> CGImage {
        CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: CGDataProvider(data: Data(pixels) as CFData)!, decode: nil,
                shouldInterpolate: false, intent: .defaultIntent)!
    }

    static func value(x: Int, y: Int, seed: Int = 0) -> UInt8 {
        var bits = UInt32(truncatingIfNeeded: y * 480 + x + 1) ^ (UInt32(seed) &* 0x9e3779b9)
        bits ^= bits >> 16; bits &*= 0x7feb352d; bits ^= bits >> 15
        bits &*= 0x846ca68b; bits ^= bits >> 16
        return UInt8(20 + bits % 210)
    }

    static func document(offset: Int, height: Int = 480, footer: Int = 0, flatPatch: Bool = false, seed: Int = 0) -> CGImage {
        let width = 480
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let worldY = y + offset
                var v = value(x: x, y: worldY, seed: seed)
                if flatPatch && (400..<526).contains(worldY) && (200..<216).contains(x) { v = 160 }
                if footer > 0 && y >= height - footer { v = 90 }
                let i = (y * width + x) * 4
                pixels[i] = v; pixels[i + 1] = v; pixels[i + 2] = v
            }
        }
        return image(pixels, width: width, height: height)
    }

    static func sparseChatView(offset: Int, height: Int = 739) -> CGImage {
        let width = 1170
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            let world = y + offset
            let start = (290..<630).contains(world) ? 700 : 0
            for x in start..<width {
                let v = value(x: x, y: world)
                let i = (y * width + x) * 4
                bytes[i] = v; bytes[i + 1] = v; bytes[i + 2] = v
            }
        }
        return image(bytes, width: width, height: height)
    }

    static func chatPage() -> CGImage {
        let w = 1170, h = 1901
        var bytes = [UInt8](repeating: 255, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                var z = UInt32(y * w + x) &* 0x9e3779b9
                z ^= z >> 15
                let shade: UInt8 = (54...83).contains(y - 1162) && (120...600).contains(x)
                    ? 240 : UInt8(truncatingIfNeeded: z)
                let i = (y * w + x) * 4
                bytes[i] = shade; bytes[i + 1] = shade; bytes[i + 2] = shade
            }
        }
        return image(bytes, width: w, height: h)
    }

    static func viewport(_ page: CGImage, offset: Int) -> CGImage {
        LongCaptureImageSampling.copyPixels(of: page, in: CGRect(x: 0, y: offset, width: page.width, height: 739),
                                            maximumBytes: 8 * 1024 * 1024)!
    }

    static func buttons(_ frame: CGImage, y: Int, span: Int = 234) -> CGImage {
        var bytes = Array(frame.dataProvider!.data! as Data)
        let x = frame.width > 600 ? 139 : 20
        func mark(_ col: Int, _ row: Int) {
            let i = (row * frame.width + col) * 4
            bytes[i] = 127; bytes[i + 1] = 127; bytes[i + 2] = 127
        }
        for r in 0..<30 {
            if r != 6 {
                for i in 0..<22 where r != 5 || i != 21 { mark(x + i, y + r) }
            }
            if r >= 6 {
                for i in 0..<22 { mark(x + span - 1 + i, y + r) }
                for i in 0..<12 { mark(x + span + 117 + i, y + r) }
            }
        }
        return image(bytes, width: frame.width, height: frame.height)
    }

    static func repeatedRows(_ offset: Int, height: Int = 480, periodic: Bool = false) -> CGImage {
        var bytes = Array(shaded(offset, height: height).dataProvider!.data! as Data)
        for y in 0..<height where y + offset < 640 {
            let source = periodic ? (y + offset) % 20 : Int(value(x: 5, y: offset + y)) % 20
            let alpha = max(0, 12 - y, 42 - (height - 1 - y))
            for x in 0..<480 {
                let i = (y * 480 + x) * 4
                for c in 0..<3 { bytes[i + c] = UInt8(Int(value(x: x, y: source)) * (64 - alpha) / 64) }
            }
        }
        return image(bytes, width: 480, height: height)
    }

    static func statusList(_ offset: Int, height: Int = 480) -> CGImage {
        var bytes = Array(document(offset: offset, height: height).dataProvider!.data! as Data)
        for y in 0..<height {
            let row = y + offset
            for x in 0..<60 {
                let i = (y * 480 + x) * 4
                bytes[i] = 255; bytes[i + 1] = 255; bytes[i + 2] = 255
                if (8..<20).contains(x), (10..<13).contains(row % 24) {
                    bytes[i + (row / 24) % 2] = 0
                    bytes[i + 2] = 0
                }
            }
        }
        return image(bytes, width: 480, height: height)
    }

    static func indexedView(offset: Int, height: Int = 480, active: Int? = nil, extra: Bool = false) -> CGImage {
        var bytes = Array(shaded(offset, height: height).dataProvider!.data! as Data)
        for y in 0..<height {
            let dash = y / 20 - 4
            let selected = active != nil && (0..<14).contains(dash) && y % 20 < 4
            for x in 0..<60 {
                let value: UInt8 = (selected && (12..<24).contains(x)) || (extra && x == 18 && y == 400)
                    ? (dash == active ? 120 : 211) : 255
                let i = (480 * y + x) * 4
                for c in 0..<3 { bytes[i + c] = value }
            }
        }
        return image(bytes, width: 480, height: height)
    }

    static func shaded(_ offset: Int, height: Int = 480, changeRow: Int? = nil, shadow: Int = 42) -> CGImage {
        let base = document(offset: offset, height: height)
        var bytes = Array(base.dataProvider!.data! as Data)
        for y in 0..<height {
            let alpha = max(0, 12 - y, shadow - (height - 1 - y))
            guard alpha > 0 || y == changeRow else { continue }
            for x in 0..<480 {
                let i = (y * 480 + x) * 4
                let value = UInt8(Int(bytes[i]) * (64 - alpha) / 64)
                for c in 0..<3 { bytes[i + c] = y == changeRow ? 0 : value }
            }
        }
        return image(bytes, width: 480, height: height)
    }

    static func oneLevelTallRedraw(_ original: CGImage) -> CGImage {
        var pixels = Array(original.dataProvider!.data! as Data)
        for y in 160..<286 {
            for x in 200..<216 {
                let i = (y * original.width + x) * 4
                for channel in 0..<3 { pixels[i + channel] += 1 }
            }
        }
        return image(pixels, width: original.width, height: original.height)
    }

    static func sparseWithSidebar(pointY: Int, lowContrast: Bool) -> CGImage {
        let width = 480, height = 480
        var pixels = [UInt8](repeating: 245, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let v: UInt8 = x < 140 ? value(x: x, y: y) : ((x == 300 && y == pointY) ? (lowContrast ? 244 : 40) : 245)
                let i = (y * width + x) * 4
                pixels[i] = v; pixels[i + 1] = v; pixels[i + 2] = v; pixels[i + 3] = 255
            }
        }
        return image(pixels, width: width, height: height)
    }

    static func periodic(offset: Int) -> CGImage {
        let width = 480, height = 480
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let v: UInt8 = (7..<16).contains((y + offset) % 24) && (40..<300).contains(x) ? 45 : 245
                let i = (y * width + x) * 4
                pixels[i] = v; pixels[i + 1] = v; pixels[i + 2] = v
            }
        }
        return image(pixels, width: width, height: height)
    }

    static func rgba(_ source: CGImage) -> [UInt8] {
        var result = [UInt8](repeating: 0, count: source.width * source.height * 4)
        let context = CGContext(data: &result, width: source.width, height: source.height, bitsPerComponent: 8,
                                bytesPerRow: source.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.interpolationQuality = .none
        context.setBlendMode(.copy)
        context.draw(source, in: CGRect(x: 0, y: 0, width: source.width, height: source.height))
        return result
    }

    static func samePixels(_ actual: CGImage, _ expected: CGImage) -> Bool {
        actual.width == expected.width && actual.height == expected.height && rgba(actual) == rgba(expected)
    }
}

