import MixerLink
import Testing

/// What each USB Channel the Mixer sends carries, read as plain values (ShowRecorder #1400), so an app can judge a
/// routing without a Mixer. No networking: these run on Linux too.
@Suite("USB send routing: X Air")
struct XAirUSBSendRoutingTests {
    @Test("Every X Air source number reads as what it is: Ch01-16, aux in L/R, FX returns, buses, FX sends, main L/R")
    func sources() {
        #expect(XAirUSBRouting.source(ofNumber: 0) == .channel(1))
        #expect(XAirUSBRouting.source(ofNumber: 15) == .channel(16))
        #expect(XAirUSBRouting.source(ofNumber: 16) == .auxIn(1))
        #expect(XAirUSBRouting.source(ofNumber: 17) == .auxIn(2))
        #expect(XAirUSBRouting.source(ofNumber: 18) == .fxReturn(1, right: false))
        #expect(XAirUSBRouting.source(ofNumber: 19) == .fxReturn(1, right: true))
        #expect(XAirUSBRouting.source(ofNumber: 25) == .fxReturn(4, right: true))
        #expect(XAirUSBRouting.source(ofNumber: 26) == .bus(1))
        #expect(XAirUSBRouting.source(ofNumber: 31) == .bus(6))
        #expect(XAirUSBRouting.source(ofNumber: 32) == .fxSend(1))
        #expect(XAirUSBRouting.source(ofNumber: 35) == .fxSend(4))
        #expect(XAirUSBRouting.source(ofNumber: 36) == .mainLeft)
        #expect(XAirUSBRouting.source(ofNumber: 37) == .mainRight)
        #expect(XAirUSBRouting.source(ofNumber: 38) == .unknown(38))
    }

    @Test("Taps 0-9 are before the fader, 10 (POST) after it; the +M taps and POST follow the channel's mute")
    func taps() {
        let names = ["AIN", "AIN+M", "IN", "IN+M", "PREEQ", "PREEQ+M", "POSTEQ", "POSTEQ+M", "PRE", "PRE+M", "POST"]
        for (number, name) in names.enumerated() {
            let tap = XAirUSBRouting.tap(ofNumber: number)
            #expect(tap?.isAfterFader == (number == 10), "\(name)")
            #expect(tap?.followsMute == (number % 2 == 1 || number == 10), "\(name)")
        }
        #expect(XAirUSBRouting.tap(ofNumber: 11) == nil)
        #expect(XAirUSBRouting.tap(ofNumber: -1) == nil)
    }

    @Test("The XR18's factory routing: USB 1-16 channels 1-16, 17-18 aux in L/R, all at AIN")
    func factoryRouting() {
        var routing = XAirUSBRouting()
        for usb in 1...18 { routing.sends[usb] = .init(source: usb - 1, tap: 0) }
        let channels = routing.channels
        #expect(channels.map(\.usbChannel) == Array(1...18))
        #expect(channels[0] == USBChannelRoute(usbChannel: 1, source: .channel(1), tap: USBTapPoint(isAfterFader: false, followsMute: false)))
        #expect(channels[15].source == .channel(16))
        #expect(channels[16].source == .auxIn(1))
        #expect(channels[17].source == .auxIn(2))
    }

    @Test("A send taken after the fader reads as after the fader")
    func postFader() {
        var routing = XAirUSBRouting.standard(lastTwo: .inputs)
        routing.sends[5] = .init(source: 4, tap: 10)
        #expect(routing.channels[4].tap == USBTapPoint(isAfterFader: true, followsMute: true))
        #expect(routing.channels[3].tap?.isAfterFader == false)
    }

