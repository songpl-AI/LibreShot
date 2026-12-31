import SwiftUI
import AppKit

enum AnnotationType: String, CaseIterable, Identifiable {
    case pen
    case rectangle
    case arrow
    case line
    case ellipse
    case text
    case number
    case mosaic
    case blur

    var id: String { self.rawValue }

    var hasEndpointHandles: Bool { self == .line || self == .arrow }

    var iconName: String {
        switch self {
        case .pen: return "pencil"
        case .rectangle: return "square"
        case .arrow: return "arrow.up.right"
        case .line: return "line.diagonal"
        case .ellipse: return "oval"
        case .text: return "textformat"
        case .number: return "1.circle"
        case .mosaic: return "square.grid.3x3.fill"
        case .blur: return "camera.filters"
        }
    }
}

enum EffectDrawingMode: String, Codable, CaseIterable, Identifiable {
    case brush
    case rectangle
    var id: String { rawValue }
    var title: String { self == .brush ? "涂抹" : "框选" }
}

enum NumberAnnotationStyle: String, Codable, CaseIterable, Identifiable {
    case outline, filled
    var id: String { rawValue }
    var title: String { self == .filled ? "实心" : "描边" }
}

enum NumberColorRole: String, CaseIterable, Identifiable {
    case border, fill, digit
    var id: String { rawValue }
    var title: String { switch self { case .border: return "边框"; case .fill: return "填充"; case .digit: return "数字" } }
}

/// Optional inks preserve the automatic colors of annotations and older preferences.
struct AnnotationInk: Codable, Equatable {
    var red: Double
    var green: Double
    var blue: Double
    init(_ color: Color) {
        let rgb = NSColor(color).usingColorSpace(.sRGB) ?? .black
        red = Double(rgb.redComponent); green = Double(rgb.greenComponent); blue = Double(rgb.blueComponent)
    }
    var color: Color { Color(red: red, green: green, blue: blue) }
    /// Compares at 8-bit sRGB precision. Converting a preset through NSColor and
    /// back can change the double by a tiny amount, which must not hide a checkmark.
    func matches(_ other: Self) -> Bool {
        func quantized(_ value: Double) -> Int {
            Int((min(1, max(0, value)) * 255).rounded())
        }
        return quantized(red) == quantized(other.red)
            && quantized(green) == quantized(other.green)
            && quantized(blue) == quantized(other.blue)
    }
    var validated: Self {
        var result = self
        func clamp(_ v: Double) -> Double { v.isFinite ? min(1, max(0, v)) : 0 }
        result.red = clamp(red); result.green = clamp(green); result.blue = clamp(blue)
        return result
    }
}

/// Persisted defaults for one tool; each annotation keeps its own snapshot.
struct AnnotationToolStyle: Codable, Equatable {
    var red: Double = 1
    var green: Double = 0
    var blue: Double = 0
    var lineWidth: CGFloat = 3
    var fontSize: CGFloat = 24
    var rectangleCornerRadius: CGFloat?
    var numberBorderInk: AnnotationInk?
    var numberFillInk: AnnotationInk?
    var numberDigitInk: AnnotationInk?
    var numberStyle: NumberAnnotationStyle = .filled
    var blockSize: CGFloat = 16
    var blurRadius: CGFloat = 12
    var brushWidth: CGFloat = 20
    var effectMode: EffectDrawingMode = .rectangle

    var color: Color {
        get {
            for preset: Color in [.red, .orange, .yellow, .green, .blue, .purple, .black, .white] {
                if let rgb = NSColor(preset).usingColorSpace(.sRGB),
                   abs(rgb.redComponent - red) < 0.000001,
                   abs(rgb.greenComponent - green) < 0.000001,
                   abs(rgb.blueComponent - blue) < 0.000001 { return preset }
            }
            return Color(nsColor: NSColor(srgbRed: red, green: green, blue: blue, alpha: 1))
        }
        set {
            guard let rgb = NSColor(newValue).usingColorSpace(.sRGB) else { return }
            red = rgb.redComponent; green = rgb.greenComponent; blue = rgb.blueComponent
        }
    }

