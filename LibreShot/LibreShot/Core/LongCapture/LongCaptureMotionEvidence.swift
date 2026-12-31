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

    /// An AppKit-style scrollbar has a long neutral track and one thumb, in a
    /// narrow flat gutter. Its thumb moves by a different distance from the page.
    /// Remove only that gutter's chrome so it cannot veto motion or repeat at seams.
    static func removingScrollbar(from image: CGImage, maximumBytes: Int,
                                  fixedIndex: NavigationIndex? = nil) -> CGImage {
        guard image.width >= 128, image.height >= 96, image.bytesPerRow > 0,
              image.height <= maximumBytes / image.bytesPerRow,
              let pixels = Pixels(image), let space = image.colorSpace else { return image }
        defer { withExtendedLifetime(pixels.data) {} }
        var gutters = [scrollbarGutter(in: pixels)].compactMap { $0 }
        if let fixedIndex, indexGutter(in: pixels) == fixedIndex {
            gutters.append(fixedIndex.columns)
        }
        guard !gutters.isEmpty else { return image }
        let width = image.width, height = image.height
        let stride = image.bytesPerRow
        var data = Data(bytes: pixels.base, count: height * stride)
        data.withUnsafeMutableBytes { bytes in
            guard let base = bytes.baseAddress else { return }
            for y in 0..<height {
                let row = base.advanced(by: y * stride)
                for gutter in gutters {
                    let backdrop = pixels.row(y) + gutter.upperBound * 4
                    for x in gutter { memcpy(row.advanced(by: x * 4), backdrop, 4) }
                }
            }
        }
        guard let provider = CGDataProvider(data: data as CFData),
              let clean = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: stride, space: space, bitmapInfo: image.bitmapInfo, provider: provider,
                decode: nil, shouldInterpolate: false, intent: image.renderingIntent) else { return image }
        return clean
    }

    struct NavigationIndex: Equatable {
        let columns: Range<Int>
        let rows: IndexSet
        let colors: Set<UInt32>

        // A periodic list can look stationary after scrolling by whole rows.
        // Require evidence inside the overlap that the marks did NOT travel
        // with the body. The sign is immaterial for identical screen positions.
        func conflictsWithTranslation(_ distance: Int, height: Int) -> Bool {
            guard distance > 0, distance < height else { return false }
            return (0..<(height - distance)).contains { rows.contains($0) != rows.contains($0 + distance) }
        }
    }

    static func navigationIndex(in image: CGImage) -> NavigationIndex? {
        guard image.width >= 128, image.height >= 96, let pixels = Pixels(image) else { return nil }
        defer { withExtendedLifetime(pixels.data) {} }
        return indexGutter(in: pixels)
    }

    /// Some scroll views use an index of short, evenly spaced marks instead
    /// of a thumb. Require an isolated strip, identical solid rectangles and
    /// a separate active shade. Never trim the width of the selection.
    private static func indexGutter(in pixels: Pixels) -> NavigationIndex? {
        let width = min(96, pixels.image.width / 8)
        let background = pixels.row(0)
        guard background[pixels.alpha] == 255 else { return nil }
        var columns: Range<Int>?, marks = IndexSet(), colors = Set<UInt32>()
        for y in 0..<pixels.image.height {
            let row = pixels.row(y)
            guard memcmp(row, background, 4) == 0 else { return nil }
            let end = columns.map { $0.upperBound + 4 } ?? width
            guard let left = (1..<end).first(where: { memcmp(row + $0 * 4, background, 4) != 0 }) else { continue }
            let color = row + left * 4
            guard left >= 4, color[pixels.alpha] == 255 else { return nil }
            var right = left + 1
            while right < end && memcmp(color, row + right * 4, 4) == 0 { right += 1 }
            let range = left..<right
            guard (4...32).contains(range.count), right + 4 <= end, columns == nil || columns == range,
                  (right..<end).allSatisfy({ memcmp(row + $0 * 4, background, 4) == 0 }) else { return nil }
            colors.insert(UnsafeRawPointer(color).loadUnaligned(as: UInt32.self))
            guard colors.count <= 3 else { return nil }
            columns = range
            marks.insert(y)
        }
        let runs = Array(marks.rangeView)
        guard let columns, colors.count >= 2, runs.count >= 6 else { return nil }
        let thickness = runs[0].count, spacing = runs[1].lowerBound - runs[0].lowerBound
        guard thickness < columns.count, spacing >= 2 * thickness,
              runs.enumerated().allSatisfy({ i, run in
                  run.count == thickness && run.lowerBound == runs[0].lowerBound + i * spacing
              }) else { return nil }
        return NavigationIndex(columns: columns, rows: marks, colors: colors)
    }

    private static func scrollbarGutter(in pixels: Pixels) -> Range<Int>? {
        let width = pixels.image.width, height = pixels.image.height
        let reference = pixels.row(height / 2) + (width - 1) * 4
        let color = (0..<4).filter { $0 != pixels.alpha }
        let channel = color[0], background = Int(reference[channel])
        let sign = background >= 128 ? 1 : -1
        func depth(_ pixel: UnsafePointer<UInt8>) -> Int {
            (background - Int(pixel[channel])) * sign
        }
        func isNeutral(_ pixel: UnsafePointer<UInt8>) -> Bool {
            pixel[pixels.alpha] == 255 && color.dropFirst().allSatisfy {
                abs(Int(pixel[$0]) - Int(pixel[channel])) <= 2
            }
        }
        guard isNeutral(reference) else { return nil }

        // The thumb can cover a sample row. Find the bare track on any one of
        // several rows, then verify its profile independently over the frame.
        let search = (width - 35)..<(width - 2)
        for y in [height / 2, height / 4, height * 3 / 4] {
            let sample = pixels.row(y)
            func isTrack(_ x: Int) -> Bool { (6...40).contains(depth(sample + x * 4)) }
            guard let right = search.last(where: isTrack), (2...12).contains(width - 1 - right) else { continue }
            // Start at the rightmost run. A separate border or nearby text is
            // outside the track and still goes through ordinary seam checks.
            let left = (search.lowerBound..<right).last(where: { !isTrack($0) }).map { $0 + 1 } ?? search.lowerBound
            let trackWidth = right - left + 1
            guard (6...28).contains(trackWidth) else { continue }
            let gutter = (left - 4)..<min(width - 2, right + 5)
            let profile = gutter.map { depth(sample + $0 * 4) }
            let thumbThreshold = 42
            var trackRows = 0, thumbStart: Int?, thumbEnd: Int?, fullThumbRows = 0
            var valid = true
            let flanks = [gutter.lowerBound - 1, gutter.upperBound, gutter.upperBound + 1]
            for rowIndex in 0..<height {
                let row = pixels.row(rowIndex)
                guard flanks.allSatisfy({ x in
                    let pixel = row + x * 4
                    return isNeutral(pixel) && abs(depth(pixel)) <= 2
                }) else { valid = false; break }
                var strong = 0, firstStrong = 0, lastStrong = 0
                var followsProfile = true, fitsThumb = true
                for (index, x) in gutter.enumerated() {
                    let pixel = row + x * 4
                    let value = depth(pixel)
                    guard isNeutral(pixel), value >= -2 else { valid = false; break }
                    let delta = value - profile[index]
                    if abs(delta) > 3 {
                        followsProfile = false
                        fitsThumb = fitsThumb && delta > 0 && (left - 2...right + 2).contains(x)
                    }
                    if value >= thumbThreshold {
                        if strong == 0 { firstStrong = x }
                        lastStrong = x
                        strong += 1
                    }
                }
                guard valid else { break }
                if followsProfile { trackRows += 1 }
                if strong > 0 || (!followsProfile && rowIndex >= 24 && rowIndex < height - 24) {
                    // A rounded tip can change the track before a dark core appears.
                    guard fitsThumb, strong == 0 || lastStrong - firstStrong + 1 == strong,
                          thumbEnd.map({ rowIndex - $0 == 1 }) ?? true else { valid = false; break }
                    thumbStart = thumbStart ?? rowIndex
                    thumbEnd = rowIndex
                    if strong >= trackWidth / 2 { fullThumbRows += 1 }
                }
            }
            guard valid, trackRows >= height / 2, fullThumbRows >= 8,
                  let start = thumbStart, let end = thumbEnd, end - start + 1 >= 12,
                  end - start + 1 <= height / 3 else { continue }

            return gutter
        }
        return nil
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

    /// Only for two snapshots taken *before* releasing the selection overlay.
    /// The second uses the live stream's region geometry. Do not apply this
    /// tolerance to stream frames: small real movements can look identical.
    func initialSelectionBeforeScrolling() -> CGImage {
        guard let (a, b) = pixels(previous, current) else { return previous }
        defer { withExtendedLifetime((a, b)) {} }
        for y in 0..<previous.height {
            let first = a.row(y), second = b.row(y)
            if memcmp(first, second, previous.width * 4) == 0 { continue }
            for index in 0..<(previous.width * 4) where first[index] != second[index] {
                if index % 4 == a.alpha || abs(Int(first[index]) - Int(second[index])) > 2 {
                    return previous
                }
            }
        }
        return current
    }

    /// A fractionally displaced bounce can change every row. Exclude it
    /// from the later range prompt only when each interior sample lies
    /// between the corresponding source sample and the same adjacent row.
    /// This never approves a frame for stitching or completion.
    var resemblesSubpixelBounce: Bool {
        guard previous.height >= 3, let (a, b) = pixels(previous, current) else { return false }
        defer { withExtendedLifetime((a, b)) {} }
        var up = true, down = true
        for y in 1..<(previous.height - 1) {
            let center = a.row(y), above = a.row(y - 1), below = a.row(y + 1), observed = b.row(y)
            for i in 0..<(previous.width * 4) where observed[i] != center[i] {
                let value = observed[i]
                up = up && (min(center[i], above[i])...max(center[i], above[i])).contains(value)
                down = down && (min(center[i], below[i])...max(center[i], below[i])).contains(value)
                if !up && !down { return false }
            }
        }
        return true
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
        for y in 0..<length {
            guard comparison.compare(a.row(y + shift), b.row(y), bytes: 0..<first.width * 4, row: y,
                                     verticalStride: (first.bytesPerRow, second.bytesPerRow)) else { return nil }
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

    /// Translucent controls composite differently over each screenful. The
    /// document under them still moves as a unit. Locate that translation via
    /// unique whole rows, then prove a contiguous, unobscured interior seam.
    struct ViewportMotion {
        let shift: Int
        let top: Int
        let bottom: Int
        var repaint: IndexSet?
    }

    func viewportMotion(edges: (top: Int, bottom: Int)?, tracking: Bool) -> ViewportMotion? {
        let h = previous.height, w = previous.width
        guard h >= 128, w >= 32, let (a, b) = pixels(previous, current) else { return nil }
        defer { withExtendedLifetime((a, b)) {} }
        let (u, v) = fingerprints(a, b)
        if edges == nil && u == v { return nil }

        let left = Self.uniqueRows(u), right = Self.uniqueRows(v)
        var votes: [Int: Int] = [:]
        for (key, i) in left where i >= 0 {
            if let j = right[key], j >= 0 { votes[i - j, default: 0] += 1 }
        }
        // Repeated toolbars and message labels can vote for a second shift.
        // Count only explanations that survive the full interior comparison.
        let candidates = votes.filter { $0.value >= 16 && ($0.key != 0 || tracking || edges != nil) }
        guard candidates.count <= 8 else { return nil }
        var verified: ViewportMotion?
        for shift in candidates.keys {
            guard let motion = verify(shift) else { continue }
            guard verified == nil else { return nil }
            verified = motion
        }
        // Consecutive messages can share every individual text row. Once
        // the chrome is known, the full ordered body can still have exactly
        // one valid alignment. Never infer new insets from repeated content.
        if verified == nil, let edges, edges.top + edges.bottom < h {
            let rows = edges.top..<(h - edges.bottom)
            if let shift = Self.exactShift(a, b, previous: Array(u[rows]), current: Array(v[rows]),
                                           firstRow: rows.lowerBound) {
                return ViewportMotion(shift: shift, top: edges.top, bottom: edges.bottom)
            }
        }
        return verified

        func verify(_ shift: Int) -> ViewportMotion? {
            let startA = max(0, shift), startB = max(0, -shift)
            let overlap = h - abs(shift)
            let knownTop = edges?.top ?? 0, knownBottom = edges?.bottom ?? 0
            func differs(_ y: Int) -> Bool { u[startA + y] != v[startB + y] }

            // Zero and nonzero displacements compete on exactly the same
            // landmarks. Only unique rows vote. Repeated text can corroborate
            // the displacement across the rest of the body.
            func verifyBody(top: Int, bottom: Int) -> ViewportMotion? {
                let end = overlap - bottom
                guard end - top >= max(64, h / 8) else { return nil }
                let rows = top..<end
                var changed = IndexSet(), landmarks = 0
                var transitions = [Int](repeating: 0, count: 4)
                for y in rows {
                    if differs(y) {
                        changed.insert(y)
                        if changed.count > rows.count / 4 { return nil }
                        continue
                    }
                    let key = u[startA + y]
                    if left[key] == startA + y && right[key] == startB + y { landmarks += 1 }
                    if y > top, key != u[startA + y - 1], !differs(y - 1) {
                        transitions[(y - top) * 4 / rows.count] += 1
                    }
                    guard memcmp(a.row(startA + y), b.row(startB + y), w * 4) == 0 else { return nil }
                }
                guard landmarks >= 16 else { return nil }
                if changed.isEmpty {
                    // Plain translations still use the document's usual seam checks.
                    guard edges != nil || top + bottom > 0 else { return nil }
                    return ViewportMotion(shift: shift, top: top, bottom: bottom)
                }
                let supported = transitions.filter { $0 >= 4 }.count
                guard supported >= (tracking ? 2 : 3),
                      Self.alignedRepaint(a, b, shift: shift, rows: rows, changed: changed) else { return nil }
                changed.shift(startingAt: 0, by: startB)
                return ViewportMotion(shift: shift, top: top, bottom: bottom, repaint: changed)
            }

            if let motion = verifyBody(top: knownTop, bottom: knownBottom) { return motion }
            guard shift != 0 || edges != nil else { return nil }
            let limit = min(320, h / 4, overlap / 3)
            // A control and an edge shadow can appear in the same frame.
            // Grow a mask only for a broad effect connected to that edge.
            // A clean run separates interior changes from the shadow.
            func edgeDepth(_ known: Int, atTop: Bool) -> Int {
                guard known < limit else { return known }
                var depth = known, clean = 0, broad = false
                for i in known..<limit {
                    let y = atTop ? i : overlap - 1 - i
                    if !differs(y) {
                        clean += 1
                        if clean >= 16 { break }
                        continue
                    }
                    depth = i + 1
                    clean = 0
                    if broad { continue }
                    let first = a.row(startA + y), second = b.row(startB + y)
                    var count = 0
                    for x in 0..<w where memcmp(first + x * 4, second + x * 4, 4) != 0 {
                        count += 1
                        if count >= max(16, w / 16) { broad = true; break }
                    }
                }
                guard broad else { return known }
                let band = atTop ? u.prefix(depth) : u.suffix(depth)
                let other = atTop ? v.prefix(depth) : v.suffix(depth)
                if band.elementsEqual(other), Set(band).count == 1 { return known }
                return depth
            }
            let top = edgeDepth(knownTop, atTop: true), bottom = edgeDepth(knownBottom, atTop: false)
            guard top > knownTop || bottom > knownBottom else { return nil }
            return verifyBody(top: top, bottom: bottom)
        }
    }

    private static func uniqueRows(_ values: [Int]) -> [Int: Int] {
        var rows: [Int: Int] = [:]
        for (y, value) in values.enumerated() {
            rows[value] = rows[value] == nil ? y : -1
        }
        return rows
    }

    /// A local repaint is evidence about the appearance of an already
    /// observed position. It cannot authorize any new rows by itself.
    private static func alignedRepaint(_ a: Pixels, _ b: Pixels, shift: Int,
                                       rows: Range<Int>, changed: IndexSet) -> Bool {
        let width = a.image.width
        let originA = max(0, shift), originB = max(0, -shift)
        // The overlap can clip a control at either edge. No rows outside
        // this interval participate in the restoration.
        var first = width, last = -1
        var maxDelta = 0, pixelCount = 0
        for y in changed {
            let p = a.row(originA + y), q = b.row(originB + y)
            var changedInRow = 0
            for x in 0..<width {
                let i = x * 4
                if memcmp(p + i, q + i, 4) == 0 { continue }
                guard p[i + a.alpha] == q[i + a.alpha] else { return false }
                first = min(first, x)
                last = max(last, x)
                changedInRow += 1
                if maxDelta <= 1 {
                    for c in i..<(i + 4) { maxDelta = max(maxDelta, abs(Int(p[c]) - Int(q[c]))) }
                }
            }
            // A new full line or panel is not an isolated control.
            pixelCount += changedInRow
            guard changedInRow * 2 < width, pixelCount <= rows.count * width / 32 else { return false }
        }
        guard maxDelta > 1, first <= last else { return false }

        // A small, independently scrolling pane can have a stationary border
        // on all four sides. Reject a second translation inside the patch.
        let columns = first..<(last + 1)
        guard let low = changed.first, let high = changed.last else { return false }
        let left = uniqueRows(rowHashes(a, columns: columns, rows: (originA + low)..<(originA + high + 1)))
        let right = uniqueRows(rowHashes(b, columns: columns, rows: (originB + low)..<(originB + high + 1)))
        var shifts: [Int: Int] = [:]
        for (key, i) in left where i >= 0 {
            guard let j = right[key], j >= 0, i != j else { continue }
            shifts[i - j, default: 0] += 1
            if shifts[i - j] == 16 { return false }
        }
        return true
    }

    /// Keep the original observation for the proven overlap. Only strip
    /// pixels outside it can extend the document. Preserve native format.
    func restoringOverlap(_ motion: ViewportMotion) -> CGImage? {
        guard let repaint = motion.repaint else { return current }
        guard let (a, b) = pixels(previous, current), let space = current.colorSpace else { return nil }
        defer { withExtendedLifetime((a, b)) {} }
        let stride = current.width * 4
        var data = Data(count: stride * current.height)
        data.withUnsafeMutableBytes { bytes in
            guard let base = bytes.baseAddress else { return }
            for y in 0..<current.height {
                let source = repaint.contains(y) ? a.row(y + motion.shift) : b.row(y)
                memcpy(base.advanced(by: y * stride), source, stride)
            }
        }
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(width: current.width, height: current.height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: stride, space: space, bitmapInfo: current.bitmapInfo,
                       provider: provider, decode: nil, shouldInterpolate: false, intent: current.renderingIntent)
    }

    var hasWidespreadChange: Bool {
        guard let (u, v) = cachedRows else { return true }
        let center = (u.count / 4)..<(u.count - u.count / 4)
        return center.lazy.filter { u[$0] != v[$0] }.count * 3 >= center.count
    }

    private var cachedRows: ([Int], [Int])?
    private func fingerprints(_ a: Pixels, _ b: Pixels) -> ([Int], [Int]) {
        if let cachedRows { return cachedRows }
        let columns = 0..<previous.width
        let rows = (Self.rowHashes(a, columns: columns), Self.rowHashes(b, columns: columns))
        cachedRows = rows
        return rows
    }

    /// A fast flick may leave less than a quarter screen in common. Use the
    /// raw row sequence in both directions, without interpolating any rows.
    /// The fingerprint is only a search index: compare the whole overlap
    /// byte-for-byte, and reject flat, periodic or competing alignments.
    func exactVerticalShift() -> Int? {
        let height = previous.height
        guard height >= 128, previous.width >= 32, let (a, b) = pixels(previous, current) else { return nil }
        defer { withExtendedLifetime((a, b)) {} }
        let (u, v) = fingerprints(a, b)
        return Self.exactShift(a, b, previous: u, current: v, firstRow: 0)
    }

    private static func exactShift(_ a: Pixels, _ b: Pixels, previous u: [Int],
                                   current v: [Int], firstRow: Int) -> Int? {
        let height = u.count, width = a.image.width
        let minimum = max(64, (height + 7) / 8)
        let down = Self.suffixMatches(u, v, minimumOverlap: minimum)
        let up = Self.suffixMatches(v, u, minimumOverlap: minimum)
        guard down.count + up.count == 1, let motion = down.first ?? up.first,
              motion.detailed, motion.shift > 0 else { return nil }
        let offsetA = firstRow + (down.isEmpty ? 0 : motion.shift)
        let offsetB = firstRow + (up.isEmpty ? 0 : motion.shift)
        for row in 0..<(height - motion.shift) {
            if memcmp(a.row(offsetA + row), b.row(offsetB + row), width * 4) != 0 { return nil }
        }
        return offsetA - offsetB
    }

    private static func rowHashes(_ pixels: Pixels, columns: Range<Int>, rows: Range<Int>? = nil) -> [Int] {
        (rows ?? 0..<pixels.image.height).map { y in
            var hash = Hasher()
            hash.combine(bytes: UnsafeRawBufferPointer(start: pixels.row(y) + columns.lowerBound * 4,
                                                       count: columns.count * 4))
            return hash.finalize()
        }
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
            let u = Self.rowHashes(a, columns: columns), v = Self.rowHashes(b, columns: columns)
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
    private static func suffixMatches(_ a: [Int], _ b: [Int], minimumOverlap: Int? = nil) -> [BandMotion] {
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
        let minimum = max(24, minimumOverlap ?? ((n + 2) / 3), firstTexture)
        var found: [BandMotion] = []
        while length >= minimum {
            // Flat-color dithering can reproduce dozens of row patterns in a
            // short cycle. Such a cycle contains no unique moving landmark.
            let period = length - border[length - 1]
            if minimumOverlap != nil, period <= length / 2 {
                // Do not skip a long periodic match and accept one of its
                // shorter suffixes as the sole explanation for a fast jump.
                return [.init(shift: n - length, detailed: false)]
            }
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
    private var edgePixels = 0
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

    mutating func compare(_ a: UnsafePointer<UInt8>, _ b: UnsafePointer<UInt8>, bytes: Range<Int>, row: Int,
                          verticalStride: (Int, Int)? = nil) -> Bool {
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
            let delta = Int((pointwiseMax(lhs, rhs) &- pointwiseMin(lhs, rhs)).max())
            if delta <= 2 {
                sawDrift = true
                // A solid line changing by one level can be a moving panel.
                let pair = UInt64(u) << 32 | UInt64(v)
                guard horizontal.accepts(pair, at: x), vertical[x].accepts(pair, at: row) else { return false }
            } else if 4 * delta <= 255,
                      Self.sameAntialiasedEdge(a + byte, b + byte, x: x, y: row,
                                               columns: (bytes.lowerBound / 4)..<(bytes.upperBound / 4),
                                               height: height, verticalStride: verticalStride, alpha: alpha,
                                               delta: delta) {
                edgePixels += 1
                guard edgePixels <= width * height / 100 else { return false }
            } else {
                guard row < height - 16, changed.count < 128,
                      !documentRevisit || row < 16 else { return false }
                changed.append(row * width + x)
            }
        }
        return true
    }

    /// A view can rasterize a clipped curve again while scrolling. Its coverage
    /// may change slightly even though the two solid colors and the contour are
    /// still in the same place. Both samples must lie on that same color ramp.
    private static func sameAntialiasedEdge(_ a: UnsafePointer<UInt8>, _ b: UnsafePointer<UInt8>,
                                            x: Int, y: Int, columns: Range<Int>, height: Int,
                                            verticalStride: (Int, Int)?, alpha: Int, delta: Int) -> Bool {
        guard a[alpha] == 255 else { return false }
        func sameRamp(previousStep: Int, currentStep: Int) -> Bool {
            let left = a - previousStep, right = a + previousStep
            let otherLeft = b - currentStep, otherRight = b + currentStep
            guard left[alpha] == 255, right[alpha] == 255,
                  otherLeft[alpha] == 255, otherRight[alpha] == 255 else { return false }
            var primary = 0, span = 0
            for c in 0..<4 {
                let l = Int(left[c]), r = Int(right[c])
                guard abs(l - Int(otherLeft[c])) <= 2, abs(r - Int(otherRight[c])) <= 2 else { return false }
                let range = (min(l, r) - 2)...(max(l, r) + 2)
                guard range.contains(Int(a[c])), range.contains(Int(b[c])) else { return false }
                if abs(r - l) > span { primary = c; span = abs(r - l) }
            }
            guard span >= 4 * delta else { return false }
            let scale = Int(right[primary]) - Int(left[primary])
            for center in [a, b] {
                let level = Int(center[primary]) - Int(left[primary])
                for c in 0..<4 {
                    let distance = (Int(center[c]) - Int(left[c])) * scale
                    let projected = level * (Int(right[c]) - Int(left[c]))
                    if abs(distance - projected) > 4 * span { return false }
                }
            }
            return true
        }
        for radius in 1...3 {
            let horizontal = columns.contains(x - radius) && columns.contains(x + radius)
            if horizontal, sameRamp(previousStep: radius * 4, currentStep: radius * 4) { return true }
            guard let verticalStride, y >= radius, y + radius < height else { continue }
            for dx in (horizontal ? [-1, 0, 1] : [0]) {
                if sameRamp(previousStep: radius * (verticalStride.0 + dx * 4),
                            currentStep: radius * (verticalStride.1 + dx * 4)) { return true }
            }
        }
        return false
    }

    var isValid: Bool {
        sawDrift && compared >= 128 && (changed.count + edgePixels) * 100 <= compared - changed.count - edgePixels &&
            LongCaptureSeamVerifier.hasSmallRedraws(changed, width: width, includingDiagonals: true)
    }
}
