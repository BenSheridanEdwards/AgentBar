/// Injected process liveness. A nil result means the process state is unknown.
public protocol PIDLiveness: Sendable {
    func isRunning(_ pid: Int32) -> Bool?
}

public struct NoPIDLiveness: PIDLiveness {
    public init() {}

    public func isRunning(_: Int32) -> Bool? { nil }
}
