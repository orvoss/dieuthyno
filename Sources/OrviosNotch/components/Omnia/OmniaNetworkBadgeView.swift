//
//  OmniaNetworkBadgeView.swift
//  boringNotch
//
//  Network badges (white vector logo on the network's colour or gradient), the omnia
//  logo icon and the avatar-with-badge used across the omnia notch UI.
//
//  The logo paths, scale/nudge transforms and fill rules mirror
//  omnia-windows/ui/src/lib/network-logos.json (Simple Icons, CC0), drawn on a 24 x 24 box.
//

import SwiftUI
import AppKit

// MARK: - SVG Path Parser

/// Minimal, strict SVG path-data (`d`) parser.
///
/// Supports `M m L l H h V v C c S s Q q T t A a Z z`, implicit command repetition
/// (including `M` → `L`), compact numbers (`-.297`, `.149`, `1.5.5`, exponents) and
/// compact arc flags (`a1 1 0 01.5.5`). Elliptical arcs become cubic Béziers
/// (SVG implementation notes F.6.5).
///
/// Output lives in the 24 x 24 viewBox; `scale` / `offsetX` / `offsetY` mirror the JSON
/// `translate(ox oy) translate(12 12) scale(s) translate(-12 -12)` transform.
struct SVGPathParser {
    private let bytes: [UInt8]
    private var index = 0

    private init(bytes: [UInt8]) {
        self.bytes = bytes
    }

    /// Parses `d` into a `Path` in 24 x 24 viewBox coordinates.
    static func path(
        from d: String,
        scale: CGFloat = 1,
        offsetX: CGFloat = 0,
        offsetY: CGFloat = 0
    ) -> Path {
        var parser = SVGPathParser(bytes: Array(d.utf8))
        let raw = parser.parse()
        if scale == 1 && offsetX == 0 && offsetY == 0 { return raw }
        // p' = (p - 12) * scale + 12 + offset
        let transform = CGAffineTransform(
            a: scale, b: 0, c: 0, d: scale,
            tx: 12 + offsetX - 12 * scale,
            ty: 12 + offsetY - 12 * scale
        )
        return raw.applying(transform)
    }

    // MARK: Tokenizer

    private mutating func skipSeparators() {
        while index < bytes.count {
            let b = bytes[index]
            // space, comma, tab, LF, FF, CR
            if b == 0x20 || b == 0x2C || b == 0x09 || b == 0x0A || b == 0x0C || b == 0x0D {
                index += 1
            } else {
                break
            }
        }
    }

    private static func isDigit(_ b: UInt8) -> Bool { b >= 0x30 && b <= 0x39 }

    private static func isCommand(_ b: UInt8) -> Bool {
        switch b | 0x20 {
        case UInt8(ascii: "m"), UInt8(ascii: "l"), UInt8(ascii: "h"), UInt8(ascii: "v"),
             UInt8(ascii: "c"), UInt8(ascii: "s"), UInt8(ascii: "q"), UInt8(ascii: "t"),
             UInt8(ascii: "a"), UInt8(ascii: "z"):
            return (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A)
        default:
            return false
        }
    }

    /// Reads one SVG number: `[+-] digits [. digits] [e[+-]digits]` or `[+-] . digits ...`.
    /// Stops at a second `.` or a sign, so `1.5.5` is `1.5` `.5` and `1-2` is `1` `-2`.
    private mutating func readNumber() -> Double? {
        skipSeparators()
        let n = bytes.count
        guard index < n else { return nil }
        var j = index
        var negative = false
        if bytes[j] == 0x2B || bytes[j] == 0x2D {
            negative = bytes[j] == 0x2D
            j += 1
        }

        var mantissa = 0.0
        var digitCount = 0
        var fractionDigits = 0
        while j < n, Self.isDigit(bytes[j]) {
            mantissa = mantissa * 10 + Double(bytes[j] - 0x30)
            digitCount += 1
            j += 1
        }
        if j < n, bytes[j] == 0x2E {
            j += 1
            while j < n, Self.isDigit(bytes[j]) {
                mantissa = mantissa * 10 + Double(bytes[j] - 0x30)
                digitCount += 1
                fractionDigits += 1
                j += 1
            }
        }
        guard digitCount > 0 else { return nil }

        var exponent = 0
        if j < n, bytes[j] == 0x65 || bytes[j] == 0x45 {
            var k = j + 1
            var expNegative = false
            if k < n, bytes[k] == 0x2B || bytes[k] == 0x2D {
                expNegative = bytes[k] == 0x2D
                k += 1
            }
            if k < n, Self.isDigit(bytes[k]) {
                var e = 0
                while k < n, Self.isDigit(bytes[k]) {
                    e = min(e * 10 + Int(bytes[k] - 0x30), 400)
                    k += 1
                }
                exponent = expNegative ? -e : e
                j = k
            }
        }

        index = j
        let netExponent = exponent - fractionDigits
        var value = netExponent >= 0
            ? mantissa * pow(10.0, Double(netExponent))
            : mantissa / pow(10.0, Double(-netExponent))
        if negative { value = -value }
        return value
    }

