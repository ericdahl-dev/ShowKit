#if canImport(Network)
import AutoGain
import OSC

/// Preamp gain on an X-Air, and the settings Mix Hold compensates (#153). Addresses and scales as read on Eric's
/// XR18 (firmware 1.26), the same scales as the X32's (`X32Values`) except the aux line in's preamps.
extension XAirDriver: GainControl, MixHoldDesk {
    /// The preamp (1-18) behind input channel `channel` (1-16), from its input source: In01-16 are preamps 1-16, the
    /// aux line in (L, R) preamps 17-18, and OFF has none.
    public func headamp(ofChannel channel: Int) async throws(MixerLinkProblem) -> Int? {
        let source = Int(try await queries.int(at: String(format: "/ch/%02d/config/insrc", channel)))
        return (0...17).contains(source) ? source + 1 : nil
    }

    /// Whether input channel `channel` (1-16) takes USB instead of its preamp (`/ch/NN/preamp/rtnsw`, 1 on; an int
    /// on Eric's XR18, firmware 1.26). Its preamp then isn't in what it records (#1147).
    public func isFedFromUSB(channel: Int) async throws(MixerLinkProblem) -> Bool {
        try await queries.int(at: String(format: "/ch/%02d/preamp/rtnsw", channel)) != 0
    }

    /// The gain of preamp `headamp` (1-18), in dB.
    public func gainDb(ofHeadamp headamp: Int) async throws(MixerLinkProblem) -> Double {
        try await deskGainDb(ofHeadamp: headamp)
    }

    /// What Mix Hold needs to know about input channel `channel` (1-16), read fresh: gate and compressor thresholds,
    /// the fader (main LR) and its 10 sends (buses 1-6, FX 1-4), each pre or post from its own tap: IN, PREEQ,
    /// POSTEQ and PRE are before the fader, POST and GRP after it. The X-Air has no mono or center.
    public func mixHoldState(ofChannel channel: Int) async throws(MixerLinkProblem) -> MixHold.ChannelState {
        let base = String(format: "/ch/%02d", channel)
        // A gate or compressor that's off doesn't change the sound: its threshold is left out, so Mix Hold leaves it (#685).
        let gate = try await queries.int(at: base + "/gate/on") == 0 ? nil
            : X32Values.gateThreshold.db(ofOSC: try await queries.float(at: base + "/gate/thr"))
        let compressor = try await queries.int(at: base + "/dyn/on") == 0 ? nil
            : X32Values.compressorThreshold.db(ofOSC: try await queries.float(at: base + "/dyn/thr"))
        let fader = X32Values.fader.db(ofOSC: try await queries.float(at: base + "/mix/fader"))
        var sends: [MixHold.Send] = []
        for bus in 1...Self.sendCount {
            let address = String(format: "%@/mix/%02d", base, bus)
            let preFader = try await queries.int(at: address + "/tap") <= 3
            let level = X32Values.level.db(ofOSC: try await queries.float(at: address + "/level"))
            sends.append(MixHold.Send(bus: bus, levelDb: level, preFader: preFader))
        }
        var state = MixHold.ChannelState(channel: channel, gateThresholdDb: gate, compressorThresholdDb: compressor,
                                         mainFaderDb: fader, otherMainsDb: [:], sends: sends)
        state.gateKey = Self.key(Int(try await queries.int(at: base + "/gate/keysrc")), of: channel)
        state.compressorKey = Self.key(Int(try await queries.int(at: base + "/dyn/keysrc")), of: channel)
        return state
    }

    /// What an X-Air key source means for `channel`: 0 is its own signal, 1-16 a channel, 17 and up a bus.
    static func key(_ source: Int, of channel: Int) -> MixHold.Key {
        switch source {
        case 0, channel: .own
        case 1...16: .channel(source)
        default: .elsewhere
        }
    }

