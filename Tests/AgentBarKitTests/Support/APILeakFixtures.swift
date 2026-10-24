import AgentBarKit
import Foundation

/// Identity sentinels enter through the same injected inputs as production adapters.
struct APILeakFixture {
    let clock = ManualClock()
    let service: AgentBarService
    let registry: InMemoryAgentRegistryStore
    let audit = InMemorySwitchAuditLog()

    init(
        refusal: SwitchRefusalCode? = nil,
        failingUsage: Bool = false,
        logDryRuns: Bool = false,
        idGenerator: any LeaseIDGenerating = RandomLeaseIDGenerator())
    {
        var config = Fixtures.standardConfig
        config.accountPolicy.audit.logDryRuns = logDryRuns
        for index in config.accounts.indices {
            config.accounts[index].label = APILeakMarkers.email
            config.accounts[index].note = "rotation " + APILeakMarkers.detail
        }
        self.registry = InMemoryAgentRegistryStore(machine: config.machine.id, policy: .init(), clock: self.clock)
        let observations = Fixtures.observations.map { observation in
            AccountUsageObservation(
                ref: observation.ref,
                isActive: observation.isActive,
                canSwitchTo: observation.canSwitchTo,
                credentialState: observation.credentialState,
                windows: observation.windows,
                dataConfidence: observation.dataConfidence,
                measuredAt: observation.measuredAt,
                measuredBy: observation.measuredBy,
                error: APILeakMarkers.detail)
        }
        let switcher = RecordingSwitcher(
            outcome: SwitchOutcome(
                env: SwitchEnvironment(codexHome: APILeakMarkers.switchHome),
                warnings: [APILeakMarkers.email, APILeakMarkers.home, APILeakMarkers.token]),
            refusal: refusal.map { SwitchRefusal(code: $0, detail: APILeakMarkers.detail) })
        self.service = AgentBarService(
            config: config,
            dependencies: AgentBarServiceDependencies(
                usage: failingUsage ? APILeakUsageFailure() : StubUsageSource(observations),
                registry: self.registry,
                switcher: switcher,
                clock: self.clock,
                audit: self.audit,
                idGenerator: idGenerator))
    }

    func seed() async throws {
        _ = try await self.registry.register(AgentRegistrationValidator.validate(Self.registration()))
    }

    func handler(credential: APIContractCredential = .all) -> AgentBarAPIHandler {
        APIContractFixtures.makeHandler(
            backend: APIFixtureBackend(value: self.service, appVersion: APILeakMarkers.detail),
            clock: self.clock,
            credential: credential)
    }

    static func registration() -> RegisterAgentRequest {
        RegisterAgentRequest(
            name: APILeakMarkers.email,
            origin: APILeakMarkers.home,
            role: .executor,
            executor: ModelSlotRequest(model: APILeakMarkers.token, provider: .codex),
            id: ServiceFixture.id.rawValue,
            avatar: self.avatar,
            currentTask: APILeakMarkers.detail,
            planner: ModelSlotRequest(model: APILeakMarkers.email, provider: .claude),
            current: CurrentAccountRequest(
                provider: .codex, accountKey: "codex-1", accountId: APILeakMarkers.rawAccount),
            handoffFrom: "mini/" + APILeakMarkers.token)
    }

    static let avatar = "data:image/png;base64," + Data([
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
    ]).base64EncodedString()
}

private struct APILeakUsageFailure: UsageSource {
    struct Failure: Error, CustomStringConvertible {
        var description: String {
            APILeakMarkers.detail
        }
    }

    func observations() async throws -> [AccountUsageObservation] { throw Failure() }
}
