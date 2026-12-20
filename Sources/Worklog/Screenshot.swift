import CoreGraphics
import Foundation
import ImageIO
import ScreenCaptureKit

enum Screenshot {
    /// Captures the main display, downscaled to at most 1280 px wide, as HEIC (~quality 0.5).
    /// Gives up after `timeout` seconds so a stuck capture can never cost the minute's sample.
    static func capture(to url: URL, timeout: Double = 6) async -> Bool {
        await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            let lock = NSLock()
            var finished = false
            func finish(_ value: Bool) {
                lock.lock()
                defer { lock.unlock() }
                guard !finished else { return }
                finished = true
                continuation.resume(returning: value)
            }
            Task { finish(await captureNow(to: url)) }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { finish(false) }
        }
    }

    private static func captureNow(to url: URL) async -> Bool {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            let mainID = CGMainDisplayID()
            guard let display = content.displays.first(where: { $0.displayID == mainID }) ?? content.displays.first
            else { return false }

            let pixelWidth = CGDisplayPixelsWide(display.displayID)
            let pixelHeight = CGDisplayPixelsHigh(display.displayID)
            guard pixelWidth > 0, pixelHeight > 0 else { return false }
            let width = min(1280, pixelWidth)
            let height = Int((Double(pixelHeight) * Double(width) / Double(pixelWidth)).rounded())

            let config = SCStreamConfiguration()
            config.width = width
            config.height = height
            config.showsCursor = false

            let filter = SCContentFilter(display: display, excludingWindows: [])
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)

            guard let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.heic" as CFString, 1, nil) else { return false }
            CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.5] as CFDictionary)
            return CGImageDestinationFinalize(dest)
        } catch {
            return false
        }
    }
}
