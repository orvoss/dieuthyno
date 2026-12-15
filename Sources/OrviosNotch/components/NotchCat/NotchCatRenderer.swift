//
//  NotchCatRenderer.swift
//  boringNotch
//
//  Vector Canvas renderer for the cat.
//

import SwiftUI

// MARK: - Vector Canvas Renderer

enum NotchCatEyeStyle {
    case open
    case halfClosed
    case closedBlink
    case closedSleeping
    case happySquint
}

enum NotchCatRenderer {
    static func draw(
        in context: GraphicsContext,
        size: CGSize,
        snapshot: NotchCatRenderSnapshot,
        style: NotchCatStyle,
        tunnelRange: ClosedRange<CGFloat>? = nil
    ) {
        let palette = NotchCatPalette.forStyle(style)
        let isWingMode = tunnelRange != nil
        let heightFitScale = min(1.0, max(0.72, (size.height - 4.0) / 22.0))
        let catScale: CGFloat = isWingMode ? min(0.88, heightFitScale) : heightFitScale
        let bottomMargin: CGFloat = size.height >= 30 ? 5.0 : 3.0
        let groundY = size.height - bottomMargin

        var catCtx = context
        catCtx.translateBy(x: snapshot.x, y: groundY)
        catCtx.scaleBy(x: snapshot.facingRight ? catScale : -catScale, y: catScale)

        switch snapshot.activity {
        case .running:
            drawRunning(in: catCtx, palette: palette, snapshot: snapshot)
        case .sitting:
            drawSitting(in: catCtx, palette: palette, snapshot: snapshot)
        case .lyingDown:
            drawLyingDown(in: catCtx, palette: palette, snapshot: snapshot)
        case .sleeping:
            drawSleeping(in: catCtx, palette: palette, snapshot: snapshot)
            drawSleepingZs(in: context, groundY: groundY, scale: catScale, snapshot: snapshot)
        case .stretching:
            drawStretching(in: catCtx, palette: palette, snapshot: snapshot)
        }

        // Mask the center hardware camera cutout so the cat cleanly ducks into and emerges from the notch.
        if let tunnel = tunnelRange, tunnel.upperBound > tunnel.lowerBound {
            let maskRect = CGRect(
                x: tunnel.lowerBound,
                y: 0,
                width: tunnel.upperBound - tunnel.lowerBound,
                height: size.height
            )
            context.fill(Path(maskRect), with: .color(.black))
        }
    }

    // MARK: Running

