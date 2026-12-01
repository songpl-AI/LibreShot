import AppKit

/// Copy only the frozen selection, retaining its original pixel layout/profile.
/// A CGImage crop alone may keep the entire display preview's storage alive.
nonisolated enum LongCaptureInitialFrameSource {
    static func selection(from image: CGImage, region: LongCaptureRegion,
                          maximumBytes: Int = 64 * 1024 * 1024) -> CGImage? {
        guard let rect = LongCaptureImageSampling.pixelRect(width: image.width, height: image.height,
            screenRect: region.screenRect, screenFrame: region.screenFrame) else { return nil }
        return LongCaptureImageSampling.copyPixels(of: image, in: rect, maximumBytes: maximumBytes)
    }
}