    private mutating func readNumbers(_ count: Int) -> [Double]? {
        var out: [Double] = []
        out.reserveCapacity(count)
        for _ in 0..<count {
            guard let v = readNumber() else { return nil }
            out.append(v)
        }
        return out
    }

    /// Arc flags are a single `0` or `1` and may be glued to what follows.
    private mutating func readFlag() -> Bool? {
        skipSeparators()
        guard index < bytes.count else { return nil }
        let b = bytes[index]
        guard b == 0x30 || b == 0x31 else { return nil }
        index += 1
        return b == 0x31
    }

    // MARK: Interpreter

    private mutating func parse() -> Path {
        var path = Path()
        var cmd: UInt8 = 0

        var cx = 0.0, cy = 0.0        // current point
        var sx = 0.0, sy = 0.0        // current subpath start
        var lastCubicX = 0.0, lastCubicY = 0.0
        var lastQuadX = 0.0, lastQuadY = 0.0
        var prev: Character = " "     // previous command, lowercased
        var needsMove = false         // after `z`, the next drawing op starts at (sx, sy)

        func ensureStart() {
            if needsMove || path.isEmpty {
                path.move(to: CGPoint(x: cx, y: cy))
                needsMove = false
            }
        }

        while true {
            skipSeparators()
            guard index < bytes.count else { break }
            let b = bytes[index]

            if Self.isCommand(b) {
                cmd = b
                index += 1
            } else if cmd == 0 || (cmd | 0x20) == UInt8(ascii: "z") {
                break // number with no command to apply to
            }

            let rel = cmd & 0x20 != 0
            let c = Character(UnicodeScalar(cmd | 0x20))
            let ox = rel ? cx : 0.0
            let oy = rel ? cy : 0.0

            switch c {
            case "m":
                guard let v = readNumbers(2) else { return path }
                cx = ox + v[0]; cy = oy + v[1]
                sx = cx; sy = cy
                path.move(to: CGPoint(x: cx, y: cy))
                needsMove = false
                // Further coordinate pairs are implicit line-tos.
                cmd = rel ? UInt8(ascii: "l") : UInt8(ascii: "L")

            case "l":
                guard let v = readNumbers(2) else { return path }
                ensureStart()
                cx = ox + v[0]; cy = oy + v[1]
                path.addLine(to: CGPoint(x: cx, y: cy))

            case "h":
                guard let v = readNumber() else { return path }
                ensureStart()
                cx = ox + v
                path.addLine(to: CGPoint(x: cx, y: cy))

            case "v":
                guard let v = readNumber() else { return path }
                ensureStart()
                cy = oy + v
                path.addLine(to: CGPoint(x: cx, y: cy))

            case "c":
                guard let v = readNumbers(6) else { return path }
                ensureStart()
                let c1x = ox + v[0], c1y = oy + v[1]
                let c2x = ox + v[2], c2y = oy + v[3]
                let ex = ox + v[4], ey = oy + v[5]
                path.addCurve(
                    to: CGPoint(x: ex, y: ey),
                    control1: CGPoint(x: c1x, y: c1y),
                    control2: CGPoint(x: c2x, y: c2y)
                )
                lastCubicX = c2x; lastCubicY = c2y
                cx = ex; cy = ey

            case "s":
                guard let v = readNumbers(4) else { return path }
                ensureStart()
                let reflect = prev == "c" || prev == "s"
                let c1x = reflect ? 2 * cx - lastCubicX : cx
                let c1y = reflect ? 2 * cy - lastCubicY : cy
                let c2x = ox + v[0], c2y = oy + v[1]
                let ex = ox + v[2], ey = oy + v[3]
                path.addCurve(
                    to: CGPoint(x: ex, y: ey),
                    control1: CGPoint(x: c1x, y: c1y),
                    control2: CGPoint(x: c2x, y: c2y)
                )
                lastCubicX = c2x; lastCubicY = c2y
                cx = ex; cy = ey

            case "q":
                guard let v = readNumbers(4) else { return path }
                ensureStart()
                let qx = ox + v[0], qy = oy + v[1]
                let ex = ox + v[2], ey = oy + v[3]
                path.addQuadCurve(to: CGPoint(x: ex, y: ey), control: CGPoint(x: qx, y: qy))
                lastQuadX = qx; lastQuadY = qy
                cx = ex; cy = ey

            case "t":
                guard let v = readNumbers(2) else { return path }
                ensureStart()
                let reflect = prev == "q" || prev == "t"
                let qx = reflect ? 2 * cx - lastQuadX : cx
                let qy = reflect ? 2 * cy - lastQuadY : cy
                let ex = ox + v[0], ey = oy + v[1]
                path.addQuadCurve(to: CGPoint(x: ex, y: ey), control: CGPoint(x: qx, y: qy))
                lastQuadX = qx; lastQuadY = qy
                cx = ex; cy = ey

            case "a":
                guard let radii = readNumbers(3),
                      let large = readFlag(),
                      let sweep = readFlag(),
                      let end = readNumbers(2) else { return path }
                ensureStart()
                let ex = ox + end[0], ey = oy + end[1]
                Self.appendArc(
                    to: &path,
                    x0: cx, y0: cy,
                    rx: radii[0], ry: radii[1], rotationDegrees: radii[2],
                    largeArc: large, sweep: sweep,
                    x1: ex, y1: ey
                )
                cx = ex; cy = ey

            case "z":
                if !path.isEmpty && !needsMove { path.closeSubpath() }
                cx = sx; cy = sy
                needsMove = true

            default:
                return path
            }

            prev = c
        }
        return path
    }

