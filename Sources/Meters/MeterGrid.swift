#if canImport(SwiftUI)
import Appearance
import MixerLink
import Observation
import SwiftUI

/// The levels of every channel, kept apart from the screen's other state so a new reading redraws the meters and
/// nothing else.
@MainActor
@Observable
public final class MeterModel {
    public private(set) var levels: [ChannelMeter] = []
    /// How many channels there are. Changes only when the input does, so views that just need the count aren't
    /// redrawn with every reading.
    public private(set) var channelCount = 0

    public init() {}

    public func reset(channelCount count: Int) {
        levels = Array(repeating: ChannelMeter(), count: count)
        if channelCount != count { channelCount = count }
    }

    public func update(from fresh: [ChannelLevel], seconds: Double) {
        guard fresh.count == levels.count else { return }
        for index in fresh.indices { levels[index].update(fresh[index], seconds: seconds) }
    }
}

/// One vertical meter per USB Channel, numbered from 1, labeled with its Source when the Mixer Link is up.
///
/// Each meter is the old peak bar (wide, behind), the VU average as a narrower bar in front, shown against
/// the target band (-18 to -15 dBFS), and a line for the held peak. What the colors mean is decided in
/// `ChannelMeter`.
public struct MeterGrid: View {
    let model: MeterModel
    /// The channels (from 0) that have clipped and not been cleared. Tapping a channel's lane clears its mark.
    var clipped: Set<Int> = []
    var clearClip: (Int) -> Void = { _ in }
    /// The USB Channels (from 1) drawn as not armed: dimmed and marked, the meter still moving (#991).
    var notArmed: Set<Int> = []
    /// Arms (true) or stops arming (false) a USB Channel (from 1), from the lane's menu; nil where that isn't offered.
    var armChannel: ((Int, Bool) -> Void)?
    var sources: [Source] = []
    /// Names the operator typed, by USB Channel number (from 1). They win over the Mixer's names.
    var typedNames: [Int: String] = [:]
    /// Called with a USB Channel number (from 1) when its label is tapped, to name it.
    var nameChannel: (Int) -> Void = { _ in }
    /// Short screens (landscape iPhone): every channel gets its number and a Mixer-color swatch, and the
    /// Source's name only when there are few enough channels to have room for it.
    var compact = false

    public init(
        model: MeterModel, clipped: Set<Int> = [], clearClip: @escaping (Int) -> Void = { _ in }, notArmed: Set<Int> = [],
        armChannel: ((Int, Bool) -> Void)? = nil, sources: [Source] = [], typedNames: [Int: String] = [:],
        nameChannel: @escaping (Int) -> Void = { _ in }, compact: Bool = false
    ) {
        self.model = model
        self.clipped = clipped
        self.clearClip = clearClip
        self.notArmed = notArmed
        self.armChannel = armChannel
        self.sources = sources
        self.typedNames = typedNames
        self.nameChannel = nameChannel
        self.compact = compact
    }

    /// The widest a meter (and its label) gets: `MeterLaneLayout.widestLane`. The strip is centered when it's narrower
    /// than the screen.
    static let maxBarWidth = CGFloat(MeterLaneLayout.widestLane)

    /// caption2's size at the default text size, which the channel numbers start from.
    #if os(macOS)
    static let defaultNumberSize: CGFloat = 10
    #else
    static let defaultNumberSize: CGFloat = 11
    #endif
    /// The channel numbers' full size, following the operator's text size like caption2 does.
    @ScaledMetric(relativeTo: .caption2) private var fullNumberSize: CGFloat = MeterGrid.defaultNumberSize

