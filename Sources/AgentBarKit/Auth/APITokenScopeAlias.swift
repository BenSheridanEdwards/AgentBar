public enum APITokenScopeAlias {
    public static func resolve(_ raw: String) -> APIScope? {
        switch raw {
        case "read": .read
        case "register", "agents:write": .agentsWrite
        case "switch", "accounts:switch": .accountsSwitch
        default: nil
        }
    }
}