    // MARK: Arc → cubic Béziers

    /// SVG endpoint-parameterised arc → centre-parameterised → ≤90° cubic segments.
    private static func appendArc(
        to path: inout Path,
        x0: Double, y0: Double,
        rx rxIn: Double, ry ryIn: Double, rotationDegrees: Double,
        largeArc: Bool, sweep: Bool,
        x1: Double, y1: Double
    ) {
        // Identical endpoints: the arc is omitted entirely.
        if x0 == x1 && y0 == y1 { return }

        var rx = abs(rxIn)
        var ry = abs(ryIn)
        // Zero radius: straight line.
        if rx < 1e-12 || ry < 1e-12 {
            path.addLine(to: CGPoint(x: x1, y: y1))
            return
        }

        let phi = rotationDegrees * .pi / 180
        let cosPhi = cos(phi)
        let sinPhi = sin(phi)

        // Step 1: (x1', y1')
        let dx2 = (x0 - x1) / 2
        let dy2 = (y0 - y1) / 2
        let x1p = cosPhi * dx2 + sinPhi * dy2
        let y1p = -sinPhi * dx2 + cosPhi * dy2

        // Scale radii up if they cannot span the endpoints.
        let lambda = (x1p * x1p) / (rx * rx) + (y1p * y1p) / (ry * ry)
        if lambda > 1 {
            let s = lambda.squareRoot()
            rx *= s
            ry *= s
        }

        // Step 2: centre (cx', cy')
        let rx2 = rx * rx
        let ry2 = ry * ry
        let numerator = rx2 * ry2 - rx2 * y1p * y1p - ry2 * x1p * x1p
        let denominator = rx2 * y1p * y1p + ry2 * x1p * x1p
        var coefficient = denominator > 0 ? max(0, numerator / denominator).squareRoot() : 0
        if largeArc == sweep { coefficient = -coefficient }
        let cxp = coefficient * (rx * y1p / ry)
        let cyp = coefficient * -(ry * x1p / rx)

        // Step 3: centre in user space
        let cx = cosPhi * cxp - sinPhi * cyp + (x0 + x1) / 2
        let cy = sinPhi * cxp + cosPhi * cyp + (y0 + y1) / 2

        // Step 4: angles
        let theta1 = atan2((y1p - cyp) / ry, (x1p - cxp) / rx)
        let theta2 = atan2((-y1p - cyp) / ry, (-x1p - cxp) / rx)
        var delta = theta2 - theta1
        if sweep && delta < 0 {
            delta += 2 * .pi
        } else if !sweep && delta > 0 {
            delta -= 2 * .pi
        }

        // Split into segments of at most 90°.
        let quarterTurn: Double = Double.pi / 2
        let segments = max(1, Int((abs(delta) / quarterTurn - 1e-9).rounded(.up)))
        let step = delta / Double(segments)
        let k = 4.0 / 3.0 * tan(step / 4)

        func map(_ u: Double, _ v: Double) -> CGPoint {
            CGPoint(
                x: cx + rx * u * cosPhi - ry * v * sinPhi,
                y: cy + rx * u * sinPhi + ry * v * cosPhi
            )
        }

        var angle = theta1
        for segment in 0..<segments {
            let a1 = angle
            let a2 = angle + step
            let cos1 = cos(a1), sin1 = sin(a1)
            let cos2 = cos(a2), sin2 = sin(a2)

            let control1 = map(cos1 - k * sin1, sin1 + k * cos1)
            let control2 = map(cos2 + k * sin2, sin2 - k * cos2)
            // Land exactly on the requested endpoint to avoid drift.
            let end = segment == segments - 1
                ? CGPoint(x: x1, y: y1)
                : map(cos2, sin2)

            path.addCurve(to: end, control1: control1, control2: control2)
            angle = a2
        }
    }
}