    private static func drawRunning(
        in context: GraphicsContext,
        palette: NotchCatPalette,
        snapshot: NotchCatRenderSnapshot
    ) {
        let p = snapshot.runCycle
        let stride = sin(p)
        let strideOpp = sin(p + .pi)
        let bounce = -CGFloat(abs(sin(p))) * 1.7
        let pitch = cos(p) * 0.055

        // Subtle tiny paw dust puffs behind the cat
        for i in 0..<2 {
            let phase = (p / (.pi * 2.0) + Double(i) * 0.5).truncatingRemainder(dividingBy: 1.0)
            let puffX = -8.5 - CGFloat(phase) * 9.0
            let puffY = -1.4 - CGFloat(phase) * 2.6
            let puffR = 1.1 + CGFloat(phase) * 0.9
            let puffAlpha = (1.0 - phase) * 0.24
            let puffRect = CGRect(x: puffX - puffR, y: puffY - puffR, width: puffR * 2, height: puffR * 2)
            context.fill(Path(ellipseIn: puffRect), with: .color(Color.white.opacity(puffAlpha)))
        }

        var ctx = context
        ctx.translateBy(x: 0, y: bounce)
        ctx.rotate(by: .radians(pitch))

        // Tail streaming behind
        let tailSway = CGFloat(sin(p * 0.75)) * 1.8
        let tailTipY = -12.6 + CGFloat(cos(p * 0.75)) * 1.4
        var tail = Path()
        tail.move(to: CGPoint(x: -6.4, y: -7.6))
        tail.addQuadCurve(
            to: CGPoint(x: -13.8, y: tailTipY),
            control: CGPoint(x: -11.0, y: -8.8 + tailSway)
        )
        strokeTail(tail, in: ctx, palette: palette, lineWidth: 2.2)

        // Far legs
        let farHindFoot = CGPoint(x: -5.2 + CGFloat(strideOpp) * 3.8, y: -0.7 - CGFloat(max(0, -strideOpp)) * 1.5)
        let farFrontFoot = CGPoint(x: 4.4 + CGFloat(stride) * 3.8, y: -0.7 - CGFloat(max(0, stride)) * 1.5)
        drawLeg(from: CGPoint(x: -4.4, y: -5.4), to: farHindFoot, color: palette.secondary, pawColor: palette.belly, in: ctx)
        drawLeg(from: CGPoint(x: 3.8, y: -5.4), to: farFrontFoot, color: palette.secondary, pawColor: palette.belly, in: ctx)

        // Body capsule
        let bodyRect = CGRect(x: -7.6, y: -10.0, width: 13.8, height: 6.3)
        let bodyPath = Path(roundedRect: bodyRect, cornerRadius: 3.1)
        fillShape(bodyPath, in: ctx, color: palette.primary, rim: palette.rimOutline)

        // Soft belly patch & coat markings clipped cleanly to body silhouette
        var bodyClip = ctx
        bodyClip.clip(to: bodyPath)
        let bellyPath = Path(ellipseIn: CGRect(x: -3.4, y: -6.2, width: 8.4, height: 2.8))
        bodyClip.fill(bellyPath, with: .color(palette.belly.opacity(0.9)))
        drawBackMarkings(in: bodyClip, palette: palette, bodyTopY: -10.0, startX: -4.2, count: 3, spacing: 2.5)

        // Near legs
        let nearHindFoot = CGPoint(x: -5.4 + CGFloat(stride) * 4.0, y: -0.5 - CGFloat(max(0, stride)) * 1.6)
        let nearFrontFoot = CGPoint(x: 4.2 + CGFloat(strideOpp) * 4.0, y: -0.5 - CGFloat(max(0, -strideOpp)) * 1.6)
        drawLeg(from: CGPoint(x: -4.8, y: -5.2), to: nearHindFoot, color: palette.primary, pawColor: palette.belly, in: ctx)
        drawLeg(from: CGPoint(x: 3.5, y: -5.2), to: nearFrontFoot, color: palette.primary, pawColor: palette.belly, in: ctx)

        // Head
        let eyeStyle: NotchCatEyeStyle = snapshot.blinkAmount > 0.55 ? .closedBlink : .open
        drawHead(
            in: ctx,
            palette: palette,
            center: CGPoint(x: 7.4, y: -10.8),
            radiusX: 4.9,
            radiusY: 4.2,
            eyeStyle: eyeStyle,
            earTwitch: snapshot.earTwitch,
            headTilt: -pitch * 0.5,
            isFrontFacing: false
        )
    }

    // MARK: Sitting

