import AgentBarKit
import Foundation

/// Reads only rollout metadata and quota events under the explicitly selected account home.
public struct CodexStepRolloutReader: Sendable {
    private let home: URL
    private let cwd: String?

    public init(
        home: URL,
        cwd: String? = nil)
    {
        self.home = home
        self.cwd = cwd
    }

    public func latest(since: Date) -> StepUsageReading? {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey]
        guard let files = FileManager.default.enumerator(
            at: self.home.appendingPathComponent("sessions"),
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]) else { return nil }
        var newest: StepUsageReading?
        for case let url as URL in files {
            guard let resource = try? url.resourceValues(forKeys: Set(keys)), resource.isSymbolicLink != true else {
                files.skipDescendants()
                continue
            }
            guard resource.isRegularFile == true, url.pathExtension == "jsonl",
                  (resource.contentModificationDate ?? .distantPast) >= since,
                  let reading = self.read(
                      url,
                      since: since),
                  (reading.measuredAt ?? .distantPast) > (newest?.measuredAt ?? .distantPast)
            else { continue }
            newest = reading
        }
        return newest
    }

    private func read(
        _ url: URL,
        since: Date) -> StepUsageReading?
    {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        do {
            let header = try handle.read(upToCount: 1_048_576) ?? Data()
            let metadata = header.split(separator: 0x0A).compactMap { self.object(Data($0)) }.first {
                $0["type"] as? String == "session_meta"
            }?["payload"] as? [String: Any]
            if let cwd = self.cwd {
                guard let sessionCwd = metadata?["cwd"] as? String else { return nil }
                let root = URL(fileURLWithPath: cwd).standardizedFileURL.path
                let path = URL(fileURLWithPath: sessionCwd).standardizedFileURL.path
                guard path == root || path.hasPrefix(root == "/" ? root : root + "/") else { return nil }
            }
            let size = try handle.seekToEnd()
            let offset = size > 524_288 ? size - 524_288 : 0
            try handle.seek(toOffset: offset)
            let tail = try handle.read(upToCount: 524_288) ?? Data()
            let lines = tail.split(separator: 0x0A)
            var latest: StepUsageReading?
            for line in lines.dropFirst(offset > 0 ? 1 : 0) {
                guard let event = self.object(Data(line)), event["type"] as? String == "event_msg",
                      let payload = event["payload"] as? [String: Any], payload["type"] as? String == "token_count",
                      let limits = payload["rate_limits"] as? [String: Any],
                      let timestamp = event["timestamp"] as? String,
                      let measuredAt = Self.date(timestamp), measuredAt >= since,
                      measuredAt > (latest?.measuredAt ?? .distantPast)
                else { continue }
                let windows = ["primary", "secondary"].compactMap { key -> (Double, Date?, QuotaWindowKind)? in
                    guard let window = limits[key] as? [String: Any],
                          let used = window["used_percent"] as? Double, used.isFinite else { return nil }
                    let reset = (window["resets_at"] as? Double).flatMap {
                        $0.isFinite ? Date(timeIntervalSince1970: $0) : nil
                    } ?? (window["resets_in_seconds"] as? Double).flatMap {
                        $0.isFinite && $0 >= 0 ? measuredAt.addingTimeInterval($0) : nil
                    }
                    return (100 - used, reset, key == "primary" ? .session : .weekly)
                }
                let binding = windows.min { $0.0 < $1.0 }
                let credits = limits["credits"] as? [String: Any]
                let balance = (credits?["balance"] as? Double)
                    ?? (credits?["balance"] as? String).flatMap(Double.init)
                var reading = StepUsageReading(
                    remaining: binding?.0,
                    spendingCredits: balance.flatMap { balance in
                        latest?.creditBalance.map { balance < $0 }
                    } ?? false,
                    creditBalance: balance)
                reading.measuredAt = measuredAt
                reading.resetsAt = binding?.1
                reading.window = binding?.2
                reading.sessionID = metadata?["id"] as? String
                latest = reading
            }
            return latest
        } catch { return nil }
    }

    private func object(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private static func date(_ raw: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: raw) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: raw)
    }
}
