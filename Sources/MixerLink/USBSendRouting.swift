/// What each USB Channel the Mixer sends to the recorder carries, and where on its strip it is taken (ShowRecorder
/// #1400), as plain values: an app judges a routing from these without a Mixer, and writes one back to put the
/// routing right or undo that. No networking here, so it builds and tests on every platform.
///
/// Read and written by `USBRoutingControl` (the X Air and X32 drivers). Each family keeps its own numbers, so a
/// routing read and written back is exact, Undo included: `XAirUSBRouting` (one send per USB Channel) and
/// `X32CardRouting` (blocks of 8 card outputs). `channels` gives either one as the same list of `USBChannelRoute`.
public enum USBSendRouting: Equatable, Sendable, Codable {
    case xAir(XAirUSBRouting)
    case x32(X32CardRouting)

    /// One route per USB Channel this routing holds, in USB Channel order.
    public var channels: [USBChannelRoute] {
        switch self {
        case .xAir(let routing): routing.channels
        case .x32(let routing): routing.channels
        }
    }

    /// Whether it holds nothing: no send, no block and no user out. A write of it changes nothing; an `unconfirmed`
    /// result that is empty means the Mixer read back everything written.
    public var isEmpty: Bool {
        switch self {
        case .xAir(let routing): routing.sends.isEmpty
        case .x32(let routing): routing.isEmpty
        }
    }

    /// What of this routing differs from `current`, as read: the writes that make the Mixer this. Nil when `current`
    /// is another family's.
    public func changes(from current: USBSendRouting) -> USBSendRouting? {
        switch (self, current) {
        case (.xAir(let wanted), .xAir(let read)): .xAir(wanted.changes(from: read))
        case (.x32(let wanted), .x32(let read)): .x32(wanted.changes(from: read))
        default: nil
        }
    }

    /// What of this routing, as written, `readBack` doesn't show: empty when the Mixer reads back all of it. A
    /// read-back of another family confirms nothing. OSC over UDP never says whether a write arrived, so only reading
    /// the Mixer again can.
    public func unconfirmed(in readBack: USBSendRouting) -> USBSendRouting {
        switch (self, readBack) {
        case (.xAir(let wanted), .xAir(let read)): .xAir(wanted.unconfirmed(in: read))
        case (.x32(let wanted), .x32(let read)): .x32(wanted.unconfirmed(in: read))
        default: self
        }
    }
}

/// One USB Channel: what it carries, and where on the strip it is taken.
public struct USBChannelRoute: Equatable, Sendable, Codable {
    /// From 1.
    public var usbChannel: Int
    public var source: USBRouteSource
    /// Nil when the tap point can't be read: an X32 card output carrying a Mixer output, Ultranet, the aux outs or a
    /// bank without a confirmed list, or carrying nothing. Never read nil as "before the fader".
    public var tap: USBTapPoint?

    public init(usbChannel: Int, source: USBRouteSource, tap: USBTapPoint?) {
        self.usbChannel = usbChannel
        self.source = source
        self.tap = tap
    }
}

/// Where on its strip a USB Channel's signal is taken.
public struct USBTapPoint: Equatable, Hashable, Sendable, Codable {
    /// After the fader: moving the fader moves the recording.
    public var isAfterFader: Bool
    /// Muting the strip mutes the recording: the X Air's "+M" taps, and any tap after the fader.
    public var followsMute: Bool

    public init(isAfterFader: Bool, followsMute: Bool) {
        self.isAfterFader = isAfterFader
        self.followsMute = followsMute
    }

    /// An input as it arrives, before anything on a strip: X32 local, AES50 and card inputs.
    public static let rawInput = USBTapPoint(isAfterFader: false, followsMute: false)
}

