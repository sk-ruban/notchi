import SwiftUI

struct UsageBarView: View {
    let usage: QuotaPeriod?
    let hasUnlimitedCredits: Bool
    let unlimitedLabel: String
    let isUsingExtraUsage: Bool
    let isFastMode: Bool
    let isLoading: Bool
    let error: String?
    let statusMessage: String?
    let isStale: Bool
    let recoveryAction: ClaudeUsageRecoveryAction
    let label: String
    var resetLabelPrefix: String?
    var compact: Bool = false
    var isEnabled: Bool = AppSettings.isUsageEnabled
    var onConnect: (() -> Void)?
    var onRetry: (() -> Void)?
    var onReload: (() -> Void)?
    var onOpenDetail: (() -> Void)?

    private static let reloadButtonFadeDuration = 0.15

    @State private var isPulsing = false
    @State private var isHovering = false

    init(
        usage: QuotaPeriod?,
        hasUnlimitedCredits: Bool = false,
        unlimitedLabel: String = String(localized: "No spending cap"),
        isUsingExtraUsage: Bool = false,
        isFastMode: Bool = false,
        isLoading: Bool,
        error: String?,
        statusMessage: String?,
        isStale: Bool,
        recoveryAction: ClaudeUsageRecoveryAction,
        label: String = String(localized: "Claude Usage"),
        resetLabelPrefix: String? = nil,
        compact: Bool = false,
        isEnabled: Bool = AppSettings.isUsageEnabled,
        onConnect: (() -> Void)? = nil,
        onRetry: (() -> Void)? = nil,
        onReload: (() -> Void)? = nil,
        onOpenDetail: (() -> Void)? = nil
    ) {
        self.usage = usage
        self.hasUnlimitedCredits = hasUnlimitedCredits
        self.unlimitedLabel = unlimitedLabel
        self.isUsingExtraUsage = isUsingExtraUsage
        self.isFastMode = isFastMode
        self.isLoading = isLoading
        self.error = error
        self.statusMessage = statusMessage
        self.isStale = isStale
        self.recoveryAction = recoveryAction
        self.label = label
        self.resetLabelPrefix = resetLabelPrefix
        self.compact = compact
        self.isEnabled = isEnabled
        self.onConnect = onConnect
        self.onRetry = onRetry
        self.onReload = onReload
        self.onOpenDetail = onOpenDetail
    }

    var showsUnlimitedCredits: Bool {
        hasUnlimitedCredits && usage == nil
    }

    var unlimitedCreditsColor: Color {
        isStale ? TerminalColors.dimmedText : TerminalColors.secondaryText
    }

    var shouldShowRecoveryButton: Bool {
        switch recoveryAction {
        case .retry, .reconnect:
            return true
        case .waitForClaudeCode, .none:
            return false
        }
    }

    /// Takes the recovery button's place while nothing is wrong: usage that loads fine can still be
    /// another login's, and only the user knows they switched. Shown on hover, since a switch is rare.
    var isReloadAvailable: Bool {
        onReload != nil && recoveryAction == .none
    }

    var recoveryActionLabel: String {
        switch recoveryAction {
        case .retry:
            return String(localized: "Retry")
        case .reconnect:
            return String(localized: "Reconnect")
        case .waitForClaudeCode:
            return String(localized: "Open Claude Code")
        case .none:
            return ""
        }
    }

    func performRecoveryAction() {
        switch recoveryAction {
        case .retry:
            onRetry?()
        case .reconnect, .waitForClaudeCode:
            onConnect?()
        case .none:
            break
        }
    }

    private var effectivePercentage: Int {
        guard let usage, !usage.isExpired else { return 0 }
        return usage.usagePercentage
    }

    var barFillPercentage: Int {
        min(max(effectivePercentage, 0), 100)
    }

    private var usageColor: Color {
        guard usage != nil else { return TerminalColors.dimmedText }
        if isStale { return TerminalColors.dimmedText }
        return TerminalColors.usageColor(forPercentUsed: effectivePercentage)
    }

    var pace: UsagePace? {
        guard let usage, !isStale else { return nil }
        return UsagePace(usage: usage)
    }

    var shouldShowExtraUsageIndicator: Bool {
        usage != nil && isUsingExtraUsage && !isStale
    }

    var shouldShowFastModeIndicator: Bool {
        usage != nil && isFastMode && !isStale
    }

    var shouldShowConnectPlaceholder: Bool {
        !isEnabled
            && !hasUnlimitedCredits
            && usage == nil
            && !isLoading
            && error == nil
            && statusMessage == nil
            && !isStale
            && recoveryAction == .none
    }

    func resetLabelText(for resetTime: String) -> String {
        if let resetLabelPrefix {
            return String(localized: "\(resetLabelPrefix) resets in \(resetTime)")
        }
        return String(localized: "Resets in \(resetTime)")
    }

