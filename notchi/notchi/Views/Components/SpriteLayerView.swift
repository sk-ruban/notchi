import AppKit
import QuartzCore
import SwiftUI

/// What the sprite layer animates; any change rebuilds its animations.
struct SpriteLayerMotion: Equatable {
    var spriteSheet: String
    var frameCount: Int
    var columns: Int
    var fps: Double
    var animationStartDate: Date
    var repeatsAnimation: Bool
    var bobDuration: Double
    var bobAmplitude: CGFloat
    var trembleAmplitude: CGFloat
    var isPaused: Bool
}

/// Draws a sprite sheet in a layer and loops its frames and bob as one discrete Core Animation
/// keyframe animation of `contentsRect`.
///
/// The render server plays it, so the app does no per-frame work, and each step only swaps
/// which part of the texture is shown: the bob is drawn by sliding that window over a sheet
/// padded with transparent rows, rather than by moving the layer. Moving the layer, even in
/// discrete steps, kept WindowServer re-evaluating the notch at the display's refresh rate.
struct SpriteLayerView: NSViewRepresentable {
    let motion: SpriteLayerMotion
    let isMirrored: Bool

    func makeNSView(context: Context) -> SpriteLayerNSView {
        SpriteLayerNSView()
    }

    func updateNSView(_ view: SpriteLayerNSView, context: Context) {
        view.update(motion: motion, isMirrored: isMirrored)
    }
}

final class SpriteLayerNSView: NSView {
    /// Steps per second of the combined frame and bob animation. The bob spans a few pixels,
    /// so stepping it at this rate reads as the same motion as a continuous one.
    static let motionStepsPerSecond: Double = 12
    /// Longest loop searched for a period that holds whole frame loops and whole bob cycles.
    private static let maxCombinedPeriod: Double = 12
    /// Transparent rows added above and below each sheet, in points; covers the largest bob.
    private static let bobMarginPoints: CGFloat = 2

    private let spriteLayer = CALayer()
    private var motion: SpriteLayerMotion?
    private var isMirrored = false
    private var sheet: PaddedSheet?
    private var animatedHeight: CGFloat = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        spriteLayer.magnificationFilter = .nearest
        spriteLayer.minificationFilter = .nearest
        spriteLayer.actions = ["contents": NSNull(), "contentsRect": NSNull(), "transform": NSNull(), "bounds": NSNull(), "position": NSNull()]
        layer?.addSublayer(spriteLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isFlipped: Bool { true }

    // Clicks belong to the SwiftUI gestures around the sprite.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        layoutSpriteLayer()
        // Offsets are computed in points of the laid-out size; redo them once it is known.
        if let motion, bounds.height != animatedHeight {
            installAnimations(for: motion)
        }
    }

