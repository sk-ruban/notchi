import SwiftUI

enum SpriteLayout {
    static let size: CGFloat = 64
    static let enlargedSpriteScale: CGFloat = 1.125

    static func spriteScale(panelScale: CGFloat) -> CGFloat {
        panelScale > 1 ? enlargedSpriteScale : 1
    }
    static let usableWidthFraction: CGFloat = 0.8
    static let leftMarginFraction: CGFloat = 0.1

    static func xOffset(xPosition: CGFloat, totalWidth: CGFloat) -> CGFloat {
        let usableWidth = totalWidth * usableWidthFraction
        let leftMargin = totalWidth * leftMarginFraction
        return leftMargin + (xPosition * usableWidth) - (totalWidth / 2)
    }

    static func depthSorted(_ sessions: [SessionData]) -> [SessionData] {
        sessions.sorted { $0.spriteYOffset < $1.spriteYOffset }
    }
}

/// Where the island is shown. In the notch its top edge is the screen's, behind the notch and the header
/// buttons, so nothing can be drawn high on it; a floating island has that room.
enum IslandPlacement {
    case notch
    case floating
}

private struct IslandPlacementKey: EnvironmentKey {
    static let defaultValue: IslandPlacement = .notch
}

extension EnvironmentValues {
    var islandPlacement: IslandPlacement {
        get { self[IslandPlacementKey.self] }
        set { self[IslandPlacementKey.self] = newValue }
    }
}

/// Where a hovered sprite's name is drawn. `offset` runs from the middle of the island's bottom edge to the
/// point of the label that `anchor` names, so the label never has to be measured to be placed.
struct SpriteNameLabelPosition: Equatable {
    enum Side {
        case above, below, left, right
    }

    let side: Side
    let offset: CGSize

    static let gap: CGFloat = 2
    private static let baseLabelHeight: CGFloat = 17

    /// The room the label's single line takes; its text follows the panel's font scale.
    static func labelHeight(panelScale: CGFloat) -> CGFloat {
        baseLabelHeight * PanelTypography.fontScale(panelScale: panelScale)
    }

    var anchor: Alignment {
        switch side {
        case .above: .bottom
        case .below: .top
        case .left: .bottomTrailing
        case .right: .bottomLeading
        }
    }

    /// `spriteX` is the sprite's center from the island's center, and `spriteYOffset` its feet from the
    /// island's bottom edge (negative is up), as the sprite itself is offset.
    static func resolve(
        placement: IslandPlacement,
        spriteX: CGFloat,
        spriteYOffset: CGFloat,
        spriteSize: CGFloat,
        labelHeight: CGFloat
    ) -> SpriteNameLabelPosition {
        switch placement {
        case .floating:
            return SpriteNameLabelPosition(
                side: .above,
                offset: CGSize(width: spriteX, height: spriteYOffset - spriteSize - gap)
            )
        case .notch:
            // Above a sprite at the back of the island is the notch itself, so the name goes under its feet.
            if -spriteYOffset >= labelHeight + gap * 2 {
                return SpriteNameLabelPosition(
                    side: .below,
                    offset: CGSize(width: spriteX, height: spriteYOffset + gap)
                )
            }
            // A sprite at the front stands too close to the island's bottom edge, which clips. Its name
            // goes beside it at foot height, toward the middle, where there is more island to fit it.
            let reach = spriteSize / 2 + gap
            return spriteX < 0
                ? SpriteNameLabelPosition(side: .right, offset: CGSize(width: spriteX + reach, height: spriteYOffset))
                : SpriteNameLabelPosition(side: .left, offset: CGSize(width: spriteX - reach, height: spriteYOffset))
        }
    }
}

