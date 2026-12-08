import CoreGraphics
import Foundation

public enum CaptureGeometry {
    /// Converts a rect in AppKit global coordinates (bottom-left origin) into the
    /// top-left-origin, display-local point rect that `SCStreamConfiguration.sourceRect` expects.
    public static func displayLocalRect(cocoaRect: CGRect, screenFrame: CGRect) -> CGRect {
        let clipped = cocoaRect.intersection(screenFrame)
        guard !clipped.isNull else { return .zero }
        return CGRect(
            x: (clipped.minX - screenFrame.minX).rounded(),
            y: (screenFrame.maxY - clipped.maxY).rounded(),
            width: clipped.width.rounded(),
            height: clipped.height.rounded()
        )
    }

    /// Converts a Quartz/CG global rect (top-left origin at the primary display) to AppKit global coordinates.
    public static func cocoaRect(fromQuartz rect: CGRect, primaryScreenHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryScreenHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    /// The encoded frame size: points × scale, optionally capped so the longer side
    /// stays within `maxLongSide`/`maxShortSide`, and rounded to even numbers (required by H.264/HEVC 4:2:0).
    public static func outputPixelSize(
        pointSize: CGSize,
        scale: CGFloat,
        cap: CGSize? = nil
    ) -> (width: Int, height: Int) {
        var w = pointSize.width * scale
        var h = pointSize.height * scale
        if let cap {
            let longSide = max(w, h), shortSide = min(w, h)
            let capLong = max(cap.width, cap.height), capShort = min(cap.width, cap.height)
            let factor = min(1, capLong / longSide, capShort / shortSide)
            w *= factor
            h *= factor
        }
        func even(_ v: CGFloat) -> Int { max(2, Int(v.rounded(.down)) & ~1) }
        return (even(w), even(h))
    }

    /// A rect from two drag points, with a minimum size so a stray click doesn't produce a 1px recording.
    public static func normalizedSelection(from a: CGPoint, to b: CGPoint) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y)).integral
    }

    public static let minimumSelectionSide: CGFloat = 40
}

public enum RecordingFileNamer {
    /// "RecBar 2026-12-08 at 14.03.22.mp4", plus " 2", " 3"… if the name is taken.
    public static func fileURL(
        in folder: URL,
        date: Date = Date(),
        fileExtension: String = "mp4",
        exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }
    ) -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let base = "RecBar \(formatter.string(from: date))"
        var candidate = folder.appendingPathComponent("\(base).\(fileExtension)")
        var n = 2
        while exists(candidate) {
            candidate = folder.appendingPathComponent("\(base) \(n).\(fileExtension)")
            n += 1
        }
        return candidate
    }

    public static func formatDuration(_ seconds: Double) -> String {
        let total = max(0, Int(seconds))
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}
