import AppKit

/// Deterministic two-direction replay. No display, app, permissions or private frames.
@main
struct LongCaptureUpwardProbe {
    static let side = 480

    enum Expected {
        case exact(CGImage)
        case pending(Int)
        case gap
    }

    // Rows [-32, 0) are white. A 32px move into this part of a real page
    // looks exactly like pulling the first screen down over a white background.
    static func page(start: Int, height: Int = side, blank: Int = 32,
                     dot: Bool = false, chrome: Bool = false, rightStart: Int? = nil,
                     shadowTop: Int = 0, shadowBottom: Int = 0) -> CGImage {
        var pixels = [UInt8](repeating: 255, count: side * height * 4)
        for y in 0..<height {
            let fixed = chrome && (y < 28 || y >= height - 24)
            for x in 0..<side {
                let origin = x < side / 2 ? start : (rightStart ?? start)
                let row = fixed ? 10000 + (y < 28 ? y : height - y) : y + origin - (chrome ? 28 : 0)
                if (-blank..<0).contains(row) && !(dot && row == -32 && x == 240) { continue }
                var bits = UInt32(truncatingIfNeeded: row * side + x + 1)
                bits ^= bits >> 16; bits &*= 0x7feb352d; bits ^= bits >> 15
                bits &*= 0x846ca68b; bits ^= bits >> 16
                let i = (y * side + x) * 4
                let shade = max(0, shadowTop - y, shadowBottom - (height - 1 - y))
                pixels[i] = UInt8((20 + Int(bits % 210)) * (64 - shade) / 64)
                pixels[i + 1] = pixels[i]
                pixels[i + 2] = pixels[i]
            }
        }
        return CGImage(width: side, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: side * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: CGDataProvider(data: Data(pixels) as CFData)!, decode: nil,
            shouldInterpolate: false, intent: .defaultIntent)!
    }

    @MainActor static func main() throws {
        let first = page(start: 0), white = page(start: -32)
        let continued = page(start: -64, height: 544)
        let longMargin = [0, -80, -160, -240, -320, -380, -400].map { page(start: $0, blank: 380) }
        var cases: [(String, [CGImage], Expected)] = [
            ("down", [white, first], .exact(page(start: -32, height: 512))),
            ("up-flat", [first, white, white], .pending(32)),
            ("up-dot-bounce", [first, page(start: -32, dot: true), first], .exact(first)),
            ("up-dot-content", [first, page(start: -32, dot: true), page(start: -64, dot: true)],
             .exact(page(start: -64, height: 544, dot: true))),
            ("up-short", [first, page(start: -1), page(start: -2), page(start: -4), white, white, page(start: -64)],
             .exact(continued)),
            ("up-long", longMargin, .exact(page(start: -400, height: 880, blank: 380))),
            ("up-reverse", [first, white, page(start: -12), first, page(start: 80)], .exact(page(start: 0, height: 560))),
            ("up-again", [first, page(start: 120), first, white, page(start: -64)], .exact(page(start: -64, height: 664))),
            ("up-past-seed", [page(start: 160), first, white, page(start: -64), first], .exact(page(start: -64, height: 704))),
            ("up-fixed-bars", [0, -2, -32, -64].map { page(start: $0, chrome: true) },
             .exact(page(start: -64, height: 544, chrome: true))),
            ("up-long-fixed-bars", [0, -80, -160, -240, -310, -360, -380].map {
                page(start: $0, blank: 360, chrome: true)
            }, .exact(page(start: -380, height: 860, blank: 360, chrome: true))),
            ("up-continue", [first, white, page(start: -64)], .exact(continued)),
            ("bounce", [first, white, first], .exact(first)),
            ("gap", [first, page(start: -700)], .gap),
            ("gap-before-margin", [first, page(start: -700), white], .gap),
            ("gap-after-margin", [first, white, page(start: -700)], .gap),
            ("no-landmark", [first, page(start: -320, blank: 480), page(start: -480, blank: 480)], .gap),
            ("independent-panes", [first, white, page(start: -80, rightStart: -112)], .gap)
        ]
        for (name, bars, top, bottom) in [("fixed", true, 0, 0), ("bottom", false, 0, 42),
                                           ("both", false, 12, 42)] {
            func view(_ offset: Int, height: Int = side) -> CGImage {
                page(start: offset, height: height, chrome: bars, shadowTop: top, shadowBottom: bottom)
            }
            cases += [
                ("\(name)-pause", [0, -32, -32].map { view($0) }, .pending(32)),
                ("\(name)-bounce", [0, -32, 0].map { view($0) }, .exact(view(0))),
                ("\(name)-bounce-steps", [0, -2, -12, -32, -17, 0].map { view($0) }, .exact(view(0))),
                ("\(name)-continue", [0, -32, -64].map { view($0) }, .exact(view(-64, height: 544))),
                ("\(name)-reverse", [120, 0, -32, 0, 160].map { view($0) }, .exact(view(0, height: 640))),
                ("\(name)-gap", [0, -32, -700].map { view($0) }, .gap)
            ]
        }
        let strict = CommandLine.arguments.contains("--require-continuity")
        var errors = 0
        for (name, frames, expected) in cases {
            let accumulator = LongCaptureFrameAccumulator()
            _ = try accumulator.seed(image: frames[0])
            // Inspect the same transition independently, without modifying the app's logging.
            let probe = LongCaptureStitcher()
            _ = probe.append(image: frames[0])
            _ = probe.append(image: frames[1])
            let diagnostics = probe.lastAppendDiagnostics
            var warnings = 0
            for (index, frame) in frames.dropFirst().enumerated() {
                let progress = accumulator.process(frame: .init(image: frame, timestamp: Double(index + 1) / 10))
                if progress?.warning != nil { warnings += 1 }
            }
            let output: CGImage?
            do {
                let image = try accumulator.renderFinalImage()
                guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                    fatalError("Rendered image has no pixels")
                }
                output = cg
            } catch LongCaptureError.incompleteCapture {
                output = nil
            }
            let result = output.map { String($0.height) } ?? "blocked"
            print("\(name)  first=\(diagnostics.outcome)  warnings=\(warnings)  output=\(result)")
            let passed: Bool
            switch expected {
            case .exact(let reference):
                passed = (!strict || warnings == 0)
                    && output.map { LongCaptureFrameDeduplicator.samePixels($0, reference) } == true
            case .pending(let pixels):
                passed = warnings == 0 && output == nil && accumulator.pendingUpperPixels == pixels
                    && accumulator.requiresRangeConfirmation
            case .gap:
                passed = warnings > 0 && output == nil
                    && (try? accumulator.renderFinalImage(allowUnverifiedRange: true)) == nil
            }
            if !passed {
                print("ERROR: \(name) failed the continuity, coverage or pixel check")
                errors += 1
            }
        }
        print("RESULT: \(cases.count - errors)/\(cases.count) upward and control scenarios passed")
        if errors > 0 { exit(1) }
    }
}
