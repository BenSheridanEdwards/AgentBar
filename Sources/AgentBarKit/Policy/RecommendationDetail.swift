import Foundation

struct RecommendationDetail: Sendable {
    let now: Date
    let timeZone: TimeZone

    func time(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = self.timeZone
        formatter.dateFormat = date.timeIntervalSince(self.now) < 24 * 60 * 60 ? "HH:mm" : "yyyy-MM-dd HH:mm"
        return formatter.string(from: date)
    }

    func wait(
        until date: Date?,
        target: AccountEvaluation?,
        bindingWindows: [QuotaWindowKind] = QuotaWindowKind.allCases) -> String
    {
        guard let date, let target else { return "No reset time known" }
        let threshold = target.floorPercent ?? 0
        let resetting = bindingWindows.compactMap { target.view.window($0) }.filter {
            $0.resetsAt == date && ($0.remainingPercent.map { $0 <= threshold } ?? false)
        }
        let resetWindow = resetting.first { $0.kind == target.bindingWindow } ?? resetting.first
        let window = (resetWindow?.kind ?? target.bindingWindow).map { " \($0.rawValue)" } ?? ""
        return "Wait until \(self.time(date)) (\(target.view.label)\(window) resets)"
    }

    func fallback(
        role: AgentRole,
        provider: AccountProvider?,
        until date: Date?,
        target: AccountEvaluation) -> String
    {
        let verb = switch role {
        case .planner: "plan"
        case .reviewer: "review"
        case .executor, .subagent: "work"
        case .verify: "verify"
        case .experiment: "experiment"
        }
        let primary = provider?.displayName ?? "Primary chain"
        let until = date.map { " until \(self.time($0))" } ?? ""
        return "\(primary) is at the floor\(until); \(verb) on \(target.view.label)"
    }

    func move(from current: AccountEvaluation?, to target: AccountEvaluation) -> String {
        guard let current else { return "Use \(target.view.label)" }
        switch current.reason {
        case .excludedProvider:
            return "\(current.view.label) is excluded from work; switch to \(target.view.label)"
        case .accountDisabled:
            return "\(current.view.label) is disabled; switch to \(target.view.label)"
        case .accountExpired:
            return "\(current.view.label) is expired; switch to \(target.view.label)"
        case .accountExhausted:
            return "\(current.view.label) is marked exhausted; switch to \(target.view.label)"
        case .notSignedInHere, .loginStateUnavailable:
            return "\(current.view.label) is unavailable on this Mac; use \(target.view.label)"
        case .hysteresis:
            let until = current.eligibleAt.map { " until \(self.time($0))" } ?? ""
            return "\(current.view.label) is on cooldown\(until); switch to \(target.view.label)"
        case .atFloor, .usageUnknown, .claimed, .credential, .exhausted, nil:
            break
        }
        if current.exhausted {
            return "\(current.view.label) is exhausted; switch to \(target.view.label)"
        }
        if current.atOrBelowFloor {
            return "\(current.view.label) is at the floor; switch to \(target.view.label)"
        }
        return "Switch to \(target.view.label)"
    }
}
