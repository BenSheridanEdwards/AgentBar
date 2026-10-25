import AgentBarBridge
import CodexBarCore
import Foundation
import Testing

struct AgentBarGrokAccountUsageTests {
    @Test
    func `managed Grok fetch rejects credentials belonging to another account`() async {
        let owner = ManagedGrokAccount(
            id: UUID(),
            email: "owner@example.com",
            userID: "owner",
            managedHomePath: "/fixture/grok",
            createdAt: 0,
            updatedAt: 0,
            lastAuthenticatedAt: nil)
        let result = await AgentBarGrokAccountUsage.fetch(
            account: owner,
            environment: [:],
            loadCredentials: { _ in self.credentials(userID: "other") },
            perform: { _ in
                Issue.record("A foreign credential must never reach the usage transport")
                return .init(result: .failure(CancellationError()), attempts: [])
            })
        if case .success = result.result { Issue.record("Expected foreign credential rejection") }
        #expect(result.attempts.isEmpty)
    }

    @Test
    func `managed Grok fetch pins its home and rejects a foreign usage identity`() async {
        let owner = ManagedGrokAccount(
            id: UUID(),
            email: "owner@example.com",
            userID: "owner",
            managedHomePath: "/fixture/grok",
            createdAt: 0,
            updatedAt: 0,
            lastAuthenticatedAt: nil)
        let result = await AgentBarGrokAccountUsage.fetch(
            account: owner,
            environment: [
                "GROK_HOME": "/wrong",
                GrokSettingsReader.oauthTokenEnvironmentKey: "fixture",
            ],
            loadCredentials: { env in
                #expect(env["GROK_HOME"] == owner.managedHomePath)
                #expect(env[GrokSettingsReader.oauthTokenEnvironmentKey] == nil)
                return self.credentials(userID: "owner")
            },
            perform: { _ in
                .init(result: .success(.init(
                    usage: UsageSnapshot(
                        primary: nil,
                        secondary: nil,
                        updatedAt: Date(),
                        identity: .init(
                            providerID: .grok,
                            accountEmail: "other@example.com",
                            accountOrganization: nil,
                            loginMethod: nil)),
                    credits: nil,
                    dashboard: nil,
                    sourceLabel: "fixture",
                    strategyID: "fixture",
                    strategyKind: .oauth)), attempts: [])
            })
        if case .success = result.result { Issue.record("A foreign usage identity must never be published") }
    }

    @Test(arguments: ["owner@example.com", nil])
    func `managed Grok accepts a successful fetch with verified credentials even without payload email`(
        email: String?) async
    {
        let owner = ManagedGrokAccount(
            id: UUID(),
            email: "owner@example.com",
            userID: "owner",
            managedHomePath: "/fixture/grok",
            createdAt: 0,
            updatedAt: 0,
            lastAuthenticatedAt: nil)
        let outcome = await AgentBarGrokAccountUsage.fetch(
            account: owner,
            environment: [:],
            loadCredentials: { _ in self.credentials(userID: "owner") },
            perform: { _ in
                .init(
                    result: .success(.init(
                        usage: UsageSnapshot(
                            primary: nil,
                            secondary: nil,
                            updatedAt: Date(),
                            identity: .init(
                                providerID: .grok,
                                accountEmail: email,
                                accountOrganization: nil,
                                loginMethod: nil)),
                        credits: nil,
                        dashboard: nil,
                        sourceLabel: "fixture",
                        strategyID: "fixture",
                        strategyKind: .oauth)),
                    attempts: [])
            })
        if case let .failure(error) = outcome.result { Issue.record("Expected success: \(error)") }
    }

    private func credentials(userID: String) -> GrokCredentials {
        GrokCredentials(
            accessToken: "fixture",
            refreshToken: nil,
            scope: "",
            authMode: "oidc",
            userId: userID,
            email: "owner@example.com",
            firstName: nil,
            lastName: nil,
            teamId: nil,
            oidcIssuer: nil,
            oidcClientId: nil,
            expiresAt: nil,
            createTime: nil)
    }
}
