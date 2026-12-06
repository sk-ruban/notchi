import SwiftUI

struct SessionSpriteView: View {
    let state: NotchiState
    let isPrimarySprite: Bool
    var mirrorSeed: String = "session-sprite"
    var animationStartDate: Date = SpriteAnimationPhase.sharedLoopAnchor
    var repeatsAnimation = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isAnimationPaused) private var isAnimationPaused
    @State private var mirroring = SpriteMirroring()
    @State private var animatedVerticalOffset: CGFloat = 0

    private var bobAmplitude: CGFloat {
        guard !reduceMotion, state.bobAmplitude > 0 else { return 0 }
        return isPrimarySprite ? state.bobAmplitude : state.bobAmplitude * 0.67
    }

    private var trembleAmplitude: CGFloat {
        guard !reduceMotion, state.emotion == .sob else { return 0 }
        return Self.sobTrembleAmplitude
    }

    private var spriteVerticalOffset: CGFloat {
        switch state.task {
        case .idle, .sleeping, .compacting: -3
        default: 0
        }
    }

    private static let sobTrembleAmplitude: CGFloat = 0.2

    var body: some View {
        // Core Animation plays the frames and the bob; SwiftUI only wakes to re-check the
        // seeded mirroring, whose windows are whole seconds.
        TimelineView(SpriteClockSchedule(interval: 1, paused: isAnimationPaused || !hasTimedMirroring)) { timeline in
            let presentation = mirroring.spriteSheetPresentation(state: state, seed: mirrorSeed, at: timeline.date)
            SpriteLayerView(
                motion: SpriteLayerMotion(
                    spriteSheet: presentation.spriteSheetName,
                    frameCount: state.frameCount,
                    columns: state.columns,
                    fps: state.animationFPS,
                    animationStartDate: effectiveAnimationStartDate,
                    repeatsAnimation: repeatsAnimation,
                    bobDuration: state.bobDuration,
                    bobAmplitude: bobAmplitude,
                    trembleAmplitude: trembleAmplitude,
                    isPaused: isAnimationPaused
                ),
                isMirrored: presentation.renderMirrored
            )
            .frame(width: 32, height: 32)
            .offset(y: animatedVerticalOffset)
        }
        .spriteMirroring($mirroring, seed: mirrorSeed, state: state)
        .onAppear {
            animatedVerticalOffset = spriteVerticalOffset
        }
        .onChange(of: spriteVerticalOffset) { _, newValue in
            if reduceMotion {
                animatedVerticalOffset = newValue
            } else {
                withAnimation(.easeInOut(duration: 0.2)) { animatedVerticalOffset = newValue }
            }
        }
    }

    private var hasTimedMirroring: Bool {
        if case .timed = state.mirrorPolicy { return true }
        return false
    }

    private var effectiveAnimationStartDate: Date {
        guard repeatsAnimation, animationStartDate == SpriteAnimationPhase.sharedLoopAnchor else {
            return animationStartDate
        }

        return SpriteAnimationPhase.variedLoopAnchor(for: mirrorSeed, spriteSheet: state.spriteSheetName)
    }
}
