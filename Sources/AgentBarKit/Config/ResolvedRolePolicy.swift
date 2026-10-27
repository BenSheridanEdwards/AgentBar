import Foundation

public struct ResolvedRolePolicy: Hashable, Sendable {
    public let role: AgentRole
    public let links: [ChainLink]
    public let onExhausted: OnExhausted
    public let fallbackLinks: [ChainLink]
    public let fallbackSource: AgentRole?
    public let maxWaitMinutes: Int?

    public init(
        role: AgentRole,
        links: [ChainLink],
        onExhausted: OnExhausted,
        fallbackLinks: [ChainLink] = [],
        fallbackSource: AgentRole? = nil,
        maxWaitMinutes: Int? = nil)
    {
        self.role = role
        self.links = links
        self.onExhausted = onExhausted
        self.fallbackLinks = fallbackLinks
        self.fallbackSource = fallbackSource
        self.maxWaitMinutes = maxWaitMinutes
    }
}

extension AccountPolicy {
    /// Resolves aliases without mutating the policy, including unvalidated programmatic policies.
    public func resolvedRole(_ role: AgentRole) -> ResolvedRolePolicy {
        var normalized = self
        // A default reviewer alias can expose another cycle after the first cycle is removed.
        for _ in AgentRole.allCases {
            let cycles = normalized.roleAliasCycles()
            guard !cycles.isEmpty else { break }
            for member in cycles.flatMap(\.self) {
                normalized.roles[member] = Self.defaultRolePolicy(member)
            }
        }
        return normalized.resolveRole(role, visited: [])
    }

    /// Primary aliases only: fallback role references select primary links and cannot create alias cycles.
    func roleAliasCycles() -> [[AgentRole]] {
        var cycles: [[AgentRole]] = []
        var processed: Set<AgentRole> = []
        for start in AgentRole.allCases where !processed.contains(start) {
            var path: [AgentRole] = []
            var positions: [AgentRole: Int] = [:]
            var current = start
            while !processed.contains(current) {
                if let position = positions[current] {
                    cycles.append(Array(path[position...]))
                    break
                }
                positions[current] = path.count
                path.append(current)
                guard case let .role(next) = self.rolePolicy(current).chain else { break }
                current = next
            }
            processed.formUnion(path)
        }
        return cycles
    }

    private func rolePolicy(_ role: AgentRole) -> RolePolicy {
        self.roles[role] ?? Self.defaultRolePolicy(role)
    }

    private func resolveRole(_ role: AgentRole, visited: Set<AgentRole>) -> ResolvedRolePolicy {
        guard !visited.contains(role) else {
            return Self.default.resolveRole(role, visited: [])
        }
        let policy = self.rolePolicy(role)
        let base: ResolvedRolePolicy = switch policy.chain {
        case let .links(links):
            self.explicitChainBase(role, links: links, visited: visited)
        case let .role(alias):
            self.resolveRole(alias, visited: visited.union([role]))
        }

        var fallbackChain = policy.fallbackChain
        if fallbackChain == nil, case .links = policy.chain {
            fallbackChain = Self.defaultRolePolicy(role).fallbackChain
        }
        let fallback: (links: [ChainLink], source: AgentRole?) = switch fallbackChain {
        case .none:
            (base.fallbackLinks, base.fallbackSource)
        case .some(nil):
            ([], nil)
        case let .some(.some(.links(links))):
            (links, nil)
        case let .some(.some(.role(source))):
            (self.primaryLinks(source, visited: []), source)
        }
        return ResolvedRolePolicy(
            role: role,
            links: base.links,
            onExhausted: policy.onExhausted ?? base.onExhausted,
            fallbackLinks: fallback.links,
            fallbackSource: fallback.source,
            maxWaitMinutes: policy.maxWaitMinutes ?? base.maxWaitMinutes)
    }

    /// Replacing an alias's primary links retains its inherited exhaustion policy.
    /// In particular, a chain-only reviewer override must keep the planner's executor fallback.
    private func explicitChainBase(
        _ role: AgentRole, links: [ChainLink], visited: Set<AgentRole>) -> ResolvedRolePolicy
    {
        guard case let .role(alias) = Self.defaultRolePolicy(role).chain else {
            return ResolvedRolePolicy(role: role, links: links, onExhausted: .fallback)
        }
        let inherited = self.resolveRole(alias, visited: visited.union([role]))
        return ResolvedRolePolicy(
            role: role,
            links: links,
            onExhausted: inherited.onExhausted,
            fallbackLinks: inherited.fallbackLinks,
            fallbackSource: inherited.fallbackSource,
            maxWaitMinutes: inherited.maxWaitMinutes)
    }

    private func primaryLinks(_ role: AgentRole, visited: Set<AgentRole>) -> [ChainLink] {
        guard !visited.contains(role) else {
            return Self.default.primaryLinks(role, visited: [])
        }
        switch self.rolePolicy(role).chain {
        case let .links(links): return links
        case let .role(alias): return self.primaryLinks(alias, visited: visited.union([role]))
        }
    }
}
