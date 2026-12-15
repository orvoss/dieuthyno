import AppKit
import CoreGraphics
import Foundation
import DieuthynoCore
import ScreenCaptureKit
import Vision

/// Errors produced by `ScreenOCRService`.
public enum ScreenOCRError: LocalizedError, Sendable, Equatable {
    case permissionDenied
    case displayNotFound
    case captureFailed(String)
    case recognitionFailed(String)
    case noTextFound

    public var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "Screen Recording permission is required to capture text. Enable dieuthyno in System Settings > Privacy & Security > Screen Recording."
        case .displayNotFound:
            return "The selected display could not be found."
        case .captureFailed(let detail):
            return "Could not capture the selected region: \(detail)"
        case .recognitionFailed(let detail):
            return "Text recognition failed: \(detail)"
        case .noTextFound:
            return "No text was detected in the selected region."
        }
    }
}

/// Offline screen capture and Vision OCR pipeline using ScreenCaptureKit and Vision.
public enum ScreenOCRService {
    /// Returns `true` when Screen Recording permission is currently granted. Never prompts the user.
    public static var hasScreenRecordingPermission: Bool {
        ScreenRecordingPermissionManager.preflight()
    }

    /// Triggers the macOS Screen Recording permission prompt if not yet granted.
    /// Call lazily only when the user initiates an OCR action.
    @MainActor
    @discardableResult
    public static func requestScreenRecordingPermission() -> Bool {
        ScreenRecordingPermissionManager.shared.requestAccess()
    }

    /// Opens macOS System Settings directly to Privacy & Security > Screen Recording.
    @MainActor
    public static func openScreenRecordingSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Captures the selected display region via ScreenCaptureKit and recognizes text offline via Vision.
    /// Returns recognized text lines ordered top-to-bottom and left-to-right (with empty-line paragraph breaks).
    public static func captureAndRecognize(
        selection: ScreenRegionSelection,
        usesLanguageCorrection: Bool
    ) async throws -> [String] {
        if !hasScreenRecordingPermission {
            let granted = await requestScreenRecordingPermission()
            if !granted {
                throw ScreenOCRError.permissionDenied
            }
        }

        let cgImage = try await captureRegion(selection)
        let lines = try await recognizeText(
            in: cgImage,
            usesLanguageCorrection: usesLanguageCorrection
        )
        return lines
    }

    /// Captures a display-local rectangle at full Retina resolution via `SCScreenshotManager`.
    public static func captureRegion(_ selection: ScreenRegionSelection) async throws -> CGImage {
        let shareableContent: SCShareableContent
        do {
            shareableContent = try await SCShareableContent.excludingDesktopWindows(
                false,
                onScreenWindowsOnly: true
            )
        } catch {
            if isPermissionError(error) {
                throw ScreenOCRError.permissionDenied
            }
            throw ScreenOCRError.captureFailed(error.localizedDescription)
        }

        guard let display = shareableContent.displays.first(where: { $0.displayID == selection.displayID }) else {
            throw ScreenOCRError.displayNotFound
        }

        let filter = SCContentFilter(display: display, excludingWindows: [])
        let config = SCStreamConfiguration()
        config.sourceRect = selection.rect
        config.width = max(1, Int((selection.rect.width * selection.backingScaleFactor).rounded()))
        config.height = max(1, Int((selection.rect.height * selection.backingScaleFactor).rounded()))
        config.showsCursor = false
        config.scalesToFit = false

        do {
            return try await SCScreenshotManager.captureImage(
                contentFilter: filter,
                configuration: config
            )
        } catch {
            if isPermissionError(error) {
                throw ScreenOCRError.permissionDenied
            }
            throw ScreenOCRError.captureFailed(error.localizedDescription)
        }
    }

    /// Runs `VNRecognizeTextRequest` off the main thread and returns lines sorted top-to-bottom, left-to-right.
    public static func recognizeText(
        in cgImage: CGImage,
        usesLanguageCorrection: Bool
    ) async throws -> [String] {
        try await Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = usesLanguageCorrection
            request.automaticallyDetectsLanguage = true

            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            do {
                try handler.perform([request])
            } catch {
                throw ScreenOCRError.recognitionFailed(error.localizedDescription)
            }

            let observations = request.results ?? []
            return Self.extractOrderedLines(from: observations)
        }.value
    }

    // MARK: - Private

    private struct RecognizedFragment {
        let text: String
        let box: CGRect
    }

    private struct VisualRow {
        var items: [RecognizedFragment]
        var minY: CGFloat
        var maxY: CGFloat

        var midY: CGFloat { (minY + maxY) / 2.0 }
        var height: CGFloat { max(maxY - minY, 0.001) }

        mutating func append(_ fragment: RecognizedFragment) {
            items.append(fragment)
            minY = min(minY, fragment.box.minY)
            maxY = max(maxY, fragment.box.maxY)
        }
    }

    /// Groups Vision observations (bottom-left normalized coordinates) into top-to-bottom rows,
    /// orders fragments left-to-right within each row, and inserts empty lines for large vertical gaps.
    private static func extractOrderedLines(from observations: [VNRecognizedTextObservation]) -> [String] {
        let fragments: [RecognizedFragment] = observations.compactMap { observation in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            let trimmed = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            return RecognizedFragment(text: candidate.string, box: observation.boundingBox)
        }

        guard !fragments.isEmpty else { return [] }

        // Sort top-to-bottom (higher midY is higher on screen in Vision coordinates).
        let sortedByY = fragments.sorted { lhs, rhs in
            if abs(lhs.box.midY - rhs.box.midY) > 0.0001 {
                return lhs.box.midY > rhs.box.midY
            }
            return lhs.box.minX < rhs.box.minX
        }

        var rows: [VisualRow] = []
        for fragment in sortedByY {
            if var lastRow = rows.last {
                let tolerance = max(lastRow.height, fragment.box.height) * 0.45
                if abs(fragment.box.midY - lastRow.midY) <= tolerance {
                    lastRow.append(fragment)
                    rows[rows.count - 1] = lastRow
                    continue
                }
            }
            rows.append(
                VisualRow(
                    items: [fragment],
                    minY: fragment.box.minY,
                    maxY: fragment.box.maxY
                )
            )
        }

        var lines: [String] = []
        lines.reserveCapacity(rows.count)

        for (index, row) in rows.enumerated() {
            if index > 0 {
                let previousRow = rows[index - 1]
                let verticalGap = previousRow.minY - row.maxY
                let referenceHeight = max(previousRow.height, row.height)
                if verticalGap > referenceHeight * 0.75 {
                    lines.append("")
                }
            }

            let rowText = row.items
                .sorted { $0.box.minX < $1.box.minX }
                .map(\.text)
                .joined(separator: " ")
            lines.append(rowText)
        }

        return lines
    }

    private static func isPermissionError(_ error: Error) -> Bool {
        if !hasScreenRecordingPermission {
            return true
        }
        let nsError = error as NSError
        // SCStreamError.userDeclined == -3801
        return nsError.domain == SCStreamErrorDomain && nsError.code == -3801
    }
}
