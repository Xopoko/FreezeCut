import AppKit
import ImageIO
import UniformTypeIdentifiers

enum PNG {
    static func validSize(_ width: Int, _ height: Int) -> Bool {
        (1...32768).contains(width) && (1...32768).contains(height) && width * height <= 100_000_000
    }

    static func data(_ image: CGImage) throws -> Data {
        let buffer = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(buffer, UTType.png.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
        return buffer as Data
    }

    static func decode(_ data: Data) throws -> CGImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source) as String?,
              type == UTType.png.identifier || type == UTType.jpeg.identifier,
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = info[kCGImagePropertyPixelWidth] as? Int, let h = info[kCGImagePropertyPixelHeight] as? Int,
              validSize(w, h), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw FreezeCutError(L("The library returned an image FreezeCut can’t read."))
        }
        return image
    }

    static func thumbnail(_ image: CGImage) throws -> CGImage {
        let scale = min(360 / Double(image.width), 240 / Double(image.height))
        if scale >= 1 { return image }
        let width = max(1, Int((Double(image.width) * scale).rounded()))
        let height = max(1, Int((Double(image.height) * scale).rounded()))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw CocoaError(.fileWriteUnknown)
        }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let result = context.makeImage() else { throw CocoaError(.fileWriteUnknown) }
        return result
    }
}

@MainActor
func showError(_ message: String) {
    NSApp.activate()
    let alert = NSAlert()
    alert.messageText = "FreezeCut"
    alert.informativeText = message
    alert.alertStyle = .warning
    alert.runModal()
}

@MainActor
enum ImageActions {
    static func copy(_ image: CGImage) {
        do { copy(try PNG.data(image)) } catch { showError(error.localizedDescription) }
    }

    @discardableResult
    static func copy(_ png: Data) -> Bool {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        return pasteboard.setData(png, forType: .png)
    }

    @discardableResult
    static func save(_ image: CGImage, in window: NSWindow?) -> Bool {
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
        let panel = NSSavePanel()
        panel.title = L("Save screenshot")
        panel.allowedContentTypes = [.png]
        panel.canCreateDirectories = true
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        panel.nameFieldStringValue = "Screenshot_\(formatter.string(from: Date())).png"
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        do {
            try PNG.data(image).write(to: url, options: .atomic)
            return true
        } catch {
            showError(L("Could not save the PNG to %1. %2", url.path, error.localizedDescription))
            return false
        }
    }
}