    private static func drawSitting(
        in context: GraphicsContext,
        palette: NotchCatPalette,
        snapshot: NotchCatRenderSnapshot
    ) {
        let breath = CGFloat(sin(snapshot.totalTime * 2.4)) * 0.35
        let tailWave = CGFloat(sin(snapshot.totalTime * 2.1)) * 2.3
        let headBob = sin(snapshot.totalTime * 1.15) * 0.045

        // Gently swishing tail behind
        var tail = Path()
        tail.move(to: CGPoint(x: -4.2, y: -2.2))
        tail.addQuadCurve(
            to: CGPoint(x: -10.4 + tailWave * 0.45, y: -7.8 + CGFloat(cos(snapshot.totalTime * 2.1)) * 1.2),
            control: CGPoint(x: -9.6, y: -2.0)
        )
        strokeTail(tail, in: context, palette: palette, lineWidth: 2.3)

        // Plump sitting silhouette
        let bodyRect = CGRect(x: -5.6, y: -10.2 - breath, width: 11.2, height: 10.0 + breath)
        let bodyPath = Path(roundedRect: bodyRect, cornerRadius: 5.0)
        fillShape(bodyPath, in: context, color: palette.primary, rim: palette.rimOutline)

        // Cozy chest bib & markings clipped cleanly to sitting body
        var bodyClip = context
        bodyClip.clip(to: bodyPath)
        let bibPath = Path(ellipseIn: CGRect(x: -0.6, y: -8.6 - breath * 0.5, width: 5.4, height: 7.6))
        bodyClip.fill(bibPath, with: .color(palette.belly.opacity(0.95)))

        if let patchA = palette.patchA {
            bodyClip.fill(Path(ellipseIn: CGRect(x: -5.6, y: -8.2, width: 4.8, height: 5.0)), with: .color(patchA))
        }
        if let patchB = palette.patchB {
            bodyClip.fill(Path(ellipseIn: CGRect(x: -5.0, y: -4.2, width: 4.0, height: 3.6)), with: .color(patchB))
        }
        if let stripe = palette.stripe {
            for i in 0..<2 {
                var s = Path()
                let sy = -7.2 + CGFloat(i) * 2.4
                s.move(to: CGPoint(x: -5.4, y: sy))
                s.addLine(to: CGPoint(x: -2.2, y: sy + 0.5))
                bodyClip.stroke(s, with: .color(stripe), style: StrokeStyle(lineWidth: 1.1, lineCap: .round))
            }
        }

        // Cute front paws neatly together
        let leftPaw = Path(roundedRect: CGRect(x: 0.4, y: -2.0, width: 2.6, height: 2.0), cornerRadius: 1.0)
        let rightPaw = Path(roundedRect: CGRect(x: 3.2, y: -2.0, width: 2.6, height: 2.0), cornerRadius: 1.0)
        context.fill(leftPaw, with: .color(palette.belly))
        context.fill(rightPaw, with: .color(palette.belly))

        // Head
        let eyeStyle: NotchCatEyeStyle = snapshot.blinkAmount > 0.5 ? .closedBlink : .open
        drawHead(
            in: context,
            palette: palette,
            center: CGPoint(x: 1.4, y: -12.6 - breath * 0.7),
            radiusX: 4.9,
            radiusY: 4.3,
            eyeStyle: eyeStyle,
            earTwitch: snapshot.earTwitch,
            headTilt: headBob,
            isFrontFacing: true
        )
    }

    // MARK: Lying Down (Loaf / Sphinx)