    // The bob's step depends on the display's scale; moving to another display changes it.
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        if let motion {
            installAnimations(for: motion)
        }
    }

    private var marginPoints: CGFloat {
        guard let sheet, sheet.frameHeightPixels > 0 else { return 0 }
        return CGFloat(sheet.marginPixels) * bounds.height / CGFloat(sheet.frameHeightPixels)
    }

    private func layoutSpriteLayer() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        spriteLayer.frame = bounds.insetBy(dx: 0, dy: -marginPoints)
        CATransaction.commit()
    }

    func update(motion newMotion: SpriteLayerMotion, isMirrored newMirrored: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        if newMirrored != isMirrored || motion == nil {
            isMirrored = newMirrored
            spriteLayer.setAffineTransform(newMirrored ? CGAffineTransform(scaleX: -1, y: 1) : .identity)
        }

        guard newMotion != motion else { return }
        if newMotion.spriteSheet != motion?.spriteSheet {
            sheet = PaddedSheet.named(newMotion.spriteSheet, marginPoints: Self.bobMarginPoints)
            spriteLayer.contents = sheet?.image
            layoutSpriteLayer()
        }
        motion = newMotion
        installAnimations(for: newMotion)
    }

    private func installAnimations(for motion: SpriteLayerMotion) {
        spriteLayer.removeAllAnimations()
        animatedHeight = bounds.height

        let now = Date()
        let mediaNow = CACurrentMediaTime()
        let elapsed = max(0, now.timeIntervalSince(motion.animationStartDate))
        spriteLayer.contentsRect = contentsRect(frame: currentFrame(elapsed: elapsed, motion: motion), bob: 0, motion: motion)

        guard !motion.isPaused, motion.fps > 0 else { return }

        if motion.bobAmplitude > 0, motion.repeatsAnimation, let period = combinedPeriod(for: motion) {
            spriteLayer.add(combinedAnimation(for: motion, period: period, now: now, mediaNow: mediaNow), forKey: "sprite")
        } else {
            spriteLayer.add(frameAnimation(for: motion, elapsed: elapsed, mediaNow: mediaNow), forKey: "sprite")
            if motion.bobAmplitude > 0 {
                spriteLayer.add(positionBobAnimation(for: motion, now: now, mediaNow: mediaNow), forKey: "bob")
            }
        }

        if motion.trembleAmplitude > 0 {
            spriteLayer.add(trembleAnimation(for: motion, now: now, mediaNow: mediaNow), forKey: "tremble")
        }
    }

    private func currentFrame(elapsed: TimeInterval, motion: SpriteLayerMotion) -> Int {
        let frameCount = max(motion.frameCount, 1)
        let frame = Int(elapsed * motion.fps)
        return motion.repeatsAnimation ? frame % frameCount : min(frame, frameCount - 1)
    }

    /// The part of the padded sheet showing `frame`, slid so the sprite sits `bob` points lower.
    /// Sheets hold a single row of frames.
    private func contentsRect(frame: Int, bob: CGFloat, motion: SpriteLayerMotion) -> CGRect {
        let columns = max(motion.columns, 1)
        let width = 1 / CGFloat(columns)
        let x = CGFloat(frame % columns) * width
        guard let sheet, bounds.height > 0 else {
            return CGRect(x: x, y: 0, width: width, height: 1)
        }
        let bobPixels = bob * CGFloat(sheet.frameHeightPixels) / bounds.height
        return CGRect(x: x, y: -bobPixels / CGFloat(sheet.image.height), width: width, height: 1)
    }

    /// The shortest loop holding whole frame loops and whole bob cycles, if there is one.
    private func combinedPeriod(for motion: SpriteLayerMotion) -> Double? {
        let loop = Double(max(motion.frameCount, 1)) / motion.fps
        var period = loop
        while period <= Self.maxCombinedPeriod + 1e-9 {
            let cycles = period / motion.bobDuration
            if abs(cycles - cycles.rounded()) < 1e-6 { return period }
            period += loop
        }
        return nil
    }

    private func snappedBob(at date: Date, motion: SpriteLayerMotion) -> CGFloat {
        let offset = bobOffset(at: date, duration: motion.bobDuration, amplitude: motion.bobAmplitude)
        guard let sheet, bounds.height > 0 else { return offset }
        let step = Self.bobStep(
            pointsPerSheetPixel: bounds.height / CGFloat(sheet.frameHeightPixels),
            backingScale: window?.backingScaleFactor ?? 2
        )
        return (offset / step).rounded() * step
    }

    /// The bob moves in whole sheet pixels, and never by less than one device pixel: on a 1x
    /// display a sheet pixel is half a device pixel, and sliding the texture by half a pixel
    /// makes the nearest filter show a different set of rows, so the outline flickers.
    static func bobStep(pointsPerSheetPixel: CGFloat, backingScale: CGFloat) -> CGFloat {
        let devicePixel = 1 / max(backingScale, 1)
        return (devicePixel / pointsPerSheetPixel).rounded(.up) * pointsPerSheetPixel
    }

    private func combinedAnimation(for motion: SpriteLayerMotion, period: Double, now: Date, mediaNow: CFTimeInterval) -> CAAnimation {
        let step = 1 / Self.motionStepsPerSecond
        let start = Date(timeIntervalSinceReferenceDate: (now.timeIntervalSinceReferenceDate / step).rounded(.down) * step)
        let stepCount = max(Int((period / step).rounded()), 1)
        // Keep only the steps where the picture changes: WindowServer's work follows the
        // number of changes, and a pixel-snapped bob holds most values for several steps.
        var values: [NSValue] = []
        var keyTimes: [NSNumber] = []
        var previous: CGRect?
        for index in 0..<stepCount {
            let date = start.addingTimeInterval(Double(index) * step)
            let elapsed = max(0, date.timeIntervalSince(motion.animationStartDate))
            let rect = contentsRect(frame: currentFrame(elapsed: elapsed, motion: motion), bob: snappedBob(at: date, motion: motion), motion: motion)
            guard rect != previous else { continue }
            previous = rect
            values.append(NSValue(rect: rect))
            keyTimes.append(NSNumber(value: Double(index) / Double(stepCount)))
        }
        keyTimes.append(1)
        let animation = CAKeyframeAnimation(keyPath: "contentsRect")
        animation.values = values
        animation.keyTimes = keyTimes
        animation.calculationMode = .discrete
        animation.duration = Double(stepCount) * step
        animation.repeatCount = .infinity
        animation.beginTime = mediaNow - now.timeIntervalSince(start)
        return animation
    }

    private func frameAnimation(for motion: SpriteLayerMotion, elapsed: TimeInterval, mediaNow: CFTimeInterval) -> CAAnimation {
        let frameCount = max(motion.frameCount, 1)
        let loopDuration = Double(frameCount) / motion.fps
        let animation = CAKeyframeAnimation(keyPath: "contentsRect")
        animation.values = (0..<frameCount).map { NSValue(rect: contentsRect(frame: $0, bob: 0, motion: motion)) }
        animation.calculationMode = .discrete
        animation.duration = loopDuration
        animation.isRemovedOnCompletion = false
        animation.fillMode = .both
        if motion.repeatsAnimation {
            animation.repeatCount = .infinity
            animation.beginTime = mediaNow - elapsed.truncatingRemainder(dividingBy: loopDuration)
        } else {
            animation.beginTime = mediaNow - min(elapsed, loopDuration)
        }
        return animation
    }

    /// Fallback when no short loop holds both the frames and the bob.
    private func positionBobAnimation(for motion: SpriteLayerMotion, now: Date, mediaNow: CFTimeInterval) -> CAAnimation {
        let steps = max(Int((motion.bobDuration * Self.motionStepsPerSecond).rounded()), 2)
        let animation = CAKeyframeAnimation(keyPath: "position.y")
        animation.values = (0..<steps).map { step in
            snappedBob(at: Date(timeIntervalSinceReferenceDate: motion.bobDuration * Double(step) / Double(steps)), motion: motion)
        }
        animation.isAdditive = true
        animation.calculationMode = .discrete
        animation.duration = motion.bobDuration
        animation.repeatCount = .infinity
        animation.beginTime = mediaNow - now.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: motion.bobDuration)
        return animation
    }

    private func trembleAnimation(for motion: SpriteLayerMotion, now: Date, mediaNow: CFTimeInterval) -> CAAnimation {
        let period = 1 / trembleFrequencyHz
        let steps = max(Int((period * Self.motionStepsPerSecond).rounded()), 2)
        let animation = CAKeyframeAnimation(keyPath: "position.x")
        animation.values = (0..<steps).map { step in
            trembleOffset(at: Date(timeIntervalSinceReferenceDate: period * Double(step) / Double(steps)), amplitude: motion.trembleAmplitude)
        }
        animation.isAdditive = true
        animation.calculationMode = .discrete
        animation.duration = period
        animation.repeatCount = .infinity
        animation.beginTime = mediaNow - now.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period)
        return animation
    }
}

