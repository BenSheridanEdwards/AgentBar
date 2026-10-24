import Foundation

enum MCPInstructions {
    static let text = AgentBarRedaction.scrub("""
    Use register_agent at start, heartbeat every 120 seconds, and unregister_agent at exit.
    Call guard before each unit of work. If ok is true, proceed; otherwise follow the returned action.
    Switch only at step boundaries. Use switch_account with target recommended, or hand off as directed.
    handoffRequired means a provider handoff; follow switch-provider or wait and waitUntil as returned.
    Omitting apply performs a dry run. apply:true requires the accounts:switch grant, enabled by starting
    agentbar mcp with --allow-switch or setting mcp.allowSwitch to true.
    """)
}