    private static func drawLyingDown(
        in context: GraphicsContext,
        palette: NotchCatPalette,
        snapshot: NotchCatRenderSnapshot
    ) {
        let breath = CGFloat(sin(snapshot.totalTime * 2.0)) * 0.45
        let tailFlick = CGFloat(sin(snapshot.totalTime * 1.6)) * 1.7

        // Lazy tail resting behind with flicking tip
        var tail = Path()
        tail.move(to: CGPoint(x: -7.8, y: -2.2))
        tail.addQuadCurve(
            to: CGPoint(x: -14.6, y: -4.5 + tailFlick),
            control: CGPoint(x: -12.2, y: -1.4)
        )
        strokeTail(tail, in: context, palette: palette, lineWidth: 2.3)

        // Cozy rounded loaf body resting on the bar
        let bodyRect = CGRect(x: -8.8, y: -7.6 - breath, width: 16.0, height: 7.5 + breath)
        let bodyPath = Path(roundedRect: bodyRect, cornerRadius: 3.7)
        fillShape(bodyPath, in: context, color: palette.primary, rim: palette.rimOutline)

        // Soft chest highlight & coat markings clipped cleanly to loaf body
        var bodyClip = context
        bodyClip.clip(to: bodyPath)
        bodyClip.fill(
            Path(ellipseIn: CGRect(x: 2.8, y: -5.4, width: 4.4, height: 4.8)),
            with: .color(palette.belly.opacity(0.92))
        )
        drawBackMarkings(in: bodyClip, palette: palette, bodyTopY: -7.6 - breath, startX: -5.2, count: 3, spacing: 2.8)

        // Two adorable sphinx paws tucked in front
        let backPaw = Path(roundedRect: CGRect(x: 5.4, y: -2.2, width: 3.4, height: 2.1), cornerRadius: 1.0)
        let frontPaw = Path(roundedRect: CGRect(x: 7.4, y: -2.0, width: 3.4, height: 2.0), cornerRadius: 1.0)
        context.fill(backPaw, with: .color(palette.secondary))
        context.fill(frontPaw, with: .color(palette.belly))

        // Relaxed head with occasional sleepy slow-blinks
        let eyeStyle: NotchCatEyeStyle
        if snapshot.blinkAmount > 0.65 {
            eyeStyle = .closedBlink
        } else if snapshot.blinkAmount > 0.25 {
            eyeStyle = .halfClosed
        } else {
            eyeStyle = .open
        }

        drawHead(
            in: context,
            palette: palette,
            center: CGPoint(x: 5.8, y: -9.0 - breath * 0.55),
            radiusX: 4.8,
            radiusY: 4.1,
            eyeStyle: eyeStyle,
            earTwitch: snapshot.earTwitch,
            headTilt: 0.03,
            isFrontFacing: false
        )
    }

    // MARK: Sleeping (Curled-up Ball)

    private static func drawSleeping(
        in context: GraphicsContext,
        palette: NotchCatPalette,
        snapshot: NotchCatRenderSnapshot
    ) {
        let breath = CGFloat(sin(snapshot.totalTime * 1.75)) * 0.55

        // Snug curled-up cat crescent/oval
        let bodyRect = CGRect(x: -8.6, y: -8.4 - breath, width: 17.2, height: 8.2 + breath)
        let bodyPath = Path(roundedRect: bodyRect, cornerRadius: 4.1)
        fillShape(bodyPath, in: context, color: palette.primary, rim: palette.rimOutline)

        // Markings across curled back clipped cleanly to body
        var bodyClip = context
        bodyClip.clip(to: bodyPath)
        drawBackMarkings(in: bodyClip, palette: palette, bodyTopY: -8.4 - breath, startX: -5.4, count: 3, spacing: 2.6)

        // Head tucked cozily on the front side
        drawHead(
            in: context,
            palette: palette,
            center: CGPoint(x: 3.8, y: -5.2 - breath * 0.35),
            radiusX: 4.4,
            radiusY: 3.7,
            eyeStyle: .closedSleeping,
            earTwitch: snapshot.earTwitch * 0.55,
            headTilt: 0.12,
            isFrontFacing: false
        )

        // Cozy tail wrapped around the base
        var wrappedTail = Path()
        wrappedTail.move(to: CGPoint(x: -7.0, y: -2.0))
        wrappedTail.addQuadCurve(
            to: CGPoint(x: 1.8, y: -1.2),
            control: CGPoint(x: -2.8, y: 0.3)
        )
        strokeTail(wrappedTail, in: context, palette: palette, lineWidth: 2.2)
    }