/// A sprite sheet redrawn with transparent rows above and below each row of frames, so a
/// `contentsRect` window can slide vertically without sampling a neighbouring row or clamping
/// the sprite's edge pixels.
private struct PaddedSheet {
    let image: CGImage
    let frameHeightPixels: Int
    let marginPixels: Int

    @MainActor private static var cache: [String: PaddedSheet] = [:]

    /// Assumes one row of frames, as every sheet in the catalog has.
    @MainActor
    static func named(_ name: String, marginPoints: CGFloat, pointHeight: CGFloat = 32) -> PaddedSheet? {
        if let cached = cache[name] { return cached }
        guard let nsImage = NSImage(named: name) else { return nil }
        var rect = CGRect(origin: .zero, size: nsImage.size)
        guard let source = nsImage.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return nil }

        let frameHeight = source.height
        let margin = Int((marginPoints * CGFloat(frameHeight) / pointHeight).rounded(.up))
        guard let context = CGContext(
            data: nil,
            width: source.width,
            height: frameHeight + 2 * margin,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.interpolationQuality = .none
        context.draw(source, in: CGRect(x: 0, y: margin, width: source.width, height: frameHeight))
        guard let padded = context.makeImage() else { return nil }

        let sheet = PaddedSheet(image: padded, frameHeightPixels: frameHeight, marginPixels: margin)
        cache[name] = sheet
        return sheet
    }
}
