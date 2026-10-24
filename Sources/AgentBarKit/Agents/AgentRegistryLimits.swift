/// Bounds shared by registration validation and registry adapters.
public enum AgentRegistryLimits {
    public static let rawShortTextBytes = 1024
    public static let rawTaskBytes = 4096
    public static let rawAvatarBytes = 43800
    public static let accountIdMaxScalars = 128
    public static let emojiMaxScalars = 16
    public static let pidRange: ClosedRange<Int32> = 2...Int32.max
    public static let hardMaxAgents = 64
    public static let maxTTLSeconds = 86400
    public static let maxRecordBytes = 65536
    public static let maxDocumentBytes = 5_242_880
    public static let maxStdinRequestBytes = 98304
}
