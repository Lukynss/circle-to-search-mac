import AppKit
import QuartzCore

/// Everything drawn on the overlay.
///
/// While the trigger key is held: a soft chromatic glow around the screen edge and a pen
/// tip that follows the pointer. While drawing: a white core line with flowing
/// colour around it, a bright tapered comet head and a few sparkles. On release:
/// the lasso morphs into a rounded frame, which shimmers while Claude is working.
final class TrailView: NSView {
    private struct Sample {
        var point: CGPoint
        var time: CFTimeInterval
    }

    private var samples: [Sample] = []
    private var link: CADisplayLink?
    private var strokeGeneration = 0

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
    private let head = CAShapeLayer()
    private let sparkles = CAEmitterLayer()
    private let dot = CALayer()

    private var selectionGroup: CALayer?
    private var ring: CAShapeLayer?
    private var shimmer: CALayer?
    private var sweeps: [CALayer] = []
    private(set) var hasSelection = false

    private static let baseWidth: CGFloat = 2.4
    private static let headWidth: CGFloat = 9
    private static let tailDuration: CFTimeInterval = 0.42
    private static let edgeDepth: CGFloat = 72
    private static let morphPoints = 120

    private static let blue = NSColor(srgbRed: 0.27, green: 0.60, blue: 1.0, alpha: 1)
    private static let violet = NSColor(srgbRed: 0.62, green: 0.44, blue: 1.0, alpha: 1)
    private static let pink = NSColor(srgbRed: 1.0, green: 0.42, blue: 0.72, alpha: 1)
    private static let amber = NSColor(srgbRed: 1.0, green: 0.68, blue: 0.36, alpha: 1)
    private static var palette: [CGColor] { [blue, violet, pink, amber, blue].map(\.cgColor) }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        guard let root = layer else { return }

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
            // Several stops approximate an ease-out falloff, so the glow has no visible inner edge.
            strip.colors = [1.0, 0.62, 0.32, 0.13, 0.035, 0.0].map { NSColor.black.withAlphaComponent($0).cgColor }
            strip.locations = [0, 0.14, 0.34, 0.58, 0.82, 1]
            edgeMask.addSublayer(strip)
        }
        edgeGlow.mask = edgeMask

        configureStroke(glowCool, color: Self.blue.withAlphaComponent(0.5), width: 5,
                        glow: Self.blue, radius: 10, offset: CGSize(width: -2, height: 2))
        configureStroke(glowWarm, color: Self.pink.withAlphaComponent(0.4), width: 5,
                        glow: Self.pink, radius: 14, offset: CGSize(width: 2, height: -2))
        configureStroke(core, color: NSColor.white.withAlphaComponent(0.96), width: Self.baseWidth,
                        glow: NSColor.black.withAlphaComponent(0.3), radius: 2, offset: .zero)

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

        dot.bounds = CGRect(x: 0, y: 0, width: 11, height: 11)
        dot.cornerRadius = 5.5
        dot.backgroundColor = NSColor.white.cgColor
        dot.borderColor = NSColor.black.withAlphaComponent(0.18).cgColor
        dot.borderWidth = 0.5
        dot.shadowColor = Self.blue.cgColor
        dot.shadowRadius = 9
        dot.shadowOpacity = 1
        dot.shadowOffset = .zero
        dot.opacity = 0

        for sublayer in [glowCool, glowWarm, chroma, core, head] { strokeGroup.addSublayer(sublayer) }
        for sublayer in [dim, spotlight, edgeGlow, strokeGroup, sparkles, dot] { root.addSublayer(sublayer) }
        layoutLayers()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layout() {
        super.layout()
        layoutLayers()
    }

    private func layoutLayers() {
        withoutAnimation {
            for sublayer in [dim, spotlight, edgeGlow, edgeMask, strokeGroup, glowCool, glowWarm, chroma, chromaMask, core, head, sparkles] {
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

    /// A conic colour wheel that turns forever.
    private func configureWheel(_ gradient: CAGradientLayer, period: CFTimeInterval, colors: [CGColor]? = nil,
                                locations: [NSNumber]? = nil) {
        gradient.type = .conic
        gradient.startPoint = CGPoint(x: 0.5, y: 0.5)
        gradient.endPoint = CGPoint(x: 0.5, y: 0)
        gradient.colors = colors ?? Self.palette
        gradient.locations = locations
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

    private func fade(_ layer: CALayer, to opacity: Float, duration: CFTimeInterval, delay: CFTimeInterval = 0,
                      completion: (() -> Void)? = nil) {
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
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(animation, forKey: "opacity")
        CATransaction.commit()
    }

    private func spring(_ keyPath: String, from: Any, to: Any, stiffness: CGFloat = 260, damping: CGFloat = 17) -> CASpringAnimation {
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
        let ring = CAShapeLayer()
        ring.bounds = CGRect(x: 0, y: 0, width: radius * 2, height: radius * 2)
        ring.position = point
        ring.path = CGPath(ellipseIn: ring.bounds, transform: nil)
        ring.fillColor = nil
        ring.strokeColor = color.cgColor
        ring.lineWidth = 1.5
        ring.opacity = 0
        layer?.insertSublayer(ring, below: dot)

        let scale = CABasicAnimation(keyPath: "transform.scale")
        scale.fromValue = 0.25
        scale.toValue = 1
        let opacity = CABasicAnimation(keyPath: "opacity")
        opacity.fromValue = 0.85
        opacity.toValue = 0
        let group = CAAnimationGroup()
        group.animations = [scale, opacity]
        group.duration = 0.55
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        CATransaction.begin()
        CATransaction.setCompletionBlock { ring.removeFromSuperlayer() }
        ring.add(group, forKey: "ripple")
        CATransaction.commit()
    }

    // MARK: Armed state

    func setArmed(_ armed: Bool, dotAt point: CGPoint?) {
        if armed {
            fade(dim, to: 0.08, duration: 0.3)
            // A beat of delay keeps an ordinary § keystroke from flashing the whole screen.
            fade(edgeGlow, to: 1, duration: 0.45, delay: 0.1)
            if let point {
                withoutAnimation { dot.position = point }
                fade(dot, to: 1, duration: 0.12)
                dot.add(spring("transform.scale", from: 0.2, to: 1, stiffness: 320, damping: 14), forKey: "pop")
                ripple(at: point, radius: 26, color: Self.blue)
            } else {
                fade(dot, to: 0, duration: 0.12)
            }
        } else {
            fade(dim, to: 0, duration: 0.25)
            fade(edgeGlow, to: 0, duration: 0.3)
            fade(dot, to: 0, duration: 0.15)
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

    func beginStroke(at point: CGPoint) {
        strokeGeneration += 1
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
        dot.add(spring("transform.scale", from: 1.6, to: 1, stiffness: 300, damping: 13), forKey: "pop")

        link?.invalidate()
        let link = displayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func addPoint(_ point: CGPoint) {
        guard let last = samples.last else { return }
        withoutAnimation {
            dot.position = point
            sparkles.emitterPosition = point
        }
        // Skip sub-pixel jitter; it only adds kinks to the curve.
        guard hypot(point.x - last.point.x, point.y - last.point.y) >= 1.5 else { return }
        samples.append(Sample(point: point, time: CACurrentMediaTime()))
        withoutAnimation {
            updatePaths()
            sparkles.birthRate = 1
        }
        rebuildHead()   // keep the comet head glued to the pointer between display refreshes
    }

    /// Returns the padded bounding box and the lasso's points (both in view
    /// coordinates), or nil when the stroke is too small to have been meant.
    func endStroke(padding: CGFloat) -> (box: CGRect, lasso: [CGPoint])? {
        stopLink()
        defer { fadeOutStroke(duration: 0.22) }
        let points = samples.map(\.point)
        guard points.count >= 4 else { return nil }
        let xs = points.map(\.x), ys = points.map(\.y)
        let raw = CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
        let length = zip(points, points.dropFirst()).reduce(CGFloat(0)) { $0 + hypot($1.1.x - $1.0.x, $1.1.y - $1.0.y) }
        guard max(raw.width, raw.height) >= 28, length >= 90 else { return nil }
        let box = raw.insetBy(dx: -padding, dy: -padding).intersection(bounds).integral
        return (box, points)
    }

    func cancelStroke() {
        stopLink()
        fadeOutStroke(duration: 0.3)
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
            self.withoutAnimation { self.updatePaths() }
        }
    }

    private func updatePaths() {
        let path = smoothedPath()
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
            sparkles.birthRate = 0   // pointer is resting: stop shedding sparks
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

    func showSelection(_ rect: CGRect, morphingFrom lasso: [CGPoint]) {
        clearSelection(animated: false)
        hasSelection = true

        let group = CALayer()
        group.frame = bounds
        let radius = min(12, min(rect.width, rect.height) / 2)
        let localRect = CGRect(origin: .zero, size: rect.size)
        let outline = CGPath(roundedRect: localRect, cornerWidth: radius, cornerHeight: radius, transform: nil)

        // Everything outside the selection steps back a little while Claude works.
        let cutout = CGMutablePath()
        cutout.addRect(bounds)
        cutout.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
        withoutAnimation { spotlight.path = cutout }

        // A band of light that keeps passing over the selection.
        let shimmer = makeShimmer(rect: rect, outline: outline)
        self.shimmer = shimmer

        // Coloured light chasing around the frame.
        let halo = makeSweep(rect: rect, outline: outline, lineWidth: 10, opacity: 0.38)
        let beam = makeSweep(rect: rect, outline: outline, lineWidth: 2.5, opacity: 1)
        sweeps = [halo, beam]

        let ring = CAShapeLayer()
        ring.frame = rect
        ring.path = outline
        ring.fillColor = nil
        ring.strokeColor = NSColor.white.withAlphaComponent(0.92).cgColor
        ring.lineWidth = 1.5
        ring.lineJoin = .round
        ring.shadowColor = Self.blue.cgColor
        ring.shadowRadius = 9
        ring.shadowOpacity = 0.95
        ring.shadowOffset = .zero
        self.ring = ring

        for sublayer in [shimmer, halo, ring, beam] { group.addSublayer(sublayer) }
        layer?.insertSublayer(group, below: sparkles)
        selectionGroup = group

        // The hand-drawn lasso relaxes into the frame, with a little overshoot.
        let morph = Self.morphPaths(lasso: lasso, rect: rect, radius: radius)
        let snap = spring("path", from: morph.from, to: morph.to, stiffness: 190, damping: 15)
        ring.add(snap, forKey: "morph")
        let thin = CABasicAnimation(keyPath: "lineWidth")
        thin.fromValue = Self.baseWidth + 0.6
        thin.toValue = 1.5
        thin.duration = 0.35
        ring.add(thin, forKey: "thin")

        // Two ripples leave the frame as it lands.
        for (index, delay) in [0.16, 0.30].enumerated() {
            let wave = CAShapeLayer()
            wave.frame = rect
            wave.path = outline
            wave.fillColor = nil
            wave.strokeColor = (index == 0 ? NSColor.white : Self.violet).withAlphaComponent(0.75).cgColor
            wave.lineWidth = 1.5
            wave.opacity = 0
            group.insertSublayer(wave, below: ring)

            let scale = CABasicAnimation(keyPath: "transform.scale")
            scale.fromValue = 1
            scale.toValue = 1 + (34 + CGFloat(index) * 14) / max(rect.width, rect.height)
            let opacity = CABasicAnimation(keyPath: "opacity")
            opacity.fromValue = 0.75
            opacity.toValue = 0
            let both = CAAnimationGroup()
            both.animations = [scale, opacity]
            both.duration = 0.7
            both.beginTime = CACurrentMediaTime() + delay
            both.timingFunction = CAMediaTimingFunction(name: .easeOut)
            wave.add(both, forKey: "wave")
        }

        setProcessing(true)
    }

    /// The lasso and the rounded frame as two polylines with the same number of
    /// points, the same winding and aligned starting points, so Core Animation can
    /// interpolate one into the other. Both are in the frame's own coordinates.
    private static func morphPaths(lasso: [CGPoint], rect: CGRect, radius: CGFloat) -> (from: CGPath, to: CGPath) {
        let count = morphPoints
        let from = resample(lasso, count: count + 1)

        // Dense counter-clockwise outline of the rounded rect.
        var dense: [CGPoint] = []
        let corners: [(CGPoint, CGFloat)] = [
            (CGPoint(x: rect.maxX - radius, y: rect.minY + radius), -.pi / 2),
            (CGPoint(x: rect.maxX - radius, y: rect.maxY - radius), 0),
            (CGPoint(x: rect.minX + radius, y: rect.maxY - radius), .pi / 2),
            (CGPoint(x: rect.minX + radius, y: rect.minY + radius), .pi),
        ]
        for (center, startAngle) in corners {
            for step in 0...10 {
                let angle = startAngle + CGFloat(step) / 10 * .pi / 2
                dense.append(CGPoint(x: center.x + radius * cos(angle), y: center.y + radius * sin(angle)))
            }
        }
        dense.append(dense[0])
        var to = Array(resample(dense, count: count + 1).dropLast())

        // Match the direction the user drew in.
        var area: CGFloat = 0
        for (a, b) in zip(lasso, lasso.dropFirst() + lasso.prefix(1)) { area += a.x * b.y - b.x * a.y }
        if area < 0 { to.reverse() }

        // Start the frame at the point nearest to where the lasso starts.
        let origin = from[0]
        let nearest = to.indices.min { hypot(to[$0].x - origin.x, to[$0].y - origin.y) < hypot(to[$1].x - origin.x, to[$1].y - origin.y) } ?? 0
        to = Array(to[nearest...] + to[..<nearest])
        to.append(to[0])

        func path(_ points: [CGPoint]) -> CGPath {
            let path = CGMutablePath()
            path.addLines(between: points.map { CGPoint(x: $0.x - rect.minX, y: $0.y - rect.minY) })
            return path
        }
        return (path(from), path(to))
    }

    /// `count` points spaced evenly along a polyline.
    private static func resample(_ points: [CGPoint], count: Int) -> [CGPoint] {
        guard points.count > 1, count > 1 else { return Array(repeating: points.first ?? .zero, count: count) }
        var lengths: [CGFloat] = [0]
        for (a, b) in zip(points, points.dropFirst()) { lengths.append(lengths.last! + hypot(b.x - a.x, b.y - a.y)) }
        let total = max(lengths.last!, 0.001)
        var result: [CGPoint] = []
        result.reserveCapacity(count)
        var segment = 0
        for index in 0..<count {
            let target = total * CGFloat(index) / CGFloat(count - 1)
            while segment < points.count - 2, lengths[segment + 1] < target { segment += 1 }
            let span = max(lengths[segment + 1] - lengths[segment], 0.0001)
            let t = min(max((target - lengths[segment]) / span, 0), 1)
            let a = points[segment], b = points[segment + 1]
            result.append(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
        }
        return result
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
        // Two comets on opposite sides, each fading from clear through the palette to white.
        let clear = NSColor.white.withAlphaComponent(0).cgColor
        configureWheel(gradient, period: 1.8,
                       colors: [clear, Self.blue.cgColor, Self.violet.cgColor, NSColor.white.cgColor, clear,
                                clear, Self.pink.cgColor, Self.amber.cgColor, NSColor.white.cgColor, clear],
                       locations: [0.08, 0.26, 0.38, 0.49, 0.5, 0.58, 0.76, 0.88, 0.99, 1])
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

        let pass = CABasicAnimation(keyPath: "locations")
        pass.fromValue = before
        pass.toValue = after
        pass.duration = 1.15
        pass.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        let loop = CAAnimationGroup()
        loop.animations = [pass]
        loop.duration = 1.7   // the pass, then a short rest
        loop.repeatCount = .infinity
        loop.beginTime = CACurrentMediaTime() + 0.25
        band.add(loop, forKey: "shimmer")
        return container
    }

    func setProcessing(_ processing: Bool) {
        guard let ring else { return }
        if processing {
            fade(spotlight, to: 0.16, duration: 0.35)
            if let shimmer { fade(shimmer, to: 1, duration: 0.3) }
            for sweep in sweeps {
                fade(sweep, to: (sweep.value(forKey: "targetOpacity") as? Float) ?? 1, duration: 0.3, delay: 0.2)
            }
            let breathe = CABasicAnimation(keyPath: "shadowRadius")
            breathe.fromValue = 5
            breathe.toValue = 14
            breathe.duration = 0.9
            breathe.autoreverses = true
            breathe.repeatCount = .infinity
            breathe.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            ring.add(breathe, forKey: "breathe")
        } else {
            ring.removeAnimation(forKey: "breathe")
            fade(spotlight, to: 0, duration: 0.5)
            let finished = sweeps + [shimmer].compactMap { $0 }
            sweeps = []
            shimmer = nil
            for layer in finished {
                fade(layer, to: 0, duration: 0.4) { layer.removeFromSuperlayer() }
            }
            // A small "got it" bump, then a quiet outline so it stays clear what the answer refers to.
            let bump = CAKeyframeAnimation(keyPath: "transform.scale")
            bump.values = [1, 1.035, 1]
            bump.keyTimes = [0, 0.4, 1]
            bump.duration = 0.4
            bump.timingFunction = CAMediaTimingFunction(name: .easeOut)
            ring.add(bump, forKey: "bump")
            fade(ring, to: 0.6, duration: 0.6)
        }
    }

    func clearSelection(animated: Bool) {
        guard let group = selectionGroup else { return }
        selectionGroup = nil
        ring = nil
        shimmer = nil
        sweeps = []
        hasSelection = false
        if animated {
            fade(spotlight, to: 0, duration: 0.2)
            fade(group, to: 0, duration: 0.2) { group.removeFromSuperlayer() }
        } else {
            withoutAnimation { spotlight.opacity = 0 }
            group.removeFromSuperlayer()
        }
    }
}
