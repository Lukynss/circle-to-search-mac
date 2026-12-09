import AppKit
import QuartzCore
import SwiftUI

/// Everything drawn on the overlay.
///
/// Uses a layer-hosting NSView (`layer = root; wantsLayer = true`) so AppKit never
/// clobbers or skips compositing our Core Animation sublayers across spaces/fullscreen.
///
/// While the trigger key is held: a soft chromatic glow around the screen edge and a pen
/// tip that follows the pointer. While drawing: either a freehand chromatic lasso with a
/// tapered comet head + sparkles, or a crisp live rectangle marquee (when holding Shift /
/// rectangle capture). On release: morphs into a high-contrast rounded frame visible on
/// both dark and light backgrounds, with shimmer while AI is working.
final class TrailView: NSView {
    private struct Sample {
        var point: CGPoint
        var time: CFTimeInterval
    }

    private var samples: [Sample] = []
    private var rectangleMode = false
    private var rectOrigin: CGPoint = .zero
    private var rectCurrent: CGPoint = .zero
    private var link: CADisplayLink?
    private var strokeGeneration = 0
    private var backingScale: CGFloat = NSScreen.main?.backingScaleFactor ?? 2.0

    private let dim = CALayer()
    private let spotlight = CAShapeLayer()
    private let edgeGlow = CALayer()
    private let edgeGradient = CAGradientLayer()
    private let edgeMask = CALayer()
    private let edgeStrips = (0..<4).map { _ in CAGradientLayer() }

    private let strokeGroup = CALayer()
    private let glowCool = CAShapeLayer()
    private let glowWarm = CAShapeLayer()
    private let chroma = CALayer()
    private let chromaGradient = CAGradientLayer()
    private let chromaMask = CAShapeLayer()
    private let core = CAShapeLayer()
    private let rectFill = CAShapeLayer()
    private let head = CAShapeLayer()
    private let sparkles = CAEmitterLayer()
    private let dot = CALayer()

    private var selectionGroup: CALayer?
    private var ring: CAShapeLayer?
    private var ringShadow: CAShapeLayer?
    private var shimmer: CALayer?
    private var sweeps: [CALayer] = []
    private(set) var hasSelection = false

    private static let baseWidth: CGFloat = 2.6
    private static let headWidth: CGFloat = 9
    private static let tailDuration: CFTimeInterval = 0.42
    private static let edgeDepth: CGFloat = 72

    private static let blue = NSColor(srgbRed: 0.27, green: 0.60, blue: 1.0, alpha: 1)
    private static let violet = NSColor(srgbRed: 0.62, green: 0.44, blue: 1.0, alpha: 1)
    private static let pink = NSColor(srgbRed: 1.0, green: 0.42, blue: 0.72, alpha: 1)
    private static let amber = NSColor(srgbRed: 1.0, green: 0.68, blue: 0.36, alpha: 1)
    private static var palette: [CGColor] { [blue, violet, pink, amber, blue].map(\.cgColor) }

    private var reduceMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        // Proper layer-hosting view: assign root layer BEFORE setting wantsLayer = true.
        let root = CALayer()
        root.frame = NSRect(origin: .zero, size: frame.size)
        root.masksToBounds = false
        self.layer = root
        self.wantsLayer = true
        self.layerContentsRedrawPolicy = .never

        dim.backgroundColor = NSColor.black.cgColor
        dim.opacity = 0

        spotlight.fillColor = NSColor.black.cgColor
        spotlight.fillRule = .evenOdd
        spotlight.opacity = 0

        // Screen-edge glow: a slowly turning colour wheel seen through four soft strips.
        edgeGlow.opacity = 0
        configureWheel(edgeGradient, period: 7)
        edgeGlow.addSublayer(edgeGradient)
        for strip in edgeStrips {
            strip.colors = [1.0, 0.62, 0.32, 0.13, 0.035, 0.0].map { NSColor.black.withAlphaComponent($0).cgColor }
            strip.locations = [0, 0.14, 0.34, 0.58, 0.82, 1]
            edgeMask.addSublayer(strip)
        }
        edgeGlow.mask = edgeMask

        rectFill.fillColor = Self.blue.withAlphaComponent(0.10).cgColor
        rectFill.strokeColor = nil

        configureStroke(glowCool, color: Self.blue.withAlphaComponent(0.55), width: 5.5,
                        glow: Self.blue, radius: 10, offset: CGSize(width: -2, height: 2))
        configureStroke(glowWarm, color: Self.pink.withAlphaComponent(0.45), width: 5.5,
                        glow: Self.pink, radius: 14, offset: CGSize(width: 2, height: -2))
        configureStroke(core, color: NSColor.white.withAlphaComponent(0.98), width: Self.baseWidth,
                        glow: NSColor.black.withAlphaComponent(0.45), radius: 2.5, offset: .zero)

        // Colour that flows along the line: a spinning wheel masked by the stroke itself.
        configureWheel(chromaGradient, period: 2.4)
        chroma.addSublayer(chromaGradient)
        chromaMask.fillColor = nil
        chromaMask.strokeColor = NSColor.black.cgColor
        chromaMask.lineWidth = 6.5
        chromaMask.lineCap = .round
        chromaMask.lineJoin = .round
        chroma.mask = chromaMask

        head.fillColor = NSColor.white.cgColor
        head.shadowColor = NSColor.white.cgColor
        head.shadowRadius = 7
        head.shadowOpacity = 1
        head.shadowOffset = .zero

        sparkles.emitterShape = .point
        sparkles.renderMode = .unordered
        sparkles.birthRate = 0
        sparkles.emitterCells = [Self.blue, Self.violet, Self.pink, .white].map(Self.sparkCell)

