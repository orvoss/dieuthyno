//
//  NotchCatSimulation.swift
//  boringNotch
//
//  Simulation state machine driving the cat's movement and activities.
//

import SwiftUI

// MARK: - Simulation State Machine

struct NotchCatRenderSnapshot {
    let x: CGFloat
    let facingRight: Bool
    let activity: NotchCatActivity
    let activityElapsed: Double
    let activityDuration: Double
    let runCycle: Double
    let totalTime: Double
    let blinkAmount: Double
    let earTwitch: Double
}

/// Non-Observable simulation controller driven cleanly by `TimelineView` + `Canvas`.
/// Keeping mutable simulation fields outside `@State` avoids SwiftUI view-update warnings
/// and per-frame view-tree diffing.
final class NotchCatSimulation {
    private var lastDate: Date?
    private var initializedWidth: Bool = false

    private var x: CGFloat = 34
    private var targetX: CGFloat = 136
    private var facingRight: Bool = true
    private var activity: NotchCatActivity = .running
    private var activityElapsed: Double = 0
    private var activityDuration: Double = 4.0
    private var runSpeed: CGFloat = 50
    private var runCycle: Double = 0
    private var totalTime: Double = 0

    // Natural micro-animations
    private var nextBlinkIn: Double = 2.4
    private var blinkTimer: Double = 0
    private var blinkDuration: Double = 0.16

    private var nextEarTwitchIn: Double = 4.2
    private var earTwitchTimer: Double = 0
    private let earTwitchDuration: Double = 0.22

    private let edgePadding: CGFloat = 20

    private func bounds(for width: CGFloat, tunnelRange: ClosedRange<CGFloat>? = nil) -> (minX: CGFloat, maxX: CGFloat) {
        let padding: CGFloat = tunnelRange != nil ? 14 : edgePadding
        let half = width * 0.5
        let minX = min(half, padding)
        let maxX = max(half, width - padding)
        return (minX, maxX)
    }

    private func wingRestPositions(width: CGFloat, tunnelRange: ClosedRange<CGFloat>) -> (left: CGFloat, right: CGFloat) {
        let leftWingWidth = max(0, tunnelRange.lowerBound)
        let rightWingWidth = max(0, width - tunnelRange.upperBound)
        let leftX = max(14, leftWingWidth * 0.5 + 0.5)
        let rightX = min(width - 14, width - rightWingWidth * 0.5 - 0.5)
        return (leftX, rightX)
    }

    func step(
        now: Date,
        width: CGFloat,
        reduceMotion: Bool,
        tunnelRange: ClosedRange<CGFloat>? = nil
    ) -> NotchCatRenderSnapshot {
        let (minX, maxX) = bounds(for: width, tunnelRange: tunnelRange)

        if !initializedWidth && width > 1 {
            initializedWidth = true
            if let tunnel = tunnelRange {
                let wings = wingRestPositions(width: width, tunnelRange: tunnel)
                if reduceMotion {
                    x = wings.right
                    targetX = wings.right
                    facingRight = false
                    activity = .sleeping
                    activityElapsed = 1.5
                    activityDuration = 12.0
                } else {
                    x = wings.left
                    targetX = wings.right
                    facingRight = true
                    activity = .running
                    runSpeed = CGFloat.random(in: 44...54)
                    activityElapsed = 0
                    activityDuration = 5.0
                }
            } else if reduceMotion {
                x = (minX + maxX) * 0.52
                targetX = x
                facingRight = true
                activity = .sleeping
                activityElapsed = 1.5
                activityDuration = 12.0
            } else {
                x = minX + 6
                targetX = minX + (maxX - minX) * CGFloat.random(in: 0.65...0.95)
                facingRight = true
                activity = .running
                runSpeed = CGFloat.random(in: 44...56)
                activityElapsed = 0
                activityDuration = 5.0
            }
        }

        let dt: Double
        if let last = lastDate {
            dt = min(max(0, now.timeIntervalSince(last)), 0.1)
        } else {
            dt = 0
        }
        lastDate = now

        if reduceMotion {
            totalTime += dt * 0.4
            if let tunnel = tunnelRange {
                let wings = wingRestPositions(width: width, tunnelRange: tunnel)
                x = wings.right
                facingRight = false
            } else {
                x = min(max(x, minX), maxX)
                facingRight = true
            }
            return NotchCatRenderSnapshot(
                x: x,
                facingRight: facingRight,
                activity: .sleeping,
                activityElapsed: 2.0,
                activityDuration: 12.0,
                runCycle: 0,
                totalTime: totalTime,
                blinkAmount: 0,
                earTwitch: 0
            )
        }

        totalTime += dt
        activityElapsed += dt
        x = min(max(x, minX), maxX)
        targetX = min(max(targetX, minX), maxX)

        // If layout resized into wing mode while resting inside the camera tunnel, snap to nearest wing.
        if let tunnel = tunnelRange, activity != .running, tunnel.contains(x) {
            let wings = wingRestPositions(width: width, tunnelRange: tunnel)
            if abs(x - wings.left) <= abs(x - wings.right) {
                x = wings.left
                facingRight = true
            } else {
                x = wings.right
                facingRight = false
            }
            targetX = x
        }

        updateMicroAnimations(dt: dt)
        updateActivity(dt: dt, width: width, minX: minX, maxX: maxX, tunnelRange: tunnelRange)

        let blinkAmount: Double
        if blinkTimer > 0 && blinkDuration > 0 {
            let p = 1.0 - (blinkTimer / blinkDuration)
            blinkAmount = sin(min(max(p, 0), 1) * .pi)
        } else {
            blinkAmount = 0
        }

        let earTwitch: Double
        if earTwitchTimer > 0 {
            let p = 1.0 - (earTwitchTimer / earTwitchDuration)
            earTwitch = sin(min(max(p, 0), 1) * .pi * 2.0)
        } else {
            earTwitch = 0
        }

        return NotchCatRenderSnapshot(
            x: x,
            facingRight: facingRight,
            activity: activity,
            activityElapsed: activityElapsed,
            activityDuration: activityDuration,
            runCycle: runCycle,
            totalTime: totalTime,
            blinkAmount: blinkAmount,
            earTwitch: earTwitch
        )
    }

