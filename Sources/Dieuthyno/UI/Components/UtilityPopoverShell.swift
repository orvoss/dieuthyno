import SwiftUI

/// Standardized compact icon button used across popover headers, hub toolbars,
/// and settings rows with consistent hover feedback, active tinting, and optional loading spinner.
public struct DieuthynoIconButton: View {
    private let symbolName: String
    private let tooltip: String
    private let tint: Color?
    private let isActive: Bool
    private let isBusy: Bool
    private let isDisabled: Bool
    private let width: CGFloat
    private let height: CGFloat
    private let action: () -> Void

    @State private var isHovering = false

    public init(
        symbolName: String,
        tooltip: String,
        tint: Color? = nil,
        isActive: Bool = false,
        isBusy: Bool = false,
        isDisabled: Bool = false,
        width: CGFloat = 22,
        height: CGFloat = 22,
        action: @escaping () -> Void
    ) {
        self.symbolName = symbolName
        self.tooltip = tooltip
        self.tint = tint
        self.isActive = isActive
        self.isBusy = isBusy
        self.isDisabled = isDisabled
        self.width = width
        self.height = height
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Group {
                if isBusy {
                    ProgressView()
                        .controlSize(.small)
                        .scaleEffect(0.7)
                } else {
                    Image(systemName: symbolName)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(foregroundColor)
                }
            }
            .frame(width: width, height: height)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(backgroundColor)
            )
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isDisabled || isBusy)
        .onHover { isHovering = $0 }
        .help(tooltip)
    }

    private var foregroundColor: Color {
        if let tint {
            return tint
        }
        return (isHovering && !isDisabled) ? .primary : .secondary
    }

    private var backgroundColor: Color {
        if isActive, let tint {
            return tint.opacity((isHovering && !isDisabled) ? 0.22 : 0.14)
        }
        return (isHovering && !isDisabled) ? DieuthynoSurface.elevatedFill : DieuthynoSurface.subtleFill
    }
}

/// Label view matching `DieuthynoIconButton` chrome and hover feedback for `Menu` triggers.
public struct DieuthynoIconMenuLabel: View {
    private let symbolName: String
    private let width: CGFloat
    private let height: CGFloat
    private let showsBadgeDot: Bool
    private let badgeColor: Color

    @State private var isHovering = false

    public init(
        symbolName: String,
        width: CGFloat = 22,
        height: CGFloat = 22,
        showsBadgeDot: Bool = false,
        badgeColor: Color = .accentColor
    ) {
        self.symbolName = symbolName
        self.width = width
        self.height = height
        self.showsBadgeDot = showsBadgeDot
        self.badgeColor = badgeColor
    }

    public var body: some View {
        ZStack(alignment: .topTrailing) {
            Image(systemName: symbolName)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(isHovering ? Color.primary : Color.secondary)
                .frame(width: width, height: height)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isHovering ? DieuthynoSurface.elevatedFill : DieuthynoSurface.subtleFill)
                )

            if showsBadgeDot {
                Circle()
                    .fill(badgeColor)
                    .frame(width: 6, height: 6)
                    .offset(x: 1, y: -1)
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .onHover { isHovering = $0 }
    }
}

/// Standardized header row for utility popovers: 30x30 tinted icon badge, title, status subtitle,
/// optional trailing accessory (e.g. refresh button), and optional master enable toggle.
public struct UtilityPopoverHeader<Accessory: View>: View {
    private let title: String
    private let subtitle: String
    private let symbolName: String
    private let tint: Color
    private let isEnabled: Binding<Bool>?
    private let accessory: Accessory

    public init(
        title: String,
        subtitle: String,
        symbolName: String,
        tint: Color,
        isEnabled: Binding<Bool>? = nil,
        @ViewBuilder accessory: () -> Accessory
    ) {
        self.title = title
        self.subtitle = subtitle
        self.symbolName = symbolName
        self.tint = tint
        self.isEnabled = isEnabled
        self.accessory = accessory()
    }

    public var body: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: DieuthynoMetrics.innerCornerRadius, style: .continuous)
                    .fill(DieuthynoSurface.iconBadgeFill(tint))
                    .frame(width: 30, height: 30)
                Image(systemName: symbolName)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(tint)
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 6)

            accessory

            if let isEnabled {
                Toggle("", isOn: isEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }
        }
    }
}

public extension UtilityPopoverHeader where Accessory == EmptyView {
    init(
        title: String,
        subtitle: String,
        symbolName: String,
        tint: Color,
        isEnabled: Binding<Bool>? = nil
    ) {
        self.init(
            title: title,
            subtitle: subtitle,
            symbolName: symbolName,
            tint: tint,
            isEnabled: isEnabled
        ) {
            EmptyView()
        }
    }
}

/// Standardized footer row for utility popovers with an optional leading control and uniform "Settings…" link.
public struct UtilityPopoverFooter<Leading: View>: View {
    private let openSettings: () -> Void
    private let leading: Leading

    public init(
        openSettings: @escaping () -> Void,
        @ViewBuilder leading: () -> Leading
    ) {
        self.openSettings = openSettings
        self.leading = leading()
    }

