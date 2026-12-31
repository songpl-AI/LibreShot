import Foundation
import CoreGraphics

/// Stable identifiers shared by the settings page and screenshot toolbar.
enum ToolbarItem: String, CaseIterable, Identifiable {
    case select, pen, rectangle, arrow, line, ellipse, text, number, mosaic, blur
    case style, undo, cancel, pin, ocr, longCapture, complete, save, saveAs
    case translate, corners

    var id: String { rawValue }
    var isRequired: Bool { self == .complete || self == .cancel }

    /// New installations and reset use this order; saved orders keep their positions.
    static let defaultOrder: [ToolbarItem] = [
        .select, .pen, .rectangle, .ellipse, .arrow, .line, .text, .number, .mosaic, .blur,
        .ocr, .translate, .undo, .pin, .corners, .save, .saveAs, .longCapture, .cancel, .complete
    ]

    var title: String {
        switch self {
        case .select: return "选择/移动"
        case .pen: return "画笔"
        case .rectangle: return "矩形"
        case .arrow: return "箭头"
        case .line: return "直线"
        case .ellipse: return "椭圆"
        case .text: return "文字"
        case .number: return "序号"
        case .mosaic: return "马赛克"
        case .blur: return "模糊"
        case .style: return "工具属性"
        case .undo: return "撤销"
        case .cancel: return "取消截图"
        case .pin: return "贴图到屏幕"
        case .ocr: return "识别文字"
        case .longCapture: return "长截图"
        case .complete: return "完成"
        case .save: return "保存"
        case .saveAs: return "另存为…"
        case .translate: return "原图翻译"
        case .corners: return "截图圆角／直角"
        }
    }

    var iconName: String {
        switch self {
        case .select: return "cursorarrow"
        case .pen: return AnnotationType.pen.iconName
        case .rectangle: return AnnotationType.rectangle.iconName
        case .arrow: return AnnotationType.arrow.iconName
        case .line: return AnnotationType.line.iconName
        case .ellipse: return AnnotationType.ellipse.iconName
        case .text: return AnnotationType.text.iconName
        case .number: return AnnotationType.number.iconName
        case .mosaic: return AnnotationType.mosaic.iconName
        case .blur: return AnnotationType.blur.iconName
        case .style: return "gearshape"
        case .undo: return "arrow.uturn.backward"
        case .cancel: return "xmark"
        case .pin: return "pin"
        case .ocr: return "text.viewfinder"
        case .longCapture: return "arrow.up.and.down.square"
        case .complete: return "checkmark"
        case .save: return "square.and.arrow.down"
        case .saveAs: return "square.and.arrow.down.on.square"
        case .translate: return "character.bubble"
        case .corners: return "rectangle"
        }
    }

    var annotationType: AnnotationType? { AnnotationType(rawValue: rawValue) }
}

struct ToolbarConfiguration {
    // Store only hidden items so newly introduced tools remain discoverable.
    var hiddenItems: Set<String> = []
    private(set) var orderedItems: [ToolbarItem]

    init(hiddenItems: Set<String> = [], itemOrder: [String] = []) {
        self.hiddenItems = hiddenItems
        // Normalize once on load: discard unknown/duplicate IDs and append new tools.
        var seen = Set<ToolbarItem>()
        var savedItems = itemOrder.compactMap(ToolbarItem.init(rawValue:))
        // Place the new tool beside Arrow once. Respect subsequent custom placement.
        if let arrow = savedItems.firstIndex(of: .arrow), !savedItems.contains(.line) {
            savedItems.insert(.line, at: arrow + 1)
        }
        orderedItems = (savedItems + ToolbarItem.defaultOrder).filter { $0 != .style && seen.insert($0).inserted }
    }

    func isVisible(_ item: ToolbarItem) -> Bool {
        item != .style && (item.isRequired || !hiddenItems.contains(item.rawValue))
    }

    var visibleItems: [ToolbarItem] { orderedItems.filter(isVisible) }

    mutating func moveItems(fromOffsets source: IndexSet, toOffset destination: Int) {
        guard !source.isEmpty, source.allSatisfy({ orderedItems.indices.contains($0) }),
              (0...orderedItems.count).contains(destination) else { return }
        let moving = source.map { orderedItems[$0] }
        let insertion = destination - source.filter { $0 < destination }.count
        for index in source.reversed() { orderedItems.remove(at: index) }
        orderedItems.insert(contentsOf: moving, at: insertion)
    }

    mutating func setVisible(_ visible: Bool, for item: ToolbarItem) {
        guard !item.isRequired else { return }
        if visible { hiddenItems.remove(item.rawValue) }
        else { hiddenItems.insert(item.rawValue) }
    }
}