    public var body: some View {
        // Only the count here, never the levels: a new reading redraws each lane's `LaneMeter` and nothing else, so a lane
        // and its menu aren't rebuilt 30 times a second under an open menu, where a tap on "Arm channel" got lost (#1135).
        let count = model.channelCount
        let reservesNameRow = anyNamed(count: count)
        // Every lane gets a width that makes the whole row fit the screen (#1174): left to their own size, 32 lanes
        // were wider than an iPhone and pushed the whole record screen sideways. Only the width changes, never the height.
        GeometryReader { geometry in
            let layout = MeterLaneLayout(channelCount: count, availableWidth: geometry.size.width)
            // One size for every number in the row, the one that fits the widest ("32") in a lane: shrunk one by one,
            // 1-9 stayed full size and 10-32 didn't, so their label rows differed in height and the bars ended on
            // different lines.
            let numberSize = CGFloat(layout.labelPointSize(fullSize: Double(fullNumberSize)))
            HStack(alignment: .bottom, spacing: layout.spacing) {
                ForEach(0..<count, id: \.self) { index in
                    MeterLane(
                        steady: MeterLane.Steady(
                            model: model, index: index, isClipped: clipped.contains(index),
                            armItem: ChannelArmMenuItem(channel: index + 1, notArmed: notArmed), offersArming: armChannel != nil,
                            source: source(at: index), compact: compact, showsName: !compact || count <= 8, reservesNameRow: reservesNameRow,
                            numberSize: numberSize),
                        clearClip: clearClip, armChannel: armChannel, nameChannel: nameChannel)
                        // Compared by its steady data alone (the closures aren't comparable), so a redraw of the screen above
                        // that changes nothing for this lane leaves its menu alone too.
                        .equatable()
                        .frame(width: layout.laneWidth)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        }
    }

    /// A not-armed lane's meter and label are dimmed; the meter still moves (#991).
    fileprivate static func dimming(_ item: ChannelArmMenuItem) -> Double { item.isArmed ? 1 : 0.45 }

    /// Whether any channel has a name to show. Then every lane keeps the same space for one, so a name under one
    /// meter never makes that meter shorter than the others.
    private func anyNamed(count: Int) -> Bool {
        (0..<count).contains { source(at: $0) != nil }
    }

    /// The Source to show for a channel: the typed name when there is one (with the Mixer's color, or none),
    /// else the Mixer's.
    private func source(at index: Int) -> Source? {
        let mixer = sources.indices.contains(index) ? sources[index] : nil
        guard let typed = typedNames[index + 1] else { return mixer }
        return Source(name: typed, color: mixer?.color ?? .off, hasMixerName: true)
    }

    /// Maps dBFS to 0...1 on a -60...0 scale.
    static func fraction(forDbfs dbfs: Double) -> Double {
        min(max((dbfs + 60) / 60, 0), 1)
    }
}

/// One channel's lane: its meter, its label, the touch zone at its foot and its menu. Everything here is steady data;
/// the level is read only inside `LaneMeter`, so a new reading never rebuilds the lane's menu (#1135).
private struct MeterLane: View, Equatable {
    /// What the lane shows, all of it comparable; the closures below aren't, and stay out of `==`.
    struct Steady: Equatable, Sendable {
        let model: MeterModel
        let index: Int
        let isClipped: Bool
        let armItem: ChannelArmMenuItem
        let offersArming: Bool
        let source: Source?
        let compact: Bool
        let showsName: Bool
        let reservesNameRow: Bool
        let numberSize: CGFloat

        nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.model === rhs.model && lhs.index == rhs.index && lhs.isClipped == rhs.isClipped && lhs.armItem == rhs.armItem
                && lhs.offersArming == rhs.offersArming && lhs.source == rhs.source && lhs.compact == rhs.compact
                && lhs.showsName == rhs.showsName && lhs.reservesNameRow == rhs.reservesNameRow
                && lhs.numberSize == rhs.numberSize
        }
    }

    let steady: Steady
    let clearClip: (Int) -> Void
    let armChannel: ((Int, Bool) -> Void)?
    let nameChannel: (Int) -> Void

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool { lhs.steady == rhs.steady }

    private var index: Int { steady.index }
    private var armItem: ChannelArmMenuItem { steady.armItem }

    var body: some View {
        VStack(spacing: 4) {
            LaneMeter(model: steady.model, index: index, isClipped: steady.isClipped, armItem: armItem, source: steady.source, clearClip: clearClip, armChannel: armChannel)
            SourceLabel(number: index + 1, source: steady.source, compact: steady.compact, showsName: steady.showsName, reservesNameRow: steady.reservesNameRow,
                        numberSize: steady.numberSize)
                .opacity(MeterGrid.dimming(armItem))
                .contentShape(Rectangle())
                .onTapGesture { nameChannel(index + 1) }
                .accessibilityAddTraits(.isButton)
                .accessibilityHint("Double tap to name this channel")
        }
        // A 44 pt touch zone at the foot of the lane (#240): the label is shorter than that, and making it
        // taller would take height from the meters. It clears a clip mark when there is one, else names.
        .overlay(alignment: .bottom) {
            Color.clear
                .frame(height: 44)
                .contentShape(Rectangle())
                .onTapGesture { if steady.isClipped { clearClip(index) } else { nameChannel(index + 1) } }
                .accessibilityHidden(true)
        }
        // The lane's menu (a long press, over the whole lane including that foot): a tap is taken, it clears a clip mark (#991).
        .contextMenu {
            if steady.offersArming, let armChannel {
                Button(armItem.title, systemImage: armItem.systemImage) {
                    armChannel(armItem.channel, armItem.armsOnTap)
                }
            }
        }
    }
}

/// The part of a lane that moves with the level: the clip mark row and the meter, and what VoiceOver says about them.
/// The only view that reads the levels, so it alone redraws with each reading.
private struct LaneMeter: View {
    let model: MeterModel
    let index: Int
    let isClipped: Bool
    let armItem: ChannelArmMenuItem
    let source: Source?
    let clearClip: (Int) -> Void
    let armChannel: ((Int, Bool) -> Void)?
    @Environment(\.appearanceMode) private var mode