// MARK: - Logo Data

/// The eight network logos on a 24 x 24 box, with the scale / nudge from `network-logos.json` baked in.
private enum OmniaNetworkLogos {
    struct Logo {
        let path: Path
        let evenOdd: Bool
    }

    static func logo(for network: OmniaNetwork) -> Logo {
        switch network {
        case .whatsapp: return whatsapp
        case .signal: return signal
        case .telegram: return telegram
        case .gmessages: return googleMessages
        case .instagram: return instagram
        case .meta: return messenger
        case .discord: return discord
        case .linkedin: return linkedin
        }
    }

    static let whatsapp = Logo(
        path: SVGPathParser.path(
            from: "M17.472 14.382c-.297 -.149 -1.758 -.867 -2.03 -.967 -.273 -.099 -.471 -.148 -.67 .15 -.197 .297 -.767 .966 -.94 1.164 -.173 .199 -.347 .223 -.644 .075 -.297 -.15 -1.255 -.463 -2.39 -1.475 -.883 -.788 -1.48 -1.761 -1.653 -2.059 -.173 -.297 -.018 -.458 .13 -.606 .134 -.133 .298 -.347 .446 -.52 .149 -.174 .198 -.298 .298 -.497 .099 -.198 .05 -.371 -.025 -.52 -.075 -.149 -.669 -1.612 -.916 -2.207 -.242 -.579 -.487 -.5 -.669 -.51 -.173 -.008 -.371 -.01 -.57 -.01 -.198 0 -.52 .074 -.792 .372 -.272 .297 -1.04 1.016 -1.04 2.479 0 1.462 1.065 2.875 1.213 3.074 .149 .198 2.096 3.2 5.077 4.487 .709 .306 1.262 .489 1.694 .625 .712 .227 1.36 .195 1.871 .118 .571 -.085 1.758 -.719 2.006 -1.413 .248 -.694 .248 -1.289 .173 -1.413 -.074 -.124 -.272 -.198 -.57 -.347m-5.421 7.403h-.004a9.87 9.87 0 0 1 -5.031 -1.378l-.361 -.214 -3.741 .982 .998 -3.648 -.235 -.374a9.86 9.86 0 0 1 -1.51 -5.26c.001 -5.45 4.436 -9.884 9.888 -9.884 2.64 0 5.122 1.03 6.988 2.898a9.825 9.825 0 0 1 2.893 6.994c-.003 5.45 -4.437 9.884 -9.885 9.884m8.413 -18.297A11.815 11.815 0 0 0 12.05 0C5.495 0 .16 5.335 .157 11.892c0 2.096 .547 4.142 1.588 5.945L.057 24l6.305 -1.654a11.882 11.882 0 0 0 5.683 1.448h.005c6.554 0 11.89 -5.335 11.893 -11.893a11.821 11.821 0 0 0 -3.48 -8.413Z",
            scale: 0.72
        ),
        evenOdd: false
    )

