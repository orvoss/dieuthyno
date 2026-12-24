import DieuthynoCore
import SwiftUI

public struct ScreenCaptureToolsPopoverView: View {
    @Bindable var utility: ScreenCaptureToolsUtility
    let openSettings: () -> Void

    @State private var copiedColorID: UUID?
    @State private var copiedOCRConfirmation: Bool = false
    @State private var copyColorResetTask: Task<Void, Never>?
    @State private var copyOCRResetTask: Task<Void, Never>?

    public init(utility: ScreenCaptureToolsUtility, openSettings: @escaping () -> Void) {
        self.utility = utility
        self.openSettings = openSettings
    }

    public var body: some View {
        UtilityPopoverShell(
            title: utility.descriptor.name,
            subtitle: utility.statusLine,
            symbolName: utility.descriptor.symbolName,
            tint: iconTint,
            isEnabled: $utility.isEnabled,
            openSettings: openSettings,
            content: {
                VStack(alignment: .leading, spacing: DieuthynoMetrics.popoverSectionSpacing) {
                    if utility.isEnabled {
                        if let errorMessage = utility.lastErrorMessage {
                            errorBanner(errorMessage)
                        }

                        quickActionsSection

                        colorFormatSection

                        recentColorsSection

                        if let lastText = utility.lastOCRText, !lastText.isEmpty {
                            lastOCRSection(lastText)
                        }
                    } else {
                        disabledBanner
                    }
                }
            },
            footerLeading: {
                Text(utility.configuration.ocrLineBreakMode.shortLabel + " · Offline")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        )
        .onAppear {
            utility.refreshPermissions()
        }
        .onDisappear {
            copyColorResetTask?.cancel()
            copyColorResetTask = nil
            copyOCRResetTask?.cancel()
            copyOCRResetTask = nil
        }
    }

    // MARK: - Error Banner

    private func errorBanner(_ message: String) -> some View {
        DieuthynoBanner(tint: .orange, padding: 9) {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.orange)

                Text(message)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 2)

                Button {
                    utility.dismissError()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Dismiss")
            }

            if !utility.hasScreenRecordingPermission {
                Button("Open Screen Recording Settings…") {
                    utility.openScreenRecordingSettings()
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }
        }
        }
    }

    // MARK: - Quick Actions

    private var quickActionsSection: some View {
        HStack(spacing: 8) {
            actionButton(
                title: "Capture Text",
                subtitle: utility.configuration.ocrShortcut?.displayString ?? "OCR",
                symbolName: "text.viewfinder",
                prominent: true
            ) {
                utility.triggerRegionOCR()
            }

            actionButton(
                title: "Pick Color",
                subtitle: utility.configuration.colorPickerShortcut?.displayString ?? "Eyedropper",
                symbolName: "eyedropper",
                prominent: false
            ) {
                utility.triggerColorPicker()
            }
        }
        .disabled(utility.isCapturing)
    }

    private func actionButton(
        title: String,
        subtitle: String,
        symbolName: String,
        prominent: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: symbolName)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(prominent ? Color.white : Color.accentColor)

                Text(title)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(prominent ? Color.white : Color.primary)
                    .lineLimit(1)

                Text(subtitle)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(prominent ? Color.white.opacity(0.82) : Color.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 9)
            .padding(.horizontal, 6)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(prominent ? Color.accentColor : Color.primary.opacity(0.06))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(
                        prominent ? Color.clear : Color.primary.opacity(0.10),
                        lineWidth: 1
                    )
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Color Output Format

    private var colorFormatSection: some View {
        HStack(spacing: 8) {
            Text("Color Format")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)

            Spacer()

            Picker("Color Format", selection: $utility.configuration.colorOutputFormat) {
                ForEach(ColorOutputFormat.allCases) { format in
                    Text(format.displayName).tag(format)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .controlSize(.small)
            .frame(maxWidth: 156)
        }
    }

    // MARK: - Recent Colors

    private var recentColorsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Recent Colors")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)

                Spacer()

                if !utility.colorHistory.isEmpty {
                    Button("Clear") {
                        utility.clearColorHistory()
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 10.5))
                }
            }

            if utility.colorHistory.isEmpty {
                Text("Picked colors appear here. Click any swatch to copy.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 4)
            } else {
                let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 5)
                LazyVGrid(columns: columns, spacing: 6) {
                    ForEach(utility.colorHistory) { color in
                        colorSwatch(color)
                    }
                }

                if let latest = utility.colorHistory.first {
                    HStack(spacing: 6) {
                        Text(latest.formatted(as: utility.configuration.colorOutputFormat))
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Text("Click swatch to copy")
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.top, 1)
                }
            }
        }
    }

    private func colorSwatch(_ color: PickedColor) -> some View {
        let formatted = color.formatted(as: utility.configuration.colorOutputFormat)
        let isCopied = copiedColorID == color.id

        return Button {
            utility.copyColor(color)
            copiedColorID = color.id
            copyColorResetTask?.cancel()
            copyColorResetTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(900))
                guard !Task.isCancelled else { return }
                if copiedColorID == color.id {
                    copiedColorID = nil
                }
            }
        } label: {
            ZStack {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color(red: color.red, green: color.green, blue: color.blue, opacity: color.alpha))
                    .frame(height: 26)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.16), lineWidth: 1)
                    )

                if isCopied {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(color.isDark ? Color.white : Color.black)
                }
            }
        }
        .buttonStyle(.plain)
        .help("Copy \(formatted)")
        .contextMenu {
            ForEach(ColorOutputFormat.allCases) { format in
                Button("Copy \(format.shortLabel): \(color.formatted(as: format))") {
                    utility.copyColor(color, format: format)
                }
            }
            Divider()
            Button("Remove", role: .destructive) {
                utility.removeColor(id: color.id)
            }
        }
    }

    // MARK: - Last OCR Snippet

    private func lastOCRSection(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Last OCR")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)

                Spacer()

                Button {
                    utility.recopyLastOCRText()
                    copiedOCRConfirmation = true
                    copyOCRResetTask?.cancel()
                    copyOCRResetTask = Task { @MainActor in
                        try? await Task.sleep(for: .seconds(1))
                        guard !Task.isCancelled else { return }
                        copiedOCRConfirmation = false
                    }
                } label: {
                    Label(
                        copiedOCRConfirmation ? "Copied" : "Re-copy",
                        systemImage: copiedOCRConfirmation ? "checkmark" : "doc.on.doc"
                    )
                    .font(.system(size: 10.5, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }

            DieuthynoCard(horizontalPadding: 8, verticalPadding: 8) {
                Text(text)
                    .font(.system(size: 11))
                    .foregroundStyle(.primary)
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
        }
    }

    // MARK: - Disabled Banner

    private var disabledBanner: some View {
        DieuthynoCard(horizontalPadding: 10, verticalPadding: 7) {
            HStack(spacing: 6) {
                Circle()
                    .fill(Color.secondary.opacity(0.45))
                    .frame(width: 7, height: 7)
                Text("OCR & Color Picker is off")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                Spacer()
            }
        }
    }

    private var iconTint: Color {
        utility.isEnabled ? utility.descriptor.category.tint : .secondary
    }
}
