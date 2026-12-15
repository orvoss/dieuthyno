import AppKit
import Darwin

/// An entry in the "Using Significant Energy" list, mirroring the native battery menu.
public struct SignificantEnergyEntry: Identifiable, Equatable {
    public enum Kind: Equatable {
        case app(pid: pid_t, bundleURL: URL?)
        case displayBrightness
    }

    public let id: String
    public let name: String
    public let kind: Kind
    /// Average power over the rolling window (apps only).
    public let averageWatts: Double?
}

/// Works out which apps are using significant energy from the kernel's per-process energy counter
/// (`ri_energy_nj`, Apple Silicon), attributing helper processes to the app responsible for them,
/// and flags a bright built-in display while on battery.
@MainActor
final class SignificantEnergyMonitor {
    /// Rolling window the average is taken over.
    private let windowSeconds: TimeInterval = 120
    /// An app averaging at least this much over the window counts as "significant".
    private let significantWatts: Double = 1.0
    /// Built-in display brightness at or above this (on battery) adds the Display Brightness row.
    private let highBrightnessFraction: Double = 0.75
    private let maxApps = 5

    private typealias ResponsibleFn = @convention(c) (pid_t) -> pid_t
    private let responsibleFor: ResponsibleFn?
    private let brightnessReader = BuiltInBrightnessReader()

    private var lastEnergyByPID: [pid_t: UInt64] = [:]
    /// Per-sample energy (joules) attributed to each app pid.
    private var samples: [(date: Date, joulesByApp: [pid_t: Double])] = []
    private var lastSampleDate: Date?

    init() {
        if let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") {
            responsibleFor = unsafeBitCast(sym, to: ResponsibleFn.self)
        } else {
            responsibleFor = nil
        }
    }

    func reset() {
        lastEnergyByPID.removeAll()
        samples.removeAll()
        lastSampleDate = nil
    }

    func sample(now: Date, isOnBattery: Bool) -> [SignificantEnergyEntry] {
        // A long gap (sleep, polling paused) would turn into one huge delta; start over instead.
        if let last = lastSampleDate, now.timeIntervalSince(last) > 30 {
            reset()
        }

        let apps = Dictionary(
            NSWorkspace.shared.runningApplications
                .filter { $0.activationPolicy == .regular && $0.processIdentifier != getpid() }
                .map { ($0.processIdentifier, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        var joulesByApp: [pid_t: Double] = [:]
        var seenPIDs: [pid_t: UInt64] = [:]
        for pid in allPIDs() {
            guard let energy = energyNanojoules(pid) else { continue }
            seenPIDs[pid] = energy
            guard let previous = lastEnergyByPID[pid], energy >= previous else { continue }
            let owner = responsibleFor?(pid) ?? pid
            let appPID: pid_t
            if apps[owner] != nil {
                appPID = owner
            } else if apps[pid] != nil {
                appPID = pid
            } else {
                continue
            }
            joulesByApp[appPID, default: 0] += Double(energy - previous) / 1e9
        }
        lastEnergyByPID = seenPIDs

        if lastSampleDate != nil {
            samples.append((now, joulesByApp))
        }
        lastSampleDate = now
        samples.removeAll { now.timeIntervalSince($0.date) > windowSeconds }

        var entries: [SignificantEnergyEntry] = []

        if let firstDate = samples.first?.date, samples.count >= 2 {
            // Each sample covers the interval before it; approximate the first one's span by the average.
            let span = max(now.timeIntervalSince(firstDate) * Double(samples.count) / Double(samples.count - 1), 1)
            var totals: [pid_t: Double] = [:]
            for sample in samples {
                for (pid, joules) in sample.joulesByApp { totals[pid, default: 0] += joules }
            }
            entries = totals
                .map { (pid: $0.key, watts: $0.value / span) }
                .filter { $0.watts >= significantWatts && apps[$0.pid] != nil }
                .sorted { $0.watts > $1.watts }
                .prefix(maxApps)
                .compactMap { item in
                    guard let app = apps[item.pid] else { return nil }
                    return SignificantEnergyEntry(
                        id: "app.\(item.pid)",
                        name: app.localizedName ?? app.bundleIdentifier ?? "PID \(item.pid)",
                        kind: .app(pid: item.pid, bundleURL: app.bundleURL),
                        averageWatts: item.watts
                    )
                }
        }

        if isOnBattery,
           let displayID = builtInDisplayID(),
           let brightness = brightnessReader.readBrightness(for: displayID),
           brightness >= highBrightnessFraction
        {
            entries.append(SignificantEnergyEntry(
                id: "display-brightness",
                name: "Display Brightness",
                kind: .displayBrightness,
                averageWatts: nil
            ))
        }

        return entries
    }

    // MARK: - Process Sampling

    private func allPIDs() -> [pid_t] {
        let estimate = proc_listallpids(nil, 0)
        guard estimate > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(estimate) + 64)
        let count = pids.withUnsafeMutableBytes { buffer in
            proc_listallpids(buffer.baseAddress, Int32(buffer.count))
        }
        guard count > 0 else { return [] }
        return Array(pids.prefix(Int(count)))
    }

    private func energyNanojoules(_ pid: pid_t) -> UInt64? {
        var info = rusage_info_v6()
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V6, $0)
            }
        }
        guard result == 0 else { return nil }
        return info.ri_energy_nj
    }

    private func builtInDisplayID() -> CGDirectDisplayID? {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return nil }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return nil }
        return ids.first { CGDisplayIsBuiltin($0) != 0 }
    }
}
