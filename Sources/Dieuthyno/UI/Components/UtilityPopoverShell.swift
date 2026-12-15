import SwiftUI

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
