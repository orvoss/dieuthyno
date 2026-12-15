import SwiftUI

/// Shared layout and corner-radius tokens across all orvios popovers, tiles, and panels.
public enum OrviosMetrics {
    public static let popoverWidth: CGFloat = 320
    public static let widePopoverWidth: CGFloat = 340
    public static let popoverPadding: CGFloat = 14
    public static let popoverSectionSpacing: CGFloat = 12

    public static let innerCornerRadius: CGFloat = 8
    public static let tileCornerRadius: CGFloat = 10
    public static let panelCornerRadius: CGFloat = 14
}

/// Shared surface fills and strokes for cohesive macOS translucent UI styling.
public enum OrviosSurface {
    public static let subtleFill = Color.primary.opacity(0.055)
    public static let elevatedFill = Color.primary.opacity(0.09)
    public static let hairlineStroke = Color.primary.opacity(0.12)

    public static func bannerFill(_ tint: Color) -> Color {
        tint.opacity(0.11)
    }

    public static func iconBadgeFill(_ tint: Color) -> Color {
        tint.opacity(0.16)
    }
}

/// Standardized subtle card container for popover sections and summary blocks.
public struct OrviosCard<Content: View>: View {
    private let horizontalPadding: CGFloat
    private let verticalPadding: CGFloat
    private let cornerRadius: CGFloat
    private let fill: Color
    private let content: Content

    public init(
        horizontalPadding: CGFloat = 10,
        verticalPadding: CGFloat = 8,
        cornerRadius: CGFloat = OrviosMetrics.innerCornerRadius,
        fill: Color = OrviosSurface.subtleFill,
        @ViewBuilder content: () -> Content
    ) {
        self.horizontalPadding = horizontalPadding
        self.verticalPadding = verticalPadding
        self.cornerRadius = cornerRadius
        self.fill = fill
        self.content = content()
    }

    public var body: some View {
        content
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(fill)
            )
    }
}

/// Standardized tinted status/alert banner for popover and settings callouts.
public struct OrviosBanner<Content: View>: View {
    private let tint: Color
    private let padding: CGFloat
    private let content: Content

    public init(
        tint: Color = .orange,
        padding: CGFloat = 10,
        @ViewBuilder content: () -> Content
    ) {
        self.tint = tint
        self.padding = padding
        self.content = content()
    }

    public var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: OrviosMetrics.innerCornerRadius, style: .continuous)
                    .fill(OrviosSurface.bannerFill(tint))
            )
    }
}
