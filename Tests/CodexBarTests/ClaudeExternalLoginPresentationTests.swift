import AppKit
import Foundation
import SwiftUI
import Testing
@testable import CodexBar
@testable import CodexBarCLI
@testable import CodexBarCore

@Suite(ClaudeOAuthDefaultsFixtures())
struct ClaudeExternalLoginPresentationTests {
    @Test
    @MainActor
    func `menu card and CLI JSON share the actionable message and the existing Refresh action`() throws {
        let error = ClaudeOAuthCredentialsError.credentialsChanged(Date(timeIntervalSince1970: 1_700_000_000))
        let model = Self.model(message: error.localizedDescription)
        #expect(model.subtitleText == error.localizedDescription)
        #expect(model.subtitleStyle == .error)
        #expect(!ProviderCredentialFailure.isAuthenticationFailure(error))
        let payload = CodexBarCLI.makeErrorPayload(error, kind: .provider)
        let json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(payload)) as? [String: Any])
        #expect(json["message"] as? String == model.subtitleText)
        #expect(MenuDescriptor.metaSection(updateReady: false).entries.contains {
            if case .action(_, .refresh) = $0 { return true }
            return false
        })
    }

    @Test
    @MainActor
    func `render synthetic external login guidance`() throws {
        guard let directory = ProcessInfo.processInfo.environment["CODEXBAR_CLAUDE_RELOGIN_PROOF_DIR"] else { return }
        let after = ClaudeOAuthCredentialsError.credentialsChanged(Date(timeIntervalSinceNow: -120))
        for (name, error) in [("before", ClaudeOAuthCredentialsError.notFound), ("after", after)] {
            let hosting = NSHostingView(rootView: UsageMenuCardView(
                model: Self.model(message: error.localizedDescription), width: 340)
                .padding(16)
                .frame(width: 372)
                .environment(\.locale, Locale(identifier: "en"))
                .background(Color(nsColor: .windowBackgroundColor))
                .preferredColorScheme(.light))
            hosting.appearance = NSAppearance(named: .aqua)
            let png = try #require(MenuLayoutScreenshotRenderTests.pngDataWithWindow(hosting: hosting))
            try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("\(name).png"))
        }
    }

    @MainActor
    private static func model(message: String) -> UsageMenuCardView.Model {
        UsageMenuCardView.Model.make(.init(
            provider: .claude,
            metadata: ClaudeProviderDescriptor.descriptor.metadata,
            snapshot: nil,
            credits: nil,
            creditsError: nil,
            dashboardError: nil,
            tokenSnapshot: nil,
            tokenError: nil,
            account: AccountInfo(email: nil, plan: nil),
            isRefreshing: false,
            lastError: ClaudeUIErrorMapper.userFacingMessage(message, staleSnapshotUpdatedAt: nil),
            usageBarsShowUsed: false,
            resetTimeDisplayStyle: .countdown,
            tokenCostUsageEnabled: false,
            showOptionalCreditsAndExtraUsage: false,
            hidePersonalInfo: true,
            now: Date(timeIntervalSince1970: 1_700_000_000)))
    }
}