/// What a USB Channel carries, as the Mixer names it. Numbers count from 1.
public enum USBRouteSource: Equatable, Hashable, Sendable, Codable {
    /// X Air: input channel 1-16, a strip, which takes whatever its own input source (`/ch/NN/config/insrc`) is.
    case channel(Int)
    /// X32: local input (AN) 1-32, the socket itself, whichever channel uses it.
    case localInput(Int)
    /// X Air: the aux line in, 1 left and 2 right. X32: Aux In 1-6.
    case auxIn(Int)
    case mainLeft
    case mainRight
    /// X Air: bus 1-6.
    case bus(Int)
    /// X Air: FX return 1-4, left or right.
    case fxReturn(Int, right: Bool)
    /// X Air: FX send 1-4.
    case fxSend(Int)
    /// X32: AES50 A or B 1-48.
    case aes50A(Int)
    case aes50B(Int)
    /// X32: the card's own input 1-32, sent back out.
    case cardInput(Int)
    /// X32: Mixer output 1-16. What the output carries, and whether after a fader, isn't read: its source list
    /// (`/outputs/main/NN/src`) isn't confirmed (ShowRecorder #1400).
    case output(Int)
    /// X32: Ultranet (P16) 1-16.
    case ultranet(Int)
    /// X32: aux out 1-6.
    case auxOut(Int)
    case monitorLeft
    case monitorRight
    /// X32: the internal or external talkback.
    case talkback(external: Bool)
    /// X32: user out 1-48, when the user out itself wasn't read.
    case userOut(Int)
    /// X32: user in 1-32, when the user in itself wasn't read.
    case userIn(Int)
    /// Nothing: an X32 user out or user in set to OFF.
    case off
    /// X32: a card bank with no confirmed slot list (24 AUX1-6/Mon, 25 AuxIN1-6/TB, or a number past 35), and the
    /// slot (1-8) in it.
    case x32Bank(Int, slot: Int)
    /// A source number this list doesn't know, as read.
    case unknown(Int)
}

/// The last two USB Channels of the standard routing (XR18 17-18, X32 31-32): the inputs there, or the main mix.
public enum LastTwoUSBChannels: Equatable, Sendable, Codable {
    case inputs
    case mainMix
}

/// An X Air's USB sends (XR18, MR18): `/routing/usb/01…18` = [source, tap], as probed on Eric's XR18 (firmware 1.26,
/// ShowRecorder #20) and listed in Patrick-Gilles Maillot's `XAirSetScene.h` (`Xusbsrc`, `Xsrcpos`).
///
/// - source: 0-15 Ch01-16 · 16-17 AuxL/R · 18-25 Fx1L…Fx4R · 26-31 Bus1-6 · 32-35 Send1-4 · 36-37 main L/R.
/// - tap: 0 AIN · 1 AIN+M · 2 IN · 3 IN+M · 4 PREEQ · 5 PREEQ+M · 6 POSTEQ · 7 POSTEQ+M · 8 PRE · 9 PRE+M · 10 POST.
///   Only POST is after the fader; the "+M" taps follow the channel's mute. Not the scale of a channel's sends
///   (`/ch/NN/mix/MM/tap`, 0-5).
public struct XAirUSBRouting: Equatable, Sendable, Codable {
    /// One USB send, as the Mixer numbers it.
    public struct Send: Equatable, Hashable, Sendable, Codable {
        public var source: Int
        public var tap: Int

        public init(source: Int, tap: Int) {
            self.source = source
            self.tap = tap
        }
    }

    /// USB Channel (1-18) to its send. Only the sends read, or to be written.
    public var sends: [Int: Send]

    public init(sends: [Int: Send] = [:]) {
        self.sends = sends
    }

    public static let usbChannelCount = 18

    /// The standard routing for a multitrack (ShowRecorder #1400, Eric, 2026-12-19): USB 1-16 from input channels
    /// 1-16, USB 17-18 from the aux line in L/R or the main mix L/R. The taps are this package's choice: AIN for the
    /// inputs, the signal as it arrives, before the fader and the mute (the XR18's factory tap); PRE for the main mix,
    /// before the main fader, so a move of it doesn't change the recording.
    public static func standard(lastTwo: LastTwoUSBChannels) -> XAirUSBRouting {
        var routing = XAirUSBRouting()
        for usb in 1...16 { routing.sends[usb] = Send(source: usb - 1, tap: ain) }
        switch lastTwo {
        case .inputs:
            routing.sends[17] = Send(source: 16, tap: ain)
            routing.sends[18] = Send(source: 17, tap: ain)
        case .mainMix:
            routing.sends[17] = Send(source: 36, tap: pre)
            routing.sends[18] = Send(source: 37, tap: pre)
        }
        return routing
    }

    static let ain = 0
    static let pre = 8
    static let post = 10

    /// One route per send held, in USB Channel order.
    public var channels: [USBChannelRoute] {
        sends.keys.sorted().compactMap { usb in
            sends[usb].map { USBChannelRoute(usbChannel: usb, source: Self.source(ofNumber: $0.source), tap: Self.tap(ofNumber: $0.tap)) }
        }
    }

