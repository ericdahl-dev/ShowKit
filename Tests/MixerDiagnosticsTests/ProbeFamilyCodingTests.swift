import Foundation
import Testing

@testable import MixerDiagnostics

/// Probe families and watch steps are strings (#71), so a family or a step added later never makes an older decoder
/// throw: an unknown value comes back as it went in.
@Suite("Probe families and watch steps")
struct ProbeFamilyCodingTests {
    @Test("The known families have these raw values")
    func families() {
        let families: [(ProbeFamily, String)] = [
            (.behringerXAir, "behringer.xair"), (.behringerX32, "behringer.x32"), (.behringerWing, "behringer.wing"),
            (.yamahaRCP, "yamaha.rcp"), (.allenHeathMIDI, "ah.midi"), (.soundcraftUi, "soundcraft.ui"),
        ]
        for (family, raw) in families {
            #expect(family.rawValue == raw)
            #expect(ProbeFamily(rawValue: raw) == family)
        }
    }

    @Test("A family encodes as a bare JSON string")
    func bareString() throws {
        let data = try JSONEncoder().encode(ProbeFamily.behringerX32)
        #expect(String(decoding: data, as: UTF8.self) == "\"behringer.x32\"")
        let list = try JSONEncoder().encode([ProbeFamily.yamahaRCP, .soundcraftUi])
        #expect(String(decoding: list, as: UTF8.self) == "[\"yamaha.rcp\",\"soundcraft.ui\"]")
    }

    @Test("An unknown family round-trips")
    func unknownFamily() throws {
        let decoded = try JSONDecoder().decode([ProbeFamily].self, from: Data("[\"roland.vr\",\"behringer.wing\"]".utf8))
        #expect(decoded == [ProbeFamily(rawValue: "roland.vr"), .behringerWing])
        #expect(String(decoding: try JSONEncoder().encode(decoded), as: UTF8.self) == "[\"roland.vr\",\"behringer.wing\"]")
    }

    @Test("A family that isn't a string fails to decode")
    func notAString() {
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(ProbeFamily.self, from: Data("7".utf8)) }
    }

    @Test("The watch steps have these raw values")
    func watchSteps() {
        let steps: [(WatchStepID, String)] = [
            (.baseline, "baseline"), (.renameChannel, "renameChannel"), (.recolorChannel, "recolorChannel"),
            (.muteChannel, "muteChannel"), (.moveFader, "moveFader"), (.changeUSBSend, "changeUSBSend"),
            (.changeInputSource, "changeInputSource"), (.putItBack, "putItBack"), (.anythingElse, "anythingElse"),
        ]
        #expect(Set(steps.map(\.0)).count == steps.count)
        for (step, raw) in steps {
            #expect(step.rawValue == raw)
        }
    }

    @Test("A watch step encodes as a bare string, and an unknown one round-trips")
    func watchStepCoding() throws {
        #expect(String(decoding: try JSONEncoder().encode(WatchStepID.moveFader), as: UTF8.self) == "\"moveFader\"")
        let unknown = try JSONDecoder().decode(WatchStepID.self, from: Data("\"panChannel\"".utf8))
        #expect(unknown == WatchStepID(rawValue: "panChannel"))
        #expect(String(decoding: try JSONEncoder().encode(unknown), as: UTF8.self) == "\"panChannel\"")
    }
}