    static func factory(for tool: AnnotationType) -> Self {
        var style = Self()
        style.color = .red
        // Defaults suit everyday screenshot annotation; saved per-tool choices take precedence.
        if tool == .text { style.fontSize = Annotation.textInputFontSize }
        if tool == .number { style.fontSize = Annotation.numberFontSize }
        if tool == .rectangle { style.rectangleCornerRadius = 8 }
        if tool == .blur { style.effectMode = .brush }
        return style
    }

    var validated: Self {
        var style = self
        func bounded(_ value: CGFloat, _ lower: CGFloat, _ upper: CGFloat, _ fallback: CGFloat) -> CGFloat {
            value.isFinite ? min(max(value, lower), upper) : fallback
        }
        style.red = Double(bounded(CGFloat(red), 0, 1, 1))
        style.green = Double(bounded(CGFloat(green), 0, 1, 0))
        style.blue = Double(bounded(CGFloat(blue), 0, 1, 0))
        if let radius = rectangleCornerRadius { style.rectangleCornerRadius = bounded(radius, 0, 128, 0) }
        style.numberBorderInk = numberBorderInk?.validated
        style.numberFillInk = numberFillInk?.validated
        style.numberDigitInk = numberDigitInk?.validated
        style.lineWidth = bounded(lineWidth, 1, 20, 3)
        style.fontSize = bounded(fontSize, 8, 128, 24)
        style.blockSize = bounded(blockSize, 4, 64, 16)
        style.blurRadius = bounded(blurRadius, 2, 32, 12)
        style.brushWidth = bounded(brushWidth, 12, 120, 20)
        return style
    }
}

/// Shared arrow geometry for display, export and pointer hit testing.
struct AnnotationArrowGeometry {
    let shaft: CGPath
    let head: CGPath
    init(start: CGPoint, end: CGPoint, lineWidth: CGFloat) {
        let length = hypot(end.x - start.x, end.y - start.y)
        let angle = atan2(end.y - start.y, end.x - start.x)
        let headLength = min(max(10, lineWidth * 4.5), length * 0.45)
        let base = CGPoint(x: end.x - headLength * cos(angle), y: end.y - headLength * sin(angle))
        let halfWidth = headLength * 0.45
        let shaft = CGMutablePath()
        shaft.move(to: start); shaft.addLine(to: base)
        let head = CGMutablePath()
        head.move(to: end)
        head.addLine(to: CGPoint(x: base.x - halfWidth * sin(angle), y: base.y + halfWidth * cos(angle)))
        head.addLine(to: CGPoint(x: base.x + halfWidth * sin(angle), y: base.y - halfWidth * cos(angle)))
        head.closeSubpath()
        self.shaft = shaft; self.head = head
    }
}

extension Annotation {
    enum Endpoint { case start, end }

    var endpointRadius: CGFloat {
        min(4, hypot(endPoint.x - startPoint.x, endPoint.y - startPoint.y) / 4)
    }

    func endpoint(at point: CGPoint) -> Endpoint? {
        guard type.hasEndpointHandles else { return nil }
        let dx = endPoint.x - startPoint.x, dy = endPoint.y - startPoint.y
        let lengthSquared = dx * dx + dy * dy
        guard lengthSquared > 0 else { return nil }
        // Leave the middle third for moving short segments. Project along the
        // stroke so the handles still have a generous target across the stroke.
        let position = ((point.x - startPoint.x) * dx + (point.y - startPoint.y) * dy) / lengthSquared
        if position < 1.0 / 3, hypot(point.x - startPoint.x, point.y - startPoint.y) <= 8 { return .start }
        if position > 2.0 / 3, hypot(point.x - endPoint.x, point.y - endPoint.y) <= 8 { return .end }
        return nil
    }

    // Points encode brush geometry; empty points retain rectangular effects.
    var isEffectBrush: Bool { (type == .mosaic || type == .blur) && !points.isEmpty }

