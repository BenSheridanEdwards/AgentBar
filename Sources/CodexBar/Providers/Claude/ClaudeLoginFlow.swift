import CodexBarCore
import Foundation

typealias ClaudeLoginFlowRunner = (
    _ timeout: TimeInterval,
    _ onPhaseChange: @escaping @Sendable (ClaudeLoginRunner.Phase) -> Void) async -> ClaudeLoginRunner.Result

@MainActor
extension StatusItemController {
    func runClaudeLoginFlow() async -> Bool { false }
    func runClaudeLoginFlow(loginRunner _: ClaudeLoginFlowRunner) async -> Bool { false }
}
