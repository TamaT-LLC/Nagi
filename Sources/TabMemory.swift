import Foundation

enum MemoryPressureLevel: Equatable, Sendable {
    case normal
    case warning
    case critical
}

struct TabSleepPolicy: Equatable, Sendable {
    var activeSpaceIdleTimeout: TimeInterval = 60 * 60
    var inactiveSpaceIdleTimeout: TimeInterval = 20 * 60
    var minimumGraceInterval: TimeInterval = 10 * 60
    var maxLoadedTabs: Int = 16
    var historyTimeoutMultiplier: Double = 2.0
    var warningIdleTimeout: TimeInterval = 10 * 60
    var warningGraceInterval: TimeInterval = 3 * 60
    var warningMaxLoadedTabs: Int = 6
    var keepCooldown: TimeInterval = 15 * 60

    struct Candidate: Equatable, Sendable {
        let id: UUID
        let viewed: Date
        let inActiveSpace: Bool
        let hasHistory: Bool
        let hasInput: Bool

        init(
            id: UUID, viewed: Date, inActiveSpace: Bool,
            hasHistory: Bool = false, hasInput: Bool = false
        ) {
            self.id = id
            self.viewed = viewed
            self.inActiveSpace = inActiveSpace
            self.hasHistory = hasHistory
            self.hasInput = hasInput
        }
    }

    func tabsToSleep(
        loaded: [Candidate],
        protected: Set<UUID>,
        keptUntil: [UUID: Date],
        now: Date,
        pressure: MemoryPressureLevel
    ) -> [UUID] {
        let eligible = loaded.filter { candidate in
            guard !protected.contains(candidate.id), !candidate.hasInput else { return false }
            if let deadline = keptUntil[candidate.id], now < deadline, pressure != .critical {
                return false
            }
            return true
        }
        guard !eligible.isEmpty else { return [] }

        switch pressure {
        case .critical:
            return eligible.sorted(by: sleepOrder).map(\.id)
        case .warning:
            return select(
                eligible: eligible,
                totalLoaded: loaded.count,
                now: now,
                activeTimeout: warningIdleTimeout,
                inactiveTimeout: warningIdleTimeout,
                grace: warningGraceInterval,
                limit: warningMaxLoadedTabs,
                historyMultiplier: 1.0)
        case .normal:
            return select(
                eligible: eligible,
                totalLoaded: loaded.count,
                now: now,
                activeTimeout: activeSpaceIdleTimeout,
                inactiveTimeout: inactiveSpaceIdleTimeout,
                grace: minimumGraceInterval,
                limit: maxLoadedTabs,
                historyMultiplier: historyTimeoutMultiplier)
        }
    }

    private func sleepOrder(_ lhs: Candidate, _ rhs: Candidate) -> Bool {
        if lhs.hasHistory != rhs.hasHistory {
            return !lhs.hasHistory
        }
        return lhs.viewed < rhs.viewed
    }

    private func select(
        eligible: [Candidate],
        totalLoaded: Int,
        now: Date,
        activeTimeout: TimeInterval,
        inactiveTimeout: TimeInterval,
        grace: TimeInterval,
        limit: Int,
        historyMultiplier: Double
    ) -> [UUID] {
        var chosen = [UUID]()
        var chosenSet = Set<UUID>()
        let byAge = eligible.sorted { $0.viewed < $1.viewed }
        for candidate in byAge {
            let baseTimeout = candidate.inActiveSpace ? activeTimeout : inactiveTimeout
            let timeout = candidate.hasHistory ? baseTimeout * historyMultiplier : baseTimeout
            if now.timeIntervalSince(candidate.viewed) >= timeout {
                chosen.append(candidate.id)
                chosenSet.insert(candidate.id)
            }
        }
        let remainingLoaded = totalLoaded - chosen.count
        if remainingLoaded > limit {
            var excess = remainingLoaded - limit
            // 履歴を持たないタブを先に休止し、戻る／進む履歴のあるタブをなるべく残す。
            let prioritized = eligible.sorted(by: sleepOrder)
            for candidate in prioritized where !chosenSet.contains(candidate.id) {
                guard excess > 0 else { break }
                let requiredGrace = candidate.hasHistory ? grace * historyMultiplier : grace
                if now.timeIntervalSince(candidate.viewed) >= requiredGrace {
                    chosen.append(candidate.id)
                    chosenSet.insert(candidate.id)
                    excess -= 1
                }
            }
        }
        return chosen
    }
}
