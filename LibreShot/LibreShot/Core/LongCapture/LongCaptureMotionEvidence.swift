import AppKit

/// Additional evidence for an already proposed translation. All positions are native pixel rows.
final class LongCaptureMotionEvidence {
    private struct Pixels {
        let image: CGImage
        let data: CFData
        let base: UnsafePointer<UInt8>
        let alpha: Int

        init?(_ image: CGImage) {
            guard image.bitsPerPixel == 32, image.bitsPerComponent == 8,
                  image.colorSpace?.model == .rgb, image.decode == nil,
                  image.width > 0, image.width <= Int.max / 4,
                  image.bytesPerRow >= image.width * 4,
                  let data = image.dataProvider?.data, let base = CFDataGetBytePtr(data),
                  image.height <= CFDataGetLength(data) / image.bytesPerRow else { return nil }
            let first: Bool
            switch image.alphaInfo {
            case .first, .premultipliedFirst, .noneSkipFirst: first = true
            case .last, .premultipliedLast, .noneSkipLast: first = false
            default: return nil
            }
            let little = image.bitmapInfo.intersection(.byteOrderMask) == .byteOrder32Little
            self.alpha = first == little ? 3 : 0
            self.image = image
            self.data = data
            self.base = base
        }

        func row(_ y: Int) -> UnsafePointer<UInt8> { base + y * image.bytesPerRow }
    }

    private struct BandMotion {
        let shift: Int
        let detailed: Bool
    }

    private let previous: CGImage
    private let current: CGImage
    private lazy var bands = measureBands()
    private var contradictedMatch = false

    init(previous: CGImage, current: CGImage) {
        self.previous = previous
        self.current = current
    }

    var hasConflictingScroll: Bool {
        contradictedMatch || Set(bands.filter { $0.detailed && $0.shift != 0 }.map(\.shift)).count > 1
    }

    func movingBody(match: LongCaptureOverlapMatch, reversed: Bool = false, footerHeight: Int,
                    allowRedraw: Bool = true, bodyStart: Int?) -> LongCaptureSeamVerifier.MovingBody? {
        let first = reversed ? current : previous
        let second = reversed ? previous : current
        let shift = first.height - match.overlapHeight
        if let exact = LongCaptureSeamVerifier.movingBody(previous: first, current: second, shift: shift,
                footerHeight: footerHeight, allowRedraw: allowRedraw, bodyStart: bodyStart) { return exact }
        let length = match.overlapHeight - footerHeight
        guard match.supportsColorComparison, allowRedraw, shift > 0, length >= 24,
              let (a, b) = pixels(first, second) else { return nil }
        defer { withExtendedLifetime((a, b)) {} }
        let displacement = reversed ? -shift : shift
        let conflicting = bands.filter { $0.shift != 0 && $0.shift != displacement }
        if !conflicting.isEmpty {
            contradictedMatch = contradictedMatch || conflicting.contains(where: \.detailed)
            return nil
        }

        // Include the whole overlap. A narrow second pane or sparse text outside
        // the global matcher's selected rows must still agree with the proposed motion.
        var comparison = LongCaptureColorComparison(width: first.width, height: length, alpha: a.alpha)
        for y in 0..<length where !comparison.compare(a.row(y + shift), b.row(y), bytes: 0..<first.width * 4, row: y) {
            return nil
        }
        guard comparison.isValid else { return nil }
        return .init(firstRow: 0, columns: Array(0..<first.width), allowsColorComparison: true)
    }

    private func pixels(_ first: CGImage, _ second: CGImage) -> (Pixels, Pixels)? {
        guard first.width == second.width, first.height == second.height,
              first.bitmapInfo == second.bitmapInfo,
              let ac = first.colorSpace, let bc = second.colorSpace, CFEqual(ac, bc),
              let a = Pixels(first), let b = Pixels(second) else { return nil }
        return (a, b)
    }

    private func measureBands() -> [BandMotion] {
        guard previous.width >= 16, previous.height >= 32,
              let (a, b) = pixels(previous, current) else { return [] }
        defer { withExtendedLifetime((a, b)) {} }
        let height = previous.height
        var motions: [BandMotion] = []
        func inspect(_ columns: Range<Int>) {
            let left = columns.lowerBound * 4, bytes = columns.count * 4
            // Equal screen columns include fixed chrome and large blank margins.
            if (0..<height).allSatisfy({ memcmp(a.row($0) + left, b.row($0) + left, bytes) == 0 }) { return }
            func hashes(_ pixels: Pixels) -> [Int] {
                (0..<height).map { y in
                    var hash = Hasher()
                    hash.combine(bytes: UnsafeRawBufferPointer(start: pixels.row(y) + left, count: bytes))
                    return hash.finalize()
                }
            }
            let u = hashes(a), v = hashes(b)
            let forward = Self.suffixMatches(u, v)
            let backward = Self.suffixMatches(v, u).filter { $0.shift != 0 }
            if forward.count + backward.count == 1 {
                let motion = forward.first ?? BandMotion(shift: -backward[0].shift, detailed: backward[0].detailed)
                let startA = max(0, motion.shift), startB = max(0, -motion.shift)
                // Hashes only locate candidates. Confirm every pixel in the band.
                if (0..<(height - abs(motion.shift))).allSatisfy({ y in
                    memcmp(a.row(startA + y) + left, b.row(startB + y) + left, bytes) == 0
                }) {
                    motions.append(motion)
                    return
                }
            }
            // A narrow pane straddling an initial boundary can hide two different
            // translations in one band. Refine only where motion is still unknown.
            if columns.count >= 12 {
                let middle = columns.lowerBound + columns.count / 2
                inspect(columns.lowerBound..<middle)
                inspect(middle..<columns.upperBound)
            }
        }
        for band in 0..<8 {
            inspect((previous.width * band / 8)..<(previous.width * (band + 1) / 8))
        }
        return motions
    }