struct IslandBackgroundView: View {
    let background: IslandBackground
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isAnimationPaused) private var isAnimationPaused

    var body: some View {
        GeometryReader { geometry in
            if background == .automatic {
                AutomaticIslandBackgroundView()
            } else if background == .water {
                TimelineView(.animation(minimumInterval: 1 / WaterAnimation.framesPerSecond, paused: reduceMotion || isAnimationPaused)) { timeline in
                    let frame = WaterAnimation.frameIndex(at: timeline.date, reduceMotion: reduceMotion)
                    Rectangle().fill(tilePaint(assetName: WaterAnimation.assetName(frame: frame)))
                }
            } else if background == .ground {
                ground(for: geometry.size)
            } else {
                Rectangle().fill(grassPaint(for: geometry.size))
            }
        }
        .clipped()
        .accessibilityHidden(true)
    }

    private func ground(for size: CGSize) -> some View {
        let craterSize = floor(min(64, size.width * 0.24, size.height * 0.55) / 2) * 2
        return ZStack(alignment: .topLeading) {
            Rectangle().fill(tilePaint(assetName: background.assetName))
            // Place two landmarks independently of the repeating terrain.
            ForEach(0..<2) { index in
                Image("IslandCrater")
                    .resizable()
                    .interpolation(.none)
                    .frame(width: craterSize, height: craterSize)
                    .position(
                        x: (size.width * (index == 0 ? 0.25 : 0.75)).rounded(),
                        y: (size.height * (index == 0 ? 0.4 : 0.65)).rounded()
                    )
            }
        }
        // Apply the panel fade once to the complete surface, not to each overlapping layer.
        .compositingGroup()
    }

    private func tilePaint(assetName: String) -> ImagePaint {
        ImagePaint(image: Image(assetName).interpolation(.none), scale: 2)
    }

    private func grassPaint(for size: CGSize) -> ImagePaint {
        let scale = max(80 / 512.0, size.height / 512)
        let drawnSize = 512 * scale
        let width = min(1, 80 / drawnSize)
        let height = min(1, size.height / drawnSize)
        // Preserve the original grassland's 80pt aspect-fill crop.
        return ImagePaint(
            image: Image("GrassIsland"),
            sourceRect: CGRect(x: (1 - width) / 2, y: (1 - height) / 2, width: width, height: height),
            scale: scale
        )
    }
}

private struct AutomaticIslandBackgroundView: View {
    private let rotation = IslandBackgroundRotation.shared

    var body: some View {
        let cycle = rotation.cycle
        TimelineView(.periodic(from: cycle.startedAt, by: IslandBackgroundCycle.interval)) { timeline in
            IslandBackgroundView(background: cycle.background(at: timeline.date))
        }
    }
}

// MARK: - Visual layer (placed in .background, no interaction)

struct GrassIslandView: View {
    @AppStorage(AppSettings.islandBackgroundKey) private var backgroundRaw = IslandBackground.grassland.rawValue
    @Environment(\.panelScale) private var panelScale
    @Environment(\.islandPlacement) private var islandPlacement
    @Environment(\.islandNotchHeight) private var islandNotchHeight

    let sessions: [SessionData]
    var selectedSessionId: String?
    var hoveredSessionId: String?
    var handoffSessionId: String?
    var handoffProgress: CGFloat = 1
    var isHandoffCollapsing = false

    var body: some View {
        GeometryReader { geometry in
            let growthRoom = SpriteGrowthRoom(
                placement: islandPlacement,
                islandHeight: geometry.size.height,
                notchHeight: islandNotchHeight,
                spriteSize: SpriteLayout.size * SpriteLayout.spriteScale(panelScale: panelScale)
            )
            ZStack(alignment: .bottom) {
                IslandBackgroundView(background: IslandBackground.resolve(backgroundRaw))
                    .frame(width: geometry.size.width, height: geometry.size.height)

                if !sessions.isEmpty {
                    ForEach(SpriteLayout.depthSorted(sessions)) { session in
                        let appearance = SessionAppearance(session: session)
                        GrassSpriteView(
                            state: appearance.spriteState(for: session),
                            sessionId: session.id,
                            xPosition: session.spriteXPosition,
                            yOffset: session.spriteYOffset,
                            totalWidth: geometry.size.width,
                            growth: growthRoom.scale(for: session),
                            glowOpacity: glowOpacity(for: session.id),
                            hueRotation: appearance.spriteHueRotation(for: session)
                        )
                        .opacity(spriteOpacity(for: session.id))
                        .blur(radius: spriteBlur(for: session.id))
                    }
                }

                if let hovered = sessions.first(where: { $0.id == hoveredSessionId }) {
                    let position = SpriteNameLabelPosition.resolve(
                        placement: islandPlacement,
                        spriteX: SpriteLayout.xOffset(xPosition: hovered.spriteXPosition, totalWidth: geometry.size.width),
                        spriteYOffset: hovered.spriteYOffset,
                        spriteSize: growthRoom.spriteSize,
                        labelHeight: SpriteNameLabelPosition.labelHeight(panelScale: panelScale)
                    )
                    SpriteNameLabel(name: Self.hoverLabel(for: hovered), position: position)
                        .modifier(SpriteGrowthLift(session: hovered, side: position.side, room: growthRoom))
                        .transition(.opacity)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .bottom)
        }
        .clipped()
        .allowsHitTesting(false)
    }

    /// The name shown by a hovered sprite: its Claude Code session name, else its folder.
    static func hoverLabel(for session: SessionData) -> String {
        session.claudeSessionName ?? session.projectName
    }

    private func glowOpacity(for sessionId: String) -> Double {
        if sessionId == selectedSessionId { return 0.7 }
        if sessionId == hoveredSessionId { return 0.3 }
        return 0
    }

    private func spriteOpacity(for sessionId: String) -> Double {
        guard sessionId == handoffSessionId else { return 1 }
        return SpriteHandoffVisuals.opacity(
            for: handoffProgress,
            isSource: isHandoffCollapsing
        )
    }

    private func spriteBlur(for sessionId: String) -> CGFloat {
        guard sessionId == handoffSessionId else { return 0 }
        return SpriteHandoffVisuals.blur(
            for: handoffProgress,
            isSource: isHandoffCollapsing
        )
    }

}

/// Names the hovered sprite, so a sprite can be matched to its session without opening it.
struct SpriteNameLabel: View {
    let name: String
    let position: SpriteNameLabelPosition

