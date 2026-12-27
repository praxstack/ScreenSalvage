import Cocoa
import SalvageCore

struct CropResult {
    let margins: Margins
    let textSize: TextSize
}

final class CropWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// Shows the crop screen on the MacBook's own panel.
final class CropController {
    private var window: CropWindow?
    private var completion: ((CropResult?) -> Void)?

    var isShowing: Bool { window != nil }

    /// Returns false when the MacBook's own screen is not available.
    @discardableResult
    func begin(completion: @escaping (CropResult?) -> Void) -> Bool {
        if let window {
            window.makeKeyAndOrderFront(nil)
            return true
        }
        guard let id = Displays.builtin(),
              let screen = Displays.screen(for: id),
              let panel = Displays.panelPixelSize(id) else { return false }

        let settings = Settings.shared
        let pixelsPerInch = Displays.pixelsPerInch(id, panel: panel)
        let notch = Displays.notchStrip(id, panel: panel)
        let currentDensity = Double(CGDisplayBounds(id).width) / (Double(panel.width) / 2)
        // The camera housing, as a span across the top of the screen.
        var notchSpan: ClosedRange<CGFloat>?
        if let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea,
           right.minX > left.maxX {
            notchSpan = (left.maxX - screen.frame.minX)...(right.minX - screen.frame.minX)
        }
        let model = CropView.Model(
            panel: panel,
            notchPixels: notch,
            notchSpan: notchSpan,
            pixelsPerInch: pixelsPerInch,
            margins: settings.margins ?? Settings.defaultMargins(panel: panel, notch: notch, pixelsPerInch: pixelsPerInch),
            textSize: settings.textSize ?? TextSize.nearest(to: currentDensity)
        )
        let view = CropView(
            frame: NSRect(origin: .zero, size: screen.frame.size),
            model: model,
            wallpaper: Wallpaper.image(for: screen)
        )
        self.completion = completion
        view.onFinish = { [weak self] result in self?.finish(result) }

        let window = CropWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.level = .screenSaver
        window.isOpaque = true
        window.backgroundColor = .black
        window.hasShadow = false
        window.animationBehavior = .none
        window.appearance = NSAppearance(named: .darkAqua)
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.acceptsMouseMovedEvents = true
        window.contentView = view
        window.setFrame(screen.frame, display: true)
        self.window = window

        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(view)
        view.playEntrance()
        return true
    }

    /// Closes the crop screen as if Cancel had been pressed.
    func cancel() {
        finish(nil)
    }

    private func finish(_ result: CropResult?) {
        guard window != nil else { return }
        window?.orderOut(nil)
        window = nil
        let done = completion
        completion = nil
        done?(result)
    }
}

/// Holds the drawn layers. Clicks fall through to the crop view behind it.
private final class CanvasView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// The crop screen: a frame the person fits to the working part of the panel,
/// with a model of their desktop laid out inside it.
final class CropView: NSView {
    struct Model {
        var panel: PixelSize
        var notchPixels: Int
        /// The camera housing's left and right edge, in view points.
        var notchSpan: ClosedRange<CGFloat>?
        var pixelsPerInch: Double
        var margins: Margins
        var textSize: TextSize
    }

    enum Handle: Int, CaseIterable {
        case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left

        var movesLeft: Bool { self == .topLeft || self == .left || self == .bottomLeft }
        var movesRight: Bool { self == .topRight || self == .right || self == .bottomRight }
        var movesTop: Bool { self == .topLeft || self == .top || self == .topRight }
        var movesBottom: Bool { self == .bottomLeft || self == .bottom || self == .bottomRight }
    }

    private enum Drag {
        case none
        case resize(Handle, start: CGRect, from: CGPoint)
        case move(start: CGRect, from: CGPoint)
        case draw(anchor: CGPoint, began: Bool)

        var isActive: Bool {
            if case .none = self { return false }
            return true
        }
    }

    var onFinish: ((CropResult?) -> Void)?

    private var model: Model
    /// The frame, in view points with a bottom-left origin.
    private var crop: CGRect = .zero
    private var activeHandle: Handle = .bottomLeft
    private var drag: Drag = .none
    private var pointer: CGPoint?
    private var entranceDone = false
    private var finished = false

    private let canvas = CanvasView()
    private let desktop = CALayer()
    private let wallpaperLayer = CALayer()
    private let menuBar = CALayer()
    private let menuLeft = CATextLayer()
    private let menuRight = CATextLayer()
    private let statusItems = CAShapeLayer()
    private let notchOutline = CAShapeLayer()
    private let notchNote = CALayer()
    private var notchNoteSize = CGSize.zero
    private let dock = CALayer()
    private var dockIcons: [CALayer] = []
    private let grid = CAShapeLayer()
    private let frameLine = CAShapeLayer()
    private let handleLayer = CAShapeLayer()
    private let activeLayer = CAShapeLayer()
    private let guides = CAShapeLayer()
    private var menuTextUnit: CGFloat = 0