    /// Gates and compressors on other channels keyed from `channel`. On the X-Air a key is a channel (1-16; 17-22 are
    /// buses, 0 is the channel's own signal), not an input as on the X32.
    public func keyedDynamics(from channel: Int) async throws(MixerLinkProblem) -> [MixHold.KeyedDynamics] {
        var keyed: [MixHold.KeyedDynamics] = []
        for other in 1...16 where other != channel {
            let base = String(format: "/ch/%02d", other)
            if Int(try await queries.int(at: base + "/gate/keysrc")) == channel, try await queries.int(at: base + "/gate/on") != 0 {
                let threshold = X32Values.gateThreshold.db(ofOSC: try await queries.float(at: base + "/gate/thr"))
                keyed.append(MixHold.KeyedDynamics(channel: other, dynamics: .gate, thresholdDb: threshold, keyChannel: channel))
            }
            if Int(try await queries.int(at: base + "/dyn/keysrc")) == channel, try await queries.int(at: base + "/dyn/on") != 0 {
                let threshold = X32Values.compressorThreshold.db(ofOSC: try await queries.float(at: base + "/dyn/thr"))
                keyed.append(MixHold.KeyedDynamics(channel: other, dynamics: .compressor, thresholdDb: threshold, keyChannel: channel))
            }
        }
        return keyed
    }

    /// Moves input channel `channel`'s preamp by `gainChangeDb` with Mix Hold: see `MixHoldDesk`.
    public func applyMixHold(channel: Int, gainChangeDb: Double, scopes: MixHold.Scopes = .all,
                             live: Set<MixHold.Setting> = []) async throws(MixerLinkProblem) -> GainStep {
        try await mixHold(channel: channel, gainChangeDb: gainChangeDb, scopes: scopes, live: live)
    }

    /// Puts back every value `step` changed: see `MixHoldDesk`.
    public func undo(_ step: GainStep) async throws(MixerLinkProblem) {
        try await undoMixHold(step)
    }

    public func undo(_ step: GainStep, ifUnmoved: Bool) async throws(MixerLinkProblem) {
        try await undoMixHold(step, ifUnmoved: ifUnmoved)
    }

    /// The input channel USB Channel `usbChannel` carries, from the routing read on connect. The aux return has no
    /// preamp of its own, so it isn't one.
    public func channel(forUSBChannel usbChannel: Int) -> Int? {
        let targets = linked.withLock { $0.targets }
        guard targets.indices.contains(usbChannel - 1), case .channel(let channel)? = targets[usbChannel - 1] else { return nil }
        return channel
    }

    /// Buses 1-6 and FX 1-4.
    static let sendCount = 10

    static func gainAddress(_ headamp: Int) -> String { String(format: "/headamp/%02d/gain", headamp) }

    /// Whether a channel link also links the preamps (the link setup's "Preamp").
    static let preampLinkAddress = "/config/linkcfg/preamp"

    /// Preamps 1-16: -12 to +60 dB. The aux line in (17-18): -12 to +20 dB.
    static func gainScale(_ headamp: Int) -> X32Values {
        headamp >= 17 ? .linear(-12, 20) : .headampGain
    }

    static func address(of setting: MixHold.Setting) -> String {
        let base = String(format: "/ch/%02d", setting.channel)
        return switch setting.parameter {
        case .gateThreshold: base + "/gate/thr"
        case .compressorThreshold: base + "/dyn/thr"
        case .mainFader: base + "/mix/fader"
        case .otherMain: base + "/mix/fader"   // the X-Air has none; never planned
        case .send(let bus): String(format: "%@/mix/%02d/level", base, bus)
        }
    }

    static func scale(of parameter: MixHold.Parameter) -> X32Values {
        switch parameter {
        case .gateThreshold: .gateThreshold
        case .compressorThreshold: .compressorThreshold
        case .mainFader: .fader
        case .otherMain, .send: .level
        }
    }
}
#endif