    var body: some View {
        Text(name)
            .panelFont(size: 10, weight: .semibold)
            .foregroundColor(.white)
            .lineLimit(1)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color.black.opacity(0.75), in: Capsule())
            .fixedSize()
            // No size of its own, so the label hangs from the one point `position` pins.
            .frame(width: 0, height: 0, alignment: position.anchor)
            .offset(position.offset)
    }
}

/// The "+N" marker for sessions the island leaves out; it sits in an overlay so its tooltip can receive hover.
struct IslandHiddenSessionsBadge: View {
    let count: Int

    private static let fontSize: CGFloat = 10

    static func tooltip(count: Int, bundle: Bundle = .main) -> String {
        String(localized: "+\(count) sessions", bundle: bundle)
    }

    var body: some View {
        Text(verbatim: "+\(count)")
            .panelFont(size: Self.fontSize, weight: .bold, design: .rounded)
            .foregroundColor(.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color.black.opacity(0.45), in: Capsule())
            .help(Self.tooltip(count: count))
    }
}

// MARK: - Interaction layer (placed in .overlay for reliable hit testing)

struct GrassTapOverlay: View {
    let sessions: [SessionData]
    @Binding var hoveredSessionId: String?
    var handoffSessionId: String?
    var handoffProgress: CGFloat = 1
    var isHandoffCollapsing = false
    var onSelectSession: ((String) -> Void)?

    @Environment(\.panelScale) private var panelScale
    @Environment(\.islandPlacement) private var islandPlacement
    @Environment(\.islandNotchHeight) private var islandNotchHeight

    var body: some View {
        GeometryReader { geometry in
            // The same room the island draws its sprites in, so each target is the size of its sprite.
            let growthRoom = SpriteGrowthRoom(
                placement: islandPlacement,
                islandHeight: geometry.size.height,
                notchHeight: islandNotchHeight,
                spriteSize: SpriteLayout.size * SpriteLayout.spriteScale(panelScale: panelScale)
            )
            ZStack(alignment: .bottom) {
                Color.clear

                if !sessions.isEmpty {
                    ForEach(SpriteLayout.depthSorted(sessions)) { session in
                        if shouldAllowInteraction(for: session.id) {
                            SpriteTapTarget(
                                session: session,
                                xPosition: session.spriteXPosition,
                                yOffset: session.spriteYOffset,
                                totalWidth: geometry.size.width,
                                growth: growthRoom.scale(for: session),
                                hoveredSessionId: $hoveredSessionId,
                                onTap: { onSelectSession?(session.id) }
                            )
                        }
                    }
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .bottom)
        }
    }

    private func shouldAllowInteraction(for sessionId: String) -> Bool {
        guard sessionId == handoffSessionId else { return true }
        return SpriteHandoffVisuals.isInteractive(
            for: handoffProgress,
            isCollapsing: isHandoffCollapsing
        )
    }
}

// MARK: - Private views

private struct SpriteTapTarget: View {
    let session: SessionData
    let xPosition: CGFloat
    let yOffset: CGFloat
    let totalWidth: CGFloat
    var growth: CGFloat = 1
    @Binding var hoveredSessionId: String?
    var onTap: (() -> Void)?

    @Environment(\.panelScale) private var panelScale
    @State private var tapScale: CGFloat = 1.0

