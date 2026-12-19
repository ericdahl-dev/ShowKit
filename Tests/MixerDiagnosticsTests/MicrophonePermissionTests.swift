import Testing

@testable import MixerDiagnostics

/// The microphone permission before the route check (#71): the check asks when the person hasn't been asked yet, so a
/// first run never records silence while the system prompt is up and reports "no signal" for what is a permission
/// problem.
@Suite("Microphone permission")
struct MicrophonePermissionTests {
    @Test("Granted: the check goes on without asking")
    func granted() async throws {
        var asks = 0
        try await MicrophonePermission.granted.require { asks += 1; return false }
        #expect(asks == 0)
    }

    @Test("Denied: the check stops with microphoneDenied, without asking again")
    func denied() async {
        var asks = 0
        await #expect(throws: RouteProblem.microphoneDenied) {
            try await MicrophonePermission.denied.require { asks += 1; return true }
        }
        #expect(asks == 0)
    }

    @Test("Not asked yet: the check asks once, and goes on when the person says yes")
    func undeterminedGranted() async throws {
        var asks = 0
        try await MicrophonePermission.undetermined.require { asks += 1; return true }
        #expect(asks == 1)
    }

    @Test("Not asked yet: the check asks once, and stops with microphoneDenied when the person says no")
    func undeterminedDenied() async {
        var asks = 0
        await #expect(throws: RouteProblem.microphoneDenied) {
            try await MicrophonePermission.undetermined.require { asks += 1; return false }
        }
        #expect(asks == 1)
    }
}
