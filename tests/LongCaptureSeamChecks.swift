import AppKit

/// Independent public pixel sequences. No app, desktop, clipboard or user files.
@main
struct LongCaptureSeamChecks {
    private struct Patch {
        let x: Int
        let y: Int
        let width: Int
        let height: Int
    }

    static func main() {
        var results: [[String: Any]] = []
        func check(_ passed: Bool, _ name: String) {
            results.append(["name": name, "passed": passed])
            print("\(passed ? "PASS" : "FAIL"): \(name)")
        }
        func send(_ accumulator: LongCaptureFrameAccumulator, offset: Int, index: Int,
                  footer: Int = 0, patches: [Patch] = []) -> LongCaptureProgress? {
            accumulator.process(frame: .init(image: fixture(offset: offset, footer: footer, patches: patches),
                                              timestamp: Double(index) / 10))
        }
        func exact(_ accumulator: LongCaptureFrameAccumulator, offsets: [Int], footers: [Int], _ name: String) {
            do {
                guard let output = try accumulator.renderFinalImage().cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                    check(false, "\(name): missing CGImage"); return
                }
                check(samePixels(output, expected(offsets: offsets, footers: footers)), name)
            } catch { check(false, "\(name): \(error.localizedDescription)") }
        }
        func incomplete(_ accumulator: LongCaptureFrameAccumulator, _ name: String) {
            do { _ = try accumulator.renderFinalImage(); check(false, name) }
            catch LongCaptureError.incompleteCapture { check(true, name) }
            catch { check(false, "\(name): unexpected \(error.localizedDescription)") }
        }
        func exactOrIncomplete(_ accumulator: LongCaptureFrameAccumulator,
                               offsets: [Int], footers: [Int], _ name: String) {
            do {
                guard let output = try accumulator.renderFinalImage().cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                    check(false, "\(name): missing CGImage"); return
                }
                check(samePixels(output, expected(offsets: offsets, footers: footers)),
                      "\(name): any successful output must match every known pixel")
            } catch LongCaptureError.incompleteCapture {
                check(true, "\(name): explicit incomplete capture")
            } catch { check(false, "\(name): unexpected \(error.localizedDescription)") }
        }

        // Fixed texture outside the moving pane must neither vote for motion
        // nor change the row background used to compare its aligned pixels.
        let clean = LongCaptureFrameAccumulator()
        for (index, offset) in [0, 120, 240].enumerated() {
            let progress = send(clean, offset: offset, index: index)
            check(progress?.warning == nil && progress?.appendedPixelHeight == 480 + offset,
                  "textured fixed sidebar and 60px header preserve offset \(offset)")
        }
        exact(clean, offsets: [0, 120, 240], footers: [0, 0, 0],
              "fixed sidebar/header output preserves known body and copied sidebar pixels")

        let reverse = LongCaptureFrameAccumulator()
        for (index, offset) in [0, 120, 240, 180, 120, 360].enumerated() {
            let progress = send(reverse, offset: offset, index: index)
            check(progress?.warning == nil, "reverse revisit beside fixed sidebar remains connected at \(offset)")
        }
        exact(reverse, offsets: [0, 120, 240, 360], footers: [0, 0, 0, 0],
              "reverse revisit leaves the committed forward frontier and exact 840px output")

        for displacement in [-96, 96] {
            let accumulator = LongCaptureFrameAccumulator()
            let seed = scrollbarPage(offset: 144, thumb: 116)
            let next = scrollbarPage(offset: 144 + displacement, thumb: 116 + displacement / 12)
            _ = accumulator.process(frame: .init(image: seed, timestamp: 0))
            let progress = accumulator.process(frame: .init(image: next, timestamp: 1))
            check(progress?.warning == nil && progress?.appendedPixelHeight == 576,
                  "native-style right scrollbar does not block motion \(displacement)")
            let low = min(144, 144 + displacement), high = max(144, 144 + displacement)
            let first = canonicalBytes(scrollbarPage(offset: low))
            let second = canonicalBytes(scrollbarPage(offset: high))
            if let result = try? accumulator.renderFinalImage().cgImage(forProposedRect: nil, context: nil, hints: nil) {
                check(canonicalBytes(result) == first + second.suffix(96 * 480 * 4),
                      "all revealed pixels are exported in order with a clean margin at \(displacement)")
            } else {
                check(false, "scrollbar above a blank gutter still produces an output at \(displacement)")
            }
        }

        let edgePane = LongCaptureFrameAccumulator()
        _ = edgePane.process(frame: .init(image: scrollbarPage(offset: 144, thumb: 116, paneOffset: 144), timestamp: 0))
        let conflictAtEdge = edgePane.process(frame: .init(
            image: scrollbarPage(offset: 240, thumb: 124, paneOffset: 192), timestamp: 1))
        check(conflictAtEdge?.warning != nil && conflictAtEdge?.appendedPixelHeight == 480,
              "an independently scrolling pane at the right edge cannot be discarded as a scrollbar")
        incomplete(edgePane, "a different right-edge scroll distance still blocks export")

        let deepRevisit = LongCaptureFrameAccumulator(limits: .init(residentDocumentBytes: 0))
        let forwardOffsets = [0, 120, 240, 360, 480, 600, 690, 810]
        let revisitOffsets = [480, 360, 240, 120, 0, 120, 240, 360, 480, 570]
        let offsets = Array(forwardOffsets.prefix(6)) + revisitOffsets + forwardOffsets.suffix(2)
        var farthest = 0
        var stayedConnected = true
        for (index, offset) in offsets.enumerated() {
            let frame = fixture(offset: offset, footer: 20, patches: [], useCaptureFormat: true)
            let progress = deepRevisit.process(frame: .init(image: frame, timestamp: Double(index) / 10))
            farthest = max(farthest, offset)
            if progress?.warning != nil || progress?.appendedPixelHeight != 480 + farthest {
                stayedConnected = false
            }
        }
        check(stayedConnected, "deep revisit with fixed chrome connects across spilled strips and resumes past the frontier")
        exact(deepRevisit, offsets: forwardOffsets, footers: forwardOffsets.map { _ in 20 },
              "deep revisit and resumed scrolling render exactly the forward-only document")

        // Start midway, move past both initial edges, cross the upper edge
        // from an interior position, then finish inside the recorded range.
        for footer in [0, 20] {
            let both = LongCaptureFrameAccumulator(limits: .init(residentDocumentBytes: 0))
            var low = 680, high = low
            let path = [680, 550, 430, 310, 190, 250, 120, 0, 130, 260, 390, 520, 650, 780, 910, 790]
            for (i, offset) in path.enumerated() {
                low = min(low, offset)
                high = max(high, offset)
                let progress = send(both, offset: offset, index: i, footer: footer)
                check(progress?.warning == nil && progress?.appendedPixelHeight == 480 + high - low,
                      "bidirectional extent at offset \(offset), fixed footer \(footer)")
            }
            let output = try? both.renderFinalImage().cgImage(forProposedRect: nil, context: nil, hints: nil)
            let expectedHeight = 480 + high - low
            let correct = output.map { rendered in
                guard rendered.height == expectedHeight else { return false }
                let bytes = canonicalBytes(rendered)
                for y in 0..<expectedHeight {
                    // The sidebar stays at a viewport position. The moving pane
                    // has an independent world coordinate, with one header/footer.
                    for x in 100..<480 {
                        let v: UInt8 = y >= expectedHeight - footer ? 90 : value(x: x, y: y < 60 ? y : low + y)
                        if bytes[(y * 480 + x) * 4] != v { return false }
                    }
                }
                return true
            }
            check(correct == true, "all body pixels in world order, one header and footer \(footer)")
        }

        let upward = LongCaptureFrameAccumulator()
        _ = send(upward, offset: 1200, index: 0)
        _ = send(upward, offset: 1080, index: 1)
        let gap = send(upward, offset: 0, index: 2)
        check(gap?.warning != nil && gap?.appendedPixelHeight == 600, "upward gap keeps the upper edge intact")
        incomplete(upward, "upward gap blocks a partial export")
        _ = send(upward, offset: 1080, index: 3)
        let resumed = send(upward, offset: 960, index: 4)
        check(resumed?.warning == nil && resumed?.appendedPixelHeight == 720,
              "return to upper edge after a gap and continue upward")

        let limited = LongCaptureFrameAccumulator(limits: .init(maximumOutputBytes: 600 * 480 * 4))
        _ = send(limited, offset: 240, index: 0)
        _ = send(limited, offset: 120, index: 1)
        let capped = send(limited, offset: 0, index: 2)
        check(capped?.warning != nil && capped?.appendedPixelHeight == 600,
              "upper growth respects the output limit without changing the document")
        _ = send(limited, offset: 120, index: 3)
        let preserved = try? limited.renderFinalImage().cgImage(forProposedRect: nil, context: nil, hints: nil)
        check(preserved?.height == 600, "last accepted upper edge remains exportable after limit recovery")

        // A caret/hover can remain at the same screen location while the body
        // scrolls. Alignment exposes both the old and new small repaint patch.
        let caret = Patch(x: 200, y: 250, width: 4, height: 4)
        for footer in [0, 20] {
            let local = LongCaptureFrameAccumulator()
            _ = send(local, offset: 0, index: 0, footer: footer)
            for (index, offset) in [120, 240].enumerated() {
                let progress = send(local, offset: offset, index: index + 1, footer: footer, patches: [caret])
                check(progress?.warning == nil && progress?.appendedPixelHeight == 480 + offset,
                      "same-screen 4x4 repaint survives consecutive 120px motion with footer \(footer), offset \(offset)")
            }
            exact(local, offsets: [0, 120, 240], footers: [footer, footer, footer],
                  "two transient repaint locations preserve the known output and single footer \(footer)")
        }

        // The header can repaint while the body moves; its pixels at zero
        // displacement must remain within the same bounded transient budget.
        let header = LongCaptureFrameAccumulator()
        _ = send(header, offset: 0, index: 0)
        _ = send(header, offset: 120, index: 1, patches: [Patch(x: 200, y: 25, width: 4, height: 4)])
        _ = send(header, offset: 240, index: 2, patches: [Patch(x: 200, y: 25, width: 4, height: 4)])
        exact(header, offsets: [0, 120, 240], footers: [0, 0, 0],
              "fixed-header repaint concurrent with motion preserves the exact known document")

        // Local tolerance is restricted to a pair of isolated transient patches,
        // far enough from the seam to leave its entering rows independently valid.
        let three = LongCaptureFrameAccumulator()
        _ = send(three, offset: 0, index: 0)
        let threeProgress = send(three, offset: 120, index: 1, patches: [
            Patch(x: 200, y: 150, width: 2, height: 2),
            Patch(x: 300, y: 220, width: 2, height: 2),
            Patch(x: 400, y: 290, width: 2, height: 2)
        ])
        check(threeProgress?.warning != nil && threeProgress?.appendedPixelHeight == 480,
              "three separated repaint patches cannot use the two-patch motion tolerance")
        incomplete(three, "three unsupported patches never export an accepted prefix")

        let edge = LongCaptureFrameAccumulator()
        _ = send(edge, offset: 0, index: 0)
        let edgeProgress = send(edge, offset: 120, index: 1,
                                patches: [Patch(x: 200, y: 350, width: 4, height: 4)])
        check(edgeProgress?.warning != nil && edgeProgress?.appendedPixelHeight == 480,
              "repaint within 16px of the overlap seam cannot excuse changed entering pixels")
        incomplete(edge, "changed pixels near the seam remain explicitly incomplete")

        let oversized = LongCaptureFrameAccumulator()
        _ = send(oversized, offset: 0, index: 0)
        let oversizedProgress = send(oversized, offset: 120, index: 1,
                                     patches: [Patch(x: 200, y: 200, width: 13, height: 10)])
        check(oversizedProgress?.warning != nil && oversizedProgress?.appendedPixelHeight == 480,
              "130 changed overlap pixels remain outside the bounded repaint tolerance")
        incomplete(oversized, "over-budget repaint never exports an accepted prefix")

        for footers in [[0, 0, 20, 20], [20, 20, 40, 40], [20, 20, 0, 0]] {
            let dynamic = LongCaptureFrameAccumulator()
            let offsets = [0, 120, 240, 360]
            for (index, offset) in offsets.enumerated() {
                _ = send(dynamic, offset: offset, index: index, footer: footers[index])
            }
            exactOrIncomplete(dynamic, offsets: offsets, footers: footers,
                              "dynamic footer \(footers) cannot silently save duplicated or missing rows")
        }

        for finalFooter in [0, 40] {
            let changedReverse = LongCaptureFrameAccumulator()
            for (index, offset) in [0, 120, 240].enumerated() {
                _ = send(changedReverse, offset: offset, index: index, footer: 20)
            }
            let progress = send(changedReverse, offset: 120, index: 3, footer: finalFooter)
            check(progress?.warning != nil,
                  "reverse revisit with changed footer 20 to \(finalFooter) cannot bypass geometry validation")
            incomplete(changedReverse,
                       "changed reverse footer \(finalFooter) cannot export a stale accepted footer")
        }

        // Independently known world positions. A revisit must leave the original
        // pixels in place, even when the same row is drawn a shade differently.
        let chat = LongCaptureFrameAccumulator(limits: .init(residentDocumentBytes: 0))
        var reference: [UInt8] = []
        var frontier = 0
        for (index, offset) in [0, 109, 235, 109, 43, 182, 324].enumerated() {
            let frame = scrollingPage(offset: offset, shade: index % 3)
            let progress = chat.process(frame: .init(image: frame, timestamp: Double(index)))
            if offset + 480 > frontier {
                let bytes = frame.dataProvider!.data! as Data
                reference.append(contentsOf: bytes[((frontier - offset) * 480 * 4)...])
                frontier = offset + 480
            }
            check(progress?.warning == nil && progress?.appendedPixelHeight == frontier,
                  "slight color drift keeps the correct position at \(offset)")
        }
        if let output = try? chat.renderFinalImage().cgImage(forProposedRect: nil, context: nil, hints: nil) {
            check(samePixels(output, image(reference, height: frontier)),
                  "returning across stored strips preserves every original output pixel")
        } else { check(false, "color drift and revisits must produce a complete image") }

        // The page moves 131px but a faint 29px-wide column moves only 79px.
        // It crosses an initial band boundary. Repeating 52 rows would look plausible.
        let panes = LongCaptureFrameAccumulator()
        let first = scrollingPage(offset: 0, shade: 0, paneOffset: 0)
        _ = panes.process(frame: .init(image: first, timestamp: 0))
        let conflict = panes.process(frame: .init(image: scrollingPage(offset: 131, shade: 0, paneOffset: 79),
                                                 timestamp: 1))
        check(conflict?.warning?.contains("其中一栏") == true && conflict?.appendedPixelHeight == 480,
              "independent scrolling in a narrow column explains the conflict and keeps the last good height")
        incomplete(panes, "two independent scroll distances block export")
        _ = panes.process(frame: .init(image: first, timestamp: 2))
        let aligned = panes.process(frame: .init(image: scrollingPage(offset: 131, shade: 0, paneOffset: 131),
                                                timestamp: 3))
        check(aligned?.warning == nil && aligned?.appendedPixelHeight == 611,
              "returning to the last good position and scrolling in sync recovers")

        // The same clipped curves can be drawn with slightly different edge
        // coverage. A changed glyph or a moved edge in the same location cannot.
        let edgeSeed = edgePage(offset: 0, redraw: false)
        for (name, center, shouldConnect) in [
            ("antialias coverage of the same contour", [118, 118, 118], true),
            ("a contour shifted by one full pixel", [210, 210, 210], false),
            ("a different ink color at the same contour", [110, 125, 110], false)
        ] {
            let accumulator = LongCaptureFrameAccumulator()
            _ = accumulator.process(frame: .init(image: edgeSeed, timestamp: 0))
            let next = edgePage(offset: 109, redraw: true, center: center)
            let progress = accumulator.process(frame: .init(image: next, timestamp: 1))
            if shouldConnect {
                let first = edgeSeed.dataProvider!.data! as Data
                let last = next.dataProvider!.data! as Data
                let reference = Array(first) + last.suffix(109 * 480 * 4)
                let rendered = try? accumulator.renderFinalImage().cgImage(forProposedRect: nil, context: nil, hints: nil)
                check(progress?.appendedPixelHeight == 589 && rendered.map { samePixels($0, image(reference, height: 589)) } == true, name)
            } else {
                check(progress?.warning != nil && progress?.appendedPixelHeight == 480, name)
                incomplete(accumulator, name + " must block export")
            }
        }

        let failed = results.filter { ($0["passed"] as? Bool) == false }.count
        let report: [String: Any] = ["suite": "LongCaptureSeamChecks", "assertions": results.count,
                                     "passed": results.count - failed, "failed": failed,
                                     "results": results,
                                     "scope": "generated public pixels; no desktop or app; expected full pixels are built independently"]
        if let path = ProcessInfo.processInfo.environment["LIBRESHOT_SEAM_QA_OUTPUT"] {
            do {
                try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
                    .write(to: URL(fileURLWithPath: path), options: .atomic)
            } catch { print("FAIL: write QA evidence: \(error)"); exit(1) }
        }
        print("RESULT: \(results.count - failed)/\(results.count) passed; \(failed) failures")
        if failed > 0 { exit(1) }
    }

    private static func value(x: Int, y: Int) -> UInt8 {
        var bits = UInt32(truncatingIfNeeded: y * 480 + x + 1)
        bits ^= bits >> 16; bits &*= 0x7feb352d; bits ^= bits >> 15
        bits &*= 0x846ca68b; bits ^= bits >> 16
        return UInt8(20 + bits % 210)
    }

    private static func scrollingPage(offset: Int, shade: Int, paneOffset: Int? = nil) -> CGImage {
        var pixels = [UInt8](repeating: 255, count: 480 * 480 * 4)
        for y in 0..<480 {
            for x in 0..<480 {
                let world = y + offset
                let tint = (x + y * 5 + shade) % 7 == 0 ? 1 : 0
                var v = value(x: x, y: world) + UInt8(tint)
                if let paneOffset, (231..<260).contains(x) {
                    let row = y + paneOffset
                    let ink = row % 23 < 8 && value(x: x, y: row) < 110
                    v = ink ? 151 : 150
                }
                let i = (y * 480 + x) * 4
                pixels[i] = v
                pixels[i + 1] = v
                pixels[i + 2] = v
            }
        }
        return image(pixels, height: 480)
    }

    private static func scrollbarPage(offset: Int, thumb: Int? = nil, paneOffset: Int? = nil) -> CGImage {
        var pixels = canonicalBytes(scrollingPage(offset: offset, shade: offset * 5 % 7))
        for y in 0..<480 {
            for x in 445..<480 {
                // A separate one-pixel screen border sits beside the scrollbar.
                // It must not invalidate the track or be cleaned from the export.
                var gray: UInt8 = x == 445 ? 247 : 255
                if let thumb, (454..<474).contains(x), (6..<474).contains(y) {
                    gray = 243
                    let inset = min(2, min(x - 454, 473 - x))
                    if (thumb - inset..<(thumb + 44 + inset)).contains(y) { gray = 121 }
                }
                if let paneOffset, (454..<474).contains(x), (y + paneOffset) % 23 < 6 {
                    gray = value(x: x, y: y + paneOffset)
                }
                let i = (y * 480 + x) * 4
                pixels[i] = gray
                pixels[i + 1] = gray
                pixels[i + 2] = gray
            }
        }
        return image(pixels, height: 480)
    }

    private static func edgePage(offset: Int, redraw: Bool, center: [Int] = [110, 110, 110]) -> CGImage {
        let base = scrollingPage(offset: offset, shade: redraw ? 1 : 0)
        var bytes = Array(base.dataProvider!.data! as Data)
        for y in 0..<480 {
            // Curves enter and leave the overlap at independent document rows.
            let row = y + offset
            let inset = row % 43
            guard inset < 12 else { continue }
            let edge = 210 + (inset * inset) / 24
            for x in (edge - 4)...(edge + 4) {
                let i = (y * 480 + x) * 4
                for c in 0..<3 {
                    bytes[i + c] = UInt8(x == edge ? center[c] : (x < edge ? 30 : 210))
                }
            }
        }
        return image(bytes, height: 480)
    }

    private static func fixture(offset: Int, footer: Int, patches: [Patch], useCaptureFormat: Bool = false) -> CGImage {
        var pixels = [UInt8](repeating: 255, count: 480 * 480 * 4)
        for y in 0..<480 {
            for x in 0..<480 {
                var v = value(x: x, y: y + offset)
                if y < 60 || x < 100 { v = value(x: x, y: y) }
                if footer > 0 && y >= 480 - footer { v = 90 }
                let i = (y * 480 + x) * 4
                pixels[i] = v; pixels[i + 1] = v; pixels[i + 2] = v
            }
        }
        for patch in patches {
            for y in patch.y..<(patch.y + patch.height) {
                for x in patch.x..<(patch.x + patch.width) {
                    let i = (y * 480 + x) * 4
                    pixels[i] = 250; pixels[i + 1] = 250; pixels[i + 2] = 250
                }
            }
        }
        if useCaptureFormat {
            // The fixture is opaque grayscale, so RGBA and BGRA use the same bytes.
            let bgra: CGBitmapInfo = [.byteOrder32Little, .init(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue)]
            return image(pixels, height: 480, bitmapInfo: bgra)
        }
        return image(pixels, height: 480)
    }

    /// Build the reference from the independently known document coordinates,
    /// copying only newly revealed rows and the last footer. No matcher/store API.
    private static func expected(offsets: [Int], footers: [Int]) -> CGImage {
        var pixels: [UInt8] = []
        var worldEnd = 0
        for (index, offset) in offsets.enumerated() {
            let source = fixture(offset: offset, footer: footers[index], patches: [])
            let data = Array(source.dataProvider!.data! as Data)
            let bodyEnd = 480 - footers[index]
            let newWorldEnd = offset + bodyEnd
            let addedRows = newWorldEnd - worldEnd
            let sourceStart = index == 0 ? 0 : bodyEnd - addedRows
            pixels.append(contentsOf: data[(sourceStart * 480 * 4)..<(bodyEnd * 480 * 4)])
            worldEnd = newWorldEnd
        }
        let footer = footers.last!
        if footer > 0 {
            let finalFrame = fixture(offset: offsets.last!, footer: footer, patches: [])
            let data = Array(finalFrame.dataProvider!.data! as Data)
            pixels.append(contentsOf: data[((480 - footer) * 480 * 4)..<data.count])
        }
        return image(pixels, height: pixels.count / (480 * 4))
    }

    private static func image(_ pixels: [UInt8], height: Int,
                              bitmapInfo: CGBitmapInfo = .init(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)) -> CGImage {
        CGImage(width: 480, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: 480 * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: bitmapInfo,
                provider: CGDataProvider(data: Data(pixels) as CFData)!, decode: nil,
                shouldInterpolate: false, intent: .defaultIntent)!
    }

    private static func canonicalBytes(_ source: CGImage) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: source.width * source.height * 4)
        let context = CGContext(data: &bytes, width: source.width, height: source.height,
                                bitsPerComponent: 8, bytesPerRow: source.width * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setBlendMode(.copy)
        context.interpolationQuality = .none
        context.draw(source, in: CGRect(x: 0, y: 0, width: source.width, height: source.height))
        return bytes
    }

    private static func samePixels(_ output: CGImage, _ reference: CGImage) -> Bool {
        output.width == reference.width && output.height == reference.height &&
            canonicalBytes(output) == canonicalBytes(reference)
    }
}
