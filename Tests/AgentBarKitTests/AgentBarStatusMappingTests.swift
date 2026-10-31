import AgentBarKit
import Testing

struct AgentBarStatusMappingTests {
    @Test
    func `service errors have stable HTTP statuses and error codes`() {
        let cases: [(AgentBarServiceError, Int, String, Bool)] = [
            (.invalidRequest(field: "role", code: "invalid"), 400, "invalid-request", false),
            (.payloadTooLarge, 413, "payload-too-large", false),
            (.unknownAgent(ServiceFixture.id), 404, "unknown-agent", false),
            (.registryFull(max: 1), 409, "registry-full", false),
            (.registryBusy, 409, "registry-busy", true),
            (.registryUnavailable, 503, "registry-unavailable", false),
            (.usageUnavailable(detail: "Fixture unavailable"), 503, "usage-unavailable", false),
        ]
        for (error, status, code, retryable) in cases {
            #expect(error.httpStatus == status)
            #expect(error.dto.error == code)
            #expect(error.retryable == retryable)
        }
    }

    @Test(arguments: SwitchRefusalCode.allCases)
    // swiftlint:disable:next cyclomatic_complexity
    func `every switch refusal preserves its exit code and maps to an HTTP status`(_ code: SwitchRefusalCode) {
        let expected: (status: Int, exitCode: Int32, retryable: Bool) = switch code {
        case .excludedProvider: (422, 1, false)
        case .manualLoginRequired: (422, 69, false)
        case .atFloor: (422, 1, false)
        case .usageUnknown: (422, 1, false)
        case .leaseConflict: (409, 75, false)
        case .guiSessionRequired: (422, 1, false)
        case .adapterFailed: (503, 69, false)
        case .leaseCap: (409, 75, false)
        case .lockBusy: (409, 75, true)
        case .liveAccountInUse: (409, 75, false)
        case .handoffTargetNotLive: (409, 75, false)
        case .scopeUnsupported: (422, 1, false)
        case .unknownTarget: (422, 64, false)
        case .noRecommendation: (422, 1, false)
        case .approvalRequired: (422, 1, false)
        case .overrideReasonRequired: (422, 1, false)
        case .credential: (422, 1, false)
        case .switcherUnavailable: (503, 69, false)
        case .accountDisabled: (422, 1, false)
        case .accountExpired: (422, 1, false)
        case .accountExhausted: (422, 1, false)
        }
        #expect(code.httpStatus == expected.status)
        #expect(code.exitCode == expected.exitCode)
        #expect(code.retryable == expected.retryable)
    }
}