    /// What an X Air USB source number carries.
    public static func source(ofNumber number: Int) -> USBRouteSource {
        switch number {
        case 0...15: .channel(number + 1)
        case 16...17: .auxIn(number - 15)
        case 18...25: .fxReturn((number - 18) / 2 + 1, right: number % 2 == 1)
        case 26...31: .bus(number - 25)
        case 32...35: .fxSend(number - 31)
        case 36: .mainLeft
        case 37: .mainRight
        default: .unknown(number)
        }
    }

    /// Where an X Air USB tap number takes the signal; nil for a number past POST.
    public static func tap(ofNumber number: Int) -> USBTapPoint? {
        guard (0...post).contains(number) else { return nil }
        return USBTapPoint(isAfterFader: number == post, followsMute: number == post || number % 2 == 1)
    }

    /// The sends of this routing that `current` doesn't already have.
    public func changes(from current: XAirUSBRouting) -> XAirUSBRouting {
        XAirUSBRouting(sends: sends.filter { current.sends[$0.key] != $0.value })
    }

    /// The sends of this routing, as written, that `readBack` doesn't show.
    public func unconfirmed(in readBack: XAirUSBRouting) -> XAirUSBRouting {
        changes(from: readBack)
    }
}

/// An X32's or M32's card outputs (the X-USB card's 32 USB Channels), routed in blocks of 8:
/// `/config/routing/CARD/1-8` … `25-32`, each a bank number. A block on user outs carries user outs 1-8 … 25-32,
/// each set on its own at `/config/userrout/out/01…48`, and one on user ins carries user ins 1-8 … 25-32, each set at
/// `/config/userrout/in/01…32`.
///
/// Bank numbers (Maillot's `X32SetScene.h`, `Xiaesrtng`; Bitfocus Companion's X32 module,
/// `GetAesCardRouteBlocks`): 0-3 AN1-8 … AN25-32 · 4-9 AES50 A1-8 … A41-48 · 10-15 AES50 B · 16-19 CARD1-8 … CARD25-32
/// · 20-21 OUT1-8, OUT9-16 · 22-23 P16 1-8, 9-16 · 24 AUX1-6/Mon · 25 AuxIN1-6/TB · 26-31 UOUT1-8 … UOUT41-48 ·
/// 32-35 UIN1-8 … UIN25-32.
///
/// A card output carrying a Mixer output can't be read as the main mix or as taken after a fader: the output's source
/// list (`/outputs/main/NN/src`) isn't confirmed, so its `source` is `.output(n)` and its `tap` nil. For the same
/// reason there is no standard routing with the main mix on 31-32 (ShowRecorder #1400). Checked against the fake X32
/// only: the X32 has never been recorded from a real desk (ShowRecorder #199).
public struct X32CardRouting: Equatable, Sendable, Codable {
    /// Block (0 for card outputs 1-8 … 3 for 25-32) to its bank number. Only the blocks read, or to be written.
    public var cardBlocks: [Int: Int]
    /// User out (1-48) to its source number. Only those read (the ones a card block carries), or to be written.
    public var userOuts: [Int: Int]
    /// User in (1-32) to its source number. Only those read (the ones a card block carries), or to be written.
    public var userIns: [Int: Int]

    public init(cardBlocks: [Int: Int] = [:], userOuts: [Int: Int] = [:], userIns: [Int: Int] = [:]) {
        self.cardBlocks = cardBlocks
        self.userOuts = userOuts
        self.userIns = userIns
    }

    public var isEmpty: Bool { cardBlocks.isEmpty && userOuts.isEmpty && userIns.isEmpty }

    public static let usbChannelCount = 32

    /// The standard routing for a multitrack (ShowRecorder #1400, Eric, 2026-12-19): card outputs 1-32 from local
    /// inputs 1-32, the inputs as they arrive, before any fader. On a model with 16 local inputs (X32 Compact,
    /// Producer and Rack, M32R) USB 17-32 then carry empty sockets. Only the inputs on 31-32: see the type's notes.
    public static func standard() -> X32CardRouting {
        X32CardRouting(cardBlocks: [0: 0, 1: 1, 2: 2, 3: 3])
    }

