import AppKit

/// Deterministic two-direction replay. No display, app, permissions or private frames.
@main
struct LongCaptureUpwardProbe {
    static let side = 480

    // Rows [-32, 0) are white. A 32px move into this part of a real page
    // looks exactly like pulling the first screen down over a white background.
    static func page(start: Int, height: Int = side, dot: Bool = false) -> CGImage {
        var pixels = [UInt8](repeating: 255, count: side * height * 4)
        for y in 0..<height {
            let row = y + start
            for x in 0..<side {
                if (-32..<0).contains(row) && !(dot && row == -32 && x == 240) { continue }
                var bits = UInt32(truncatingIfNeeded: row * side + x + 1)
                bits ^= bits >> 16; bits &*= 0x7feb352d; bits ^= bits >> 15
                bits &*= 0x846ca68b; bits ^= bits >> 16
                let i = (y * side + x) * 4
                pixels[i] = UInt8(20 + bits % 210)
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
        let cases: [(String, [CGImage], CGImage?)] = [
            ("down", [white, first], page(start: -32, height: 512)),
            ("up-flat", [first, white], nil),
            ("up-dot", [first, page(start: -32, dot: true)], page(start: -32, height: 512, dot: true)),
            ("up-continue", [first, white, page(start: -64)], page(start: -64, height: 544)),
            ("bounce", [first, white, first], first),
            ("gap", [first, page(start: -700)], nil)
        ]
        var errors = 0
        for (name, frames, reference) in cases {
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
            if let reference {
                if output.map({ LongCaptureFrameDeduplicator.samePixels($0, reference) }) != true {
                    print("ERROR: \(name) output differs from the independent page")
                    errors += 1
                }
            } else if name == "gap" && output != nil {
                print("ERROR: missing coverage exported")
                errors += 1
            }
            if name == "up-continue" && warnings > 0 && CommandLine.arguments.contains("--require-continuity") {
                print("ERROR: temporary whitespace broke a continuous upward scroll")
                errors += 1
            }
        }
        if errors > 0 { exit(1) }
    }
}
