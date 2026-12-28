import CoreGraphics

/// Damaged strips along each edge of the panel, in native panel pixels.
public struct Margins: Codable, Equatable {
    public var left: Int
    public var right: Int
    public var top: Int
    public var bottom: Int

    public init(left: Int = 0, right: Int = 0, top: Int = 0, bottom: Int = 0) {
        self.left = left
        self.right = right
        self.top = top
        self.bottom = bottom
    }
}

public struct PixelSize: Codable, Equatable {
    public var width: Int
    public var height: Int

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }
}

/// A rectangle in native panel pixels. The origin is the panel's top-left corner.
public struct PixelRect: Equatable {
    public var x: Int
    public var y: Int
    public var width: Int
    public var height: Int

    public init(x: Int, y: Int, width: Int, height: Int) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

public enum SafeArea {
    /// The working area is never allowed to shrink below this, so a bad
    /// calibration cannot produce a desktop too small to use.
    public static let minimumSize = PixelSize(width: 800, height: 500)

    private static func even(_ value: Int) -> Int { value - (value % 2) }

    private static func clamp(_ value: Int, _ low: Int, _ high: Int) -> Int {
        min(max(value, low), max(low, high))
    }

    /// Margins made non-negative, even, and small enough to leave `minimumSize`.
    public static func clamp(_ margins: Margins, panel: PixelSize) -> Margins {
        let spareWidth = panel.width - minimumSize.width
        let spareHeight = panel.height - minimumSize.height
        var result = Margins()
        result.left = even(clamp(margins.left, 0, spareWidth))
        result.right = even(clamp(margins.right, 0, spareWidth - result.left))
        result.bottom = even(clamp(margins.bottom, 0, spareHeight))
        result.top = even(clamp(margins.top, 0, spareHeight - result.bottom))
        return result
    }

    /// The working rectangle left after removing the margins.
    public static func rect(panel: PixelSize, margins: Margins) -> PixelRect {
        let m = clamp(margins, panel: panel)
        return PixelRect(
            x: m.left,
            y: m.top,
            width: panel.width - m.left - m.right,
            height: panel.height - m.top - m.bottom
        )
    }

    /// Size in points of the virtual desktop that fills `safe`.
    /// A density of 1 gives two panel pixels per point (the sharpest setting);
    /// larger values give more room and smaller text.
    public static func virtualPointSize(safe: PixelRect, density: Double) -> PixelSize {
        let d = min(max(density, 1.0), 2.0)
        func points(_ pixels: Int) -> Int {
            let value = Int((Double(pixels) / 2.0 * d).rounded())
            return max(2, even(value))
        }
        return PixelSize(width: points(safe.width), height: points(safe.height))
    }

    /// Identifies a calibrated layout, so a layout the person has already
    /// confirmed they can see is not asked about again.
    public static func signature(panel: PixelSize, margins: Margins, density: Double) -> String {
        let m = clamp(margins, panel: panel)
        let d = Int((density * 1000).rounded())
        return "\(panel.width)x\(panel.height)|\(m.left),\(m.right),\(m.top),\(m.bottom)|\(d)"
    }

    /// Reads the area and the density, in thousandths, back out of a signature.
    public static func confirmed(_ signature: String) -> (margins: Margins, density: Int)? {
        let parts = signature.split(separator: "|")
        guard parts.count == 3, let density = Int(parts[2]) else { return nil }
        let m = parts[1].split(separator: ",").compactMap { Int($0) }
        guard m.count == 4 else { return nil }
        return (Margins(left: m[0], right: m[1], top: m[2], bottom: m[3]), density)
    }
}