    private static func drawSleepingZs(
        in context: GraphicsContext,
        groundY: CGFloat,
        scale: CGFloat,
        snapshot: NotchCatRenderSnapshot
    ) {
        guard snapshot.activityElapsed > 0.35 else { return }
        let fadeIn = min(1.0, (snapshot.activityElapsed - 0.35) / 0.5)
        let dir: CGFloat = snapshot.facingRight ? 1.0 : -1.0
        let originX = snapshot.x + dir * 5.0 * scale

        for i in 0..<3 {
            let phase = (snapshot.activityElapsed * 0.38 + Double(i) * 0.333).truncatingRemainder(dividingBy: 1.0)
            let alpha = sin(phase * .pi) * 0.78 * fadeIn
            guard alpha > 0.03 else { continue }

            let zX = originX + dir * CGFloat(phase) * 5.2 * scale + CGFloat(sin(phase * .pi * 2.0)) * 1.1 * scale
            let zY = groundY - (10.4 + CGFloat(phase) * 8.0) * scale
            let sz = (2.7 + CGFloat(phase) * 1.9) * scale

            var zPath = Path()
            zPath.move(to: CGPoint(x: zX - sz * 0.5, y: zY - sz * 0.5))
            zPath.addLine(to: CGPoint(x: zX + sz * 0.5, y: zY - sz * 0.5))
            zPath.addLine(to: CGPoint(x: zX - sz * 0.5, y: zY + sz * 0.5))
            zPath.addLine(to: CGPoint(x: zX + sz * 0.5, y: zY + sz * 0.5))

            context.stroke(
                zPath,
                with: .color(Color.white.opacity(alpha)),
                style: StrokeStyle(lineWidth: 0.95, lineCap: .round, lineJoin: .round)
            )
        }
    }

    // MARK: Stretching (Big Cat Stretch)

    private static func drawStretching(
        in context: GraphicsContext,
        palette: NotchCatPalette,
        snapshot: NotchCatRenderSnapshot
    ) {
        let progress = min(max(snapshot.activityElapsed / max(snapshot.activityDuration, 0.01), 0), 1)
        let s = CGFloat(sin(progress * .pi))

        // Tall happy tail straight up with a tiny curved hook
        var tail = Path()
        tail.move(to: CGPoint(x: -6.2, y: -9.4 - s * 1.4))
        tail.addCurve(
            to: CGPoint(x: -9.4, y: -16.8 - s * 1.6),
            control1: CGPoint(x: -7.8, y: -13.5 - s * 1.4),
            control2: CGPoint(x: -6.4, y: -17.4 - s * 1.6)
        )
        strokeTail(tail, in: context, palette: palette, lineWidth: 2.2)

        // Back legs planted firmly, rump raised
        drawLeg(from: CGPoint(x: -5.4, y: -9.0 - s * 1.2), to: CGPoint(x: -6.2, y: -0.6), color: palette.secondary, pawColor: palette.belly, in: context)
        drawLeg(from: CGPoint(x: -4.2, y: -9.0 - s * 1.2), to: CGPoint(x: -4.4, y: -0.6), color: palette.primary, pawColor: palette.belly, in: context)

        // Swooping arched stretch body
        var torso = Path()
        torso.move(to: CGPoint(x: -6.8, y: -9.8 - s * 1.4))
        torso.addQuadCurve(
            to: CGPoint(x: 4.8 + s * 1.2, y: -4.8 + s * 1.1),
            control: CGPoint(x: -0.8, y: -7.2 + s * 1.4)
        )
        torso.addQuadCurve(
            to: CGPoint(x: 3.4 + s * 0.8, y: -1.8 + s * 0.4),
            control: CGPoint(x: 5.4 + s * 1.2, y: -2.4)
        )
        torso.addQuadCurve(
            to: CGPoint(x: -6.8, y: -5.2 - s * 0.6),
            control: CGPoint(x: -1.8, y: -2.6 + s * 0.6)
        )
        torso.closeSubpath()
        fillShape(torso, in: context, color: palette.primary, rim: palette.rimOutline)

        var torsoClip = context
        torsoClip.clip(to: torso)
        drawBackMarkings(in: torsoClip, palette: palette, bodyTopY: -9.2 - s * 0.8, startX: -4.4, count: 3, spacing: 2.6)

        // Front paws extended forward along the bar
        drawLeg(from: CGPoint(x: 3.4, y: -3.2 + s * 0.6), to: CGPoint(x: 9.6 + s * 2.6, y: -0.8), color: palette.secondary, pawColor: palette.belly, in: context)
        drawLeg(from: CGPoint(x: 4.2, y: -3.0 + s * 0.6), to: CGPoint(x: 11.0 + s * 2.8, y: -0.6), color: palette.primary, pawColor: palette.belly, in: context)

        // Head dipped forward with blissful squint
        drawHead(
            in: context,
            palette: palette,
            center: CGPoint(x: 7.0 + s * 1.4, y: -6.6 + s * 0.8),
            radiusX: 4.7,
            radiusY: 4.0,
            eyeStyle: s > 0.25 ? .happySquint : .open,
            earTwitch: 0,
            headTilt: Double(s) * 0.14,
            isFrontFacing: false
        )
    }