    var body: some View {
        if shouldShowConnectPlaceholder {
            Button(action: { onConnect?() }) {
                HStack(spacing: 4) {
                    Image(systemName: "lock.shield")
                        .panelFont(size: 10)
                    Text("Tap to show Claude usage")
                        .panelFont(size: 11, weight: .medium)
                }
                .foregroundColor(TerminalColors.dimmedText)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
            .padding(.top, 3)
            .padding(.leading, 2)
            .padding(.bottom, -7)
        } else {
            connectedView
        }
    }

    private var connectedView: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                if let error, usage == nil {
                    Text(error)
                        .panelFont(size: 11, weight: .medium)
                        .foregroundColor(TerminalColors.red.opacity(0.8))
                } else if showsUnlimitedCredits {
                    Text(unlimitedLabel)
                        .panelFont(size: 11, weight: .medium)
                        .foregroundColor(unlimitedCreditsColor)
                        .lineLimit(1)
                } else if let usage, let resetTime = usage.formattedResetTime {
                    HStack(alignment: .center, spacing: 4) {
                        Text(resetLabelText(for: resetTime))
                            .panelFont(size: 11, weight: .medium)
                            .foregroundColor(TerminalColors.secondaryText)
                            .lineLimit(1)
                        if let runOutTime = pace?.formattedRunOutTime {
                            Text("• \(String(localized: "Out in \(runOutTime)"))")
                                .panelFont(size: 11, weight: .medium)
                                .foregroundColor(TerminalColors.amber)
                                .lineLimit(1)
                                .layoutPriority(1)
                        }
                        if let statusMessage {
                            Text("• \(statusMessage)")
                                .panelFont(size: 10)
                                .foregroundColor(Color.white.opacity(0.35))
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                    }
                } else if let statusMessage, usage != nil {
                    Text(statusMessage)
                        .panelFont(size: 10)
                        .foregroundColor(TerminalColors.dimmedText)
                } else {
                    Text(label)
                        .panelFont(size: 11, weight: .medium)
                        .foregroundColor(TerminalColors.secondaryText)
                }
                Spacer()
                if isLoading {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    HStack(alignment: .center, spacing: 6) {
                        if shouldShowFastModeIndicator {
                            Text("Fast")
                                .panelFont(size: 10, weight: .medium)
                                .foregroundColor(TerminalColors.amber)
                                .lineLimit(1)
                        }
                        if shouldShowExtraUsageIndicator {
                            Text("Extra Usage")
                                .panelFont(size: 10, weight: .medium)
                                .foregroundColor(TerminalColors.red.opacity(0.85))
                                .lineLimit(1)
                        }
                        if onOpenDetail != nil {
                            Image(systemName: "chart.bar.xaxis")
                                .panelFont(size: 10, weight: .medium)
                                .foregroundColor(TerminalColors.secondaryText)
                        }
                        if usage != nil {
                            Text("\(effectivePercentage)%")
                                .panelFont(size: 11, weight: .semibold, design: .monospaced)
                                .foregroundColor(usageColor)
                        }
                        if shouldShowRecoveryButton {
                            recoveryButton
                        } else if isReloadAvailable && isHovering {
                            reloadButton
                                .transition(.opacity)
                        }
                    }
                    .padding(.bottom, 1)
                }
            }

            if !showsUnlimitedCredits {
                progressBar
            }
        }
        .padding(.top, compact ? 0 : 5)
        .contentShape(Rectangle())
        .onTapGesture { onOpenDetail?() }
        .onHover { hovering in
            withAnimation(.easeInOut(duration: Self.reloadButtonFadeDuration)) { isHovering = hovering }
        }
        // The button only appears on hover, so keyboard and VoiceOver users reach reload from here.
        .accessibilityActions {
            if isReloadAvailable {
                Button(String(localized: "Reload usage")) { onReload?() }
            }
        }
    }

    private var recoveryButton: some View {
        Button(action: performRecoveryAction) {
            Image(systemName: "arrow.clockwise")
                .panelFont(size: 11, weight: .semibold)
                .foregroundColor(isStale ? TerminalColors.secondaryText : TerminalColors.red.opacity(0.8))
                .opacity(isPulsing ? 0.8 : 1.0)
                .offset(y: -1)
                .animation(.easeInOut(duration: 1.4).repeatForever(autoreverses: true), value: isPulsing)
        }
        .buttonStyle(RecoveryButtonStyle())
        .help(recoveryActionLabel)
        .accessibilityLabel(recoveryActionLabel)
        .onAppear { isPulsing = true }
    }

    private var reloadButton: some View {
        Button(action: { onReload?() }) {
            Image(systemName: "arrow.clockwise")
                .panelFont(size: 10, weight: .medium)
                .foregroundColor(TerminalColors.secondaryText)
                .offset(y: -1)
        }
        .buttonStyle(RecoveryButtonStyle())
        .help(String(localized: "Reload usage"))
        .accessibilityLabel(String(localized: "Reload usage"))
    }

    private var progressBar: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(TerminalColors.subtleBackground)

                if usage != nil {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(usageColor)
                        .frame(width: geometry.size.width * Double(barFillPercentage) / 100)
                }
            }
        }
        .frame(height: 4)
    }

}

private struct RecoveryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.8 : 1.0)
            .animation(.spring(response: 0.28, dampingFraction: 0.45), value: configuration.isPressed)
            .onChange(of: configuration.isPressed) { _, pressed in
                if pressed {
                    HapticService.shared.playButtonPress()
                }
            }
    }
}