        dot.bounds = CGRect(x: 0, y: 0, width: 12, height: 12)
        dot.cornerRadius = 6
        dot.backgroundColor = NSColor.white.cgColor
        dot.borderColor = NSColor.black.withAlphaComponent(0.28).cgColor
        dot.borderWidth = 1
        dot.shadowColor = Self.blue.cgColor
        dot.shadowRadius = 9
        dot.shadowOpacity = 1
        dot.shadowOffset = .zero
        dot.opacity = 0

        for sublayer in [rectFill, glowCool, glowWarm, chroma, core, head] { strokeGroup.addSublayer(sublayer) }
        for sublayer in [dim, spotlight, edgeGlow, strokeGroup, sparkles, dot] { root.addSublayer(sublayer) }
        updateScale(backingScale)
        layoutLayers()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        if let scale = window?.backingScaleFactor { updateScale(scale) }
    }

    func updateScale(_ scale: CGFloat) {
        let s = max(scale, 1)
        backingScale = s
        guard let root = layer else { return }
        withoutAnimation { applyScale(s, to: root) }
    }

    private func applyScale(_ scale: CGFloat, to layer: CALayer) {
        layer.contentsScale = scale
        if let mask = layer.mask { applyScale(scale, to: mask) }
        for sub in layer.sublayers ?? [] { applyScale(scale, to: sub) }
    }

    override func layout() {
        super.layout()
        layoutLayers()
    }

    private func layoutLayers() {
        withoutAnimation {
            layer?.frame = bounds
            for sublayer in [dim, spotlight, edgeGlow, edgeMask, strokeGroup, rectFill, glowCool, glowWarm, chroma, chromaMask, core, head, sparkles] {
                sublayer.frame = bounds
            }
            let side = hypot(bounds.width, bounds.height)
            edgeGradient.bounds = CGRect(x: 0, y: 0, width: side, height: side)
            edgeGradient.position = CGPoint(x: bounds.midX, y: bounds.midY)

            let d = Self.edgeDepth, w = bounds.width, h = bounds.height
            let strips: [(CGRect, CGPoint, CGPoint)] = [
                (CGRect(x: 0, y: h - d, width: w, height: d), CGPoint(x: 0.5, y: 1), CGPoint(x: 0.5, y: 0)),
                (CGRect(x: 0, y: 0, width: w, height: d), CGPoint(x: 0.5, y: 0), CGPoint(x: 0.5, y: 1)),
                (CGRect(x: 0, y: 0, width: d, height: h), CGPoint(x: 0, y: 0.5), CGPoint(x: 1, y: 0.5)),
                (CGRect(x: w - d, y: 0, width: d, height: h), CGPoint(x: 1, y: 0.5), CGPoint(x: 0, y: 0.5)),
            ]
            for (strip, spec) in zip(edgeStrips, strips) {
                strip.frame = spec.0
                strip.startPoint = spec.1
                strip.endPoint = spec.2
            }
        }
    }

    // MARK: Building blocks

    private func configureStroke(_ layer: CAShapeLayer, color: NSColor, width: CGFloat,
                                 glow: NSColor, radius: CGFloat, offset: CGSize) {
        layer.fillColor = nil
        layer.strokeColor = color.cgColor
        layer.lineWidth = width
        layer.lineCap = .round
        layer.lineJoin = .round
        layer.shadowColor = glow.cgColor
        layer.shadowRadius = radius
        layer.shadowOpacity = 1
        layer.shadowOffset = offset
    }

    /// A conic colour wheel that turns forever (static when Reduce Motion is on).
    private func configureWheel(_ gradient: CAGradientLayer, period: CFTimeInterval, colors: [CGColor]? = nil,
                                locations: [NSNumber]? = nil) {
        gradient.type = .conic
        gradient.startPoint = CGPoint(x: 0.5, y: 0.5)
        gradient.endPoint = CGPoint(x: 0.5, y: 0)
        gradient.colors = colors ?? Self.palette
        gradient.locations = locations
        gradient.removeAnimation(forKey: "spin")
        guard !reduceMotion else { return }
        let spin = CABasicAnimation(keyPath: "transform.rotation.z")
        spin.fromValue = 0
        spin.toValue = -2 * Double.pi
        spin.duration = period
        spin.repeatCount = .infinity
        spin.isRemovedOnCompletion = false
        gradient.add(spin, forKey: "spin")
    }

    private static let sparkImage: CGImage? = {
        let size = 24
        guard let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let gradient = CGGradient(colorsSpace: nil, colors: [
                  NSColor.white.cgColor, NSColor.white.withAlphaComponent(0.5).cgColor, NSColor.white.withAlphaComponent(0).cgColor,
              ] as CFArray, locations: [0, 0.3, 1]) else { return nil }
        let center = CGPoint(x: size / 2, y: size / 2)
        context.drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center,
                                   endRadius: CGFloat(size) / 2, options: [])
        return context.makeImage()
    }()

    private static func sparkCell(_ color: NSColor) -> CAEmitterCell {
        let cell = CAEmitterCell()
        cell.contents = sparkImage
        cell.color = color.cgColor
        cell.birthRate = 16
        cell.lifetime = 0.6
        cell.lifetimeRange = 0.3
        cell.velocity = 26
        cell.velocityRange = 24
        cell.emissionRange = 2 * .pi
        cell.scale = 0.2
        cell.scaleRange = 0.12
        cell.scaleSpeed = -0.22
        cell.alphaSpeed = -1.5
        return cell
    }

    private func withoutAnimation(_ body: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        body()
        CATransaction.commit()
    }

    private static let smoothOut = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
    private static let smoothInOut = CAMediaTimingFunction(controlPoints: 0.45, 0.0, 0.55, 1.0)

    private func fade(_ layer: CALayer, to opacity: Float, duration: CFTimeInterval, delay: CFTimeInterval = 0,
                      timing: CAMediaTimingFunction = TrailView.smoothOut,
                      completion: (() -> Void)? = nil) {
        if reduceMotion {
            layer.removeAnimation(forKey: "opacity")
            withoutAnimation { layer.opacity = opacity }
            completion?()
            return
        }
        let from = layer.presentation()?.opacity ?? layer.opacity
        CATransaction.begin()
        CATransaction.setCompletionBlock(completion)
        withoutAnimation { layer.opacity = opacity }
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = from
        animation.toValue = opacity
        animation.duration = duration
        animation.beginTime = CACurrentMediaTime() + delay
        animation.fillMode = .backwards
        animation.timingFunction = timing
        layer.add(animation, forKey: "opacity")
        CATransaction.commit()
    }

    private func spring(_ keyPath: String, from: Any, to: Any, stiffness: CGFloat = 280, damping: CGFloat = 25) -> CASpringAnimation {
        let animation = CASpringAnimation(keyPath: keyPath)
        animation.fromValue = from
        animation.toValue = to
        animation.mass = 1
        animation.stiffness = stiffness
        animation.damping = damping
        animation.duration = animation.settlingDuration
        return animation
    }

    /// A ring that expands from `point` and fades: used when the pen arms and lands.
    private func ripple(at point: CGPoint, radius: CGFloat, color: NSColor) {
        guard !reduceMotion else { return }
        let ring = CAShapeLayer()
        ring.contentsScale = backingScale
        ring.bounds = CGRect(x: 0, y: 0, width: radius * 2, height: radius * 2)
        ring.position = point
        ring.path = CGPath(ellipseIn: ring.bounds, transform: nil)
        ring.fillColor = nil
        ring.strokeColor = color.cgColor
        ring.lineWidth = 1.5
        ring.opacity = 0
        layer?.insertSublayer(ring, below: dot)

        let scale = CABasicAnimation(keyPath: "transform.scale")
        scale.fromValue = 0.28
        scale.toValue = 1
        let opacity = CABasicAnimation(keyPath: "opacity")
        opacity.fromValue = 0.8
        opacity.toValue = 0
        let group = CAAnimationGroup()
        group.animations = [scale, opacity]
        group.duration = 0.50
        group.timingFunction = Self.smoothOut
        CATransaction.begin()
        CATransaction.setCompletionBlock { ring.removeFromSuperlayer() }
        ring.add(group, forKey: "ripple")
        CATransaction.commit()
    }

    // MARK: Armed state

    func setArmed(_ armed: Bool, dotAt point: CGPoint?) {
        if armed {
            fade(dim, to: 0.08, duration: 0.28)
            // A short delay keeps an ordinary § keystroke from flashing the whole screen.
            fade(edgeGlow, to: 1, duration: 0.42, delay: 0.07)
            if let point {
                withoutAnimation { dot.position = point }
                fade(dot, to: 1, duration: 0.12)
                if !reduceMotion {
                    dot.add(spring("transform.scale", from: 0.35, to: 1, stiffness: 380, damping: 26), forKey: "pop")
                }
                ripple(at: point, radius: 26, color: Self.blue)
            } else {
                fade(dot, to: 0, duration: 0.14)
            }
        } else {
            fade(dim, to: 0, duration: 0.24)
            fade(edgeGlow, to: 0, duration: 0.28)
            fade(dot, to: 0, duration: 0.16)
            sparkles.birthRate = 0
        }
    }

    func moveDot(to point: CGPoint?) {
        withoutAnimation {
            if let point {
                dot.position = point
                dot.opacity = 1
            } else {
                dot.opacity = 0
            }
        }
    }

    // MARK: Stroke

    func beginStroke(at point: CGPoint, rectangle: Bool = false) {
        strokeGeneration += 1
        rectangleMode = rectangle
        rectOrigin = point
        rectCurrent = point
        samples = [Sample(point: point, time: CACurrentMediaTime())]
        withoutAnimation {
            strokeGroup.removeAllAnimations()
            strokeGroup.opacity = 1
            dot.position = point
            dot.opacity = 1
            sparkles.emitterPosition = point
            chromaGradient.position = point
            updatePaths()
        }
        ripple(at: point, radius: 18, color: .white)
        if !reduceMotion {
            dot.add(spring("transform.scale", from: 1.38, to: 1, stiffness: 360, damping: 24), forKey: "pop")
        }

        link?.invalidate()
        if !reduceMotion && !rectangle {
            let link = displayLink(target: self, selector: #selector(tick(_:)))
            link.add(to: .main, forMode: .common)
            self.link = link
        }
    }

    func addPoint(_ point: CGPoint, rectangle: Bool = false) {
        guard let last = samples.last else { return }
        if rectangle { rectangleMode = true }
        rectCurrent = point
        withoutAnimation {
            dot.position = point
            sparkles.emitterPosition = point
        }
        if rectangleMode {
            withoutAnimation {
                head.path = nil
                sparkles.birthRate = 0
                updatePaths()
            }
            return
        }
        // Skip sub-pixel jitter; it only adds kinks to the curve.
        guard hypot(point.x - last.point.x, point.y - last.point.y) >= 1.5 else { return }
        samples.append(Sample(point: point, time: CACurrentMediaTime()))
        withoutAnimation {
            updatePaths()
            sparkles.birthRate = reduceMotion ? 0 : 1
        }
        if !reduceMotion { rebuildHead() }
    }

    /// Returns the padded bounding box and the lasso's points (both in view
    /// coordinates), or nil when the stroke is too small to have been meant.
    func endStroke(padding: CGFloat) -> (box: CGRect, lasso: [CGPoint])? {
        stopLink()
        defer { fadeOutStroke(duration: 0.08) }
        if rectangleMode {
            let raw = currentMarqueeRect()
            guard raw.width >= 20, raw.height >= 20 else { return nil }
            let box = raw.intersection(bounds).integral
            let corners = [
                CGPoint(x: box.minX, y: box.minY),
                CGPoint(x: box.maxX, y: box.minY),
                CGPoint(x: box.maxX, y: box.maxY),
                CGPoint(x: box.minX, y: box.maxY),
                CGPoint(x: box.minX, y: box.minY),
            ]
            return (box, corners)
        }
        let points = samples.map(\.point)
        guard points.count >= 4 else { return nil }
        let xs = points.map(\.x), ys = points.map(\.y)
        let raw = CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
        let length = zip(points, points.dropFirst()).reduce(CGFloat(0)) { $0 + hypot($1.1.x - $1.0.x, $1.1.y - $1.0.y) }
        guard max(raw.width, raw.height) >= 24, length >= 70 else { return nil }
        let box = raw.insetBy(dx: -padding, dy: -padding).intersection(bounds).integral
        return (box, points)
    }

    func cancelStroke() {
        stopLink()
        rectangleMode = false
        fadeOutStroke(duration: 0.25)
    }

    private func currentMarqueeRect() -> CGRect {
        CGRect(
            x: min(rectOrigin.x, rectCurrent.x),
            y: min(rectOrigin.y, rectCurrent.y),
            width: abs(rectCurrent.x - rectOrigin.x),
            height: abs(rectCurrent.y - rectOrigin.y)
        )
    }

    private func stopLink() {
        link?.invalidate()
        link = nil
        sparkles.birthRate = 0
    }

    private func fadeOutStroke(duration: CFTimeInterval) {
        let generation = strokeGeneration
        withoutAnimation { head.path = nil }
        fade(strokeGroup, to: 0, duration: duration) { [weak self] in
            guard let self, self.strokeGeneration == generation else { return }
            self.samples.removeAll()
            self.rectangleMode = false
            self.withoutAnimation { self.updatePaths() }
        }
    }

    private func updatePaths() {
        let path: CGPath?
        if rectangleMode {
            let rect = currentMarqueeRect()
            let r = min(16, min(rect.width, rect.height) / 3.0)
            let rounded = Self.continuousRoundedRect(in: rect, radius: r)
            path = rounded
            rectFill.path = rounded
        } else {
            path = smoothedPath()
            rectFill.path = nil
        }
        glowCool.path = path
        glowWarm.path = path
        chromaMask.path = path
        core.path = path

        // Centre the colour wheel on the lasso so the hues travel around it.
        guard let box = path?.boundingBoxOfPath, !box.isNull else { return }
        let side = max(hypot(box.width, box.height) + 60, 240)
        chromaGradient.bounds = CGRect(x: 0, y: 0, width: side, height: side)
        chromaGradient.position = CGPoint(x: box.midX, y: box.midY)
    }

    /// Apple's exact native continuous squircle (`RoundedRectangle(style: .continuous)`),
    /// matching macOS 26 Liquid Glass windows pixel-for-pixel.
    static func continuousRoundedRect(in rect: CGRect, radius rawRadius: CGFloat) -> CGPath {
        let w = rect.width, h = rect.height
        guard w > 0.5, h > 0.5 else { return CGPath(rect: rect, transform: nil) }
        let r = min(max(rawRadius, 0), min(w, h) * 0.48)
        return RoundedRectangle(cornerRadius: r, style: .continuous).path(in: rect).cgPath
    }

    /// Quadratic curves through the midpoints: cheap, and smooth at any sample rate.
    private func smoothedPath() -> CGPath? {
        guard let first = samples.first else { return nil }
        let path = CGMutablePath()
        path.move(to: first.point)
        guard samples.count > 1 else {
            path.addLine(to: first.point)
            return path
        }
        for i in 1..<samples.count - 1 {
            let current = samples[i].point, next = samples[i + 1].point
            path.addQuadCurve(to: CGPoint(x: (current.x + next.x) / 2, y: (current.y + next.y) / 2), control: current)
        }
        path.addLine(to: samples[samples.count - 1].point)
        return path
    }

    /// Runs once per display refresh (120 Hz on ProMotion).
    @objc private func tick(_ link: CADisplayLink) {
        rebuildHead()
        if let last = samples.last, CACurrentMediaTime() - last.time > 0.09, sparkles.birthRate != 0 {
            sparkles.birthRate = 0
        }
    }

    /// The comet head: a ribbon that is widest at the pointer and tapers into the
    /// base line as each sample ages.
    private func rebuildHead() {
        let now = CACurrentMediaTime()
        var start = samples.count - 1
        while start > 0, now - samples[start - 1].time < Self.tailDuration { start -= 1 }
        let recent = samples[max(start, 0)...]

        guard recent.count >= 2 else {
            withoutAnimation { head.path = nil }
            return
        }

        let points = Array(recent)
        var leftEdge: [CGPoint] = [], rightEdge: [CGPoint] = []
        leftEdge.reserveCapacity(points.count)
        rightEdge.reserveCapacity(points.count)

        for i in points.indices {
            let before = points[max(i - 1, 0)].point
            let after = points[min(i + 1, points.count - 1)].point
            let length = max(hypot(after.x - before.x, after.y - before.y), 0.001)
            let nx = -(after.y - before.y) / length, ny = (after.x - before.x) / length
            let freshness = max(0, 1 - (now - points[i].time) / Self.tailDuration)
            let eased = freshness * freshness * (3 - 2 * freshness)
            let half = (Self.baseWidth + (Self.headWidth - Self.baseWidth) * eased) / 2
            let p = points[i].point
            leftEdge.append(CGPoint(x: p.x + nx * half, y: p.y + ny * half))
            rightEdge.append(CGPoint(x: p.x - nx * half, y: p.y - ny * half))
        }

        let ribbon = CGMutablePath()
        ribbon.move(to: leftEdge[0])
        for p in leftEdge.dropFirst() { ribbon.addLine(to: p) }
        for p in rightEdge.reversed() { ribbon.addLine(to: p) }
        ribbon.closeSubpath()
        withoutAnimation { head.path = ribbon }
    }

    // MARK: Selection frame

    func showSelection(_ rect: CGRect, morphingFrom lasso: [CGPoint], processing: Bool = true) {
        clearSelection(animated: false)
        hasSelection = true

        let group = CALayer()
        group.frame = bounds
        let radius = min(22, min(rect.width, rect.height) / 3.0)
        let localRect = CGRect(origin: .zero, size: rect.size)
        let morph = Self.smoothMorphPaths(lasso: lasso, rect: rect, radius: radius)
        let outline = morph.to

        // Everything outside the selection steps back a little so the selection stands out.
        let cutout = CGMutablePath()
        cutout.addRect(bounds)
        cutout.addPath(Self.continuousRoundedRect(in: rect, radius: radius))
        withoutAnimation {
            spotlight.removeAnimation(forKey: "opacity")
            spotlight.path = cutout
        }

        // A band of light that passes over the selection while processing.
        let shimmer = makeShimmer(rect: rect, outline: Self.continuousRoundedRect(in: localRect, radius: radius))
        self.shimmer = shimmer

        // Coloured light chasing around the smooth rounded frame (also morphs from the lasso!).
        let halo = makeSweep(rect: rect, outline: outline, lineWidth: 11, opacity: 0.44)
        let beam = makeSweep(rect: rect, outline: outline, lineWidth: 2.6, opacity: 1)
        sweeps = [halo, beam]

        // Subtle dark outer halo so the white border stays readable on bright white pages too.
        let ringShadow = CAShapeLayer()
        ringShadow.frame = rect
        ringShadow.path = outline
        ringShadow.fillColor = nil
        ringShadow.strokeColor = NSColor.black.withAlphaComponent(0.40).cgColor
        ringShadow.lineWidth = 4.0
        ringShadow.lineJoin = .round
        ringShadow.lineCap = .round
        self.ringShadow = ringShadow

        let ring = CAShapeLayer()
        ring.frame = rect
        ring.path = outline
        ring.fillColor = nil
        ring.strokeColor = NSColor.white.withAlphaComponent(0.96).cgColor
        ring.lineWidth = 2.0
        ring.lineJoin = .round
        ring.lineCap = .round
        ring.shadowColor = Self.violet.cgColor
        ring.shadowRadius = 11
        ring.shadowOpacity = 0.85
        ring.shadowOffset = .zero
        self.ring = ring

        for sublayer in [shimmer, halo, ringShadow, ring, beam] { group.addSublayer(sublayer) }
        applyScale(backingScale, to: group)
        layer?.insertSublayer(group, below: sparkles)
        selectionGroup = group

        if !reduceMotion {
            // Smooth 120 Hz GPU cubic-Bézier morph: the hand-drawn stroke fluidly transforms into
            // the silky continuous rounded frame (ring, shadow, AND chromatic halo/beam all in sync!).
            let snap = spring("path", from: morph.from, to: morph.to, stiffness: 250, damping: 25)
            ring.add(snap, forKey: "morph")
            ringShadow.add(snap, forKey: "morph")

            for (sweepLayer, inset) in [(halo, CGFloat(11)), (beam, CGFloat(2.6))] {
                if let maskLayer = sweepLayer.mask as? CAShapeLayer {
                    var shift = CGAffineTransform(translationX: inset, y: inset)
                    if let shiftedFrom = morph.from.copy(using: &shift),
                       let shiftedTo = morph.to.copy(using: &shift) {
                        let sweepSnap = spring("path", from: shiftedFrom, to: shiftedTo, stiffness: 250, damping: 25)
                        maskLayer.add(sweepSnap, forKey: "morph")
                    }
                }
            }

            let thin = CABasicAnimation(keyPath: "lineWidth")
            thin.fromValue = Self.baseWidth + 0.6
            thin.toValue = 2.0
            thin.duration = 0.34
            thin.timingFunction = Self.smoothOut
            ring.add(thin, forKey: "thin")

            // Two crisp continuous-corner ripples leave the frame as it settles.
            for (index, delay) in [0.16, 0.28].enumerated() {
                let wave = CAShapeLayer()
                wave.contentsScale = backingScale
                wave.frame = rect
                wave.path = outline
                wave.fillColor = nil
                wave.strokeColor = (index == 0 ? Self.blue : Self.pink).withAlphaComponent(0.62).cgColor
                wave.lineWidth = 1.5
                wave.opacity = 0
                group.insertSublayer(wave, below: ringShadow)

                let scale = CABasicAnimation(keyPath: "transform.scale")
                scale.fromValue = 1
                scale.toValue = 1 + (28 + CGFloat(index) * 14) / max(rect.width, rect.height)
                let opacity = CABasicAnimation(keyPath: "opacity")
                opacity.fromValue = 0.65
                opacity.toValue = 0
                let both = CAAnimationGroup()
                both.animations = [scale, opacity]
                both.duration = 0.56
                both.beginTime = CACurrentMediaTime() + delay
                both.timingFunction = Self.smoothOut
                wave.add(both, forKey: "wave")
            }
        }

        if processing {
            setProcessing(true)
        } else {
            // Preview / waiting-for-prompt state: chromatic aura rides along the morphing stroke immediately.
            fade(spotlight, to: 0.13, duration: 0.28)
            fade(ring, to: 0.96, duration: 0.12)
            fade(ringShadow, to: 0.80, duration: 0.16)
            if !reduceMotion {
                if sweeps.count >= 2 {
                    fade(sweeps[0], to: 0.28, duration: 0.20)
                    fade(sweeps[1], to: 0.62, duration: 0.20)
                }
            }
        }
    }

    private struct CubicSeg {
        var p0: CGPoint
        var c1: CGPoint
        var c2: CGPoint
        var p3: CGPoint

        func reversed() -> CubicSeg {
            CubicSeg(p0: p3, c1: c2, c2: c1, p3: p0)
        }

        func splitHalf() -> (CubicSeg, CubicSeg) {
            func mid(_ a: CGPoint, _ b: CGPoint) -> CGPoint {
                CGPoint(x: (a.x + b.x) * 0.5, y: (a.y + b.y) * 0.5)
            }
            let m01 = mid(p0, c1)
            let m12 = mid(c1, c2)
            let m23 = mid(c2, p3)
            let m012 = mid(m01, m12)
            let m123 = mid(m12, m23)
            let m0123 = mid(m012, m123)
            return (
                CubicSeg(p0: p0, c1: m01, c2: m012, p3: m0123),
                CubicSeg(p0: m0123, c1: m123, c2: m23, p3: p3)
            )
        }

        func approxLength() -> CGFloat {
            var prev = p0
            var total: CGFloat = 0
            for step in 1...8 {
                let t = CGFloat(step) / 8.0
                let u = 1.0 - t
                let u2 = u * u, t2 = t * t
                let pt = CGPoint(
                    x: u2 * u * p0.x + 3 * u2 * t * c1.x + 3 * u * t2 * c2.x + t2 * t * p3.x,
                    y: u2 * u * p0.y + 3 * u2 * t * c1.y + 3 * u * t2 * c2.y + t2 * t * p3.y
                )
                total += hypot(pt.x - prev.x, pt.y - prev.y)
                prev = pt
            }
            return total
        }
    }

    /// Builds a matched pair of exact cubic Bézier CGPaths:
    /// `to` is Apple's EXACT `RoundedRectangle(style: .continuous)` squircle decomposed via
    /// lossless de Casteljau subdivision (zero approximation, zero corner overshoot), and `from`
    /// traces the hand-drawn lasso with chord-length-safe tangents so Core Animation morphs
    /// smoothly at native display refresh rate directly into pixel-perfect Apple squircle corners.
    static func smoothMorphPaths(lasso: [CGPoint], rect: CGRect, radius rawRadius: CGFloat) -> (from: CGPath, to: CGPath) {
        let applePath = continuousRoundedRect(in: rect, radius: rawRadius)
        var rawSegments: [CubicSeg] = []
        var current = CGPoint.zero
        var subpathStart = CGPoint.zero

        applePath.applyWithBlock { elementPtr in
            let el = elementPtr.pointee
            switch el.type {
            case .moveToPoint:
                current = el.points[0]
                subpathStart = current
            case .addLineToPoint:
                let p = el.points[0]
                if hypot(p.x - current.x, p.y - current.y) > 0.01 {
                    let c1 = CGPoint(x: current.x + (p.x - current.x) / 3.0, y: current.y + (p.y - current.y) / 3.0)
                    let c2 = CGPoint(x: current.x + (p.x - current.x) * 2.0 / 3.0, y: current.y + (p.y - current.y) * 2.0 / 3.0)
                    rawSegments.append(CubicSeg(p0: current, c1: c1, c2: c2, p3: p))
                }
                current = p
            case .addQuadCurveToPoint:
                let q = el.points[0], p = el.points[1]
                let c1 = CGPoint(x: current.x + (q.x - current.x) * 2.0 / 3.0, y: current.y + (q.y - current.y) * 2.0 / 3.0)
                let c2 = CGPoint(x: p.x + (q.x - p.x) * 2.0 / 3.0, y: p.y + (q.y - p.y) * 2.0 / 3.0)
                rawSegments.append(CubicSeg(p0: current, c1: c1, c2: c2, p3: p))
                current = p
            case .addCurveToPoint:
                let c1 = el.points[0], c2 = el.points[1], p = el.points[2]
                rawSegments.append(CubicSeg(p0: current, c1: c1, c2: c2, p3: p))
                current = p
            case .closeSubpath:
                if hypot(subpathStart.x - current.x, subpathStart.y - current.y) > 0.01 {
                    let c1 = CGPoint(x: current.x + (subpathStart.x - current.x) / 3.0, y: current.y + (subpathStart.y - current.y) / 3.0)
                    let c2 = CGPoint(x: current.x + (subpathStart.x - current.x) * 2.0 / 3.0, y: current.y + (subpathStart.y - current.y) * 2.0 / 3.0)
                    rawSegments.append(CubicSeg(p0: current, c1: c1, c2: c2, p3: subpathStart))
                }
                current = subpathStart
            @unknown default:
                break
            }
        }

        // Lossless de Casteljau subdivision on long edges so the lasso morphs evenly along straight sides too.
        let totalPerimeter = max(rawSegments.reduce(CGFloat(0)) { $0 + $1.approxLength() }, 1)
        let maxSegLen = max(totalPerimeter / 36.0, 12.0)
        var targetSegs: [CubicSeg] = []
        for seg in rawSegments {
            var queue = [seg]
            while !queue.isEmpty {
                let s = queue.removeFirst()
                if s.approxLength() > maxSegLen && targetSegs.count + queue.count < 80 {
                    let (a, b) = s.splitHalf()
                    queue.insert(b, at: 0)
                    queue.insert(a, at: 0)
                } else {
                    targetSegs.append(s)
                }
            }
        }
        guard !targetSegs.isEmpty else {
            let localOutline = continuousRoundedRect(in: CGRect(origin: .zero, size: rect.size), radius: rawRadius)
            return (localOutline, localOutline)
        }

        // Build closed lasso polyline.
        let closedLasso: [CGPoint] = {
            guard lasso.count >= 2 else { return targetSegs.map(\.p0) + [targetSegs[0].p0] }
            var pts = lasso
            if let first = pts.first, let last = pts.last, hypot(first.x - last.x, first.y - last.y) > 2 {
                pts.append(first)
            }
            return pts
        }()

        // Match winding direction of targetSegs to closedLasso so the loop never twists.
        func signedArea(_ pts: [CGPoint]) -> CGFloat {
            guard pts.count >= 3 else { return 0 }
            var a: CGFloat = 0
            for i in 0..<pts.count {
                let p1 = pts[i], p2 = pts[(i + 1) % pts.count]
                a += p1.x * p2.y - p2.x * p1.y
            }
            return a
        }
        let lassoArea = signedArea(Array(closedLasso.dropLast()))
        let targetArea = signedArea(targetSegs.map(\.p0))
        if (lassoArea < 0 && targetArea > 0) || (lassoArea > 0 && targetArea < 0) {
            targetSegs = targetSegs.reversed().map { $0.reversed() }
        }

        // Align starting segment to the nearest vertex to lasso[0].
        let anchor = closedLasso[0]
        let nearest = targetSegs.indices.min {
            hypot(targetSegs[$0].p0.x - anchor.x, targetSegs[$0].p0.y - anchor.y) <
            hypot(targetSegs[$1].p0.x - anchor.x, targetSegs[$1].p0.y - anchor.y)
        } ?? 0
        targetSegs = Array(targetSegs[nearest...] + targetSegs[..<nearest])

        // Cumulative arc-length fractions of target segment endpoints.
        var targetCum: [CGFloat] = [0]
        targetCum.reserveCapacity(targetSegs.count + 1)
        for seg in targetSegs {
            targetCum.append(targetCum.last! + seg.approxLength())
        }
        let targetTotal = max(targetCum.last!, 0.001)
        let fractions = targetCum.dropLast().map { $0 / targetTotal }

        // Resample the closed lasso at those exact fractions.
        var lassoCum: [CGFloat] = [0]
        lassoCum.reserveCapacity(closedLasso.count)
        for i in 0..<(closedLasso.count - 1) {
            let a = closedLasso[i], b = closedLasso[i + 1]
            lassoCum.append(lassoCum.last! + hypot(b.x - a.x, b.y - a.y))
        }
        let lassoTotal = max(lassoCum.last!, 0.001)

        var src: [CGPoint] = []
        src.reserveCapacity(fractions.count)
        var sIdx = 0
        for frac in fractions {
            let dist = frac * lassoTotal
            while sIdx < closedLasso.count - 2, lassoCum[sIdx + 1] < dist { sIdx += 1 }
            let span = max(lassoCum[sIdx + 1] - lassoCum[sIdx], 0.0001)
            let t = min(max((dist - lassoCum[sIdx]) / span, 0), 1)
            let a = closedLasso[sIdx], b = closedLasso[sIdx + 1]
            src.append(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
        }

        // Gentle smoothing on sampled lasso points.
        let n = src.count
        var smoothSrc = src
        for i in 0..<n {
            let prev = src[(i - 1 + n) % n], curr = src[i], next = src[(i + 1) % n]
            smoothSrc[i] = CGPoint(
                x: prev.x * 0.14 + curr.x * 0.72 + next.x * 0.14,
                y: prev.y * 0.14 + curr.y * 0.72 + next.y * 0.14
            )
        }

        // Build chord-length-safe cubic Bézier loop for the lasso (handles strictly scaled to chord/3 → zero overshoot).
        var unitTangents: [CGPoint] = []
        unitTangents.reserveCapacity(n)
        for i in 0..<n {
            let prev = smoothSrc[(i - 1 + n) % n]
            let next = smoothSrc[(i + 1) % n]
            let dx = next.x - prev.x, dy = next.y - prev.y
            let len = max(hypot(dx, dy), 0.001)
            unitTangents.append(CGPoint(x: dx / len, y: dy / len))
        }

        let ox = rect.minX, oy = rect.minY
        let fromPath = CGMutablePath()
        fromPath.move(to: CGPoint(x: smoothSrc[0].x - ox, y: smoothSrc[0].y - oy))
        for i in 0..<n {
            let p1 = smoothSrc[i]
            let p2 = smoothSrc[(i + 1) % n]
            let d = hypot(p2.x - p1.x, p2.y - p1.y) / 3.0
            let t1 = unitTangents[i]
            let t2 = unitTangents[(i + 1) % n]
            let c1 = CGPoint(x: p1.x + t1.x * d - ox, y: p1.y + t1.y * d - oy)
            let c2 = CGPoint(x: p2.x - t2.x * d - ox, y: p2.y - t2.y * d - oy)
            fromPath.addCurve(to: CGPoint(x: p2.x - ox, y: p2.y - oy), control1: c1, control2: c2)
        }
        fromPath.closeSubpath()

        // Exact Apple continuous squircle target path in local rect coordinates.
        let toPath = CGMutablePath()
        toPath.move(to: CGPoint(x: targetSegs[0].p0.x - ox, y: targetSegs[0].p0.y - oy))
        for seg in targetSegs {
            toPath.addCurve(
                to: CGPoint(x: seg.p3.x - ox, y: seg.p3.y - oy),
                control1: CGPoint(x: seg.c1.x - ox, y: seg.c1.y - oy),
                control2: CGPoint(x: seg.c2.x - ox, y: seg.c2.y - oy)
            )
        }
        toPath.closeSubpath()

        return (fromPath, toPath)
    }

    /// A conic gradient spinning behind a rounded-rect stroke mask.
    private func makeSweep(rect: CGRect, outline: CGPath, lineWidth: CGFloat, opacity: Float) -> CALayer {
        let inset = lineWidth
        let container = CALayer()
        container.frame = rect.insetBy(dx: -inset, dy: -inset)
        container.opacity = 0

        let mask = CAShapeLayer()
        mask.frame = container.bounds
        var shift = CGAffineTransform(translationX: inset, y: inset)
        mask.path = outline.copy(using: &shift)
        mask.fillColor = nil
        mask.strokeColor = NSColor.black.cgColor
        mask.lineWidth = lineWidth
        container.mask = mask

        let side = hypot(container.bounds.width, container.bounds.height) + 8
        let gradient = CAGradientLayer()
        gradient.bounds = CGRect(x: 0, y: 0, width: side, height: side)
        gradient.position = CGPoint(x: container.bounds.midX, y: container.bounds.midY)
        // Smooth, symmetrical twin-lobe conic light — zero sharp cutoffs anywhere around the frame.
        let clear = NSColor.white.withAlphaComponent(0).cgColor
        configureWheel(
            gradient,
            period: 2.6,
            colors: [
                clear,
                Self.blue.withAlphaComponent(0.60).cgColor,
                Self.violet.withAlphaComponent(0.90).cgColor,
                NSColor.white.withAlphaComponent(0.92).cgColor,
                Self.violet.withAlphaComponent(0.55).cgColor,
                clear,
                Self.pink.withAlphaComponent(0.60).cgColor,
                Self.amber.withAlphaComponent(0.85).cgColor,
                NSColor.white.withAlphaComponent(0.90).cgColor,
                Self.pink.withAlphaComponent(0.50).cgColor,
                clear,
            ],
            locations: [0.00, 0.11, 0.20, 0.26, 0.34, 0.48, 0.61, 0.70, 0.76, 0.84, 0.98]
        )
        container.addSublayer(gradient)

        container.setValue(opacity, forKey: "targetOpacity")
        return container
    }

    private func makeShimmer(rect: CGRect, outline: CGPath) -> CALayer {
        let container = CALayer()
        container.frame = rect
        container.opacity = 0
        let mask = CAShapeLayer()
        mask.frame = container.bounds
        mask.path = outline
        container.mask = mask

        let band = CAGradientLayer()
        band.frame = container.bounds
        band.startPoint = CGPoint(x: 0, y: 0.7)
        band.endPoint = CGPoint(x: 1, y: 0.3)
        let clear = NSColor.white.withAlphaComponent(0).cgColor
        band.colors = [clear, Self.blue.withAlphaComponent(0.20).cgColor, NSColor.white.withAlphaComponent(0.34).cgColor,
                       Self.pink.withAlphaComponent(0.20).cgColor, clear]
        let before: [NSNumber] = [-0.6, -0.42, -0.3, -0.18, 0]
        let after: [NSNumber] = [1, 1.18, 1.3, 1.42, 1.6]
        band.locations = before
        container.addSublayer(band)

        if !reduceMotion {
            let pass = CABasicAnimation(keyPath: "locations")
            pass.fromValue = before
            pass.toValue = after
            pass.duration = 1.25
            pass.timingFunction = Self.smoothInOut
            let loop = CAAnimationGroup()
            loop.animations = [pass]
            loop.duration = 1.85
            loop.repeatCount = .infinity
            loop.beginTime = CACurrentMediaTime() + 0.22
            band.add(loop, forKey: "shimmer")
        }
        return container
    }

    func setProcessing(_ processing: Bool) {
        guard let ring else { return }
        if processing {
            fade(spotlight, to: 0.18, duration: 0.32)
            fade(ring, to: 1, duration: 0.22)
            if let ringShadow { fade(ringShadow, to: 0.9, duration: 0.22) }
            if !reduceMotion {
                if let shimmer { fade(shimmer, to: 1, duration: 0.32) }
                for sweep in sweeps {
                    fade(sweep, to: (sweep.value(forKey: "targetOpacity") as? Float) ?? 1, duration: 0.32, delay: 0.08)
                }
                let breathe = CABasicAnimation(keyPath: "shadowRadius")
                breathe.fromValue = 6
                breathe.toValue = 13
                breathe.duration = 1.05
                breathe.autoreverses = true
                breathe.repeatCount = .infinity
                breathe.timingFunction = Self.smoothInOut
                ring.add(breathe, forKey: "breathe")
            }
        } else {
            ring.removeAnimation(forKey: "breathe")
            fade(spotlight, to: 0.06, duration: 0.48)
            // Keep sweep/shimmer layers attached (at opacity 0) so follow-up questions can re-trigger them!
            for layer in sweeps + [shimmer].compactMap({ $0 }) {
                fade(layer, to: 0, duration: 0.38)
            }
            if !reduceMotion {
                let bump = CAKeyframeAnimation(keyPath: "transform.scale")
                bump.values = [1, 1.018, 1]
                bump.keyTimes = [0, 0.38, 1]
                bump.duration = 0.38
                bump.timingFunction = Self.smoothOut
                ring.add(bump, forKey: "bump")
                ringShadow?.add(bump, forKey: "bump")
            }
            fade(ring, to: 0.72, duration: 0.48)
            if let ringShadow { fade(ringShadow, to: 0.55, duration: 0.48) }
        }
    }

    func clearSelection(animated: Bool) {
        guard let group = selectionGroup else { return }
        selectionGroup = nil
        ring = nil
        ringShadow = nil
        shimmer = nil
        sweeps = []
        hasSelection = false
        if animated && !reduceMotion {
            fade(spotlight, to: 0, duration: 0.22)
            fade(group, to: 0, duration: 0.22) { group.removeFromSuperlayer() }
        } else {
            spotlight.removeAnimation(forKey: "opacity")
            withoutAnimation { spotlight.opacity = 0 }
            group.removeFromSuperlayer()
        }
    }
}
