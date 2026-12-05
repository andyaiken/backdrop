import BackdropCore
import QuartzCore

/// Anywhere cues are painted: the projector's output, or the console's live
/// preview. Renderers never know which, except that a surface carries its
/// role for the one renderer that needs it.
///
/// A surface is a black layer filling the output, holding an inset layer
/// sized by the show's percentage geometry. Renderers mount into the inset
/// and measure it, never the output. Everything outside the inset stays
/// black, because anything else is light spilling onto the set.
public final class SurfaceLayer: StillLayer {
    public enum Role: Sendable {
        case live
        case preview
    }

    public let role: Role
    /// Where the picture lands. Renderers add their layers here.
    public let inset = StillLayer()

    public var geometry = Geometry() {
        didSet { updateInset() }
    }

    /// A focusing aid: a frame round the inset and a cross through its
    /// centre, in brass. Only ever on in edit mode.
    public var showsGuides = false {
        didSet { guides.isHidden = !showsGuides }
    }

    private let guides = GuidesLayer()

    /// Black over the picture while one cue gives way to the next: clear at
    /// 0, black at 1. Separate from blackout, which fades the inset itself.
    public var curtain = 0.0 {
        didSet { curtainLayer.opacity = Float(curtain) }
    }

    private let curtainLayer = StillLayer()

    /// The cue that was on stage, as a still picture, over the one that is
    /// there now: 1 is all of it, 0 is none. A crossfade fades it out.
    public var dissolve = 0.0 {
        didSet {
            if dissolve <= 0 {
                dissolveLayer.contents = nil
                wipeEdge = nil
            }
            // A wipe keeps the old picture at full strength and takes it
            // away from one side or corner instead.
            dissolveLayer.opacity = wipeEdge == nil ? Float(dissolve) : (dissolve > 0 ? 1 : 0)
            updateWipeMask()
        }
    }

    /// Where the wipe in progress started from, if the old picture is being
    /// wiped away rather than faded.
    private var wipeEdge: WipeEdge?
    private let wipeMask = CAShapeLayer()