    /// Used by the Settings preview card so the user can tap to see every pose on demand.
    @discardableResult
    func cyclePreviewActivity(width: CGFloat) -> NotchCatActivity {
        let (minX, maxX) = bounds(for: width)
        let order: [NotchCatActivity] = [.running, .lyingDown, .sleeping, .stretching, .sitting]
        let currentIndex = order.firstIndex(of: activity) ?? 0
        let next = order[(currentIndex + 1) % order.count]

        activity = next
        activityElapsed = next == .sleeping ? 0.6 : 0

        switch next {
        case .running:
            pickDistantRunTarget(width: width, minX: minX, maxX: maxX, tunnelRange: nil)
            activityDuration = 5.0
        case .sitting:
            activityDuration = 4.0
        case .lyingDown:
            activityDuration = 6.5
        case .sleeping:
            activityDuration = 9.0
        case .stretching:
            activityDuration = 1.45
        }
        return next
    }

    private func updateMicroAnimations(dt: Double) {
        if blinkTimer > 0 {
            blinkTimer = max(0, blinkTimer - dt)
        } else {
            nextBlinkIn -= dt
            if nextBlinkIn <= 0 {
                // Slower affectionate blinks when lounging
                blinkDuration = (activity == .lyingDown)
                    ? Double.random(in: 0.26...0.40)
                    : Double.random(in: 0.13...0.19)
                blinkTimer = blinkDuration
                nextBlinkIn = Double.random(in: 2.2...4.8)
            }
        }

        if earTwitchTimer > 0 {
            earTwitchTimer = max(0, earTwitchTimer - dt)
        } else {
            nextEarTwitchIn -= dt
            if nextEarTwitchIn <= 0 {
                earTwitchTimer = earTwitchDuration
                nextEarTwitchIn = Double.random(in: 3.5...8.5)
            }
        }
    }