    public var body: some View {
        HStack(spacing: 8) {
            leading
            Spacer(minLength: 8)
            Button("Settings…") {
                openSettings()
            }
            .buttonStyle(.link)
            .font(.system(size: 11.5))
        }
    }
}

public extension UtilityPopoverFooter where Leading == EmptyView {
    init(openSettings: @escaping () -> Void) {
        self.init(openSettings: openSettings) {
            EmptyView()
        }
    }
}

/// Unified popover shell enforcing consistent width, padding, header/body/footer dividers, and spacing.
public struct UtilityPopoverShell<HeaderAccessory: View, BodyContent: View, FooterLeading: View>: View {
    private let title: String
    private let subtitle: String
    private let symbolName: String
    private let tint: Color
    private let isEnabled: Binding<Bool>?
    private let width: CGFloat
    private let spacing: CGFloat
    private let openSettings: () -> Void
    private let headerAccessory: HeaderAccessory
    private let content: BodyContent
    private let footerLeading: FooterLeading

    public init(
        title: String,
        subtitle: String,
        symbolName: String,
        tint: Color,
        isEnabled: Binding<Bool>? = nil,
        width: CGFloat = DieuthynoMetrics.popoverWidth,
        spacing: CGFloat = DieuthynoMetrics.popoverSectionSpacing,
        openSettings: @escaping () -> Void,
        @ViewBuilder headerAccessory: () -> HeaderAccessory,
        @ViewBuilder content: () -> BodyContent,
        @ViewBuilder footerLeading: () -> FooterLeading
    ) {
        self.title = title
        self.subtitle = subtitle
        self.symbolName = symbolName
        self.tint = tint
        self.isEnabled = isEnabled
        self.width = width
        self.spacing = spacing
        self.openSettings = openSettings
        self.headerAccessory = headerAccessory()
        self.content = content()
        self.footerLeading = footerLeading()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            UtilityPopoverHeader(
                title: title,
                subtitle: subtitle,
                symbolName: symbolName,
                tint: tint,
                isEnabled: isEnabled
            ) {
                headerAccessory
            }

            Divider()
                .opacity(0.6)

            content

            Divider()
                .opacity(0.6)

            UtilityPopoverFooter(openSettings: openSettings) {
                footerLeading
            }
        }
        .padding(DieuthynoMetrics.popoverPadding)
        .frame(width: width)
    }
}

public extension UtilityPopoverShell where HeaderAccessory == EmptyView, FooterLeading == EmptyView {
    init(
        title: String,
        subtitle: String,
        symbolName: String,
        tint: Color,
        isEnabled: Binding<Bool>? = nil,
        width: CGFloat = DieuthynoMetrics.popoverWidth,
        spacing: CGFloat = DieuthynoMetrics.popoverSectionSpacing,
        openSettings: @escaping () -> Void,
        @ViewBuilder content: () -> BodyContent
    ) {
        self.init(
            title: title,
            subtitle: subtitle,
            symbolName: symbolName,
            tint: tint,
            isEnabled: isEnabled,
            width: width,
            spacing: spacing,
            openSettings: openSettings,
            headerAccessory: { EmptyView() },
            content: content,
            footerLeading: { EmptyView() }
        )
    }
}

public extension UtilityPopoverShell where HeaderAccessory == EmptyView {
    init(
        title: String,
        subtitle: String,
        symbolName: String,
        tint: Color,
        isEnabled: Binding<Bool>? = nil,
        width: CGFloat = DieuthynoMetrics.popoverWidth,
        spacing: CGFloat = DieuthynoMetrics.popoverSectionSpacing,
        openSettings: @escaping () -> Void,
        @ViewBuilder content: () -> BodyContent,
        @ViewBuilder footerLeading: () -> FooterLeading
    ) {
        self.init(
            title: title,
            subtitle: subtitle,
            symbolName: symbolName,
            tint: tint,
            isEnabled: isEnabled,
            width: width,
            spacing: spacing,
            openSettings: openSettings,
            headerAccessory: { EmptyView() },
            content: content,
            footerLeading: footerLeading
        )
    }
}

public extension UtilityPopoverShell where FooterLeading == EmptyView {
    init(
        title: String,
        subtitle: String,
        symbolName: String,
        tint: Color,
        isEnabled: Binding<Bool>? = nil,
        width: CGFloat = DieuthynoMetrics.popoverWidth,
        spacing: CGFloat = DieuthynoMetrics.popoverSectionSpacing,
        openSettings: @escaping () -> Void,
        @ViewBuilder headerAccessory: () -> HeaderAccessory,
        @ViewBuilder content: () -> BodyContent
    ) {
        self.init(
            title: title,
            subtitle: subtitle,
            symbolName: symbolName,
            tint: tint,
            isEnabled: isEnabled,
            width: width,
            spacing: spacing,
            openSettings: openSettings,
            headerAccessory: headerAccessory,
            content: content,
            footerLeading: { EmptyView() }
        )
    }
}
