import AppKit
import WholescreenCore
import ScreenCaptureKit

// Pictures of other applications' windows: small ones for the cards in the control
// center and on the home screen, and one at full size to show Claude. macOS only hands
// them over to an app that has been given Screen Recording; without it the cards show
// the application's icon, and Claude is asked without a picture.
//
// A window is drawn whether or not anything is in front of it, so a card shows what its
// window looks like now, not what it looked like when it was last on top.

final class Capture {
    /// Called on the main thread with a window's number when there is a new picture of it.
    var onPicture: ((CGWindowID, CGImage) -> Void)?

    private var content: SCShareableContent?
    private var contentAt = Date.distantPast
    private var busy = false

    var allowed: Bool { CGPreflightScreenCaptureAccess() }

    /// What can be captured. Asking is not quick, so the answer is kept for a moment.
    private func shareable(fresh: Bool) async -> SCShareableContent? {
        if !fresh, let content, Date().timeIntervalSince(contentAt) < 3 { return content }
        guard let found = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false) else { return content }
        content = found
        contentAt = Date()
        return found
    }

    private func shoot(_ window: SCWindow, width: CGFloat) async -> CGImage? {
        guard window.frame.width > 1, window.frame.height > 1 else { return nil }
        let configuration = SCStreamConfiguration()
        configuration.width = max(1, Int(width))
        configuration.height = max(1, Int(width * window.frame.height / window.frame.width))
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        return try? await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: configuration)
    }

    /// New pictures of these windows, `width` pixels across. One round at a time: a
    /// round asked for while another is under way is dropped, and the next one a
    /// moment later catches up.
    func refresh(_ ids: [CGWindowID], width: CGFloat) {
        guard allowed, !busy, !ids.isEmpty else { return }
        busy = true
        Task { @MainActor in
            let content = await shareable(fresh: false)
            var missing = false
            for id in ids {
                guard let window = content?.windows.first(where: { $0.windowID == id }) else {
                    missing = true
                    continue
                }
                if let image = await shoot(window, width: width) { onPicture?(id, image) }
            }
            // A window that was not there to be captured has probably just been opened.
            if missing { contentAt = .distantPast }
            busy = false
        }
    }

    /// A picture of a window as it is drawn, whatever is in front of it: base64 PNG, its
    /// longer side no more than `longest` pixels. Nil if it cannot be had.
    func picture(_ id: CGWindowID, longest: Int, done: @escaping (String?) -> Void) {
        guard allowed else {
            done(nil)
            return
        }
        Task { @MainActor in
            var encoded: String?
            if let window = await shareable(fresh: true)?.windows.first(where: { $0.windowID == id }) {
                let scale = NSScreen.main?.backingScaleFactor ?? 2
                let wide = window.frame.width >= window.frame.height
                let most = CGFloat(longest)
                let width = wide ? min(most, window.frame.width * scale) : min(most, window.frame.height * scale) * window.frame.width / window.frame.height
                if let image = await shoot(window, width: width),
                   let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) {
                    encoded = png.base64EncodedString()
                }
            }
            done(encoded)
        }
    }
}