/// Show every enabled action directly, wrapping balanced rows only when space is limited.
enum ToolbarAlignment: String, CaseIterable {
    case left, center, right
    var title: String {
        switch self { case .left: return "左对齐"; case .center: return "居中"; case .right: return "右对齐" }
    }
}

struct ToolbarLayout {
    static let buttonSize: CGFloat = 30
    static let spacing: CGFloat = 3
    static let padding: CGFloat = 6

    let rows: [[ToolbarItem]]
    let size: CGSize
    let horizontalSpacing: CGFloat

    init(items: [ToolbarItem], availableWidth: CGFloat) {
        // Keep full-size buttons on one row when tightening only the gaps is enough.
        let spare = availableWidth - Self.padding * 2 - CGFloat(items.count) * Self.buttonSize
        let gap = floor(spare / CGFloat(max(1, items.count - 1)))
        horizontalSpacing = gap >= 1 ? min(gap, Self.spacing) : Self.spacing
        let columns = max(1, Int((availableWidth - Self.padding * 2 + horizontalSpacing)
            / (Self.buttonSize + horizontalSpacing)))
        let rowCount = max(1, (items.count + columns - 1) / columns)
        var nextIndex = 0
        rows = (0..<rowCount).map { row in
            let count = items.count / rowCount + (row < items.count % rowCount ? 1 : 0)
            defer { nextIndex += count }
            return Array(items[nextIndex..<(nextIndex + count)])
        }
        let columnCount = rows.map(\.count).max() ?? 0
        size = CGSize(
            width: CGFloat(columnCount) * Self.buttonSize + CGFloat(max(0, columnCount - 1)) * horizontalSpacing + Self.padding * 2,
            height: CGFloat(rowCount) * Self.buttonSize + CGFloat(rowCount - 1) * Self.spacing + Self.padding * 2
        )
    }

    func position(selection: CGRect, screenSize: CGSize, accessorySize: CGSize = .zero, alignment: ToolbarAlignment = .center) -> CGPoint {
        let toolbarWidth = size.width
        let preferredX: CGFloat
        switch alignment {
        case .left: preferredX = selection.minX + toolbarWidth / 2
        case .center: preferredX = selection.midX
        case .right: preferredX = selection.maxX - toolbarWidth / 2
        }
        let size = CGSize(width: max(size.width, accessorySize.width),
                          height: size.height + accessorySize.height)
        let margin: CGFloat = 10
        let below = selection.maxY + margin + size.height / 2
        let above = selection.minY - margin - size.height / 2
        let preferredY = below + size.height / 2 <= screenSize.height - margin ? below : above
        return CGPoint(
            x: max(margin + size.width / 2, min(preferredX, screenSize.width - margin - size.width / 2)),
            y: max(margin + size.height / 2, min(preferredY, screenSize.height - margin - size.height / 2))
        )
    }

    func frame(selection: CGRect, screenSize: CGSize, accessorySize: CGSize = .zero, alignment: ToolbarAlignment = .center) -> CGRect {
        let center = position(selection: selection, screenSize: screenSize, accessorySize: accessorySize, alignment: alignment)
        let combined = CGSize(width: max(size.width, accessorySize.width), height: size.height + accessorySize.height)
        return CGRect(x: center.x - combined.width / 2, y: center.y - combined.height / 2,
                      width: combined.width, height: combined.height)
    }

    func tooltipFrame(for item: ToolbarItem, tooltipSize: CGSize, toolbarCenter: CGPoint, screenSize: CGSize, preferAbove: Bool = false) -> CGRect {
        let margin: CGFloat = 10
        let width = min(tooltipSize.width, max(0, screenSize.width - margin * 2))
        var anchorX = toolbarCenter.x
        if let row = rows.first(where: { $0.contains(item) }), let column = row.firstIndex(of: item) {
            let rowWidth = CGFloat(row.count) * Self.buttonSize + CGFloat(row.count - 1) * horizontalSpacing
            anchorX = toolbarCenter.x - rowWidth / 2 + CGFloat(column) * (Self.buttonSize + horizontalSpacing) + Self.buttonSize / 2
        }
        let below = toolbarCenter.y + size.height / 2 + 6
        let above = toolbarCenter.y - size.height / 2 - 6 - tooltipSize.height
        let preferredY = preferAbove && above >= margin ? above : (below + tooltipSize.height <= screenSize.height - margin ? below : above)
        return CGRect(
            x: max(margin, min(anchorX - width / 2, screenSize.width - margin - width)),
            y: max(margin, min(preferredY, screenSize.height - margin - tooltipSize.height)),
            width: width, height: tooltipSize.height
        )
    }
}