    static let signal = Logo(
        path: SVGPathParser.path(
            from: "M12 0q-.934 0 -1.83 .139l.17 1.111a11 11 0 0 1 3.32 0l.172 -1.111A12 12 0 0 0 12 0M9.152 .34A12 12 0 0 0 5.77 1.742l.584 .961a10.8 10.8 0 0 1 3.066 -1.27zm5.696 0 -.268 1.094a10.8 10.8 0 0 1 3.066 1.27l.584 -.962A12 12 0 0 0 14.848 .34M12 2.25a9.75 9.75 0 0 0 -8.539 14.459c.074 .134 .1 .292 .064 .441l-1.013 4.338 4.338 -1.013a.62 .62 0 0 1 .441 .064A9.7 9.7 0 0 0 12 21.75c5.385 0 9.75 -4.365 9.75 -9.75S17.385 2.25 12 2.25m-7.092 .068a12 12 0 0 0 -2.59 2.59l.909 .664a11 11 0 0 1 2.345 -2.345zm14.184 0 -.664 .909a11 11 0 0 1 2.345 2.345l.909 -.664a12 12 0 0 0 -2.59 -2.59M1.742 5.77A12 12 0 0 0 .34 9.152l1.094 .268a10.8 10.8 0 0 1 1.269 -3.066zm20.516 0 -.961 .584a10.8 10.8 0 0 1 1.27 3.066l1.093 -.268a12 12 0 0 0 -1.402 -3.383zM.138 10.168A12 12 0 0 0 0 12q0 .934 .139 1.83l1.111 -.17A11 11 0 0 1 1.125 12q0 -.848 .125 -1.66zm23.723 .002 -1.111 .17q.125 .812 .125 1.66c0 .848 -.042 1.12 -.125 1.66l1.111 .172a12.1 12.1 0 0 0 0 -3.662M1.434 14.58l-1.094 .268a12 12 0 0 0 .96 2.591l-.265 1.14 1.096 .255 .36 -1.539 -.188 -.365a10.8 10.8 0 0 1 -.87 -2.35m21.133 0a10.8 10.8 0 0 1 -1.27 3.067l.962 .584a12 12 0 0 0 1.402 -3.383zm-1.793 3.848a11 11 0 0 1 -2.345 2.345l.664 .909a12 12 0 0 0 2.59 -2.59zm-19.959 1.1L.357 21.48a1.8 1.8 0 0 0 2.162 2.161l1.954 -.455 -.256 -1.095 -1.953 .455a.675 .675 0 0 1 -.81 -.81l.454 -1.954zm16.832 1.769a10.8 10.8 0 0 1 -3.066 1.27l.268 1.093a12 12 0 0 0 3.382 -1.402zm-10.94 .213 -1.54 .36 .256 1.095 1.139 -.266c.814 .415 1.683 .74 2.591 .961l.268 -1.094a10.8 10.8 0 0 1 -2.35 -.869zm3.634 1.24 -.172 1.111a12.1 12.1 0 0 0 3.662 0l-.17 -1.111q-.812 .125 -1.66 .125a11 11 0 0 1 -1.66 -.125",
            scale: 0.72
        ),
        evenOdd: false
    )

    static let telegram = Logo(
        path: SVGPathParser.path(
            from: "M16.906 7.224c.1 -.002 .321 .023 .465 .14a.506 .506 0 0 1 .171 .325c.016 .093 .036 .306 .02 .472 -.18 1.898 -.962 6.502 -1.36 8.627 -.168 .9 -.499 1.201 -.82 1.23 -.696 .065 -1.225 -.46 -1.9 -.902 -1.056 -.693 -1.653 -1.124 -2.678 -1.8 -1.185 -.78 -.417 -1.21 .258 -1.91 .177 -.184 3.247 -2.977 3.307 -3.23 .007 -.032 .014 -.15 -.056 -.212s-.174 -.041 -.249 -.024c-.106 .024 -1.793 1.14 -5.061 3.345 -.48 .33 -.913 .49 -1.302 .48 -.428 -.008 -1.252 -.241 -1.865 -.44 -.752 -.245 -1.349 -.374 -1.297 -.789 .027 -.216 .325 -.437 .893 -.663 3.498 -1.524 5.83 -2.529 6.998 -3.014 3.332 -1.386 4.025 -1.627 4.476 -1.635z",
            scale: 1.15,
            offsetX: 0.6,
            offsetY: -0.4
        ),
        evenOdd: false
    )

    static let googleMessages = Logo(
        path: SVGPathParser.path(
            from: "M4.911 7.089h11.456a2.197 2.197 0 0 1 2.165 2.19v5.863a2.213 2.213 0 0 1 -2.177 2.178H8.04c-1.174 0 -2.04 -.99 -2.04 -2.178v-4.639L4.503 7.905c-.31 -.42 -.05 -.816 .408 -.816zm3.415 2.19c-.347 0 -.68 .21 -.68 .544 0 .334 .333 .544 .68 .544h7.905c.346 0 .68 -.21 .68 -.544 0 -.334 -.334 -.545 -.68 -.545zm0 2.177c-.347 0 -.68 .21 -.68 .544 0 .334 .333 .544 .68 .544h7.905c.346 0 .68 -.21 .68 -.544 0 -.334 -.334 -.544 -.68 -.544zm-.013 2.19c-.346 0 -.68 .21 -.68 .544 0 .334 .334 .544 .68 .544h5.728c.347 0 .68 -.21 .68 -.544 0 -.334 -.333 -.545 -.68 -.545z",
            scale: 1.1,
            offsetX: 0.4,
            offsetY: -0.2
        ),
        evenOdd: true
    )

