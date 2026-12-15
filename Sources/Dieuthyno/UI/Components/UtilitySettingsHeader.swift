import SwiftUI

/// Standardized 38x38 hero icon header section used at the top of every utility Settings view.
public struct UtilitySettingsHeader<ExtraRows: View>: View {
    private let title: String
    private let subtitle: String
    private let symbolName: String
    private let tint: Color
    private let isEnabled: Binding<Bool>?
    private let extraRows: ExtraRows

    public init(
        title: String,
        subtitle: String,
        symbolName: String,
        tint: Color,
        isEnabled: Binding<Bool>? = nil,
        @ViewBuilder extraRows: () -> ExtraRows
    ) {
        self.title = title
        self.subtitle = subtitle
        self.symbolName = symbolName
        self.tint = tint
        self.isEnabled = isEnabled
        self.extraRows = extraRows()
    }

    public var body: some View {
        Section {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: DieuthynoMetrics.tileCornerRadius, style: .continuous)
                        .fill(DieuthynoSurface.iconBadgeFill(tint))
                        .frame(width: 38, height: 38)
                    Image(systemName: symbolName)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(tint)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.headline)
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if let isEnabled {
                    Toggle("Enabled", isOn: isEnabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                }
            }
            .padding(.vertical, 2)

            extraRows
        }
    }
}

public extension UtilitySettingsHeader where ExtraRows == EmptyView {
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