    // MARK: Shared Primitives

    private static func drawHead(
        in context: GraphicsContext,
        palette: NotchCatPalette,
        center: CGPoint,
        radiusX: CGFloat,
        radiusY: CGFloat,
        eyeStyle: NotchCatEyeStyle,
        earTwitch: Double,
        headTilt: Double,
        isFrontFacing: Bool
    ) {
        var ctx = context
        ctx.translateBy(x: center.x, y: center.y)
        ctx.rotate(by: .radians(headTilt))

        // Back (left) ear
        var backEar = Path()
        backEar.move(to: CGPoint(x: -radiusX * 0.72, y: -radiusY * 0.36))
        backEar.addLine(to: CGPoint(x: -radiusX * 0.56, y: -radiusY * 1.62))
        backEar.addLine(to: CGPoint(x: -radiusX * 0.04, y: -radiusY * 0.74))
        backEar.closeSubpath()
        fillShape(backEar, in: ctx, color: isFrontFacing ? palette.primary : palette.secondary, rim: palette.rimOutline)

        var backInner = Path()
        backInner.move(to: CGPoint(x: -radiusX * 0.58, y: -radiusY * 0.52))
        backInner.addLine(to: CGPoint(x: -radiusX * 0.50, y: -radiusY * 1.32))
        backInner.addLine(to: CGPoint(x: -radiusX * 0.18, y: -radiusY * 0.76))
        backInner.closeSubpath()
        ctx.fill(backInner, with: .color(palette.innerEar))

        // Front (right) ear with optional twitch
        let twitchX = CGFloat(earTwitch) * 1.2
        let twitchY = abs(CGFloat(earTwitch)) * 0.65
        var frontEar = Path()
        frontEar.move(to: CGPoint(x: radiusX * 0.08, y: -radiusY * 0.76))
        frontEar.addLine(to: CGPoint(x: radiusX * 0.58 + twitchX, y: -radiusY * 1.64 + twitchY))
        frontEar.addLine(to: CGPoint(x: radiusX * 0.76, y: -radiusY * 0.36))
        frontEar.closeSubpath()
        fillShape(frontEar, in: ctx, color: palette.primary, rim: palette.rimOutline)

        var frontInner = Path()
        frontInner.move(to: CGPoint(x: radiusX * 0.22, y: -radiusY * 0.76))
        frontInner.addLine(to: CGPoint(x: radiusX * 0.52 + twitchX * 0.8, y: -radiusY * 1.34 + twitchY))
        frontInner.addLine(to: CGPoint(x: radiusX * 0.62, y: -radiusY * 0.50))
        frontInner.closeSubpath()
        ctx.fill(frontInner, with: .color(palette.innerEar))

        // Head oval
        let headRect = CGRect(x: -radiusX, y: -radiusY, width: radiusX * 2, height: radiusY * 2)
        let headPath = Path(ellipseIn: headRect)
        fillShape(headPath, in: ctx, color: palette.primary, rim: palette.rimOutline)

        // Head coat markings & muzzle clipped cleanly inside the head silhouette
        var headClip = ctx
        headClip.clip(to: headPath)

        // Calico temple patch
        if let patchA = palette.patchA {
            let patch = Path(ellipseIn: CGRect(x: -radiusX * 0.95, y: -radiusY * 0.98, width: radiusX * 1.05, height: radiusY * 0.96))
            headClip.fill(patch, with: .color(patchA.opacity(0.92)))
        }

        // Forehead tabby ticks
        if let stripe = palette.stripe {
            let tickBaseX: CGFloat = isFrontFacing ? 0.0 : 0.9
            for dx in [-1.1, 0.0, 1.1] as [CGFloat] {
                var tick = Path()
                tick.move(to: CGPoint(x: tickBaseX + dx, y: -radiusY + 0.3))
                tick.addLine(to: CGPoint(x: tickBaseX + dx * 0.85, y: -radiusY + 2.1))
                headClip.stroke(tick, with: .color(stripe), style: StrokeStyle(lineWidth: 0.8, lineCap: .round))
            }
        }

        // Soft muzzle highlight
        let muzzleCenterX: CGFloat = isFrontFacing ? 0.2 : 1.5
        let muzzleRect = CGRect(
            x: muzzleCenterX - radiusX * 0.44,
            y: radiusY * 0.05,
            width: radiusX * 0.88,
            height: radiusY * 0.78
        )
        headClip.fill(Path(ellipseIn: muzzleRect), with: .color(palette.belly.opacity(0.92)))

        // Eyes
        let leftEyeX: CGFloat = isFrontFacing ? -1.65 : -0.35
        let rightEyeX: CGFloat = isFrontFacing ? 2.05 : 2.85
        let eyeY: CGFloat = -0.35
        drawEye(at: CGPoint(x: leftEyeX, y: eyeY), style: eyeStyle, palette: palette, in: ctx)
        drawEye(at: CGPoint(x: rightEyeX, y: eyeY), style: eyeStyle, palette: palette, in: ctx)

        // Tiny pink nose
        let noseX: CGFloat = isFrontFacing ? 0.2 : 1.55
        let noseRect = CGRect(x: noseX - 0.75, y: 0.65, width: 1.5, height: 1.05)
        ctx.fill(Path(ellipseIn: noseRect), with: .color(palette.nose))

        // Tiny whiskers
        var whiskers = Path()
        whiskers.move(to: CGPoint(x: radiusX * 0.72, y: 0.8))
        whiskers.addLine(to: CGPoint(x: radiusX * 1.24, y: 0.35))
        whiskers.move(to: CGPoint(x: radiusX * 0.72, y: 1.6))
        whiskers.addLine(to: CGPoint(x: radiusX * 1.20, y: 2.05))
        if isFrontFacing {
            whiskers.move(to: CGPoint(x: -radiusX * 0.72, y: 0.8))
            whiskers.addLine(to: CGPoint(x: -radiusX * 1.24, y: 0.35))
            whiskers.move(to: CGPoint(x: -radiusX * 0.72, y: 1.6))
            whiskers.addLine(to: CGPoint(x: -radiusX * 1.20, y: 2.05))
        }
        ctx.stroke(whiskers, with: .color(palette.whisker), style: StrokeStyle(lineWidth: 0.55, lineCap: .round))
    }