    /// Bounds of the whole annotation, including intermediate freehand points.
    var selectionBounds: CGRect {
        if type == .text { return textBoundingRect }
        if type == .line {
            return CGRect(from: startPoint, to: endPoint).insetBy(dx: -lineWidth / 2, dy: -lineWidth / 2)
        }
        if type == .arrow {
            return arrowGeometry.shaft.boundingBoxOfPath.union(arrowGeometry.head.boundingBoxOfPath)
                .insetBy(dx: -lineWidth / 2, dy: -lineWidth / 2)
        }
        if type == .number {
            let radius = numberRadius
            return CGRect(x: startPoint.x - radius, y: startPoint.y - radius, width: radius * 2, height: radius * 2)
        }
        if (type == .pen || isEffectBrush), !points.isEmpty {
            let xs = points.map(\.x), ys = points.map(\.y)
            return CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
                .insetBy(dx: -lineWidth / 2, dy: -lineWidth / 2)
        }
        return CGRect(from: startPoint, to: endPoint)
    }
    /// Shared geometry for live drawing, selection and exported multi-digit numbers.
    var numberRadius: CGFloat {
        let size = textBoundingSize
        return max(fontSize, max(size.width, size.height)) / 2 + fontSize / 4
    }

    /// 文字标注的输入字号
    static let textInputFontSize: CGFloat = 24
    /// 序号标注的字号
    static let numberFontSize: CGFloat = 16

    /// 文字标注的文本包围盒尺寸（按实际字体度量，适配中英文，替代原来的 0.6 估算）
    var textBoundingSize: CGSize {
        AnnotationTextLayout(text: text, fontSize: fontSize, isNumber: type == .number).size
    }

    /// 文字标注的包围盒（左上角锚定 startPoint）
    var textBoundingRect: CGRect {
        CGRect(origin: startPoint, size: textBoundingSize)
    }

    var arrowGeometry: AnnotationArrowGeometry {
        AnnotationArrowGeometry(start: startPoint, end: endPoint, lineWidth: lineWidth)
    }

    var linePath: CGPath {
        let path = CGMutablePath()
        path.move(to: startPoint)
        path.addLine(to: endPoint)
        return path
    }

    var rectanglePath: CGPath {
        let rect = CGRect(from: startPoint, to: endPoint)
        let radius = min(max(0, rectangleCornerRadius ?? 0), min(rect.width, rect.height) / 2)
        return CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
    }

    var numberFillColor: Color { numberFillInk?.color ?? color }
    var numberBorderColor: Color { numberBorderInk?.color ?? color }
    var numberBorderWidth: CGFloat { numberStyle == .filled && numberBorderInk == nil ? 0 : lineWidth }

    var textColor: NSColor {
        if type == .number, let ink = numberDigitInk { return NSColor(ink.color) }
        guard type == .number, numberStyle == .filled,
              let rgb = NSColor(numberFillColor).usingColorSpace(.sRGB) else { return NSColor(numberBorderColor) }
        func linear(_ component: CGFloat) -> CGFloat {
            component <= 0.04045 ? component / 12.92 : pow((component + 0.055) / 1.055, 2.4)
        }
        let luminance = 0.2126 * linear(rgb.redComponent) + 0.7152 * linear(rgb.greenComponent) + 0.0722 * linear(rgb.blueComponent)
        return luminance > 0.45 ? .black : .white
    }

    /// Hit visible strokes rather than their empty bounding-box interiors.
    /// Shared by pointer selection and hover feedback.
    func containsSelectionPoint(_ point: CGPoint) -> Bool {
        let tolerance: CGFloat = 6
        let rect = CGRect(from: startPoint, to: endPoint)
        let path = CGMutablePath()
        switch type {
        case .text:
            return textBoundingRect.insetBy(dx: -tolerance, dy: -tolerance).contains(point)
        case .number:
            return hypot(point.x - startPoint.x, point.y - startPoint.y) <= numberRadius + tolerance
        case .rectangle:
            path.addPath(rectanglePath)
        case .ellipse:
            path.addEllipse(in: rect)
        case .line:
            path.addPath(linePath)
        case .arrow:
            let arrow = arrowGeometry
            if arrow.head.contains(point) { return true }
            path.addPath(arrow.shaft); path.addPath(arrow.head)
        case .pen, .mosaic, .blur:
            if type != .pen && !isEffectBrush { return rect.insetBy(dx: -tolerance, dy: -tolerance).contains(point) }
            if let first = points.first {
                if points.allSatisfy({ $0 == first }) {
                    return hypot(point.x - first.x, point.y - first.y) <= lineWidth / 2 + tolerance
                }
                path.move(to: first)
                for next in points.dropFirst() { path.addLine(to: next) }
            } else if type == .blur {
                path.addRect(rect)
            } else {
                return false
            }
        }
        return path.copy(strokingWithWidth: lineWidth + tolerance * 2,
                         lineCap: .round, lineJoin: .round, miterLimit: 10).contains(point)
    }
}

