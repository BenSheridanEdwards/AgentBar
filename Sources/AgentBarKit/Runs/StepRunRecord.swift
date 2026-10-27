import Foundation

public struct StepRunRecord: Codable, Sendable {
    public var id: String
    public var agent: String
    public var role: AgentRole
    public var task: String
    public var provider: AccountProvider?
    public var account: String?
    public var start: Date
    public var end: Date
    public var durationSeconds: Double
    public var exitCode: Int32
    public var handoff: Bool
    public var reason: String?
    public var remainingStart: Double?
    public var remainingEnd: Double?
    public var usageDelta: Double?
    public var overrideReason: String?
    public var suppressedReason: String?
    public var warnings: [String]?

    public init(
        id: String,
        agent: String,
        role: AgentRole,
        task: String,
        start: Date)
    {
        self.id = id
        self.agent = agent
        self.role = role
        self.task = task
        self.start = start
        self.end = start
        self.durationSeconds = 0
        self.exitCode = 78
        self.handoff = false
    }
}
