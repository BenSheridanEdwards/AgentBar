import CodexBarCore

extension UsageMenuCardView.Model {
    static func staleResetMetrics(_ metrics: [Metric], input: Input) -> [Metric] {
        guard input.lastKnownUsageCapturedAt != nil else { return metrics }
        return metrics.map { metric in
            let window: RateWindow? = switch metric.id {
            case "primary": input.snapshot?.primary
            case "secondary": input.snapshot?.secondary
            case "tertiary": input.snapshot?.tertiary
            default: nil
            }
            guard let reset = window?.resetsAt, reset <= input.now else { return metric }
            var result = metric
            result.statusText = nil
            result.resetText = L("Stale · reset elapsed")
            result.detailText = nil
            result.detailLeftText = nil
            result.detailRightText = nil
            result.pacePercent = nil
            return result
        }
    }
}
