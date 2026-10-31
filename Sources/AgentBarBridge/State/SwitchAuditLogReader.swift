import AgentBarKit
import Foundation

/// Replays machine login history without locking, creating files, or inspecting credentials.
public struct SwitchAuditLogReader: Sendable {
    public enum Resolution: Equatable, Sendable {
        case account(AccountKey), unknown(String)
    }

    private let fileURL: URL
    private let keepFiles: Int

    public init(fileURL: URL, keepFiles: Int) {
        self.fileURL = fileURL
        self.keepFiles = max(0, keepFiles)
    }

    public func machineLogin(provider: AccountProvider, at requestedAt: Date) -> Resolution {
        let urls = stride(from: self.keepFiles, through: 1, by: -1)
            .map { self.fileURL.appendingPathExtension(String($0)) } + [self.fileURL]
        let decoder = AgentBarJSON.decoder()
        var records: [SwitchAuditRecord] = []
        for url in urls {
            guard let data = try? Data(contentsOf: url) else { continue }
            for line in data.split(separator: 10) {
                guard let record = try? decoder.decode(SwitchAuditRecord.self, from: Data(line)),
                      record.scope == .machine, record.provider == provider, record.ts <= requestedAt else { continue }
                records.append(record)
            }
        }
        // Swift's stable sort preserves archive/line order for records sharing a timestamp.
        records.sort { $0.ts < $1.ts }
        var login = Resolution.unknown("no-switch-before-run")
        for record in records {
            if record.action == .switch, record.applied, record.result == .ok, let key = record.to {
                login = .account(key)
            } else if record.action == .postCheck {
                if record.result == .reverted { login = .unknown("login-reverted") }
                if record.result == .diverged { login = .unknown("login-diverged") }
            }
        }
        return login
    }
}
