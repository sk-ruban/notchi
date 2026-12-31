import SwiftUI

struct SettingsAppearanceView: View {
    @AppStorage(AppSettings.showSpriteWhenIdleKey) private var showSpriteWhenIdle = true
    @AppStorage(AppSettings.hideInFullScreenKey) private var hideInFullScreen = false
    @AppStorage(AppSettings.showGrassIslandKey) private var showGrassIsland = true
    @AppStorage(AppSettings.showGitBranchAndPullRequestKey) private var showGitBranchAndPullRequest = true

    var body: some View {
        ScrollView {
            settings
        }
        .scrollIndicators(.never)
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: SettingsLayout.sectionSpacing) {
            IslandBackgroundSettingsView()

            AppIconSettingsView()

            Divider().background(Color.white.opacity(0.08))

            PanelSizeSettingsView()

            MainUsageBarSettingsView()

            Divider().background(Color.white.opacity(0.08))

            Button(action: { showSpriteWhenIdle.toggle() }) {
                SettingsRowView(icon: "pip.exit", title: "Show Sprite When Idle") {
                    ToggleSwitch(isOn: showSpriteWhenIdle)
                }
            }
            .buttonStyle(.plain)

            Button(action: { hideInFullScreen.toggle() }) {
                SettingsRowView(icon: "arrow.up.left.and.arrow.down.right", title: "Hide in Full Screen") {
                    ToggleSwitch(isOn: hideInFullScreen)
                }
            }
            .buttonStyle(.plain)

            Button(action: { showGrassIsland.toggle() }) {
                SettingsRowView(icon: "leaf", title: "Show Island") {
                    ToggleSwitch(isOn: showGrassIsland)
                }
            }
            .buttonStyle(.plain)

            Button(action: { showGitBranchAndPullRequest.toggle() }) {
                SettingsRowView(icon: "arrow.triangle.branch", title: "Show Git Branch & PR") {
                    ToggleSwitch(isOn: showGitBranchAndPullRequest)
                }
            }
            .buttonStyle(.plain)

            Divider().background(Color.white.opacity(0.08))

            NotchLayoutSettingsView()
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .padding(.bottom, SettingsLayout.panelHorizontalPadding)
    }
}

private struct PanelSizeSettingsView: View {
    @AppStorage(AppSettings.expandedPanelScaleKey) private var scaleRaw = ExpandedPanelScale.automatic.rawValue
    @State private var isExpanded = false

    private var scale: ExpandedPanelScale { ExpandedPanelScale(rawValue: scaleRaw) ?? .automatic }

    private func resolvedName(for option: ExpandedPanelScale) -> String {
        option.resolved(visibleScreenHeight: NotchPanelManager.shared.visibleScreenHeight).displayName
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsPickerHeader(
                icon: "arrow.up.left.and.arrow.down.right",
                title: "Panel Size",
                value: scale.displayName,
                isExpanded: isExpanded
            ) {
                isExpanded.toggle()
            }

            if isExpanded {
                SettingsPicker(rowCount: ExpandedPanelScale.allCases.count) {
                    ForEach(ExpandedPanelScale.allCases) { option in
                        SettingsPickerOption(
                            title: option.displayName,
                            isSelected: scale == option,
                            hint: option == .automatic ? resolvedName(for: option) : nil
                        ) {
                            AppSettings.expandedPanelScale = option
                            isExpanded = false
                        }
                    }
                }
            }
        }
        .animation(.spring(response: 0.3), value: isExpanded)
    }
}

private struct MainUsageBarSettingsView: View {
    @AppStorage(AppSettings.mainUsageBarPeriodKey) private var periodRaw = MainUsageBarPeriod.session.rawValue
    @State private var isExpanded = false

    private var period: MainUsageBarPeriod { AppSettings.mainUsageBarPeriod(fromRaw: periodRaw) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsPickerHeader(
                icon: "chart.bar.xaxis",
                title: "Main Usage Bar",
                value: period.displayName,
                isExpanded: isExpanded
            ) {
                isExpanded.toggle()
            }

            if isExpanded {
                SettingsPicker(rowCount: MainUsageBarPeriod.allCases.count) {
                    ForEach(MainUsageBarPeriod.allCases) { option in
                        SettingsPickerOption(title: option.displayName, isSelected: period == option) {
                            AppSettings.mainUsageBarPeriod = option
                            isExpanded = false
                        }
                    }
                }
            }
        }
        .animation(.spring(response: 0.3), value: isExpanded)
    }
}

private struct NotchLayoutSettingsView: View {
    private enum Side { case left, right }

    @AppStorage(AppSettings.notchLeftContentKey) private var leftRaw = NotchSlotContent.ring.rawValue
    @AppStorage(AppSettings.notchRightContentKey) private var rightRaw = NotchSlotContent.latest.rawValue
    @State private var isLeftExpanded = false
    @State private var isRightExpanded = false

    private var left: NotchSlotContent { NotchSlotContent(rawValue: leftRaw) ?? .ring }
    private var right: NotchSlotContent { NotchSlotContent(rawValue: rightRaw) ?? .latest }

    var body: some View {
        VStack(alignment: .leading, spacing: SettingsLayout.sectionSpacing) {
            sideRow(.left, icon: "rectangle.lefthalf.filled", title: "Notch Left", isExpanded: $isLeftExpanded)
            sideRow(.right, icon: "rectangle.righthalf.filled", title: "Notch Right", isExpanded: $isRightExpanded)
        }
        .animation(.spring(response: 0.3), value: isLeftExpanded)
        .animation(.spring(response: 0.3), value: isRightExpanded)
    }