    private let card = NSVisualEffectView()
    private let sizeNumber = NSTextField(labelWithString: "")
    private let sizeDetail = NSTextField(labelWithString: "")
    private let textSizeControl = NSSegmentedControl()

    private let clockText: String = {
        let formatter = DateFormatter()
        formatter.dateFormat = "EEE d MMM  h:mm a"
        return formatter.string(from: Date())
    }()

    init(frame: NSRect, model: Model, wallpaper: CGImage?) {
        self.model = model
        super.init(frame: frame)
        crop = rect(for: SafeArea.clamp(model.margins, panel: model.panel))
        buildCanvas(wallpaper: wallpaper)
        buildCard()
        updateReadout()
        layoutLayers(animated: false)
        layoutCard()
        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self
        ))
    }

    required init?(coder: NSCoder) { nil }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: Geometry

    private var pixelsPerPoint: CGFloat { CGFloat(model.panel.width) / max(bounds.width, 1) }

    private var minimumSize: CGSize {
        CGSize(
            width: CGFloat(SafeArea.minimumSize.width) / pixelsPerPoint,
            height: CGFloat(SafeArea.minimumSize.height) / pixelsPerPoint
        )
    }

    /// Where the camera notch strip ends, measured up from the bottom.
    private var notchLine: CGFloat { bounds.height - CGFloat(model.notchPixels) / pixelsPerPoint }

    /// True when the frame reaches up beside the camera, so that the camera
    /// sits on top of a piece of the menu bar.
    private var cameraCoversMenuBar: Bool {
        guard model.notchPixels > 0, let span = model.notchSpan else { return false }
        return crop.maxY > notchLine + 1 && crop.minX < span.upperBound && crop.maxX > span.lowerBound
    }

    /// Lowers the top of the frame to just under the camera. A frame too
    /// short to be cut down is moved down as a whole.
    private func clearCamera() {
        var rect = crop
        if notchLine - rect.minY < minimumSize.height {
            rect.origin.y = max(bounds.minY, notchLine - minimumSize.height)
        }
        rect.size.height = notchLine - rect.minY
        activeHandle = .top
        setCrop(rect)
    }

    /// View points taken up by one point of the finished desktop.
    private var unit: CGFloat { (2 / pixelsPerPoint) / CGFloat(model.textSize.density) }

    private func rect(for margins: Margins) -> CGRect {
        let s = pixelsPerPoint
        return CGRect(
            x: CGFloat(margins.left) / s,
            y: CGFloat(margins.bottom) / s,
            width: CGFloat(model.panel.width - margins.left - margins.right) / s,
            height: CGFloat(model.panel.height - margins.top - margins.bottom) / s
        )
    }

    private func margins(for rect: CGRect) -> Margins {
        let s = pixelsPerPoint
        return SafeArea.clamp(
            Margins(
                left: Int((rect.minX * s).rounded()),
                right: Int(((bounds.width - rect.maxX) * s).rounded()),
                top: Int(((bounds.height - rect.maxY) * s).rounded()),
                bottom: Int((rect.minY * s).rounded())
            ),
            panel: model.panel
        )
    }

    /// Pulls edges onto the screen edges and the notch line when they are
    /// close. Only the edges being dragged move; `handle` nil means all four.
    private func snapped(_ rect: CGRect, handle: Handle? = nil) -> CGRect {
        let reach: CGFloat = 10
        var minX = rect.minX, maxX = rect.maxX, minY = rect.minY, maxY = rect.maxY
        if handle?.movesLeft ?? true, minX < reach { minX = 0 }
        if handle?.movesRight ?? true, bounds.width - maxX < reach { maxX = bounds.width }
        if handle?.movesBottom ?? true, minY < reach { minY = 0 }
        if handle?.movesTop ?? true {
            if bounds.height - maxY < reach {
                maxY = bounds.height
            } else if model.notchPixels > 0, abs(maxY - notchLine) < reach {
                maxY = notchLine
            }
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    private func resized(_ start: CGRect, handle: Handle, by delta: CGPoint) -> CGRect {
        var minX = start.minX, maxX = start.maxX, minY = start.minY, maxY = start.maxY
        let least = minimumSize
        if handle.movesLeft { minX = min(max(start.minX + delta.x, 0), maxX - least.width) }
        if handle.movesRight { maxX = max(min(start.maxX + delta.x, bounds.width), minX + least.width) }
        if handle.movesBottom { minY = min(max(start.minY + delta.y, 0), maxY - least.height) }
        if handle.movesTop { maxY = max(min(start.maxY + delta.y, bounds.height), minY + least.height) }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    private func drawn(from anchor: CGPoint, to point: CGPoint) -> CGRect {
        let least = minimumSize
        let a = CGPoint(x: min(max(anchor.x, 0), bounds.width), y: min(max(anchor.y, 0), bounds.height))
        let p = CGPoint(x: min(max(point.x, 0), bounds.width), y: min(max(point.y, 0), bounds.height))
        var rect = CGRect(x: min(a.x, p.x), y: min(a.y, p.y), width: abs(a.x - p.x), height: abs(a.y - p.y))
        if rect.width < least.width {
            if p.x < a.x { rect.origin.x = a.x - least.width }
            rect.size.width = least.width
        }
        if rect.height < least.height {
            if p.y < a.y { rect.origin.y = a.y - least.height }
            rect.size.height = least.height
        }
        rect.origin.x = min(max(rect.origin.x, 0), bounds.width - rect.width)
        rect.origin.y = min(max(rect.origin.y, 0), bounds.height - rect.height)
        return rect
    }

    private func handle(at point: CGPoint) -> Handle? {
        let r = crop
        let corner: CGFloat = 26
        let edge: CGFloat = 12
        let corners: [(Handle, CGPoint)] = [
            (.topLeft, CGPoint(x: r.minX, y: r.maxY)), (.topRight, CGPoint(x: r.maxX, y: r.maxY)),
            (.bottomLeft, CGPoint(x: r.minX, y: r.minY)), (.bottomRight, CGPoint(x: r.maxX, y: r.minY)),
        ]
        for (handle, at) in corners where hypot(point.x - at.x, point.y - at.y) <= corner { return handle }
        if point.y >= r.minY - edge, point.y <= r.maxY + edge {
            if abs(point.x - r.minX) <= edge { return .left }
            if abs(point.x - r.maxX) <= edge { return .right }
        }
        if point.x >= r.minX - edge, point.x <= r.maxX + edge {
            if abs(point.y - r.minY) <= edge { return .bottom }
            if abs(point.y - r.maxY) <= edge { return .top }
        }
        return nil
    }

    // MARK: Canvas

    private func buildCanvas(wallpaper: CGImage?) {
        canvas.frame = bounds
        canvas.autoresizingMask = [.width, .height]
        let root = CALayer()
        root.backgroundColor = Self.unusedPattern().cgColor
        canvas.layer = root
        canvas.wantsLayer = true
        addSubview(canvas)

        desktop.masksToBounds = true
        desktop.backgroundColor = NSColor(srgbRed: 0.15, green: 0.20, blue: 0.27, alpha: 1).cgColor
        wallpaperLayer.contentsGravity = .resizeAspectFill
        wallpaperLayer.masksToBounds = true
        wallpaperLayer.contents = wallpaper
        desktop.addSublayer(wallpaperLayer)

        menuBar.backgroundColor = NSColor(white: 0, alpha: 0.30).cgColor
        for layer in [menuLeft, menuRight] {
            layer.contentsScale = 2
            layer.truncationMode = .end
            menuBar.addSublayer(layer)
        }
        menuRight.alignmentMode = .right
        statusItems.fillColor = NSColor(white: 1, alpha: 0.82).cgColor
        menuBar.addSublayer(statusItems)
        desktop.addSublayer(menuBar)

        dock.backgroundColor = NSColor(white: 0, alpha: 0.26).cgColor
        dock.borderColor = NSColor(white: 1, alpha: 0.16).cgColor
        dock.borderWidth = 1
        let tones: [CGFloat] = [0.52, 0.34, 0.46, 0.30, 0.50, 0.36, 0.44, 0.28]
        for tone in tones {
            let icon = CALayer()
            icon.backgroundColor = NSColor(white: 1, alpha: tone).cgColor
            dock.addSublayer(icon)
            dockIcons.append(icon)
        }
        desktop.addSublayer(dock)
        root.addSublayer(desktop)

        grid.fillColor = nil
        grid.strokeColor = NSColor(white: 1, alpha: 0.28).cgColor
        grid.lineWidth = 1
        grid.opacity = 0
        root.addSublayer(grid)

        frameLine.fillColor = nil
        frameLine.strokeColor = Palette.frame.cgColor
        frameLine.lineWidth = 1.5
        root.addSublayer(frameLine)

        for (layer, color) in [(handleLayer, Palette.frame), (activeLayer, NSColor.white)] {
            layer.fillColor = nil
            layer.strokeColor = color.cgColor
            layer.lineWidth = 4
            layer.lineCap = .square
            layer.lineJoin = .miter
            layer.shadowColor = NSColor.black.cgColor
            layer.shadowOpacity = 0.55
            layer.shadowRadius = 3
            layer.shadowOffset = .zero
            root.addSublayer(layer)
        }

        // Shown when the frame reaches up beside the camera: the camera then
        // covers a piece of the menu bar, and the person should know before choosing.
        notchOutline.fillColor = nil
        notchOutline.strokeColor = Palette.frame.cgColor
        notchOutline.lineWidth = 1.5
        notchOutline.lineDashPattern = [4, 3]
        notchOutline.isHidden = true
        root.addSublayer(notchOutline)

        notchNote.backgroundColor = NSColor(white: 0, alpha: 0.80).cgColor
        notchNote.cornerRadius = 9
        notchNote.borderWidth = 1
        notchNote.borderColor = Palette.hairline.cgColor
        notchNote.isHidden = true
        let lines: [(String, NSFont, NSColor)] = [
            ("The camera covers this part of the menu bar", .systemFont(ofSize: 12.5, weight: .medium), NSColor(white: 1, alpha: 0.95)),
            ("Click here to move the frame below it", .systemFont(ofSize: 11.5, weight: .medium), Palette.frame),
        ]
        let widest = lines.map { ceil(NSAttributedString(string: $0.0, attributes: [.font: $0.1]).size().width) }.max() ?? 240
        notchNoteSize = CGSize(width: widest + 28, height: 50)
        for (index, line) in lines.enumerated() {
            let text = CATextLayer()
            text.contentsScale = 2
            text.alignmentMode = .center
            text.string = NSAttributedString(string: line.0, attributes: [.font: line.1, .foregroundColor: line.2])
            text.frame = CGRect(x: 0, y: index == 0 ? 26 : 8, width: notchNoteSize.width, height: 17)
            notchNote.addSublayer(text)
        }
        root.addSublayer(notchNote)

        guides.fillColor = nil
        guides.strokeColor = Palette.frame.withAlphaComponent(0.55).cgColor
        guides.lineWidth = 1
        guides.lineDashPattern = [5, 5]
        guides.opacity = 0
        root.addSublayer(guides)
    }

    /// A faint diagonal hatch for the part of the panel that will be left dark.
    private static func unusedPattern() -> NSColor {
        let size = NSSize(width: 14, height: 14)
        let image = NSImage(size: size, flipped: false) { rect in
            Palette.unused.setFill()
            rect.fill()
            NSColor(white: 1, alpha: 0.055).setStroke()
            let path = NSBezierPath()
            path.lineWidth = 1
            path.move(to: NSPoint(x: -2, y: -2))
            path.line(to: NSPoint(x: 16, y: 16))
            path.stroke()
            return true
        }
        return NSColor(patternImage: image)
    }

    private func layoutLayers(animated: Bool) {
        CATransaction.begin()
        if !animated { CATransaction.setDisableActions(true) }
        let r = crop
        let u = unit
        desktop.frame = r
        wallpaperLayer.frame = CGRect(origin: .zero, size: r.size)

        let barHeight = (24 * u).rounded()
        menuBar.frame = CGRect(x: 0, y: r.height - barHeight, width: r.width, height: barHeight)
        if abs(menuTextUnit - u) > 0.001 {
            menuTextUnit = u
            let size = 13 * u
            let regular = NSFont.systemFont(ofSize: size, weight: .regular)
            let strong = NSFont.systemFont(ofSize: size, weight: .semibold)
            let ink = NSColor(white: 1, alpha: 0.95)
            let left = NSMutableAttributedString(string: "\u{F8FF}", attributes: [.font: NSFont.systemFont(ofSize: size * 1.15), .foregroundColor: ink])
            left.append(NSAttributedString(string: "    Finder", attributes: [.font: strong, .foregroundColor: ink]))
            left.append(NSAttributedString(string: "    File    Edit    View    Go    Window    Help", attributes: [.font: regular, .foregroundColor: ink]))
            menuLeft.string = left
            menuRight.string = NSAttributedString(string: clockText, attributes: [.font: regular, .foregroundColor: ink])
        }
        let textHeight = (13 * u * 1.35).rounded()
        let textY = ((barHeight - textHeight) / 2).rounded()
        let inset = 16 * u
        menuLeft.frame = CGRect(x: inset, y: textY, width: max(r.width * 0.62 - inset, 10), height: textHeight)
        menuRight.frame = CGRect(x: r.width * 0.62, y: textY, width: max(r.width * 0.38 - inset, 10), height: textHeight)

        // Model status icons, to the left of the clock.
        let clockWidth = ceil((menuRight.string as? NSAttributedString)?.size().width ?? 0)
        let itemWidth = 15 * u, itemHeight = 11 * u, itemGap = 13 * u
        var itemX = r.width - inset - clockWidth - 18 * u
        let items = CGMutablePath()
        for _ in 0..<10 {
            itemX -= itemWidth
            guard itemX > r.width * 0.5 else { break }
            items.addRoundedRect(
                in: CGRect(x: itemX, y: (barHeight - itemHeight) / 2, width: itemWidth, height: itemHeight),
                cornerWidth: 3 * u, cornerHeight: 3 * u
            )
            itemX -= itemGap
        }
        statusItems.frame = menuBar.bounds
        statusItems.path = items

        if entranceDone, cameraCoversMenuBar, let span = model.notchSpan {
            let housing = CGRect(x: span.lowerBound - 3, y: notchLine - 3, width: span.upperBound - span.lowerBound + 6, height: bounds.height - notchLine + 12)
            notchOutline.path = CGPath(roundedRect: housing, cornerWidth: 9, cornerHeight: 9, transform: nil)
            let top = min(r.maxY - barHeight, notchLine) - 12
            var origin = CGPoint(x: (span.lowerBound + span.upperBound - notchNoteSize.width) / 2, y: top - notchNoteSize.height)
            origin.x = min(max(origin.x, r.minX + 8), max(r.maxX - notchNoteSize.width - 8, r.minX + 8))
            notchNote.frame = CGRect(origin: origin, size: notchNoteSize).integral
            notchOutline.isHidden = false
            notchNote.isHidden = false
        } else {
            notchOutline.isHidden = true
            notchNote.isHidden = true
        }

        let icon = 46 * u, gap = 5 * u, pad = 6 * u
        let count = CGFloat(dockIcons.count)
        let dockWidth = count * icon + (count - 1) * gap + 2 * pad
        dock.frame = CGRect(x: ((r.width - dockWidth) / 2).rounded(), y: (7 * u).rounded(), width: dockWidth, height: icon + 2 * pad)
        dock.cornerRadius = icon * 0.24 + pad
        for (index, layer) in dockIcons.enumerated() {
            layer.frame = CGRect(x: pad + CGFloat(index) * (icon + gap), y: pad, width: icon, height: icon)
            layer.cornerRadius = icon * 0.24
        }

        frameLine.path = CGPath(rect: r.insetBy(dx: 0.75, dy: 0.75), transform: nil)
        handleLayer.path = handlePath(in: r, only: nil)
        activeLayer.path = handlePath(in: r, only: activeHandle)
        grid.path = thirdsPath(in: r)
        CATransaction.commit()
    }

    /// Corner brackets and edge bars, drawn just inside the frame so they stay
    /// visible when the frame sits against the edge of the panel.
    private func handlePath(in r: CGRect, only: Handle?) -> CGPath {
        let path = CGMutablePath()
        let inset: CGFloat = 3
        let arm: CGFloat = 22
        let bar: CGFloat = 26
        let box = r.insetBy(dx: inset, dy: inset)
        func wants(_ handle: Handle) -> Bool { only == nil || only == handle }
        if wants(.topLeft) {
            path.move(to: CGPoint(x: box.minX + arm, y: box.maxY))
            path.addLine(to: CGPoint(x: box.minX, y: box.maxY))
            path.addLine(to: CGPoint(x: box.minX, y: box.maxY - arm))
        }
        if wants(.topRight) {
            path.move(to: CGPoint(x: box.maxX - arm, y: box.maxY))
            path.addLine(to: CGPoint(x: box.maxX, y: box.maxY))
            path.addLine(to: CGPoint(x: box.maxX, y: box.maxY - arm))
        }
        if wants(.bottomLeft) {
            path.move(to: CGPoint(x: box.minX + arm, y: box.minY))
            path.addLine(to: CGPoint(x: box.minX, y: box.minY))
            path.addLine(to: CGPoint(x: box.minX, y: box.minY + arm))
        }
        if wants(.bottomRight) {
            path.move(to: CGPoint(x: box.maxX - arm, y: box.minY))
            path.addLine(to: CGPoint(x: box.maxX, y: box.minY))
            path.addLine(to: CGPoint(x: box.maxX, y: box.minY + arm))
        }
        if wants(.top) {
            path.move(to: CGPoint(x: box.midX - bar / 2, y: box.maxY))
            path.addLine(to: CGPoint(x: box.midX + bar / 2, y: box.maxY))
        }
        if wants(.bottom) {
            path.move(to: CGPoint(x: box.midX - bar / 2, y: box.minY))
            path.addLine(to: CGPoint(x: box.midX + bar / 2, y: box.minY))
        }
        if wants(.left) {
            path.move(to: CGPoint(x: box.minX, y: box.midY - bar / 2))
            path.addLine(to: CGPoint(x: box.minX, y: box.midY + bar / 2))
        }
        if wants(.right) {
            path.move(to: CGPoint(x: box.maxX, y: box.midY - bar / 2))
            path.addLine(to: CGPoint(x: box.maxX, y: box.midY + bar / 2))
        }
        return path
    }

    private func thirdsPath(in r: CGRect) -> CGPath {
        let path = CGMutablePath()
        for step in [1.0 / 3.0, 2.0 / 3.0] {
            let x = (r.minX + r.width * step).rounded() + 0.5
            let y = (r.minY + r.height * step).rounded() + 0.5
            path.move(to: CGPoint(x: x, y: r.minY))
            path.addLine(to: CGPoint(x: x, y: r.maxY))
            path.move(to: CGPoint(x: r.minX, y: y))
            path.addLine(to: CGPoint(x: r.maxX, y: y))
        }
        return path
    }

    private func updateGuides() {
        var visible = false
        if entranceDone, let p = pointer {
            var resizing = false
            switch drag {
            case .resize, .draw: resizing = true
            case .move, .none: break
            }
            let outside = !crop.insetBy(dx: -14, dy: -14).contains(p)
            visible = resizing || (outside && !drag.isActive)
            if visible {
                let path = CGMutablePath()
                path.move(to: CGPoint(x: 0, y: p.y.rounded() + 0.5))
                path.addLine(to: CGPoint(x: bounds.width, y: p.y.rounded() + 0.5))
                path.move(to: CGPoint(x: p.x.rounded() + 0.5, y: 0))
                path.addLine(to: CGPoint(x: p.x.rounded() + 0.5, y: bounds.height))
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                guides.path = path
                CATransaction.commit()
            }
        }
        guides.opacity = visible ? 1 : 0
    }

    // MARK: Card

    private func label(_ text: String, size: CGFloat, weight: NSFont.Weight, color: NSColor, digits: Bool = false) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = digits
            ? .monospacedDigitSystemFont(ofSize: size, weight: weight)
            : .systemFont(ofSize: size, weight: weight)
        field.textColor = color
        return field
    }

    private func buildCard() {
        card.material = .hudWindow
        card.blendingMode = .withinWindow
        card.state = .active
        card.appearance = NSAppearance(named: .darkAqua)
        card.wantsLayer = true
        card.layer?.cornerRadius = 16
        card.layer?.masksToBounds = true
        card.layer?.borderWidth = 1
        card.layer?.borderColor = Palette.hairline.cgColor

        let title = label("Frame the part of the screen that works", size: 15, weight: .semibold, color: Palette.ink)
        let body = NSTextField(wrappingLabelWithString: "Drag the corners, like cropping a photo. Your desktop will fit inside the frame.")
        body.font = .systemFont(ofSize: 13)
        body.textColor = Palette.inkSecondary
        body.preferredMaxLayoutWidth = 380

        sizeNumber.font = .monospacedDigitSystemFont(ofSize: 30, weight: .semibold)
        sizeNumber.textColor = Palette.frame
        let sizeCaption = label("working screen", size: 12, weight: .medium, color: Palette.ink)
        sizeDetail.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        sizeDetail.textColor = Palette.inkTertiary
        let sizeText = NSStackView(views: [sizeCaption, sizeDetail])
        sizeText.orientation = .vertical
        sizeText.alignment = .leading
        sizeText.spacing = 2
        let sizeRow = NSStackView(views: [sizeNumber, sizeText])
        sizeRow.orientation = .horizontal
        sizeRow.alignment = .centerY
        sizeRow.spacing = 10

        let textSizeCaption = label("Text size", size: 12, weight: .medium, color: Palette.inkSecondary)
        textSizeControl.segmentCount = TextSize.allCases.count
        for size in TextSize.allCases {
            textSizeControl.setLabel(size.title, forSegment: size.rawValue)
        }
        textSizeControl.trackingMode = .selectOne
        textSizeControl.selectedSegment = model.textSize.rawValue
        textSizeControl.target = self
        textSizeControl.action = #selector(textSizeChanged)
        textSizeControl.refusesFirstResponder = true
        let textSizeRow = NSStackView(views: [textSizeCaption, NSView(), textSizeControl])
        textSizeRow.orientation = .horizontal
        textSizeRow.alignment = .centerY
        textSizeRow.distribution = .fill

        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancelPressed))
        cancel.bezelStyle = .rounded
        cancel.controlSize = .large
        cancel.keyEquivalent = "\u{1b}"
        cancel.refusesFirstResponder = true
        let use = Card.primaryButton("Use This Area", target: self, action: #selector(usePressed))
        use.keyEquivalent = "\r"
        use.refusesFirstResponder = true
        let buttons = NSStackView(views: [cancel, NSView(), use])
        buttons.orientation = .horizontal
        buttons.distribution = .fill

        let hint = label("Arrow keys nudge the white handle. Tab picks another.", size: 11, weight: .regular, color: Palette.inkTertiary)

        let stack = NSStackView(views: [title, body, sizeRow, textSizeRow, buttons, hint])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.setCustomSpacing(4, after: title)
        stack.setCustomSpacing(16, after: body)
        stack.setCustomSpacing(14, after: sizeRow)
        stack.setCustomSpacing(18, after: textSizeRow)
        stack.setCustomSpacing(12, after: buttons)
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 16, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false

        // A steady dark tint, so the text reads the same over a bright wallpaper.
        let tint = NSView()
        tint.wantsLayer = true
        tint.layer?.backgroundColor = NSColor(white: 0, alpha: 0.34).cgColor
        tint.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(tint)
        card.addSubview(stack)
        let width: CGFloat = 420
        NSLayoutConstraint.activate([
            tint.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            tint.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            tint.topAnchor.constraint(equalTo: card.topAnchor),
            tint.bottomAnchor.constraint(equalTo: card.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            stack.topAnchor.constraint(equalTo: card.topAnchor),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor),
            stack.widthAnchor.constraint(equalToConstant: width),
            textSizeRow.widthAnchor.constraint(equalToConstant: width - 40),
            buttons.widthAnchor.constraint(equalToConstant: width - 40),
        ])
        card.setFrameSize(NSSize(width: width, height: stack.fittingSize.height))
        addSubview(card)
    }

    private func layoutCard() {
        let size = card.frame.size
        var origin = CGPoint(x: crop.midX - size.width / 2, y: crop.midY - size.height / 2)
        origin.x = min(max(origin.x, 8), bounds.width - size.width - 8)
        origin.y = min(max(origin.y, 8), bounds.height - size.height - 8)
        card.setFrameOrigin(CGPoint(x: origin.x.rounded(), y: origin.y.rounded()))
    }

    private func updateReadout() {
        let safe = SafeArea.rect(panel: model.panel, margins: margins(for: crop))
        let width = Double(safe.width) / model.pixelsPerInch
        let height = Double(safe.height) / model.pixelsPerInch
        let diagonal = (width * width + height * height).squareRoot()
        sizeNumber.stringValue = String(format: "%.1f\u{2033}", diagonal)
        sizeDetail.stringValue = String(format: "%.1f \u{00D7} %.1f in  \u{00B7}  %.1f \u{00D7} %.1f cm", width, height, width * 2.54, height * 2.54)
    }

    private func setCard(dimmed: Bool) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.14
            card.animator().alphaValue = dimmed ? 0.10 : 1
        }
    }

    // MARK: Entrance

    /// Starts with the desktop filling the screen and draws it down into the
    /// frame, which shows what the app is about to do.
    func playEntrance() {
        let target = crop
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            entranceDone = true
            layoutLayers(animated: false)
            return
        }
        crop = bounds
        for layer in [frameLine, handleLayer, activeLayer] { layer.opacity = 0 }
        card.alphaValue = 0
        layoutLayers(animated: false)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self else { return }
            self.crop = target
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.55)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(controlPoints: 0.23, 1, 0.32, 1))
            CATransaction.setCompletionBlock { [weak self] in
                guard let self else { return }
                self.entranceDone = true
                for layer in [self.frameLine, self.handleLayer, self.activeLayer] { layer.opacity = 1 }
                self.layoutLayers(animated: false)
                self.layoutCard()
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.2
                    self.card.animator().alphaValue = 1
                }
            }
            self.layoutLayers(animated: true)
            CATransaction.commit()
        }
    }

    // MARK: Changes

    private func setCrop(_ rect: CGRect) {
        crop = rect
        layoutLayers(animated: false)
        updateReadout()
        if !drag.isActive { layoutCard() }
    }

    @objc private func textSizeChanged() {
        model.textSize = TextSize(rawValue: textSizeControl.selectedSegment) ?? .standard
        layoutLayers(animated: true)
        window?.makeFirstResponder(self)
    }

    @objc private func usePressed() { finish(confirm: true) }
    @objc private func cancelPressed() { finish(confirm: false) }

    private func finish(confirm: Bool) {
        guard !finished, entranceDone else { return }
        finished = true
        NSCursor.arrow.set()
        onFinish?(confirm ? CropResult(margins: margins(for: crop), textSize: model.textSize) : nil)
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        guard entranceDone else { return }
        let point = convert(event.locationInWindow, from: nil)
        pointer = point
        if card.frame.contains(point), !card.isHidden { return }
        if !notchNote.isHidden, notchNote.frame.contains(point) {
            clearCamera()
            return
        }
        if let handle = handle(at: point) {
            activeHandle = handle
            drag = .resize(handle, start: crop, from: point)
        } else if crop.contains(point) {
            drag = .move(start: crop, from: point)
            NSCursor.closedHand.set()
        } else {
            drag = .draw(anchor: point, began: false)
        }
        setCard(dimmed: true)
        grid.opacity = 1
        layoutLayers(animated: false)
        updateGuides()
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        pointer = point
        switch drag {
        case .none:
            return
        case .resize(let handle, let start, let from):
            setCrop(snapped(resized(start, handle: handle, by: CGPoint(x: point.x - from.x, y: point.y - from.y)), handle: handle))
        case .move(let start, let from):
            var rect = start.offsetBy(dx: point.x - from.x, dy: point.y - from.y)
            rect.origin.x = min(max(rect.origin.x, 0), bounds.width - rect.width)
            rect.origin.y = min(max(rect.origin.y, 0), bounds.height - rect.height)
            setCrop(rect)
        case .draw(let anchor, let began):
            if !began, hypot(point.x - anchor.x, point.y - anchor.y) < 8 { return }
            drag = .draw(anchor: anchor, began: true)
            setCrop(snapped(drawn(from: anchor, to: point)))
        }
        updateGuides()
    }

    override func mouseUp(with event: NSEvent) {
        guard drag.isActive else { return }
        drag = .none
        pointer = convert(event.locationInWindow, from: nil)
        grid.opacity = 0
        layoutCard()
        setCard(dimmed: false)
        updateGuides()
        updateCursor()
    }

    override func mouseMoved(with event: NSEvent) {
        pointer = convert(event.locationInWindow, from: nil)
        updateGuides()
        updateCursor()
    }

    override func mouseExited(with event: NSEvent) {
        pointer = nil
        updateGuides()
    }

    private func updateCursor() {
        guard entranceDone, !drag.isActive, let point = pointer else { return }
        if card.frame.contains(point) {
            NSCursor.arrow.set()
        } else if !notchNote.isHidden, notchNote.frame.contains(point) {
            NSCursor.pointingHand.set()
        } else if let handle = handle(at: point) {
            cursor(for: handle).set()
        } else if crop.contains(point) {
            NSCursor.openHand.set()
        } else {
            NSCursor.crosshair.set()
        }
    }

    private func cursor(for handle: Handle) -> NSCursor {
        let position: NSCursor.FrameResizePosition
        switch handle {
        case .topLeft: position = .topLeft
        case .top: position = .top
        case .topRight: position = .topRight
        case .right: position = .right
        case .bottomRight: position = .bottomRight
        case .bottom: position = .bottom
        case .bottomLeft: position = .bottomLeft
        case .left: position = .left
        }
        return NSCursor.frameResize(position: position, directions: .all)
    }

    // MARK: Keyboard

    override func keyDown(with event: NSEvent) {
        guard entranceDone else { return }
        let flags = event.modifierFlags
        let step: CGFloat = flags.contains(.option) ? 1 : flags.contains(.shift) ? 20 : 4
        switch event.keyCode {
        case 123: nudge(dx: -step, dy: 0)
        case 124: nudge(dx: step, dy: 0)
        case 125: nudge(dx: 0, dy: -step)
        case 126: nudge(dx: 0, dy: step)
        case 48:
            let all = Handle.allCases
            let next = (activeHandle.rawValue + (flags.contains(.shift) ? all.count - 1 : 1)) % all.count
            activeHandle = all[next]
            layoutLayers(animated: false)
        case 36, 76: finish(confirm: true)
        case 53: finish(confirm: false)
        default: super.keyDown(with: event)
        }
    }

    private func nudge(dx: CGFloat, dy: CGFloat) {
        setCrop(resized(crop, handle: activeHandle, by: CGPoint(x: dx, y: dy)))
    }
}