    static let instagram = Logo(
        path: SVGPathParser.path(
            from: "M7.0301 .084c-1.2768 .0602 -2.1487 .264 -2.911 .5634 -.7888 .3075 -1.4575 .72 -2.1228 1.3877 -.6652 .6677 -1.075 1.3368 -1.3802 2.127 -.2954 .7638 -.4956 1.6365 -.552 2.914 -.0564 1.2775 -.0689 1.6882 -.0626 4.947 .0062 3.2586 .0206 3.6671 .0825 4.9473 .061 1.2765 .264 2.1482 .5635 2.9107 .308 .7889 .72 1.4573 1.388 2.1228 .6679 .6655 1.3365 1.0743 2.1285 1.38 .7632 .295 1.6361 .4961 2.9134 .552 1.2773 .056 1.6884 .069 4.9462 .0627 3.2578 -.0062 3.668 -.0207 4.9478 -.0814 1.28 -.0607 2.147 -.2652 2.9098 -.5633 .7889 -.3086 1.4578 -.72 2.1228 -1.3881 .665 -.6682 1.0745 -1.3378 1.3795 -2.1284 .2957 -.7632 .4966 -1.636 .552 -2.9124 .056 -1.2809 .0692 -1.6898 .063 -4.948 -.0063 -3.2583 -.021 -3.6668 -.0817 -4.9465 -.0607 -1.2797 -.264 -2.1487 -.5633 -2.9117 -.3084 -.7889 -.72 -1.4568 -1.3876 -2.1228C21.2982 1.33 20.628 .9208 19.8378 .6165 19.074 .321 18.2017 .1197 16.9244 .0645 15.6471 .0093 15.236 -.005 11.977 .0014 8.718 .0076 8.31 .0215 7.0301 .0839m.1402 21.6932c-1.17 -.0509 -1.8053 -.2453 -2.2287 -.408 -.5606 -.216 -.96 -.4771 -1.3819 -.895 -.422 -.4178 -.6811 -.8186 -.9 -1.378 -.1644 -.4234 -.3624 -1.058 -.4171 -2.228 -.0595 -1.2645 -.072 -1.6442 -.079 -4.848 -.007 -3.2037 .0053 -3.583 .0607 -4.848 .05 -1.169 .2456 -1.805 .408 -2.2282 .216 -.5613 .4762 -.96 .895 -1.3816 .4188 -.4217 .8184 -.6814 1.3783 -.9003 .423 -.1651 1.0575 -.3614 2.227 -.4171 1.2655 -.06 1.6447 -.072 4.848 -.079 3.2033 -.007 3.5835 .005 4.8495 .0608 1.169 .0508 1.8053 .2445 2.228 .408 .5608 .216 .96 .4754 1.3816 .895 .4217 .4194 .6816 .8176 .9005 1.3787 .1653 .4217 .3617 1.056 .4169 2.2263 .0602 1.2655 .0739 1.645 .0796 4.848 .0058 3.203 -.0055 3.5834 -.061 4.848 -.051 1.17 -.245 1.8055 -.408 2.2294 -.216 .5604 -.4763 .96 -.8954 1.3814 -.419 .4215 -.8181 .6811 -1.3783 .9 -.4224 .1649 -1.0577 .3617 -2.2262 .4174 -1.2656 .0595 -1.6448 .072 -4.8493 .079 -3.2045 .007 -3.5825 -.006 -4.848 -.0608M16.953 5.5864A1.44 1.44 0 1 0 18.39 4.144a1.44 1.44 0 0 0 -1.437 1.4424M5.8385 12.012c.0067 3.4032 2.7706 6.1557 6.173 6.1493 3.4026 -.0065 6.157 -2.7701 6.1506 -6.1733 -.0065 -3.4032 -2.771 -6.1565 -6.174 -6.1498 -3.403 .0067 -6.156 2.771 -6.1496 6.1738M8 12.0077a4 4 0 1 1 4.008 3.9921A3.9996 3.9996 0 0 1 8 12.0077",
            scale: 0.66
        ),
        evenOdd: false
    )

    static let messenger = Logo(
        path: SVGPathParser.path(
            from: "M12 0C5.24 0 0 4.952 0 11.64c0 3.499 1.434 6.521 3.769 8.61a.96 .96 0 0 1 .323 .683l.065 2.135a.96 .96 0 0 0 1.347 .85l2.381 -1.053a.96 .96 0 0 1 .641 -.046A13 13 0 0 0 12 23.28c6.76 0 12 -4.952 12 -11.64S18.76 0 12 0m6.806 7.44c.522 -.03 .971 .567 .63 1.094l-4.178 6.457a.707 .707 0 0 1 -.977 .208l-3.87 -2.504a.44 .44 0 0 0 -.49 .007l-4.363 3.01c-.637 .438 -1.415 -.317 -.995 -.966l4.179 -6.457a.706 .706 0 0 1 .977 -.21l3.87 2.505c.15 .097 .344 .094 .491 -.007l4.362 -3.008a.7 .7 0 0 1 .364 -.13",
            scale: 0.66
        ),
        evenOdd: false
    )