    var body: some View {
        let meter = model.levels.indices.contains(index) ? model.levels[index] : ChannelMeter()
        VStack(spacing: 2) {
            // Shape as well as color: a triangle with an exclamation mark. The row is always there so
            // a clip doesn't move the meters.
            if !armItem.isArmed, !isClipped {
                LaneMark(systemName: "circle.slash").foregroundStyle(.secondary)
            } else {
                LaneMark(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(mode == .system ? Color.red : Color(Palette.meter(.red, mode: mode)))
                    .opacity(isClipped ? 1 : 0)
            }
            MeterBar(meter: meter)
                .frame(maxHeight: .infinity)
                .opacity(MeterGrid.dimming(armItem))
        }
        .contentShape(Rectangle())
        .onTapGesture { if isClipped { clearClip(index) } }
        .accessibilityElement(children: .ignore)
        // The Source's name too, so a VoiceOver user hears "Level, USB Channel 1, Kick" (#249).
        .accessibilityLabel(MeterGrid.levelLabel(index: index, source: source))
        // Coarse on purpose: the zone and any clip, not a dB number that changes every frame.
        .accessibilityValue((armItem.isArmed ? "" : "Not armed. ") + meter.spoken(clipped: isClipped))
        .accessibilityAddTraits(isClipped ? .isButton : [])
        .accessibilityHint(isClipped ? "Double tap to clear the clip mark" : "")
        .accessibilityAction(named: armItem.accessibilityName) {
            armChannel?(armItem.channel, armItem.armsOnTap)
        }
    }
}

/// The mark over a lane's meter (clipped, or not armed), at its usual size when the lane has room for it and smaller
/// in a narrow lane (32 channels on an iPhone, #1174), so it stays inside its own lane.
private struct LaneMark: View {
    let systemName: String

