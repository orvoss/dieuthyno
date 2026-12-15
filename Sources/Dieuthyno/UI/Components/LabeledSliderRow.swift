import SwiftUI

/// Uniform settings slider row with title, monospaced-digit value readout, slider, and optional caption.
public struct LabeledSliderRow: View {
    private let title: String
    private let valueText: String
    private let value: Binding<Double>
    private let range: ClosedRange<Double>
    private let step: Double?
    private let subtitle: String?

    public init(
        _ title: String,
        valueText: String,
        value: Binding<Double>,
        in range: ClosedRange<Double>,
        step: Double? = nil,
        subtitle: String? = nil
    ) {
        self.title = title
        self.valueText = valueText
        self.value = value
        self.range = range
        self.step = step
        self.subtitle = subtitle
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                Spacer()
                Text(valueText)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }

            if let step {
                Slider(value: value, in: range, step: step)
            } else {
                Slider(value: value, in: range)
            }

            if let subtitle {
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