struct Annotation: Identifiable, Equatable {
    let id = UUID()
    var type: AnnotationType
    var color: Color
    var points: [CGPoint] = [] // For pen
    var startPoint: CGPoint = .zero // For shapes
    var endPoint: CGPoint = .zero // For shapes
    var mosaicBlockSize: CGFloat = 16
    var blurRadius: CGFloat = 12
    var lineWidth: CGFloat = 3.0
    var text: String = ""  // For text annotations
    var fontSize: CGFloat = 16.0
    var rectangleCornerRadius: CGFloat?
    var numberBorderInk: AnnotationInk?
    var numberFillInk: AnnotationInk?
    var numberDigitInk: AnnotationInk?
    var numberStyle: NumberAnnotationStyle = .outline
}

/// One TextKit layout for display, editing, hit bounds and export.
/// Keeping glyph origins at (0, 0) avoids switching baseline conventions on edit.
final class AnnotationTextLayout {
    let storage: NSTextStorage
    let manager = NSLayoutManager()
    let container = NSTextContainer(size: NSSize(width: 100000, height: 100000))
    let size: CGSize

    static func font(size: CGFloat, isNumber: Bool) -> NSFont {
        NSFont.systemFont(ofSize: size, weight: isNumber ? .semibold : .medium)
    }

    init(text: String, fontSize: CGFloat, isNumber: Bool, color: NSColor = .labelColor) {
        let font = Self.font(size: fontSize, isNumber: isNumber)
        storage = NSTextStorage(string: text, attributes: [.font: font, .foregroundColor: color])
        container.lineFragmentPadding = 0
        container.widthTracksTextView = false
        container.heightTracksTextView = false
        // NSTextView fixes fallback fonts when assigning its string (notably CJK).
        storage.fixAttributes(in: NSRange(location: 0, length: storage.length))
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        manager.ensureLayout(for: container)
        let used = manager.usedRect(for: container)
        size = CGSize(width: max(2, ceil(used.maxX)),
                      height: max(ceil(manager.defaultLineHeight(for: font)), ceil(used.maxY)))
    }

    /// SwiftUI often draws an `NSImage` from a 1× representation, so committed
    /// text looks soft beside the Retina text editor. Pass the destination
    /// pixels-per-point and the same glyphs are rasterized at that scale.
    func image() -> NSImage { pointImage() }

    func image(scale: CGFloat) -> NSImage {
        guard scale >= 1, let raster = rasterImage(scale: scale) else { return pointImage() }
        return raster
    }

    func cgImage(scale: CGFloat) -> CGImage? {
        guard scale >= 1, let raster = rasterRepresentation(scale: scale) else { return nil }
        return raster.cgImage
    }

    private func pointImage() -> NSImage {
        NSImage(size: size, flipped: true) { [self] _ in
            drawGlyphs()
            return true
        }
    }

    private func rasterImage(scale: CGFloat) -> NSImage? {
        guard let rep = rasterRepresentation(scale: scale), let cgImage = rep.cgImage else { return nil }
        return NSImage(cgImage: cgImage, size: size)
    }

    private func rasterRepresentation(scale: CGFloat) -> NSBitmapImageRep? {
        let pixelWidth = max(1, Int(ceil(size.width * scale)))
        let pixelHeight = max(1, Int(ceil(size.height * scale)))
        guard let cgContext = CGContext(
            data: nil,
            width: pixelWidth,
            height: pixelHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        cgContext.clear(CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
        // Draw the same flipped point image into this pixel buffer. The handler then
        // rasterizes glyphs at the destination scale and keeps the editor's baseline.
        let graphics = NSGraphicsContext(cgContext: cgContext, flipped: false)
        graphics.imageInterpolation = .none
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        pointImage().draw(
            in: NSRect(x: 0, y: 0, width: CGFloat(pixelWidth), height: CGFloat(pixelHeight)),
            from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil
        )
        NSGraphicsContext.restoreGraphicsState()
        guard let cgImage = cgContext.makeImage() else { return nil }
        let rep = NSBitmapImageRep(cgImage: cgImage)
        rep.size = size
        return rep
    }

    private func drawGlyphs() {
        manager.drawGlyphs(forGlyphRange: manager.glyphRange(for: container), at: .zero)
    }
}