    /// Prefix-function search finds every sufficiently long suffix/prefix overlap
    /// in linear time, so periodic lists cannot turn the check into a quadratic scan.
    private static func suffixMatches(_ a: [Int], _ b: [Int]) -> [BandMotion] {
        let n = b.count
        var border = [Int](repeating: 0, count: n)
        var distinct: Set<Int> = [b[0]]
        var firstTexture = n + 1, detailedTexture = n + 1
        for i in 1..<n {
            var j = border[i - 1]
            while j > 0, b[j] != b[i] { j = border[j - 1] }
            if b[j] == b[i] { j += 1 }
            border[i] = j
            if distinct.count < 16, distinct.insert(b[i]).inserted {
                if distinct.count == 2 { firstTexture = i + 1 }
                if distinct.count == 16 { detailedTexture = i + 1 }
            }
        }
        var length = 0
        for row in a {
            while length > 0, b[length] != row { length = border[length - 1] }
            if b[length] == row { length += 1 }
        }
        let minimum = max(24, (n + 2) / 3, firstTexture)
        var found: [BandMotion] = []
        while length >= minimum {
            // Flat-color dithering can reproduce dozens of row patterns in a
            // short cycle. Such a cycle contains no unique moving landmark.
            let period = length - border[length - 1]
            if period > length / 2 {
                found.append(.init(shift: n - length, detailed: length >= detailedTexture))
            }
            if found.count == 2 { break }
            length = border[length - 1]
        }
        return found
    }
}

/// Shared by a pair of screenshots and by a verified revisit across stored strips.
/// Pixel allowances affect comparison only. The document retains the original strips.
struct LongCaptureColorComparison {
    private let width: Int
    private let height: Int
    private let alpha: Int
    private let documentRevisit: Bool
    private var changed: [Int] = []
    private var compared = 0
    private var sawDrift = false
    private var vertical: [Run]

    private struct Run {
        var pair: UInt64 = 0
        var end = -2
        var count = 0

        mutating func accepts(_ value: UInt64, at position: Int) -> Bool {
            count = end == position - 1 && pair == value ? count + 1 : 1
            end = position
            pair = value
            return count < 32
        }
    }

    init(width: Int, height: Int, alpha: Int = 3, documentRevisit: Bool = false) {
        self.width = width
        self.height = height
        self.alpha = alpha
        self.documentRevisit = documentRevisit
        vertical = Array(repeating: Run(), count: width)
    }

    mutating func compare(_ a: UnsafePointer<UInt8>, _ b: UnsafePointer<UInt8>, bytes: Range<Int>, row: Int) -> Bool {
        compared += bytes.count / 4
        if memcmp(a + bytes.lowerBound, b + bytes.lowerBound, bytes.count) == 0 { return true }
        var horizontal = Run()
        for byte in stride(from: bytes.lowerBound, to: bytes.upperBound, by: 4) {
            let u = UnsafeRawPointer(a + byte).loadUnaligned(as: UInt32.self)
            let v = UnsafeRawPointer(b + byte).loadUnaligned(as: UInt32.self)
            if u == v { continue }
            guard a[byte + alpha] == b[byte + alpha] else { return false }
            let x = byte / 4
            let lhs = unsafeBitCast(u, to: SIMD4<UInt8>.self)
            let rhs = unsafeBitCast(v, to: SIMD4<UInt8>.self)
            if (pointwiseMax(lhs, rhs) &- pointwiseMin(lhs, rhs)).max() <= 2 {
                sawDrift = true
                // A solid line changing by one level can be a moving panel.
                let pair = UInt64(u) << 32 | UInt64(v)
                guard horizontal.accepts(pair, at: x), vertical[x].accepts(pair, at: row) else { return false }
            } else {
                guard row < height - 16, changed.count < 128,
                      !documentRevisit || row < 16 else { return false }
                changed.append(row * width + x)
            }
        }
        return true
    }

    var isValid: Bool {
        sawDrift && compared >= 128 && changed.count * 100 <= compared - changed.count &&
            LongCaptureSeamVerifier.hasSmallRedraws(changed, width: width, includingDiagonals: true)
    }
}
