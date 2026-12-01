import AppKit

enum LongCaptureImageSampling {
    nonisolated static func pixelRect(width: Int, height: Int, screenRect: CGRect, screenFrame: CGRect) -> CGRect? {
        guard width > 0, height > 0, screenFrame.width > 0, screenFrame.height > 0,
              screenFrame.origin.x.isFinite, screenFrame.origin.y.isFinite,
              screenFrame.width.isFinite, screenFrame.height.isFinite,
              screenRect.origin.x.isFinite, screenRect.origin.y.isFinite,
              screenRect.width.isFinite, screenRect.height.isFinite else { return nil }
        let scaleX = CGFloat(width) / screenFrame.width
        let scaleY = CGFloat(height) / screenFrame.height
        let x = (screenRect.origin.x - screenFrame.origin.x) * scaleX
        let relativeY = screenRect.origin.y - screenFrame.origin.y
        let y = (screenFrame.height - relativeY - screenRect.height) * scaleY
        let cropRect = CGRect(
            x: x,
            y: y,
            width: screenRect.width * scaleX,
            height: screenRect.height * scaleY
        )
        let imageRect = CGRect(x: 0, y: 0, width: width, height: height)
        let finalRect = cropRect.integral.intersection(imageRect)
        guard !finalRect.isNull, !finalRect.isEmpty else { return nil }
        return finalRect
    }

    /// Copy native pixels into an independent provider without changing their color profile.
    nonisolated static func copyPixels(of image: CGImage, in region: CGRect? = nil, maximumBytes: Int) -> CGImage? {
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let rect = region ?? bounds
        guard rect.integral == rect, bounds.contains(rect),
              image.bitsPerComponent == 8, image.bitsPerPixel == 32,
              image.decode == nil, maximumBytes > 0, let colorSpace = image.colorSpace,
              let width = Int(exactly: rect.width), let height = Int(exactly: rect.height),
              width > 0, height > 0, width <= maximumBytes / 4,
              height <= maximumBytes / (width * 4),
              image.width <= Int.max / 4, image.bytesPerRow >= image.width * 4,
              image.height <= Int.max / image.bytesPerRow,
              let data = image.dataProvider?.data,
              CFDataGetLength(data) >= image.bytesPerRow * image.height,
              let source = CFDataGetBytePtr(data) else { return nil }
        defer { withExtendedLifetime(data) {} }
        let rowBytes = width * 4
        let x = Int(rect.minX), y = Int(rect.minY)
        var pixels = Data(count: rowBytes * height)
        pixels.withUnsafeMutableBytes { destination in
            guard let base = destination.baseAddress else { return }
            for row in 0..<height {
                memcpy(base.advanced(by: row * rowBytes),
                       source + (y + row) * image.bytesPerRow + x * 4, rowBytes)
            }
        }
        guard let provider = CGDataProvider(data: pixels as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: rowBytes, space: colorSpace, bitmapInfo: image.bitmapInfo,
                       provider: provider, decode: nil, shouldInterpolate: false,
                       intent: image.renderingIntent)
    }

    static func crop(image: CGImage, screenRect: CGRect, screenFrame: CGRect) -> CGImage? {
        guard let finalRect = pixelRect(width: image.width, height: image.height,
                                       screenRect: screenRect, screenFrame: screenFrame) else { return nil }
        guard let crop = image.cropping(to: finalRect),
              let context = CGContext(data: nil, width: crop.width, height: crop.height,
                                      bitsPerComponent: 8, bytesPerRow: 0,
                                      space: crop.colorSpace ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else {
            return nil
        }
        context.interpolationQuality = .none
        context.setBlendMode(.copy)
        context.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
        return context.makeImage()
    }
    
    static func scale(image: CGImage, to size: CGSize) -> CGImage? {
        let width = max(Int(size.width.rounded()), 1)
        let height = max(Int(size.height.rounded()), 1)
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            return nil
        }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }
    
    static func grayscalePixels(from image: CGImage) -> [UInt8]? {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return nil }
        var pixels = [UInt8](repeating: 0, count: width * height)
        guard let context = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            return nil
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return pixels
    }
}