    var body: some View {
        ViewThatFits(in: .horizontal) {
            Image(systemName: systemName).font(.caption2)
            Image(systemName: systemName).font(.system(size: 7))
        }
    }
}

struct MeterBar: View {
    let meter: ChannelMeter
    @Environment(\.appearanceMode) private var mode
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        GeometryReader { geometry in
            let height = geometry.size.height
            ZStack(alignment: .bottom) {
                RoundedRectangle(cornerRadius: 3).fill(.quaternary)
                    .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(.secondary.opacity(0.5), lineWidth: 1))
                // The target band behind the bar, with an edge line at each end so it shows on a light screen too.
                let bandTop = height * MeterGrid.fraction(forDbfs: MeterZone.bandHighDbfs)
                let bandBottom = height * MeterGrid.fraction(forDbfs: MeterZone.bandLowDbfs)
                Rectangle()
                    .fill(ink.opacity(0.14))
                    .frame(height: bandTop - bandBottom)
                    .overlay(alignment: .top) { Rectangle().fill(ink.opacity(0.55)).frame(height: 1) }
                    .overlay(alignment: .bottom) { Rectangle().fill(ink.opacity(0.55)).frame(height: 1) }
                    .offset(y: -bandBottom)
                // The peak bar, as the old meter drew it. A bar only a pixel or two tall gets no outline, so a quiet
                // channel doesn't look like it has signal.
                let peakHeight = height * MeterGrid.fraction(forDbfs: Self.dbfs(ofLinear: meter.peakBar))
                RoundedRectangle(cornerRadius: 3)
                    .fill(peakBarColor)
                    .overlay { if peakHeight >= 4, let outline { RoundedRectangle(cornerRadius: 3).strokeBorder(outline, lineWidth: 1.5) } }
                    .frame(height: peakHeight)
                // The average, narrower and in front, with an edge so it never melts into the peak bar's color.
                let averageHeight = height * MeterGrid.fraction(forDbfs: meter.averageDbfs)
                RoundedRectangle(cornerRadius: 2)
                    .fill(averageColor)
                    .overlay { if averageHeight >= 4 { RoundedRectangle(cornerRadius: 2).strokeBorder(averageEdge, lineWidth: geometry.size.width < 14 ? 1 : 1.5) } }
                    .frame(width: geometry.size.width * 0.5, height: averageHeight)
                // The held peak: thicker as well as red when it's near clipping, so color isn't the only cue. In an
                // outlined meter it has a light core, so it still shows where it meets the bar's black edge.
                Rectangle()
                    .fill(meter.peakIsHot ? color(.red) : ink)
                    .overlay { if outline != nil, !meter.peakIsHot { Rectangle().fill(.white).frame(height: 1) } }
                    .frame(height: meter.peakIsHot ? 4 : (outline != nil ? 3 : 2))
                    .offset(y: -max(height * MeterGrid.fraction(forDbfs: meter.peakDbfs) - 1, 0))
                    .opacity(meter.peakDbfs <= VUMeter.floorDbfs ? 0 : 1)
            }
            .clipShape(RoundedRectangle(cornerRadius: 3))
        }
        .frame(minWidth: 8, maxWidth: MeterGrid.maxBarWidth)
    }

    /// Text-colored ink for edges: black on a light screen, white on a dark one.
    private var ink: Color { mode == .system ? .primary : Color(Palette.primaryText(mode)) }

    /// The black edge on a light screen (Sunlight, or System in light mode), where a yellow bar has no edge of its own.
    private var outline: Color? {
        if let outline = Palette.meterOutline(mode) { return Color(outline) }
        return mode == .system && colorScheme == .light ? .black : nil
    }

    /// The average bar's edge: solid in Sunlight and light mode, softer in Dark where white lines on 18 lanes get busy.
    private var averageEdge: Color { mode == .dark ? ink.opacity(0.7) : ink }

    private static func dbfs(ofLinear level: Float) -> Double {
        level > 0 ? 20 * log10(Double(level)) : VUMeter.floorDbfs
    }

    private func color(_ color: Palette.MeterColor) -> Color {
        mode == .system ? systemColor(color) : Color(Palette.meter(color, mode: mode))
    }

    private func systemColor(_ color: Palette.MeterColor) -> Color {
        switch color {
        case .green: .green
        case .yellow: .yellow
        case .red: .red
        case .low: Color(red: 0.45, green: 0.58, blue: 0.72)
        case .orange: .orange
        }
    }

    private var peakBarColor: Color {
        switch meter.peakBarZone {
        case .green: color(.green)
        case .yellow: color(.yellow)
        case .red: color(.red)
        }
    }

    private var averageColor: Color {
        switch meter.zone {
        case .low: color(.low)
        case .onTarget: color(.green)
        case .hot: color(.orange)
        }
    }
}

/// The USB Channel number, and the Source's name on its Mixer color when known.
struct SourceLabel: View {
    let number: Int
    let source: Source?
    var compact = false
    var showsName = true
    /// Keep the name row's space even with no name, so every lane is the same height.
    var reservesNameRow = false
    /// The number's size, the same for every lane in the row (`MeterLaneLayout.labelPointSize`), so every label is the
    /// same height. Nil: caption2, shrunk to fit on its own.
    var numberSize: CGFloat?
    @Environment(\.colorScheme) private var colorScheme

    private var nameHeight: CGFloat { compact ? 16 : 28 }

