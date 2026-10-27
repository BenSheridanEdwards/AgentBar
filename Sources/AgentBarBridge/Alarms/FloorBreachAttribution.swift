import AgentBarKit
import Foundation

/// Only allowlisted environment selectors leave the scanner. Never argv, tokens, or auth files.
public struct FloorProcess: Sendable {
    public let pid: Int32
    public let codexHome: String?
    public let runID: String?

    public init(pid: Int32, codexHome: String? = nil, runID: String? = nil) {
        self.pid = pid
        self.codexHome = codexHome
        self.runID = runID
    }

    /// The scanner supplies only selected environment entries; no host fallback is permitted.
    public init?(pid: Int32, selectors: [String: String], isCodex: Bool) {
        let configured = selectors["CODEX_HOME"].flatMap { $0.isEmpty ? nil : $0 }
        let home: String? = if let configured {
            configured
        } else if isCodex, let user = selectors["HOME"], user.hasPrefix("/") {
            URL(fileURLWithPath: user).appendingPathComponent(".codex").path
        } else {
            nil
        }
        guard home != nil || selectors["AGENTBAR_RUN_ID"] != nil else { return nil }
        self.init(pid: pid, codexHome: home, runID: selectors["AGENTBAR_RUN_ID"])
    }
}

public enum FloorBreachAttribution {
    public static func suspects(
        snapshot: FloorUsageSnapshot,
        homes: [URL],
        processes: [FloorProcess],
        since: Date) -> [FloorBreachSuspect]
    {
        guard snapshot.ref.provider == .codex else { return [] }
        let paths = Set(homes.map { $0.resolvingSymlinksInPath().standardizedFileURL.path })
        var result = processes.filter { process in
            process.pid > 1 && process.codexHome
                .map { paths.contains(URL(fileURLWithPath: $0).resolvingSymlinksInPath().standardizedFileURL.path) } ==
                true
        }.sorted { $0.pid < $1.pid }.map { FloorBreachSuspect(pid: $0.pid) }
        var rollouts = Set<String>()
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey]
        for home in homes {
            let sessions = home.appendingPathComponent("sessions", isDirectory: true)
            guard (try? sessions.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink != true,
                  let files = FileManager.default.enumerator(
                      at: sessions,
                      includingPropertiesForKeys: Array(keys),
                      options: [.skipsHiddenFiles])
            else { continue }
            for case let url as URL in files {
                guard let resource = try? url.resourceValues(forKeys: keys), resource.isSymbolicLink != true else {
                    files.skipDescendants()
                    continue
                }
                guard resource.isRegularFile == true, url.pathExtension == "jsonl",
                      (resource.contentModificationDate ?? .distantPast) > since,
                      self.matches(url: url, snapshot: snapshot)
                else { continue }
                rollouts.insert(url.resolvingSymlinksInPath().standardizedFileURL.path)
            }
        }
        result += rollouts.sorted().map { FloorBreachSuspect(rolloutPath: $0) }
        return result
    }

    private static func matches(url: URL, snapshot: FloorUsageSnapshot) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        // Bound memory and ignore any partial leading JSON record. Only quota metadata is examined.
        guard let size = try? handle.seekToEnd() else { return false }
        let offset = size > 1_048_576 ? size - 1_048_576 : 0
        guard (try? handle.seek(toOffset: offset)) != nil,
              let tail = try? handle.read(upToCount: 1_048_576) else { return false }
        for line in tail.split(separator: 0x0A).dropFirst(offset > 0 ? 1 : 0).reversed() {
            guard let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  object["type"] as? String == "event_msg",
                  let payload = object["payload"] as? [String: Any], payload["type"] as? String == "token_count",
                  let limits = payload["rate_limits"] as? [String: Any] else { continue }
            var matches = 0
            var disagrees = false
            for (kind, name) in [(QuotaWindowKind.session, "primary"), (.weekly, "secondary")] {
                guard let reset = snapshot.windows.first(where: { $0.kind == kind })?.resetsAt,
                      let window = limits[name] as? [String: Any], let observed = window["resets_at"] as? Double
                else { continue }
                if abs(observed - reset.timeIntervalSince1970) < 1 { matches += 1 } else { disagrees = true }
            }
            if matches > 0, !disagrees { return true }
        }
        return false
    }
}