    /// One route per card output of the blocks held, in USB Channel order.
    public var channels: [USBChannelRoute] {
        cardBlocks.keys.sorted().filter { (0...3).contains($0) }.flatMap { block in
            (1...8).map { slot in
                let usb = block * 8 + slot
                let source = Self.source(ofBank: cardBlocks[block]!, slot: slot, userOuts: userOuts, userIns: userIns)
                return USBChannelRoute(usbChannel: usb, source: source, tap: Self.tap(of: source))
            }
        }
    }

    /// The user outs (1-48) bank `bank` carries, when it is a user out bank.
    public static func userOuts(ofBank bank: Int) -> ClosedRange<Int>? {
        (26...31).contains(bank) ? ((bank - 26) * 8 + 1)...((bank - 26) * 8 + 8) : nil
    }

    /// The user ins (1-32) bank `bank` carries, when it is a user in bank.
    public static func userIns(ofBank bank: Int) -> ClosedRange<Int>? {
        (32...35).contains(bank) ? ((bank - 32) * 8 + 1)...((bank - 32) * 8 + 8) : nil
    }

    static func source(ofBank bank: Int, slot: Int, userOuts: [Int: Int], userIns: [Int: Int]) -> USBRouteSource {
        switch bank {
        case 0...3: .localInput(bank * 8 + slot)
        case 4...9: .aes50A((bank - 4) * 8 + slot)
        case 10...15: .aes50B((bank - 10) * 8 + slot)
        case 16...19: .cardInput((bank - 16) * 8 + slot)
        case 20...21: .output((bank - 20) * 8 + slot)
        case 22...23: .ultranet((bank - 22) * 8 + slot)
        case 26...31:
            userOuts[(bank - 26) * 8 + slot].map(userOutSource(ofNumber:)) ?? .userOut((bank - 26) * 8 + slot)
        case 32...35:
            userIns[(bank - 32) * 8 + slot].map(userInSource(ofNumber:)) ?? .userIn((bank - 32) * 8 + slot)
        default: .x32Bank(bank, slot: slot)
        }
    }

    /// What a user out source number is (Bitfocus Companion's X32 module, `GetUserOutSources`): 0 OFF · 1-32 local
    /// in · 33-80 AES50 A · 81-128 AES50 B · 129-160 card in · 161-166 aux in · 167-168 talkback internal, external
    /// · 169-184 out 1-16 · 185-200 Ultranet · 201-206 aux out · 207-208 monitor L/R.
    public static func userOutSource(ofNumber number: Int) -> USBRouteSource {
        switch number {
        case 0: .off
        case 1...32: .localInput(number)
        case 33...80: .aes50A(number - 32)
        case 81...128: .aes50B(number - 80)
        case 129...160: .cardInput(number - 128)
        case 161...166: .auxIn(number - 160)
        case 167: .talkback(external: false)
        case 168: .talkback(external: true)
        case 169...184: .output(number - 168)
        case 185...200: .ultranet(number - 184)
        case 201...206: .auxOut(number - 200)
        case 207: .monitorLeft
        case 208: .monitorRight
        default: .unknown(number)
        }
    }

    /// What a user in source number is (Bitfocus Companion's X32 module, `GetUserInSources`): the user out list up to
    /// 168, talkback external. Past that, unknown.
    public static func userInSource(ofNumber number: Int) -> USBRouteSource {
        number <= 168 ? userOutSource(ofNumber: number) : .unknown(number)
    }

    /// Inputs reach the card as they arrive; anything else's tap isn't read. A user in or user out not read has none.
    static func tap(of source: USBRouteSource) -> USBTapPoint? {
        switch source {
        case .localInput, .aes50A, .aes50B, .cardInput, .auxIn: .rawInput
        default: nil
        }
    }

    /// The blocks, user outs and user ins of this routing that `current` doesn't already have.
    public func changes(from current: X32CardRouting) -> X32CardRouting {
        X32CardRouting(cardBlocks: cardBlocks.filter { current.cardBlocks[$0.key] != $0.value },
                       userOuts: userOuts.filter { current.userOuts[$0.key] != $0.value },
                       userIns: userIns.filter { current.userIns[$0.key] != $0.value })
    }

    /// The blocks, user outs and user ins of this routing, as written, that `readBack` doesn't show.
    public func unconfirmed(in readBack: X32CardRouting) -> X32CardRouting {
        changes(from: readBack)
    }
}