    private static func drawEye(
        at point: CGPoint,
        style: NotchCatEyeStyle,
        palette: NotchCatPalette,
        in context: GraphicsContext
    ) {
        switch style {
        case .open:
            let eyeRect = CGRect(x: point.x - 0.85, y: point.y - 1.05, width: 1.7, height: 2.1)
            context.fill(Path(ellipseIn: eyeRect), with: .color(palette.eye))
            let catchlight = CGRect(x: point.x + 0.05, y: point.y - 0.82, width: 0.68, height: 0.68)
            context.fill(Path(ellipseIn: catchlight), with: .color(palette.eyeHighlight))

        case .halfClosed:
            let lowerRect = CGRect(x: point.x - 0.85, y: point.y - 0.2, width: 1.7, height: 1.1)
            context.fill(Path(ellipseIn: lowerRect), with: .color(palette.eye))
            var lid = Path()
            lid.move(to: CGPoint(x: point.x - 1.0, y: point.y - 0.1))
            lid.addLine(to: CGPoint(x: point.x + 1.0, y: point.y - 0.1))
            context.stroke(lid, with: .color(palette.closedEye), style: StrokeStyle(lineWidth: 0.95, lineCap: .round))

        case .closedBlink:
            var line = Path()
            line.move(to: CGPoint(x: point.x - 0.95, y: point.y + 0.1))
            line.addQuadCurve(
                to: CGPoint(x: point.x + 0.95, y: point.y + 0.1),
                control: CGPoint(x: point.x, y: point.y + 0.55)
            )
            context.stroke(line, with: .color(palette.closedEye), style: StrokeStyle(lineWidth: 1.05, lineCap: .round))

        case .closedSleeping:
            var arc = Path()
            arc.move(to: CGPoint(x: point.x - 0.95, y: point.y - 0.15))
            arc.addQuadCurve(
                to: CGPoint(x: point.x + 0.95, y: point.y - 0.15),
                control: CGPoint(x: point.x, y: point.y + 0.95)
            )
            context.stroke(arc, with: .color(palette.closedEye), style: StrokeStyle(lineWidth: 1.05, lineCap: .round))

        case .happySquint:
            var arc = Path()
            arc.move(to: CGPoint(x: point.x - 0.95, y: point.y + 0.45))
            arc.addQuadCurve(
                to: CGPoint(x: point.x + 0.95, y: point.y + 0.45),
                control: CGPoint(x: point.x, y: point.y - 0.85)
            )
            context.stroke(arc, with: .color(palette.closedEye), style: StrokeStyle(lineWidth: 1.05, lineCap: .round))
        }
    }

