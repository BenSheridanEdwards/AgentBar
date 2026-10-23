import CodexBarCore
import Foundation

extension ProviderPayload {
    func redacted(mode: DashboardIdentityMode) -> Self {
        guard mode == .redacted else { return self }
        var payload = self
        payload.account = nil
        if let usage = self.usage, let identity = usage.identity {
            payload.usage = usage.withIdentity(ProviderIdentitySnapshot(
                providerID: identity.providerID,
                accountEmail: DashboardSnapshotBuilder.dashboardEmail(identity.accountEmail, mode: mode),
                accountOrganization: nil,
                loginMethod: identity.loginMethod,
                accountID: identity.accountID,
                widgetAccountOwnerID: identity.widgetAccountOwnerID))
        }
        payload.openaiDashboard = self.openaiDashboard?.redactingServeEmail()
        payload.diagnostic = self.diagnostic.map { DashboardSnapshotBuilder.redactEmailShapedText($0, mode: mode) }
        payload.error = self.error.map {
            ProviderErrorPayload(
                code: $0.code,
                message: DashboardSnapshotBuilder.redactEmailShapedText($0.message, mode: mode),
                kind: $0.kind)
        }
        return payload
    }
}

extension CostPayload {
    func redacted(mode: DashboardIdentityMode) -> Self {
        guard mode == .redacted else { return self }
        var payload = self
        payload.projects = self.projects.map { project in
            var redacted = project
            redacted.name = DashboardSnapshotBuilder.redactEmailShapedText(project.name, mode: mode)
            redacted.path = nil
            redacted.sources = project.sources.map { source in
                var redactedSource = source
                redactedSource.name = DashboardSnapshotBuilder.redactEmailShapedText(source.name, mode: mode)
                redactedSource.path = nil
                return redactedSource
            }
            return redacted
        }
        return payload
    }
}

extension OpenAIDashboardSnapshot {
    fileprivate func redactingServeEmail() -> Self {
        Self(
            signedInEmail: nil,
            accountID: self.accountID,
            codeReviewRemainingPercent: self.codeReviewRemainingPercent,
            codeReviewLimit: self.codeReviewLimit,
            creditEvents: self.creditEvents,
            dailyBreakdown: self.dailyBreakdown,
            usageBreakdown: self.usageBreakdown,
            creditsPurchaseURL: self.creditsPurchaseURL,
            primaryLimit: self.primaryLimit,
            secondaryLimit: self.secondaryLimit,
            extraRateWindows: self.extraRateWindows,
            creditsRemaining: self.creditsRemaining,
            creditsAvailable: self.creditsAvailable,
            balanceIsWorkspace: self.balanceIsWorkspace,
            codexCreditLimit: self.codexCreditLimit,
            accountPlan: self.accountPlan,
            subscriptionExpiresAt: self.subscriptionExpiresAt,
            subscriptionRenewsAt: self.subscriptionRenewsAt,
            updatedAt: self.updatedAt)
    }
}