    @Test("Standard routing: USB 1-16 from channels 1-16 before the fader (AIN), 17-18 the aux in L/R")
    func standardInputs() {
        let routing = XAirUSBRouting.standard(lastTwo: .inputs)
        #expect(routing.sends.count == 18)
        for usb in 1...16 { #expect(routing.sends[usb] == .init(source: usb - 1, tap: 0), "USB \(usb)") }
        #expect(routing.sends[17] == .init(source: 16, tap: 0))
        #expect(routing.sends[18] == .init(source: 17, tap: 0))
        #expect(routing.channels.allSatisfy { $0.tap?.isAfterFader == false && $0.tap?.followsMute == false })
    }

    @Test("Standard routing with the main mix on 17-18: main L/R, before the main fader (PRE)")
    func standardMainMix() {
        let routing = XAirUSBRouting.standard(lastTwo: .mainMix)
        for usb in 1...16 { #expect(routing.sends[usb] == .init(source: usb - 1, tap: 0), "USB \(usb)") }
        #expect(routing.sends[17] == .init(source: 36, tap: 8))
        #expect(routing.sends[18] == .init(source: 37, tap: 8))
        #expect(routing.channels[16].source == .mainLeft)
        #expect(routing.channels[17].source == .mainRight)
    }

    @Test("Changes from the routing read: only the sends that differ")
    func changes() {
        var current = XAirUSBRouting.standard(lastTwo: .inputs)
        current.sends[3] = .init(source: 36, tap: 0)
        current.sends[5] = .init(source: 4, tap: 10)
        let change = XAirUSBRouting.standard(lastTwo: .inputs).changes(from: current)
        #expect(change.sends == [3: .init(source: 2, tap: 0), 5: .init(source: 4, tap: 0)])
        #expect(XAirUSBRouting.standard(lastTwo: .inputs).changes(from: XAirUSBRouting.standard(lastTwo: .inputs)).sends.isEmpty)
    }

    @Test("Unconfirmed: the sends the read-back doesn't show as written, source or tap")
    func unconfirmed() {
        let wanted = XAirUSBRouting.standard(lastTwo: .mainMix)
        var readBack = wanted
        readBack.sends[17] = .init(source: 36, tap: 0)
        readBack.sends[2] = nil
        #expect(wanted.unconfirmed(in: readBack).sends == [17: .init(source: 36, tap: 8), 2: .init(source: 1, tap: 0)])
        #expect(wanted.unconfirmed(in: wanted).sends.isEmpty)
    }

    @Test("Undo: the routing read before, written whole, puts every send back")
    func undo() {
        var before = XAirUSBRouting()
        for usb in 1...18 { before.sends[usb] = .init(source: 36 + (usb + 1) % 2, tap: 10) }
        let after = XAirUSBRouting.standard(lastTwo: .inputs)
        #expect(before.changes(from: after) == before, "every send differs, so undoing writes all 18 back")
    }
}

@Suite("USB send routing: X32 card outputs")
struct X32CardRoutingTests {
    @Test("A card block on local inputs carries AN n, as raw inputs: before the fader, not muted")
    func localInputs() {
        let routing = X32CardRouting(cardBlocks: [0: 0, 1: 1, 2: 2, 3: 3])
        let channels = routing.channels
        #expect(channels.map(\.usbChannel) == Array(1...32))
        #expect(channels.map(\.source) == (1...32).map { .localInput($0) })
        #expect(channels.allSatisfy { $0.tap == USBTapPoint(isAfterFader: false, followsMute: false) })
    }

    @Test("Each bank number reads as what it carries (Maillot's X32SetScene.h and Bitfocus Companion's X32 module)")
    func banks() {
        func first(_ bank: Int) -> USBRouteSource? { X32CardRouting(cardBlocks: [0: bank]).channels.first?.source }
        func last(_ bank: Int) -> USBRouteSource? { X32CardRouting(cardBlocks: [3: bank]).channels.last?.source }
        #expect(first(1) == .localInput(9))
        #expect(first(4) == .aes50A(1))
        #expect(last(9) == .aes50A(48))
        #expect(first(10) == .aes50B(1))
        #expect(last(15) == .aes50B(48))
        #expect(first(16) == .cardInput(1))
        #expect(last(19) == .cardInput(32))
        #expect(first(20) == .output(1))
        #expect(last(21) == .output(16))
        #expect(first(22) == .ultranet(1))
        #expect(last(23) == .ultranet(16))
        #expect(first(26) == .userOut(1))
        #expect(last(31) == .userOut(48))
        #expect(first(32) == .userIn(1))
        #expect(last(35) == .userIn(32))
        #expect(first(24) == .x32Bank(24, slot: 1), "AUX1-6/Mon: no slot list confirmed")
        #expect(first(36) == .x32Bank(36, slot: 1))
    }

    @Test("Outputs, Ultranet and banks without a confirmed list have no known tap")
    func unknownTaps() {
        let routing = X32CardRouting(cardBlocks: [0: 20, 1: 22, 2: 24, 3: 4])
        #expect(routing.channels[0].tap == nil)
        #expect(routing.channels[8].tap == nil)
        #expect(routing.channels[16].tap == nil)
        #expect(routing.channels[24].tap == USBTapPoint(isAfterFader: false, followsMute: false), "AES50 inputs are raw inputs")
    }

    @Test("A block on user outs reads each user out's source when it was read; OFF carries nothing")
    func userOuts() {
        var userOuts: [Int: Int] = [:]
        for out in 25...32 { userOuts[out] = 0 }
        userOuts[25] = 25        // Local In 25
        userOuts[26] = 33        // AES50-A 1
        userOuts[27] = 129       // Card In 1
        userOuts[28] = 161       // Aux In 1
        userOuts[29] = 169       // Out 1
        let routing = X32CardRouting(cardBlocks: [0: 0, 1: 1, 2: 2, 3: 29], userOuts: userOuts)
        let upper = routing.channels.suffix(8).map(\.source)
        #expect(upper == [.localInput(25), .aes50A(1), .cardInput(1), .auxIn(1), .output(1), .off, .off, .off])
        #expect(routing.channels[24].tap == USBTapPoint(isAfterFader: false, followsMute: false))
        #expect(routing.channels[28].tap == nil, "an output's tap isn't read")
        #expect(routing.channels[29].tap == nil, "nothing to tap")
        #expect(X32CardRouting(cardBlocks: [3: 29]).channels.last?.source == .userOut(32), "a user out not read is named, not guessed")
    }

    @Test("A block on user ins reads each user in's source when it was read; one not read has no tap, never a raw input")
    func userIns() {
        var userIns: [Int: Int] = [:]
        for input in 1...8 { userIns[input] = 0 }
        userIns[1] = 3           // Local In 3
        userIns[2] = 129         // Card In 1
        let routing = X32CardRouting(cardBlocks: [0: 32], userIns: userIns)
        #expect(routing.channels.map(\.source) == [.localInput(3), .cardInput(1), .off, .off, .off, .off, .off, .off])
        #expect(routing.channels[0].tap == .rawInput)
        #expect(routing.channels[2].tap == nil, "a user in set to OFF carries nothing")
        let unread = X32CardRouting(cardBlocks: [0: 32]).channels
        #expect(unread.first?.source == .userIn(1))
        #expect(unread.allSatisfy { $0.tap == nil })
        #expect(X32CardRouting.userIns(ofBank: 35) == 25...32)
        #expect(X32CardRouting.userIns(ofBank: 29) == nil)
    }

    @Test("Every user in source number (Bitfocus Companion's X32 module, GetUserInSources): the user out list to 168")
    func userInSources() {
        #expect(X32CardRouting.userInSource(ofNumber: 0) == .off)
        #expect(X32CardRouting.userInSource(ofNumber: 32) == .localInput(32))
        #expect(X32CardRouting.userInSource(ofNumber: 160) == .cardInput(32))
        #expect(X32CardRouting.userInSource(ofNumber: 168) == .talkback(external: true))
        #expect(X32CardRouting.userInSource(ofNumber: 169) == .unknown(169))
    }

    @Test("Every user out source number (Bitfocus Companion's X32 module, GetUserOutSources)")
    func userOutSources() {
        #expect(X32CardRouting.userOutSource(ofNumber: 0) == .off)
        #expect(X32CardRouting.userOutSource(ofNumber: 32) == .localInput(32))
        #expect(X32CardRouting.userOutSource(ofNumber: 80) == .aes50A(48))
        #expect(X32CardRouting.userOutSource(ofNumber: 81) == .aes50B(1))
        #expect(X32CardRouting.userOutSource(ofNumber: 160) == .cardInput(32))
        #expect(X32CardRouting.userOutSource(ofNumber: 166) == .auxIn(6))
        #expect(X32CardRouting.userOutSource(ofNumber: 167) == .talkback(external: false))
        #expect(X32CardRouting.userOutSource(ofNumber: 168) == .talkback(external: true))
        #expect(X32CardRouting.userOutSource(ofNumber: 184) == .output(16))
        #expect(X32CardRouting.userOutSource(ofNumber: 200) == .ultranet(16))
        #expect(X32CardRouting.userOutSource(ofNumber: 206) == .auxOut(6))
        #expect(X32CardRouting.userOutSource(ofNumber: 207) == .monitorLeft)
        #expect(X32CardRouting.userOutSource(ofNumber: 208) == .monitorRight)
        #expect(X32CardRouting.userOutSource(ofNumber: 209) == .unknown(209))
    }

    @Test("Standard routing: card outputs 1-32 from local inputs 1-32; only the card blocks are written")
    func standard() {
        let routing = X32CardRouting.standard()
        #expect(routing == X32CardRouting(cardBlocks: [0: 0, 1: 1, 2: 2, 3: 3]))
        #expect(routing.channels.map(\.source) == (1...32).map { .localInput($0) })
    }

    @Test("Changes and unconfirmed go by block, and by user out")
    func changesAndUnconfirmed() {
        let current = X32CardRouting(cardBlocks: [0: 0, 1: 1, 2: 2, 3: 29], userOuts: [25: 0])
        let change = X32CardRouting.standard().changes(from: current)
        #expect(change == X32CardRouting(cardBlocks: [3: 3]))
        let undo = current.changes(from: X32CardRouting.standard())
        #expect(undo == X32CardRouting(cardBlocks: [3: 29], userOuts: [25: 0]), "user outs the standard never wrote are written back as read")
        #expect(change.unconfirmed(in: X32CardRouting(cardBlocks: [0: 0, 1: 1, 2: 2, 3: 29])) == change)
        #expect(change.unconfirmed(in: X32CardRouting.standard()).isEmpty)
    }
}

@Suite("USB send routing: either family")
struct USBSendRoutingTests {
    #if canImport(Network)
    @Test("The standard routing for each family; the X32 offers no main mix on 31-32 (no confirmed address for it)")
    func standards() {
        #expect(USBSendRouting.standard(for: .xAir, lastTwo: .inputs) == .xAir(.standard(lastTwo: .inputs)))
        #expect(USBSendRouting.standard(for: .xAir, lastTwo: .mainMix) == .xAir(.standard(lastTwo: .mainMix)))
        #expect(USBSendRouting.standard(for: .x32, lastTwo: .inputs) == .x32(.standard()))
        #expect(USBSendRouting.standard(for: .x32, lastTwo: .mainMix) == nil)
        #expect(USBSendRouting.standard(for: .wing, lastTwo: .inputs) == nil)
    }
    #endif

    @Test("Channels, changes and unconfirmed pass through to the family's routing; across families nothing is written")
    func passThrough() {
        let xAir = USBSendRouting.xAir(.standard(lastTwo: .inputs))
        #expect(xAir.channels.count == 18)
        let x32 = USBSendRouting.x32(.standard())
        #expect(x32.channels.count == 32)
        #expect(x32.changes(from: x32)?.isEmpty == true)
        #expect(xAir.changes(from: x32) == nil)
        #expect(xAir.unconfirmed(in: xAir).isEmpty)
        #expect(xAir.unconfirmed(in: x32) == xAir, "a read-back from another family confirms nothing")
    }
}