    private static func drawLeg(
        from start: CGPoint,
        to end: CGPoint,
        color: Color,
        pawColor: Color,
        in context: GraphicsContext
    ) {
        var path = Path()
        path.move(to: start)
        path.addLine(to: end)
        context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 2.1, lineCap: .round))

        // Cute tiny paw tip / mitten
        let pawRect = CGRect(x: end.x - 1.15, y: end.y - 0.95, width: 2.3, height: 1.9)
        context.fill(Path(ellipseIn: pawRect), with: .color(pawColor))
    }

    private static func strokeTail(
        _ path: Path,
        in context: GraphicsContext,
        palette: NotchCatPalette,
        lineWidth: CGFloat
    ) {
        if let rim = palette.rimOutline {
            context.stroke(path, with: .color(rim), style: StrokeStyle(lineWidth: lineWidth + 1.1, lineCap: .round, lineJoin: .round))
        }
        context.stroke(path, with: .color(palette.primary), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
    }

    private static func fillShape(
        _ path: Path,
        in context: GraphicsContext,
        color: Color,
        rim: Color?
    ) {
        context.fill(path, with: .color(color))
        if let rim {
            context.stroke(path, with: .color(rim), style: StrokeStyle(lineWidth: 0.75, lineCap: .round, lineJoin: .round))
        }
    }

    private static func drawBackMarkings(
        in context: GraphicsContext,
        palette: NotchCatPalette,
        bodyTopY: CGFloat,
        startX: CGFloat,
        count: Int,
        spacing: CGFloat
    ) {
        if let stripe = palette.stripe {
            for i in 0..<count {
                let x = startX + CGFloat(i) * spacing
                var s = Path()
                s.move(to: CGPoint(x: x, y: bodyTopY + 0.4))
                s.addLine(to: CGPoint(x: x - 0.4, y: bodyTopY + 2.8))
                context.stroke(s, with: .color(stripe), style: StrokeStyle(lineWidth: 1.15, lineCap: .round))
            }
        }
        if let patchA = palette.patchA {
            context.fill(
                Path(ellipseIn: CGRect(x: startX - 1.2, y: bodyTopY + 0.4, width: 4.8, height: 3.4)),
                with: .color(patchA)
            )
        }
        if let patchB = palette.patchB {
            context.fill(
                Path(ellipseIn: CGRect(x: startX + 3.2, y: bodyTopY + 1.2, width: 4.0, height: 3.0)),
                with: .color(patchB)
            )
        }
    }
}