    static let discord = Logo(
        path: SVGPathParser.path(
            from: "M20.317 4.3698a19.7913 19.7913 0 0 0 -4.8851 -1.5152 .0741 .0741 0 0 0 -.0785 .0371c-.211 .3753 -.4447 .8648 -.6083 1.2495 -1.8447 -.2762 -3.68 -.2762 -5.4868 0 -.1636 -.3933 -.4058 -.8742 -.6177 -1.2495a.077 .077 0 0 0 -.0785 -.037 19.7363 19.7363 0 0 0 -4.8852 1.515 .0699 .0699 0 0 0 -.0321 .0277C.5334 9.0458 -.319 13.5799 .0992 18.0578a.0824 .0824 0 0 0 .0312 .0561c2.0528 1.5076 4.0413 2.4228 5.9929 3.0294a.0777 .0777 0 0 0 .0842 -.0276c.4616 -.6304 .8731 -1.2952 1.226 -1.9942a.076 .076 0 0 0 -.0416 -.1057c-.6528 -.2476 -1.2743 -.5495 -1.8722 -.8923a.077 .077 0 0 1 -.0076 -.1277c.1258 -.0943 .2517 -.1923 .3718 -.2914a.0743 .0743 0 0 1 .0776 -.0105c3.9278 1.7933 8.18 1.7933 12.0614 0a.0739 .0739 0 0 1 .0785 .0095c.1202 .099 .246 .1981 .3728 .2924a.077 .077 0 0 1 -.0066 .1276 12.2986 12.2986 0 0 1 -1.873 .8914 .0766 .0766 0 0 0 -.0407 .1067c.3604 .698 .7719 1.3628 1.225 1.9932a.076 .076 0 0 0 .0842 .0286c1.961 -.6067 3.9495 -1.5219 6.0023 -3.0294a.077 .077 0 0 0 .0313 -.0552c.5004 -5.177 -.8382 -9.6739 -3.5485 -13.6604a.061 .061 0 0 0 -.0312 -.0286zM8.02 15.3312c-1.1825 0 -2.1569 -1.0857 -2.1569 -2.419 0 -1.3332 .9555 -2.4189 2.157 -2.4189 1.2108 0 2.1757 1.0952 2.1568 2.419 0 1.3332 -.9555 2.4189 -2.1569 2.4189zm7.9748 0c-1.1825 0 -2.1569 -1.0857 -2.1569 -2.419 0 -1.3332 .9554 -2.4189 2.1569 -2.4189 1.2108 0 2.1757 1.0952 2.1568 2.419 0 1.3332 -.946 2.4189 -2.1568 2.4189z",
            scale: 0.66
        ),
        evenOdd: false
    )

    static let linkedin = Logo(
        path: SVGPathParser.path(
            from: "M20.447 20.452h-3.554v-5.569c0 -1.328 -.027 -3.037 -1.852 -3.037 -1.853 0 -2.136 1.445 -2.136 2.939v5.667H9.351V9h3.414v1.561h.046c.477 -.9 1.637 -1.85 3.37 -1.85 3.601 0 4.267 2.37 4.267 5.455v6.286zM5.337 7.433c-1.144 0 -2.063 -.926 -2.063 -2.065 0 -1.138 .92 -2.063 2.063 -2.063 1.14 0 2.064 .925 2.064 2.063 0 1.139 -.925 2.065 -2.064 2.065zm1.782 13.019H3.555V9h3.564v11.452zM22.225 0H1.771C.792 0 0 .774 0 1.729v20.542C0 23.227 .792 24 1.771 24h20.451C23.2 24 24 23.227 24 22.271V1.729C24 .774 23.2 0 22.222 0h.003z",
            scale: 0.62
        ),
        evenOdd: false
    )

}

/// Draws a 24 x 24 viewBox path centred in the largest square that fits the rect.
private struct OmniaVectorShape: Shape {
    let vectorPath: Path

    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 24
        let transform = CGAffineTransform(
            a: s, b: 0, c: 0, d: s,
            tx: rect.midX - 12 * s,
            ty: rect.midY - 12 * s
        )
        return vectorPath.applying(transform)
    }
}

// MARK: - Network Badge

/// Rounded-square network badge: white logo on the network's colour (or gradient).
struct OmniaNetworkBadgeView: View {
    let network: OmniaNetwork
    var size: CGFloat = 14
    var outlined: Bool = true
    var outlineColor: Color = .black

    private var cornerRadius: CGFloat { size * 0.28 }
    private var outlineWidth: CGFloat { max(1, min(2, size * 0.1)) }

    var body: some View {
        let logo = OmniaNetworkLogos.logo(for: network)
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        ZStack {
            badgeFill(shape)
            OmniaVectorShape(vectorPath: logo.path)
                .fill(Color.white, style: FillStyle(eoFill: logo.evenOdd))
        }
        .frame(width: size, height: size)
        .background {
            if outlined {
                // Cutout ring: a larger rounded square behind the badge.
                RoundedRectangle(cornerRadius: cornerRadius + outlineWidth, style: .continuous)
                    .fill(outlineColor)
                    .frame(width: size + outlineWidth * 2, height: size + outlineWidth * 2)
            }
        }
        .accessibilityLabel(network.displayName)
    }