    @ViewBuilder
    private func sideRow(_ side: Side, icon: String, title: LocalizedStringKey, isExpanded: Binding<Bool>) -> some View {
        let selection = side == .left ? left : right
        VStack(alignment: .leading, spacing: 0) {
            SettingsPickerHeader(
                icon: icon,
                title: title,
                value: selection.displayName,
                isExpanded: isExpanded.wrappedValue
            ) {
                isExpanded.wrappedValue.toggle()
            }

            if isExpanded.wrappedValue {
                picker(side)
            }
        }
    }

    private func picker(_ side: Side) -> some View {
        SettingsPicker(rowCount: NotchSlotContent.allCases.count) {
            ForEach(NotchSlotContent.allCases) { option in
                optionRow(side, option: option)
            }
        }
    }

    private func optionRow(_ side: Side, option: NotchSlotContent) -> some View {
        let selection = side == .left ? left : right
        let other = side == .left ? right : left
        let isSelected = selection == option
        return SettingsPickerOption(
            title: option.displayName,
            isSelected: isSelected,
            hint: pickHint(option: option, isSelected: isSelected, other: other)
        ) {
            select(option, for: side)
        }
    }

    private func pickHint(option: NotchSlotContent, isSelected: Bool, other: NotchSlotContent) -> String? {
        guard !isSelected else { return nil }
        if option == other, other != .nothing { return String(localized: "Swap") }
        if NotchSlotContent.conflict(option, other) { return String(localized: "Replace") }
        return nil
    }

    private func select(_ option: NotchSlotContent, for side: Side) {
        switch side {
        case .left:
            AppSettings.notchLeftContent = option
            isLeftExpanded = false
        case .right:
            AppSettings.notchRightContent = option
            isRightExpanded = false
        }
    }

}

private struct IslandBackgroundSettingsView: View {
    @AppStorage(AppSettings.islandBackgroundKey) private var backgroundRaw = IslandBackground.grassland.rawValue

    private var selection: IslandBackground { IslandBackground.resolve(backgroundRaw) }

    var body: some View {
        VStack(alignment: .leading, spacing: SettingsLayout.pickerInset) {
            SettingsRowView(icon: "photo", title: "Island Background") {
                if selection == .automatic {
                    Text("Cycles every 30 min")
                        .panelFont(size: 11)
                        .foregroundColor(TerminalColors.secondaryText)
                        .lineLimit(1)
                }
            }

            HStack(spacing: 8) {
                ForEach(IslandBackground.allCases) { option in
                    SettingsPictureButton(
                        name: option.displayName,
                        isSelected: selection == option,
                        action: { AppSettings.islandBackground = option }
                    ) {
                        preview(for: option)
                            .frame(height: 48)
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                            .padding(6)
                            .frame(maxWidth: .infinity)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
    }

    @ViewBuilder
    private func preview(for option: IslandBackground) -> some View {
        if option == .automatic {
            HStack(spacing: 0) {
                ForEach(IslandBackground.terrains) { terrain in
                    IslandBackgroundView(background: terrain)
                }
            }
            .overlay {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(5)
                    .background(.black.opacity(0.55), in: Circle())
            }
        } else {
            IslandBackgroundView(background: option)
        }
    }
}

private struct AppIconSettingsView: View {
    private static let iconSize: CGFloat = 38
    private static let iconSpacing: CGFloat = 6

    @AppStorage(AppSettings.appIconKey) private var iconRaw = AppIcon.builtIn.rawValue
    @State private var couldNotChange = false

    private var selection: AppIcon { AppIcon.resolve(iconRaw) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsRowView(icon: "app.dashed", title: "App Icon") {
                HStack(spacing: Self.iconSpacing) {
                    ForEach(AppIcon.allCases) { option in
                        SettingsPictureButton(
                            name: option.displayName,
                            isSelected: selection == option,
                            action: { select(option) }
                        ) {
                            // An icon set only loads through AppKit; SwiftUI finds nothing by that name.
                            Image(nsImage: NSImage(named: option.assetName) ?? NSImage())
                                .resizable()
                                .interpolation(.high)
                                .frame(width: Self.iconSize, height: Self.iconSize)
                        }
                    }
                }
            }

            if couldNotChange {
                SettingsProblemText(text: String(
                    localized: "Notchi can't change its icon here. Move it to your Applications folder to fix it."
                ))
            }
        }
    }

    private func select(_ icon: AppIcon) {
        AppSettings.appIcon = icon
        Task { couldNotChange = await !AppIconService.shared.apply(icon) }
    }
}

/// One of the pictures in a row to choose from, outlined while it's the chosen one.
private struct SettingsPictureButton<Picture: View>: View {
    private static var cornerRadius: CGFloat { 8 }

    let name: String
    let isSelected: Bool
    let action: () -> Void
    @ViewBuilder let picture: () -> Picture

    var body: some View {
        Button(action: action) {
            picture()
                .background(TerminalColors.subtleBackground)
                .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius))
                .overlay {
                    RoundedRectangle(cornerRadius: Self.cornerRadius)
                        .stroke(isSelected ? TerminalColors.green : .clear, lineWidth: 1)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(NoHighlightButtonStyle())
        .help(name)
        .accessibilityLabel(name)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
