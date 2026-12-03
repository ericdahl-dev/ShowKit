/// A Mixer kept in memory (#27): an X-Air, or an X32 or M32, as much of it as switching inputs to USB touches. No
/// socket and no timeout, so the Input Switch module's tests, and an app's, run anywhere and at once.
///
/// It takes writes by the drivers' rules. An X-Air changes the inputs a write lists, 1-16 and the aux return, and
/// ignores a routing that carries X32 blocks. An X32 writes exactly the blocks listed, to the table named, ignores a
/// routing without blocks, reads the table its Record/Play switch is on, and has no USB trims. Those rules were copied
/// from `XAirDriver` and `X32Driver` by reading them. It is not a real Mixer and was never compared with one.
public actor InMemoryMixer: InputSwitchMixer {
    /// One write sent to the Mixer, whether or not it arrived.
    public enum Write: Equatable, Sendable {
        case sources(USBReturnRouting)
        case trims(USBReturnTrims)
    }

    private let family: InputSwitchCapabilities
    /// An X-Air's inputs and trims.
    private var sources: USBReturnRouting
    private var trims: USBReturnTrims
    /// An X32's two tables of input blocks, and the one its Record/Play switch is on.
    private var tables: [X32InputBlocks.Table: [Int: Int]]
    private var liveTable: X32InputBlocks.Table

    /// What every read throws; nil while the Mixer answers.
    private var problem: InputSwitchProblem?
    private var writesBeforeSilence: Int?
    private var losesWrites = false
    private var lostBlocks: Set<Int> = []
    private var lagReads = 0
    private var lagged: USBReturnRouting?

    /// Every write sent, in order, lost ones included.
    public private(set) var writes: [Write] = []
    /// How many times anything was asked: capabilities, inputs or trims, answered or not.
    public private(set) var queries = 0
    /// How many times the trims were asked.
    public private(set) var trimQueries = 0

    private init(family: InputSwitchCapabilities, sources: USBReturnRouting = USBReturnRouting(), trims: USBReturnTrims = USBReturnTrims(),
                 tables: [X32InputBlocks.Table: [Int: Int]] = [:], liveTable: X32InputBlocks.Table = .record) {
        self.family = family
        self.sources = sources
        self.trims = trims
        self.tables = tables
        self.liveTable = liveTable
    }

    /// An X-Air: channels 1-16 and the aux return, on their preamps and with their USB trims at 0 dB unless `sources`
    /// and `trims` say otherwise. With `answersAuxReturn` false its aux return answers nothing, and takes no write.
    public static func xAir(sources: USBReturnRouting = USBReturnRouting(), trims: USBReturnTrims = USBReturnTrims(),
                            answersAuxReturn: Bool = true) -> InMemoryMixer {
        var allSources = InputSwitchCapabilities.xAir.allInputs(onUSB: false)
        var allTrims = USBReturnTrims(channels: allSources.channels.mapValues { _ in 0 }, auxReturn: 0)
        for (channel, on) in sources.channels where allSources.channels[channel] != nil { allSources.channels[channel] = on }
        for (channel, db) in trims.channels where allTrims.channels[channel] != nil { allTrims.channels[channel] = db }
        allSources.auxReturn = answersAuxReturn ? sources.auxReturn ?? false : nil
        allTrims.auxReturn = answersAuxReturn ? trims.auxReturn ?? 0 : nil
        return InMemoryMixer(family: .xAir, sources: allSources, trims: allTrims)
    }

    /// An X32 or M32 whose Record/Play switch is on `table`, with `banks` as that table's four blocks. The other
    /// table has every block on its local inputs.
    public static func x32(banks: [Int] = [0, 1, 2, 3], table: X32InputBlocks.Table = .record) -> InMemoryMixer {
        let other: X32InputBlocks.Table = table == .record ? .play : .record
        return InMemoryMixer(family: .x32, tables: [table: blocks(banks), other: blocks([0, 1, 2, 3])], liveTable: table)
    }

    private static func blocks(_ banks: [Int]) -> [Int: Int] {
        Dictionary(uniqueKeysWithValues: X32InputBlocks.blockNames.indices.map { ($0, banks.indices.contains($0) ? banks[$0] : $0) })
    }

    // MARK: The seam

    public func capabilities() async throws(InputSwitchProblem) -> InputSwitchCapabilities {
        try asked()
        return family
    }

    public func usbReturns() async throws(InputSwitchProblem) -> USBReturnRouting {
        try asked()
        if lagReads > 0 {
            lagReads -= 1
        } else if let lagged {
            take(lagged)
            self.lagged = nil
        }
        guard family.switching == .perBlock else { return sources }
        let blocks = X32InputBlocks(table: liveTable, banks: tables[liveTable] ?? [:])
        return USBReturnRouting(channels: blocks.inputsOnUSB, inputBlocks: blocks)
    }

    public func setUSBReturns(_ routing: USBReturnRouting) async {
        writes.append(.sources(routing))
        defer { wrote() }
        guard !losesWrites else { return }
        if lagReads > 0 { lagged = routing } else { take(routing) }
    }

    public func usbTrims() async throws(InputSwitchProblem) -> USBReturnTrims {
        trimQueries += 1
        try asked()
        guard family.hasTrims else { throw .other("This mixer's USB trims can't be set from here") }
        return trims
    }

    public func setUSBTrims(_ new: USBReturnTrims) async {
        writes.append(.trims(new))
        defer { wrote() }
        guard !losesWrites, family.hasTrims else { return }
        for (channel, db) in new.channels where trims.channels[channel] != nil { trims.channels[channel] = db }
        if let aux = new.auxReturn, trims.auxReturn != nil { trims.auxReturn = aux }
    }

    private func asked() throws(InputSwitchProblem) {
        queries += 1
        if let problem { throw problem }
    }

    private func wrote() {
        guard let left = writesBeforeSilence else { return }
        writesBeforeSilence = left - 1
        if left <= 1 {
            writesBeforeSilence = nil
            problem = .noReply
        }
    }

    private func take(_ routing: USBReturnRouting) {
        guard family.switching == .perBlock else {
            // The X-Air driver sends nothing for a routing read from an X32.
            guard routing.inputBlocks == nil else { return }
            for (channel, on) in routing.channels where sources.channels[channel] != nil { sources.channels[channel] = on }
            if let aux = routing.auxReturn, sources.auxReturn != nil { sources.auxReturn = aux }
            return
        }
        // The X32 driver sends only blocks, and only ones the desk has.
        guard let blocks = routing.inputBlocks else { return }
        for (block, bank) in blocks.banks
        where X32InputBlocks.blockNames.indices.contains(block) && X32InputBlocks.bankNumbers.contains(bank) && !lostBlocks.contains(block) {
            tables[blocks.table]?[block] = bank
        }
    }

    // MARK: For a test to look at, and to break

    /// An X32's banks in `table`, in block order.
    public func banks(_ table: X32InputBlocks.Table = .record) -> [Int] {
        X32InputBlocks.blockNames.indices.map { tables[table]?[$0] ?? -1 }
    }

    /// Moves an X32's Record/Play switch, as someone at the desk would.
    public func moveRecordPlaySwitch(to table: X32InputBlocks.Table) {
        liveTable = table
    }

    /// Every read throws `problem` from now on. Writes still arrive, unless they are lost too (`loseWrites()`).
    public func stopAnswering(_ problem: InputSwitchProblem = .noReply) {
        self.problem = problem
    }

    /// The Mixer takes this many more writes, then stops answering (`.noReply`): gone partway through a switch.
    public func stopAnswering(afterWrites count: Int) {
        if count > 0 { writesBeforeSilence = count } else { problem = .noReply }
    }

    /// Answers again, takes writes again, and no longer lags.
    public func answerAgain() {
        problem = nil
        writesBeforeSilence = nil
        losesWrites = false
        lostBlocks = []
        lagReads = 0
    }

    /// Writes go nowhere and nothing says so, as UDP off the Mixer's network.
    public func loseWrites() {
        losesWrites = true
    }

    /// An X32 loses the writes of these blocks (0-3) only.
    public func loseWrites(ofBlocks blocks: Set<Int>) {
        lostBlocks = blocks
    }

    /// A write of inputs arrives only after this many more reads, as a Mixer slow to apply it.
    public func lag(reads: Int) {
        lagReads = reads
    }
}
