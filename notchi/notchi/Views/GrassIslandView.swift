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

/// Places each session's subagents as minis around its sprite.
enum SubagentLayout {
    static let scale: CGFloat = 0.5
    static let visibleLimit = 3
    /// Minis stand slightly in front of their parent.
    static let forwardOffset: CGFloat = 3

    // All in full-size sprite widths.
    /// Distances from the parent's center, in order of preference; positive ones point at the island's middle.
    private static let slots: [CGFloat] = [0.6, -0.6, 1.1, -1.1, 1.6, -1.6]
    private static let clearanceFromSprites: CGFloat = 0.55
    private static let clearanceFromMinis: CGFloat = 0.45

    /// Each session's mini positions relative to its own sprite. Minis take spots clear of every
    /// other sprite and mini first, and only overlap one when the island is too crowded.
    static func xOffsets(
        for sessions: [(xPosition: CGFloat, subagentCount: Int)],
        spriteSize: CGFloat,
        islandWidth: CGFloat,
        hiddenEdgeWidth: CGFloat
    ) -> [[CGFloat]] {
        let middle = islandWidth / 2
        let edgeInset = hiddenEdgeWidth + spriteSize * scale / 2
        let sprites = sessions.map { middle + SpriteLayout.xOffset(xPosition: $0.xPosition, totalWidth: islandWidth) }
        var minis: [CGFloat] = []

        return zip(sessions, sprites).map { session, parent in
            let towardMiddle: CGFloat = parent < middle ? 1 : -1
            let spots = slots
                .map { parent + $0 * towardMiddle * spriteSize }
                .filter { (edgeInset...(islandWidth - edgeInset)).contains($0) }
            let isClear = { (spot: CGFloat) in
                sprites.allSatisfy { abs($0 - spot) >= clearanceFromSprites * spriteSize }
                    && minis.allSatisfy { abs($0 - spot) >= clearanceFromMinis * spriteSize }
            }
            let placed = (spots.filter(isClear) + spots.filter { !isClear($0) })
                .prefix(min(session.subagentCount, visibleLimit))
            minis += placed
            return placed.map { $0 - parent }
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

    let sessions: [SessionData]
    /// T3 Code delegates by the session of the chat that started them, shown as minis beside it.
    var delegatesBySession: [String: [SessionData]] = [:]
    var selectedSessionId: String?
    var hoveredSessionId: String?
    var handoffSessionId: String?
    var handoffProgress: CGFloat = 1
    var isHandoffCollapsing = false

    @Environment(\.panelScale) private var panelScale

    var body: some View {
        let spriteSize = SpriteLayout.size * SpriteLayout.spriteScale(panelScale: panelScale)
        GeometryReader { geometry in
            ZStack(alignment: .bottom) {
                IslandBackgroundView(background: IslandBackground.resolve(backgroundRaw))
                    .frame(width: geometry.size.width, height: geometry.size.height)

                if !sessions.isEmpty {
                    let sorted = SpriteLayout.depthSorted(sessions)
                    ForEach(sorted) { session in
                        GrassSpriteView(
                            state: session.state,
                            seed: session.id,
                            size: spriteSize,
                            glowOpacity: glowOpacity(for: session.id)
                        )
                        .offset(
                            x: SpriteLayout.xOffset(xPosition: session.spriteXPosition, totalWidth: geometry.size.width),
                            y: session.spriteYOffset
                        )
                        .opacity(spriteOpacity(for: session.id))
                        .blur(radius: spriteBlur(for: session.id))
                    }

                    // Above every full-size sprite, so a neighbor never hides a mini.
                    let minis = sorted.map { IslandMini.minis(of: $0, delegates: delegatesBySession[$0.id] ?? []) }
                    let miniOffsets = miniOffsets(for: sorted, miniCounts: minis.map(\.count), spriteSize: spriteSize)
                    ForEach(Array(zip(sorted, zip(minis, miniOffsets))), id: \.0.id) { session, placed in
                        MiniSprites(minis: placed.0, xOffsets: placed.1, size: spriteSize * SubagentLayout.scale)
                            .offset(
                                x: SpriteLayout.xOffset(xPosition: session.spriteXPosition, totalWidth: geometry.size.width),
                                y: session.spriteYOffset + SubagentLayout.forwardOffset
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
                        spriteSize: SpriteLayout.size * SpriteLayout.spriteScale(panelScale: panelScale),
                        labelHeight: SpriteNameLabelPosition.labelHeight(panelScale: panelScale)
                    )
                    SpriteNameLabel(name: Self.hoverLabel(for: hovered), position: position)
                        .transition(.opacity)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .bottom)
        }
        .clipped()
        .allowsHitTesting(false)
    }

    private func miniOffsets(for sessions: [SessionData], miniCounts: [Int], spriteSize: CGFloat) -> [[CGFloat]] {
        SubagentLayout.xOffsets(
            for: zip(sessions, miniCounts).map { ($0.spriteXPosition, $1) },
            spriteSize: spriteSize,
            // The open panel's width, so minis don't change places while the panel animates open.
            islandWidth: NotchConstants.expandedPanelContentWidth * panelScale + NotchConstants.expandedPanelHorizontalPadding,
            // The island runs under the panel's side padding, which the notch shape cuts off.
            hiddenEdgeWidth: NotchConstants.expandedPanelHorizontalPadding / 2
        )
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

    static func tooltip(count: Int, bundle: Bundle = .main) -> String {
        String(localized: "+\(count) sessions", bundle: bundle)
    }

    var body: some View {
        IslandCountBadge(count: count, fontSize: 10)
            .help(Self.tooltip(count: count))
    }
}

private struct IslandCountBadge: View {
    let count: Int
    let fontSize: CGFloat

    var body: some View {
        Text(verbatim: "+\(count)")
            .panelFont(size: fontSize, weight: .bold, design: .rounded)
            .foregroundColor(.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color.black.opacity(0.45), in: Capsule())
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

    var body: some View {
        GeometryReader { geometry in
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
    @Binding var hoveredSessionId: String?
    var onTap: (() -> Void)?

    @Environment(\.panelScale) private var panelScale
    @State private var tapScale: CGFloat = 1.0

    var body: some View {
        let spriteSize = SpriteLayout.size * SpriteLayout.spriteScale(panelScale: panelScale)
        return Button(action: handleTap) {
            Color.clear
                .frame(width: spriteSize, height: spriteSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(NoHighlightButtonStyle())
        .contextMenu {
            SessionColorMenu(session: session)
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

/// A mini beside a session's sprite: one of its subagents, or a T3 Code delegate it started.
struct IslandMini: Identifiable {
    let id: String
    let state: NotchiState

    /// A delegate has no full-size sprite of its own, so its subagents stand beside the chat too.
    static func minis(of session: SessionData, delegates: [SessionData]) -> [IslandMini] {
        subagentMinis(of: session) + delegates.flatMap { delegate in
            [IslandMini(id: delegate.id, state: delegate.state)] + subagentMinis(of: delegate)
        }
    }

    private static func subagentMinis(of session: SessionData) -> [IslandMini] {
        session.activeSubagents.map { subagent in
            IslandMini(
                id: subagent.id,
                state: NotchiState(task: subagent.displayedTask, spriteFamily: session.provider.spriteFamily)
            )
        }
    }
}

/// A session's minis, positioned relative to its sprite.
private struct MiniSprites: View {
    let minis: [IslandMini]
    let xOffsets: [CGFloat]
    let size: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let badgeFontSize: CGFloat = 8
    private static let animation = Animation.spring(response: 0.4, dampingFraction: 0.75)

    var body: some View {
        let hiddenCount = minis.count - xOffsets.count

        ZStack(alignment: .bottom) {
            ForEach(Array(zip(minis, xOffsets)), id: \.0.id) { mini, xOffset in
                GrassSpriteView(
                    state: mini.state,
                    seed: mini.id,
                    size: size
                )
                .offset(x: xOffset)
                // Scaling around the shared base makes a mini emerge from its parent and return to it.
                .transition(reduceMotion ? .opacity : .scale(scale: 0.1, anchor: .bottom).combined(with: .opacity))
            }

            if hiddenCount > 0, let lastOffset = xOffsets.last {
                IslandCountBadge(count: hiddenCount, fontSize: Self.badgeFontSize)
                    .fixedSize()
                    .offset(x: lastOffset, y: -size)
                    .transition(.opacity)
            }
        }
        .animation(Self.animation, value: minis.map(\.id))
        .animation(Self.animation, value: xOffsets)
    }
}

private struct GrassSpriteView: View {
    let state: NotchiState
    let seed: String
    let size: CGFloat
    var glowOpacity: Double = 0
    var hueRotation: Angle?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isAnimationPaused) private var isAnimationPaused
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
        return TimelineView(.animation(minimumInterval: motion.frameInterval, paused: isAnimationPaused || !motion.isAnimating)) { timeline in
            let presentation = mirroring.spriteSheetPresentation(state: state, seed: seed, at: timeline.date)
            SpriteSheetView(
                spriteSheet: presentation.spriteSheetName,
                frameCount: state.frameCount,
                columns: state.columns,
                fps: state.animationFPS,
                animationStartDate: SpriteAnimationPhase.variedLoopAnchor(for: seed, spriteSheet: state.spriteSheetName),
                isMirrored: presentation.renderMirrored
            )
            .frame(width: size, height: size)
            .background(alignment: .bottom) {
                if glowOpacity > 0 {
                    Ellipse()
                        .fill(glowColor.opacity(glowOpacity))
                        .frame(
                            width: size * 0.85,
                            height: size * 0.25
                        )
                        .blur(radius: 8)
                        .offset(y: 4)
                }
            }
            .rotationEffect(.degrees(swayDegrees(at: timeline.date, amplitude: motion.swayAmplitude)), anchor: .bottom)
            .offset(
                x: trembleOffset(at: timeline.date, amplitude: motion.trembleAmplitude),
                y: bobOffset(at: timeline.date, duration: motion.bobDuration, amplitude: motion.bobAmplitude)
            )
        }
        .spriteMirroring($mirroring, seed: seed, state: state)
    }
}
