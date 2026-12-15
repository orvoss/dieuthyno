//
//  NotchCatPalette.swift
//  boringNotch
//
//  Cat activity enum and per-style colour palettes.
//

import SwiftUI

// MARK: - Activity & Palette

enum NotchCatActivity: String, CaseIterable, Equatable, Sendable {
    case running
    case sitting
    case lyingDown
    case sleeping
    case stretching

    var displayName: String {
        switch self {
        case .running: return "Running"
        case .sitting: return "Sitting"
        case .lyingDown: return "Lying down"
        case .sleeping: return "Sleeping"
        case .stretching: return "Stretching"
        }
    }
}

struct NotchCatPalette {
    let primary: Color
    let secondary: Color
    let belly: Color
    let stripe: Color?
    let patchA: Color?
    let patchB: Color?
    let innerEar: Color
    let nose: Color
    let eye: Color
    let eyeHighlight: Color
    let closedEye: Color
    let rimOutline: Color?
    let whisker: Color

    static func forStyle(_ style: NotchCatStyle) -> NotchCatPalette {
        switch style {
        case .ginger:
            return NotchCatPalette(
                primary: Color(red: 0.95, green: 0.62, blue: 0.31),
                secondary: Color(red: 0.82, green: 0.47, blue: 0.20),
                belly: Color(red: 0.99, green: 0.90, blue: 0.78),
                stripe: Color(red: 0.77, green: 0.40, blue: 0.14),
                patchA: nil,
                patchB: nil,
                innerEar: Color(red: 0.98, green: 0.70, blue: 0.75),
                nose: Color(red: 0.96, green: 0.56, blue: 0.62),
                eye: Color(red: 0.14, green: 0.14, blue: 0.16),
                eyeHighlight: .white,
                closedEye: Color(red: 0.35, green: 0.20, blue: 0.10),
                rimOutline: nil,
                whisker: Color.white.opacity(0.42)
            )
        case .white:
            return NotchCatPalette(
                primary: Color(red: 0.95, green: 0.94, blue: 0.92),
                secondary: Color(red: 0.82, green: 0.81, blue: 0.80),
                belly: Color(red: 1.0, green: 0.99, blue: 0.98),
                stripe: nil,
                patchA: nil,
                patchB: nil,
                innerEar: Color(red: 0.97, green: 0.69, blue: 0.76),
                nose: Color(red: 0.96, green: 0.60, blue: 0.68),
                eye: Color(red: 0.15, green: 0.16, blue: 0.20),
                eyeHighlight: .white,
                closedEye: Color(red: 0.35, green: 0.34, blue: 0.38),
                rimOutline: nil,
                whisker: Color.white.opacity(0.45)
            )
        case .tuxedo:
            return NotchCatPalette(
                primary: Color(red: 0.22, green: 0.23, blue: 0.28),
                secondary: Color(red: 0.15, green: 0.16, blue: 0.20),
                belly: Color(red: 0.96, green: 0.96, blue: 0.98),
                stripe: nil,
                patchA: nil,
                patchB: nil,
                innerEar: Color(red: 0.95, green: 0.66, blue: 0.74),
                nose: Color(red: 0.96, green: 0.64, blue: 0.72),
                eye: Color(red: 1.0, green: 0.82, blue: 0.38),
                eyeHighlight: .white,
                closedEye: Color(red: 0.78, green: 0.79, blue: 0.85),
                rimOutline: Color.white.opacity(0.28),
                whisker: Color.white.opacity(0.50)
            )
        case .calico:
            return NotchCatPalette(
                primary: Color(red: 0.96, green: 0.94, blue: 0.91),
                secondary: Color(red: 0.84, green: 0.81, blue: 0.78),
                belly: Color(red: 0.99, green: 0.98, blue: 0.96),
                stripe: nil,
                patchA: Color(red: 0.93, green: 0.57, blue: 0.27),
                patchB: Color(red: 0.26, green: 0.26, blue: 0.30),
                innerEar: Color(red: 0.97, green: 0.69, blue: 0.75),
                nose: Color(red: 0.95, green: 0.59, blue: 0.65),
                eye: Color(red: 0.14, green: 0.15, blue: 0.18),
                eyeHighlight: .white,
                closedEye: Color(red: 0.35, green: 0.30, blue: 0.28),
                rimOutline: nil,
                whisker: Color.white.opacity(0.42)
            )
        case .gray:
            return NotchCatPalette(
                primary: Color(red: 0.69, green: 0.72, blue: 0.77),
                secondary: Color(red: 0.53, green: 0.56, blue: 0.62),
                belly: Color(red: 0.88, green: 0.90, blue: 0.93),
                stripe: Color(red: 0.41, green: 0.44, blue: 0.50),
                patchA: nil,
                patchB: nil,
                innerEar: Color(red: 0.95, green: 0.68, blue: 0.75),
                nose: Color(red: 0.92, green: 0.58, blue: 0.65),
                eye: Color(red: 0.45, green: 0.86, blue: 0.62),
                eyeHighlight: .white,
                closedEye: Color(red: 0.25, green: 0.28, blue: 0.33),
                rimOutline: nil,
                whisker: Color.white.opacity(0.45)
            )
        case .void:
            return NotchCatPalette(
                primary: Color(red: 0.15, green: 0.16, blue: 0.20),
                secondary: Color(red: 0.11, green: 0.12, blue: 0.15),
                belly: Color(red: 0.20, green: 0.21, blue: 0.26),
                stripe: nil,
                patchA: nil,
                patchB: nil,
                innerEar: Color(red: 0.88, green: 0.56, blue: 0.66),
                nose: Color(red: 0.85, green: 0.55, blue: 0.64),
                eye: Color(red: 1.0, green: 0.84, blue: 0.36),
                eyeHighlight: .white,
                closedEye: Color(red: 0.72, green: 0.74, blue: 0.82),
                rimOutline: Color.white.opacity(0.34),
                whisker: Color.white.opacity(0.48)
            )
        }
    }
}
