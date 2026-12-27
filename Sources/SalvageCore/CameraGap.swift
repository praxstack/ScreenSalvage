/// The camera housing at the top of the panel, and the gap the menu bar
/// keeps for it on the working desktop.
///
/// macOS keeps menu bar icons clear of the camera on the laptop panel itself,
/// but it does not know that the working desktop has a camera in front of it.
/// The app puts an empty menu bar item across the camera's span instead.
public enum CameraGap {
    /// The housing as a span of the working desktop, in desktop points.
    /// `housing` is its left and right edge in panel pixels, `stripHeight`
    /// how far down it reaches. Nil when the working area starts below the
    /// camera or lies beside it.
    public static func span(
        housing: ClosedRange<Int>,
        stripHeight: Int,
        panel: PixelSize,
        margins: Margins,
        desktopWidth: Int,
        cushion: Double = 4
    ) -> ClosedRange<Double>? {
        let safe = SafeArea.rect(panel: panel, margins: margins)
        guard stripHeight > 0, safe.y < stripHeight, desktopWidth > 0, safe.width > 0 else { return nil }
        let low = max(housing.lowerBound, safe.x)
        let high = min(housing.upperBound, safe.x + safe.width)
        guard high > low else { return nil }
        let pixelsPerPoint = Double(safe.width) / Double(desktopWidth)
        let start = max(0, Double(low - safe.x) / pixelsPerPoint - cushion)
        let end = min(Double(desktopWidth), Double(high - safe.x) / pixelsPerPoint + cushion)
        return start...end
    }

    public enum Step: Equatable {
        /// The empty item is in the right place: make it this wide.
        case widen(to: Double)
        /// Icons to its right reach under the camera: move it this many
        /// points nearer the right edge.
        case moveRight(by: Double)
    }

    /// What to do with the empty item, given how far its right edge is from
    /// the right edge of the screen. Icons are packed from the right, so that
    /// distance is the same on every screen.
    public static func step(rightGap: Double, desktopWidth: Double, span: ClosedRange<Double>) -> Step {
        let room = desktopWidth - span.upperBound
        if rightGap > room + 0.5 { return .moveRight(by: rightGap - room) }
        return .widen(to: desktopWidth - rightGap - span.lowerBound)
    }
}