    var body: some View {
        VStack(spacing: 2) {
            numberText
                .secondaryText()
            if let source {
                if showsName {
                    name(MeterGrid.shownName(of: source))
                        .font(.caption2.weight(.semibold))
                        .minimumScaleFactor(0.6)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 2)
                        .frame(maxWidth: MeterGrid.maxBarWidth, minHeight: nameHeight, maxHeight: nameHeight)
                        .foregroundStyle(source.color.chipText(on: colorScheme))
                        .background(source.color.inverted ? source.color.swiftUIColor : Color.clear, in: RoundedRectangle(cornerRadius: 3))
                        .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(source.color.swiftUIColor.opacity(0.6)))
                } else {
                    // No room for the name: the Mixer's color for this channel, as a bar under the number.
                    RoundedRectangle(cornerRadius: 2)
                        .fill(source.color.swiftUIColor)
                        .frame(maxWidth: MeterGrid.maxBarWidth, minHeight: 4, maxHeight: 4)
                }
            } else if showsName, reservesNameRow {
                Color.clear.frame(height: nameHeight)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(MeterGrid.laneLabel(number: number, source: source))
    }

    /// One line always: a wrapped "10" would make that lane's meter shorter than the others. With a row size, no shrinking
    /// of its own and one fixed height, so every lane's meter ends on the same line.
    @ViewBuilder
    private var numberText: some View {
        if let numberSize {
            Text("\(number)")
                .font(.system(size: numberSize))
                .monospacedDigit()
                .lineLimit(1)
                .frame(height: numberSize * 1.2)
        } else {
            Text("\(number)")
                .font(.caption2)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.5)
        }
    }

    /// Whole words only: one line if it fits, else a word per line, else those lines shrunk or cut short.
    /// A two-line Text would break inside a word in a narrow lane ("Sna / re", #378).
    @ViewBuilder
    private func name(_ name: String) -> some View {
        if compact {
            Text(name).lineLimit(1)
        } else {
            ViewThatFits(in: .horizontal) {
                Text(name).lineLimit(1)
                lines(name)
            }
        }
    }

    private func lines(_ name: String) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(SourceNameLines.split(name).enumerated()), id: \.offset) { _, line in
                Text(line).lineLimit(1)
            }
        }
    }
}

extension MixerColor {
    /// The name's color on its chip: the Mixer's color, or on a reversed chip, which is filled with that color, black.
    /// White is drawn as the screen's text color, so a reversed white chip is black on a light screen and its name white (#61).
    public func chipText(on scheme: ColorScheme) -> Color {
        guard inverted else { return swiftUIColor }
        return hue == .white && scheme == .light ? .white : .black
    }

    /// The Mixer's color on the screen. White is the screen's text color, so it shows on a light screen too.
    public var swiftUIColor: Color {
        switch hue {
        case .off: .secondary
        case .red: .red
        case .green: .green
        case .yellow: .yellow
        case .blue: .blue
        case .magenta: .pink
        case .cyan: .cyan
        case .white: .primary
        }
    }
}

#Preview("Name chips in narrow lanes") {
    let names = ["Snare", "Bass", "Keys 1", "Overhead 1", "Kick", "Lead Vox Left"]
    VStack(spacing: 24) {
        ForEach([22.0, 30.0, 44.0], id: \.self) { width in
            HStack(spacing: 2) {
                ForEach(Array(names.enumerated()), id: \.offset) { index, name in
                    SourceLabel(number: index + 1, source: Source(name: name, color: MixerColor(hue: .cyan, inverted: index.isMultiple(of: 2))))
                        .frame(width: width)
                }
            }
        }
    }
    .padding()
}

extension MeterGrid {
    /// The name under a lane: the Source's `displayName` (ShowRecorder #1386), or a dash when the Mixer has no name for it.
    static func shownName(of source: Source) -> String {
        source.hasMixerName ? source.displayName : "–"
    }

    /// What VoiceOver says for a level meter: "Level, USB Channel 1, Kick" (#249).
    static func levelLabel(index: Int, source: Source?) -> String {
        source.map { "Level, USB Channel \(index + 1), \($0.displayName)" } ?? "Level, USB Channel \(index + 1)"
    }

    /// What VoiceOver says for a lane's label: "USB Channel 1, Kick".
    static func laneLabel(number: Int, source: Source?) -> String {
        source.map { "USB Channel \(number), \($0.displayName)" } ?? "USB Channel \(number)"
    }
}
#endif