    @ViewBuilder
    private func badgeFill(_ shape: RoundedRectangle) -> some View {
        if let colors = network.gradientColors, !colors.isEmpty {
            shape.fill(
                LinearGradient(
                    colors: colors,
                    startPoint: .bottomLeading,
                    endPoint: .topTrailing
                )
            )
        } else {
            shape.fill(network.primaryColor)
        }
    }
}

// MARK: - omnia Logo Icon

/// The omnia logo, crisp at 12-18pt (notch tab bar, closed-notch wings).
struct OmniaLogoIcon: View {
    var size: CGFloat = 14
    var color: Color = .white

    var body: some View {
        OmniaLogoShape()
            .fill(color, style: FillStyle(eoFill: true))
            .frame(width: size, height: size)
    }
}

/// The official omnia "O" (from omnia-android's monochrome launcher icon):
/// a ring with an oval hole tilted 20°. Hole is 1/3 x 2/3 of the outer radius.
struct OmniaLogoShape: Shape {
    func path(in rect: CGRect) -> Path {
        let r = min(rect.width, rect.height) / 2
        let center = CGPoint(x: rect.midX, y: rect.midY)
        var path = Path()
        path.addEllipse(in: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
        let hole = Path(ellipseIn: CGRect(x: -r / 3, y: -r * 2 / 3, width: r * 2 / 3, height: r * 4 / 3))
        let tilt = CGAffineTransform(rotationAngle: 20 * .pi / 180)
            .concatenating(CGAffineTransform(translationX: center.x, y: center.y))
        path.addPath(hole, transform: tilt)
        return path
    }
}

// MARK: - Avatar

/// Circular avatar (photo, or tinted initials) with network badge(s) at the bottom-trailing corner.
struct OmniaAvatarView: View {
    let name: String
    let image: NSImage?
    let networks: [OmniaNetwork]
    var size: CGFloat = 28
    var showBadge: Bool = true
    var badgeOutlineColor: Color = .black

    var body: some View {
        avatar
            .frame(width: size, height: size)
            .overlay(alignment: .bottomTrailing) {
                if showBadge { badges }
            }
    }

    @ViewBuilder
    private var avatar: some View {
        if let image {
            Image(nsImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: size, height: size)
                .clipShape(Circle())
        } else {
            ZStack {
                Circle().fill(tint.background)
                Text(initials)
                    .font(.system(size: size * (initials.count > 1 ? 0.36 : 0.44), weight: .bold))
                    .foregroundStyle(tint.letter)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
            }
        }
    }

    @ViewBuilder
    private var badges: some View {
        let shown = Array(networks.prefix(2))
        if shown.count == 1, let network = shown.first {
            let d = size * 0.44
            OmniaNetworkBadgeView(network: network, size: d, outlineColor: badgeOutlineColor)
                .offset(x: d * 0.2, y: d * 0.2)
        } else if shown.count > 1 {
            let d = size * 0.38
            HStack(spacing: -d * 0.35) {
                ForEach(Array(shown.enumerated()), id: \.offset) { _, network in
                    OmniaNetworkBadgeView(network: network, size: d, outlineColor: badgeOutlineColor)
                }
            }
            .offset(x: d * 0.2, y: d * 0.2)
        }
    }

    // MARK: Initials & tint

    private var initials: String {
        let words = name.split(whereSeparator: { $0.isWhitespace })
        let letters = words.compactMap { word -> String? in
            // First letter/digit; non-ASCII symbols (emoji) also count so they aren't skipped.
            guard let first = word.first(where: { $0.isLetter || $0.isNumber || !$0.isASCII }) else {
                return nil
            }
            return String(first).uppercased()
        }
        switch letters.count {
        case 0: return "?"
        case 1: return letters[0]
        default: return letters[0] + letters[letters.count - 1]
        }
    }

    /// Bright tint with a dark letter; stable per name (FNV-1a, not the randomly seeded `hashValue`).
    private var tint: (background: Color, letter: Color) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return (OmniaBrand.purple, .white)
        }
        var hash: UInt64 = 0xcbf29ce484222325
        for scalar in trimmed.lowercased().unicodeScalars {
            hash ^= UInt64(scalar.value)
            hash = hash &* 0x100000001b3
        }
        let hue = Double(hash % 360) / 360.0
        return (
            Color(hue: hue, saturation: 0.42, brightness: 0.92),
            Color(hue: hue, saturation: 0.70, brightness: 0.20)
        )
    }
}