    /// Leaves only the part of the old picture the wipe has yet to reach.
    private func updateWipeMask() {
        guard let edge = wipeEdge else {
            dissolveLayer.mask = nil
            return
        }
        let size = inset.bounds.size
        let polygon = edge.remaining(after: 1 - dissolve)
        let path = CGMutablePath()
        // The layer's y runs up the stage; the polygon's runs down it.
        let points = polygon.map { CGPoint(x: $0.x * size.width, y: (1 - $0.y) * size.height) }
        if let first = points.first {
            path.move(to: first)
            for p in points.dropFirst() { path.addLine(to: p) }
            path.closeSubpath()
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        wipeMask.frame = CGRect(origin: .zero, size: size)
        wipeMask.path = path
        dissolveLayer.mask = wipeMask
        CATransaction.commit()
    }

    private let dissolveLayer = StillLayer()

    /// Where a slide projector's change has got to. See `Slide`.
    public var slide = Slide() {
        didSet { if slide != oldValue { updateSlide() } }
    }

    /// A slide projector changing slides. The old picture, held as the
    /// dissolve's still, is pushed off to the left; the stage behind it is
    /// the lamp's warm light; then the live picture comes in from the left
    /// over the lamp.
    public struct Slide: Equatable, Sendable {
        /// How far the old picture has gone off to the left: 0 is still in
        /// place, 1 is gone.
        public var outgoing: Double
        /// The lamp's light behind the pictures: 0 is off, 1 is full.
        public var lamp: Double
        /// How far the live picture still has to come in from the left: 1 is
        /// wholly off the stage, 0 is in place.
        public var incoming: Double

        public init(outgoing: Double = 0, lamp: Double = 0, incoming: Double = 0) {
            self.outgoing = outgoing
            self.lamp = lamp
            self.incoming = incoming
        }
    }

    private let lampLayer = LampLayer()
    private let lampMask = StillLayer()

    /// Moves the live picture by shifting everything in the inset, and the
    /// layers that are not the picture back again, so they stay put.
    private func updateSlide() {
        let w = inset.bounds.width, h = inset.bounds.height
        let pull = CGFloat(slide.incoming) * w
        let undo = CATransform3DMakeTranslation(pull, 0, 0)
        inset.sublayerTransform = CATransform3DMakeTranslation(-pull, 0, 0)
        for layer in [curtainLayer, lampLayer, guides] { layer.transform = undo }
        dissolveLayer.transform = CATransform3DMakeTranslation(pull - CGFloat(slide.outgoing) * w, 0, 0)
        lampLayer.opacity = Float(slide.lamp)
        // A still of the stage is clear where the stage is black. A slide is
        // film, so the old one stops the lamp everywhere, black and all.
        dissolveLayer.backgroundColor = slide.lamp > 0 ? CGColor(gray: 0, alpha: 1) : nil
        // The lamp sits above the live picture, so it shows only to the
        // right of it, where the new slide has yet to cover.
        lampMask.frame = CGRect(x: w - pull, y: 0, width: pull, height: h)
    }

    /// The picture the inset shows now, for a crossfade to fade out. Taken
    /// from the layers themselves, which cannot see a Metal layer; a renderer
    /// that draws on one hands over its own image instead (see `Snapshots`).
    public func snapshot(replacing own: CGImage? = nil) -> CGImage? {
        if let own { return own }
        let scale = max(contentsScale, 1)
        let w = Int((inset.bounds.width * scale).rounded()), h = Int((inset.bounds.height * scale).rounded())
        guard w > 0, h > 0, let context = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.scaleBy(x: scale, y: scale)
        // Guides are a focusing aid, not part of the picture.
        let guidesHidden = guides.isHidden
        guides.isHidden = true
        // Drawn layers may not have been asked for their pixels yet.
        func display(_ layer: CALayer) {
            layer.displayIfNeeded()
            layer.sublayers?.forEach(display)
        }
        display(inset)
        renderStacked(inset, in: context)
        guides.isHidden = guidesHidden
        return context.makeImage()
    }

    /// Draws a layer into a bitmap with the inset's sublayers stacked by
    /// zPosition. The screen honours it, but `render(in:)` draws in array
    /// order, which would put the curtain under the picture it covers.
    func renderStacked(_ layer: CALayer, in context: CGContext) {
        let original = inset.sublayers
        inset.sublayers = original?.enumerated().sorted { ($0.element.zPosition, $0.offset) < ($1.element.zPosition, $1.offset) }.map(\.element)
        layer.render(in: context)
        inset.sublayers = original
    }

    /// Puts a picture under the curtain at full strength, to fade out.
    /// With `wipingFrom`, the picture is wiped off the stage from that side
    /// or corner instead.
    public func startDissolve(from image: CGImage?, wipingFrom edge: WipeEdge? = nil) {
        dissolveLayer.contents = image
        wipeEdge = image == nil ? nil : edge
        dissolve = image == nil ? 0 : 1
    }

    /// How long blackout takes to fade.
    public static let blackoutDuration: CFTimeInterval = 0.4

    public init(role: Role) {
        self.role = role
        super.init()
        backgroundColor = CGColor(gray: 0, alpha: 1)
        masksToBounds = true
        inset.masksToBounds = true
        addSublayer(inset)
        // Above anything a renderer adds, however its layers are stacked in
        // depth, with the guides above that.
        curtainLayer.backgroundColor = CGColor(gray: 0, alpha: 1)
        curtainLayer.opacity = 0
        curtainLayer.zPosition = 1000
        inset.addSublayer(curtainLayer)
        dissolveLayer.opacity = 0
        dissolveLayer.zPosition = 900
        dissolveLayer.contentsGravity = .resize
        inset.addSublayer(dissolveLayer)
        // Over the live picture, under the old one sliding away.
        lampLayer.opacity = 0
        lampLayer.zPosition = 850
        lampMask.backgroundColor = CGColor(gray: 1, alpha: 1)
        lampLayer.mask = lampMask
        // Below the old picture in drawing order as well as in depth, so a
        // rendered copy of the stage stacks them as the screen does.
        inset.insertSublayer(lampLayer, below: dissolveLayer)
        guides.isHidden = true
        guides.zPosition = 2000
        inset.addSublayer(guides)
    }

    override public init(layer: Any) {
        role = (layer as? SurfaceLayer)?.role ?? .preview
        super.init(layer: layer)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Places the inset within the output by the geometry. Call after the
    /// surface's bounds change.
    public func updateInset() {
        inset.frame = geometry.insetRect(in: bounds.size).flipped(within: bounds.height)
        curtainLayer.frame = inset.bounds
        dissolveLayer.frame = inset.bounds
        lampLayer.frame = inset.bounds
        updateSlide()
        if wipeEdge != nil { updateWipeMask() }
        guides.frame = inset.bounds
        guides.layoutLines()
    }

    /// Fades the picture out or back in. The output stays black either way.
    public func setBlackout(_ on: Bool, animated: Bool) {
        let target: Float = on ? 0 : 1
        guard inset.opacity != target else { return }
        let from = inset.presentation()?.opacity ?? inset.opacity
        inset.opacity = target
        guard animated else {
            inset.removeAnimation(forKey: "blackout")
            return
        }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = from
        fade.toValue = target
        fade.duration = Self.blackoutDuration
        fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        inset.add(fade, forKey: "blackout")
    }
}

/// A projector lamp shining on an empty gate: a warm, bright centre falling
/// away to a dimmer, browner warm at the edges.
final class LampLayer: CAGradientLayer {
    override init() {
        super.init()
        type = .radial
        startPoint = CGPoint(x: 0.5, y: 0.5)
        endPoint = CGPoint(x: 1.05, y: 1.1)
        colors = [CGColor(srgbRed: 1, green: 0.97, blue: 0.89, alpha: 1),
                  CGColor(srgbRed: 0.98, green: 0.9, blue: 0.73, alpha: 1),
                  CGColor(srgbRed: 0.7, green: 0.55, blue: 0.36, alpha: 1)]
        locations = [0, 0.5, 1]
    }

    override init(layer: Any) {
        super.init(layer: layer)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func action(forKey event: String) -> (any CAAction)? {
        nil
    }
}

/// The alignment guides: a 1-point frame, and lines through the centre.
final class GuidesLayer: StillLayer {
    private let horizontal = StillLayer()
    private let vertical = StillLayer()

    override init() {
        super.init()
        borderColor = Palette.brass.cgColor(alpha: 0.55)
        borderWidth = 1
        for line in [horizontal, vertical] {
            line.backgroundColor = Palette.brass.cgColor(alpha: 0.3)
            addSublayer(line)
        }
    }

    override init(layer: Any) {
        super.init(layer: layer)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func layoutLines() {
        let line: CGFloat = 1
        vertical.frame = CGRect(x: bounds.midX - line / 2, y: 0, width: line, height: bounds.height)
        horizontal.frame = CGRect(x: 0, y: bounds.midY - line / 2, width: bounds.width, height: line)
    }
}