    private func updateActivity(
        dt: Double,
        width: CGFloat,
        minX: CGFloat,
        maxX: CGFloat,
        tunnelRange: ClosedRange<CGFloat>?
    ) {
        switch activity {
        case .running:
            let delta = targetX - x
            let distance = abs(delta)
            if distance <= 1.2 || maxX - minX < 4 {
                x = targetX
                if let tunnel = tunnelRange {
                    // Face inward toward the notch when resting on a side wing so tail & z's stay inside the wing.
                    let mid = (tunnel.lowerBound + tunnel.upperBound) * 0.5
                    facingRight = x < mid
                }
                transitionAfterRun(width: width, minX: minX, maxX: maxX, tunnelRange: tunnelRange)
            } else {
                facingRight = delta >= 0
                // Dart briskly while fully hidden behind the physical camera notch so transitions feel snappy.
                let isDeepInsideTunnel: Bool
                if let tunnel = tunnelRange {
                    isDeepInsideTunnel = x > (tunnel.lowerBound + 15) && x < (tunnel.upperBound - 15)
                } else {
                    isDeepInsideTunnel = false
                }
                let effectiveSpeed = isDeepInsideTunnel ? max(runSpeed * 3.2, 165) : runSpeed
                let step = min(distance, effectiveSpeed * CGFloat(dt))
                x += (delta >= 0 ? step : -step)
                runCycle += dt * Double(runSpeed / 4.8)
            }

        case .sitting:
            if activityElapsed >= activityDuration {
                let roll = Double.random(in: 0..<1)
                if roll < 0.45 {
                    startRunning(width: width, minX: minX, maxX: maxX, tunnelRange: tunnelRange)
                } else if roll < 0.80 {
                    startLyingDown()
                } else {
                    startSleeping()
                }
            }

        case .lyingDown:
            if activityElapsed >= activityDuration {
                let roll = Double.random(in: 0..<1)
                if roll < 0.50 {
                    startSleeping()
                } else if roll < 0.78 {
                    startStretching()
                } else {
                    startRunning(width: width, minX: minX, maxX: maxX, tunnelRange: tunnelRange)
                }
            }

        case .sleeping:
            if activityElapsed >= activityDuration {
                let roll = Double.random(in: 0..<1)
                if roll < 0.68 {
                    startStretching()
                } else {
                    startSitting()
                }
            }

        case .stretching:
            if activityElapsed >= activityDuration {
                startRunning(width: width, minX: minX, maxX: maxX, tunnelRange: tunnelRange)
            }
        }
    }

    private func transitionAfterRun(
        width: CGFloat,
        minX: CGFloat,
        maxX: CGFloat,
        tunnelRange: ClosedRange<CGFloat>?
    ) {
        let roll = Double.random(in: 0..<1)
        if roll < 0.38 {
            startLyingDown()
        } else if roll < 0.70 {
            startSitting()
        } else if roll < 0.86 {
            startSleeping()
        } else {
            // Playful zoomies back across the bar
            startRunning(width: width, minX: minX, maxX: maxX, tunnelRange: tunnelRange)
        }
    }

    private func startRunning(
        width: CGFloat,
        minX: CGFloat,
        maxX: CGFloat,
        tunnelRange: ClosedRange<CGFloat>?
    ) {
        activity = .running
        activityElapsed = 0
        activityDuration = 6.0
        pickDistantRunTarget(width: width, minX: minX, maxX: maxX, tunnelRange: tunnelRange)
    }

    private func pickDistantRunTarget(
        width: CGFloat,
        minX: CGFloat,
        maxX: CGFloat,
        tunnelRange: ClosedRange<CGFloat>?
    ) {
        if let tunnel = tunnelRange {
            let wings = wingRestPositions(width: width, tunnelRange: tunnel)
            let mid = (tunnel.lowerBound + tunnel.upperBound) * 0.5
            targetX = x < mid ? wings.right : wings.left
            facingRight = targetX >= x
            runSpeed = CGFloat.random(in: 42...54)
            return
        }

        let span = max(0, maxX - minX)
        let mid = (minX + maxX) * 0.5
        if span < 12 {
            targetX = mid
        } else if x < mid {
            targetX = CGFloat.random(in: (minX + span * 0.58)...maxX)
        } else {
            targetX = CGFloat.random(in: minX...(minX + span * 0.42))
        }
        facingRight = targetX >= x
        runSpeed = CGFloat.random(in: 44...60)
    }

    private func startSitting() {
        activity = .sitting
        activityElapsed = 0
        activityDuration = Double.random(in: 2.2...4.4)
    }

    private func startLyingDown() {
        activity = .lyingDown
        activityElapsed = 0
        activityDuration = Double.random(in: 4.5...8.5)
    }

    private func startSleeping() {
        activity = .sleeping
        activityElapsed = 0
        activityDuration = Double.random(in: 7.5...13.0)
    }

    private func startStretching() {
        activity = .stretching
        activityElapsed = 0
        activityDuration = 1.35
    }
}
