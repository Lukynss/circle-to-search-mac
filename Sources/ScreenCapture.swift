import AppKit
import ScreenCaptureKit

enum CaptureError: LocalizedError {
    case displayNotFound
    case encodingFailed

    var errorDescription: String? {
        switch self {
        case .displayNotFound: return "Could not find the display to capture."
        case .encodingFailed: return "Could not encode the screenshot."
        }
    }
}

enum ScreenCapture {
    /// Longest edge sent to AI, in pixels. Larger crops are scaled down.
    private static let maxEdge: CGFloat = 2200

    static var tempDirectory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("CircleToSearch", isDirectory: true)
    }

    /// Captures `selection` at native resolution, leaving this app's own windows
    /// (the lasso, the frame, the popover) out of the picture.
    static func capture(_ selection: Selection) async throws -> CGImage {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let screen = selection.screen
        let displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
            throw CaptureError.displayNotFound
        }

        let ownApp = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        let filter = SCContentFilter(display: display, excludingApplications: ownApp, exceptingWindows: [])

        // sourceRect is relative to the display, in points, with a top-left origin.
        let frame = screen.frame
        let rect = selection.rect
        let source = CGRect(x: rect.minX - frame.minX, y: frame.maxY - rect.maxY, width: rect.width, height: rect.height)
        let scale = CGFloat(filter.pointPixelScale)

        let config = SCStreamConfiguration()
        config.sourceRect = source
        config.width = max(1, Int(source.width * scale))
        config.height = max(1, Int(source.height * scale))
        config.showsCursor = false
        config.captureResolution = .best

        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    /// Encodes `image` directly to PNG `Data` in memory (no disk I/O needed for base64 providers).
    static func encodePNG(_ image: CGImage) throws -> Data {
        let scaled = downscaled(image)
        guard let data = NSBitmapImageRep(cgImage: scaled).representation(using: .png, properties: [:]) else {
            throw CaptureError.encodingFailed
        }
        return data
    }

    /// Writes PNG `data` to a temporary file on demand (for CLI tools that require `-i <file>`).
    static func writeTempPNG(data: Data) throws -> URL {
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        let url = tempDirectory.appendingPathComponent("capture-\(UUID().uuidString).png")
        try data.write(to: url, options: .atomic)
        return url
    }

    static func removeTemporaryFiles() {
        try? FileManager.default.removeItem(at: tempDirectory)
    }

    private static func downscaled(_ image: CGImage) -> CGImage {
        let longest = CGFloat(max(image.width, image.height))
        guard longest > maxEdge else { return image }
        let factor = maxEdge / longest
        let width = Int(CGFloat(image.width) * factor), height = Int(CGFloat(image.height) * factor)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return image }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage() ?? image
    }
}