    var body: some View {
        let spriteSize = SpriteLayout.size * SpriteLayout.spriteScale(panelScale: panelScale) * growth
        return Button(action: handleTap) {
            Color.clear
                .frame(width: spriteSize, height: spriteSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(NoHighlightButtonStyle())
        .contextMenu {
            SessionColorMenu(session: session)
            SessionPetMenu(session: session)
        }
        .onHover { hovering in
            if hovering {
                hoveredSessionId = session.id
            } else if hoveredSessionId == session.id {
                hoveredSessionId = nil
            }
        }
        .scaleEffect(tapScale)
        .offset(x: SpriteLayout.xOffset(xPosition: xPosition, totalWidth: totalWidth), y: yOffset)
    }

    private func handleTap() {
        withAnimation(.spring(response: 0.2, dampingFraction: 0.5)) { tapScale = 1.15 }
        Task {
            try? await Task.sleep(for: .milliseconds(150))
            withAnimation(.spring(response: 0.2, dampingFraction: 0.7)) { tapScale = 1.0 }
        }
        onTap?()
    }
}

struct GrassSpriteMotion {
    let state: NotchiState
    let reduceMotion: Bool

    static let sobTrembleAmplitude: CGFloat = 0.3

    var bobAmplitude: CGFloat {
        guard !reduceMotion, state.bobAmplitude > 0 else { return 0 }
        return state.task == .working ? 1.5 : 1
    }

    var swayAmplitude: Double {
        guard !reduceMotion else { return 0 }
        return (state.task == .sleeping || state.task == .compacting) ? 0 : state.swayAmplitude
    }

    var trembleAmplitude: CGFloat {
        guard !reduceMotion, state.emotion == .sob else { return 0 }
        return Self.sobTrembleAmplitude
    }

    var isAnimating: Bool {
        bobAmplitude > 0 || swayAmplitude > 0 || trembleAmplitude > 0
    }

    var frameInterval: Double { 1.0 / 30 }

    var bobDuration: Double {
        state.task == .working ? 1.0 : state.bobDuration
    }
}

private struct GrassSpriteView: View {
    let state: NotchiState
    let sessionId: String
    let xPosition: CGFloat
    let yOffset: CGFloat
    let totalWidth: CGFloat
    var growth: CGFloat = 1
    var glowOpacity: Double = 0
    var hueRotation: Angle?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isAnimationPaused) private var isAnimationPaused
    @Environment(\.panelScale) private var panelScale
    @State private var mirroring = SpriteMirroring()

    private let swayDuration: Double = 2.0
    private let glowColor = Color(red: 0.4, green: 0.7, blue: 1.0)

    private func swayDegrees(at date: Date, amplitude: Double) -> Double {
        guard amplitude > 0 else { return 0 }
        let t = date.timeIntervalSinceReferenceDate
        let phase = (t / swayDuration).truncatingRemainder(dividingBy: 1.0)
        return sin(phase * .pi * 2) * amplitude
    }

    var body: some View {
        let motion = GrassSpriteMotion(state: state, reduceMotion: reduceMotion)
        let spriteSize = SpriteLayout.size * SpriteLayout.spriteScale(panelScale: panelScale)
        return TimelineView(.animation(minimumInterval: motion.frameInterval, paused: isAnimationPaused || !motion.isAnimating)) { timeline in
            let presentation = mirroring.spriteSheetPresentation(state: state, seed: sessionId, at: timeline.date)
            SpriteSheetView(
                spriteSheet: presentation.spriteSheetName,
                frameCount: state.frameCount,
                columns: state.columns,
                fps: state.animationFPS,
                animationStartDate: SpriteAnimationPhase.variedLoopAnchor(for: sessionId, spriteSheet: state.spriteSheetName),
                isMirrored: presentation.renderMirrored
            )
            .modifier(SpriteHueRotation(angle: hueRotation))
            .frame(width: spriteSize, height: spriteSize)
            .background(alignment: .bottom) {
                if glowOpacity > 0 {
                    Ellipse()
                        .fill(glowColor.opacity(glowOpacity))
                        .frame(
                            width: spriteSize * 0.85,
                            height: spriteSize * 0.25
                        )
                        .blur(radius: 8)
                        .offset(y: 4)
                }
            }
            .modifier(SpriteGrowthEffect(scale: growth))
            .rotationEffect(.degrees(swayDegrees(at: timeline.date, amplitude: motion.swayAmplitude)), anchor: .bottom)
            .offset(
                x: SpriteLayout.xOffset(xPosition: xPosition, totalWidth: totalWidth)
                    + trembleOffset(at: timeline.date, amplitude: motion.trembleAmplitude),
                y: yOffset + bobOffset(at: timeline.date, duration: motion.bobDuration, amplitude: motion.bobAmplitude)
            )
        }
        .spriteMirroring($mirroring, seed: sessionId, state: state)
    }
}
