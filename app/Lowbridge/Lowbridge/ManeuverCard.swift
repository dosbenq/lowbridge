import LowbridgeEngine
import LowbridgeGuidance
import SwiftUI

/// The header of the driving screen (LB-072, redrawn for the Inlay design): a dark navy panel at the top with the upcoming
/// maneuver, the distance to it and the road; under a divider the lane line, the lane heads-up and "Then", the turn after it, which is
/// there all the way (NextTurns); at its foot the amber "Look for" line. A tap says both turns again. Under the header stands one card, with
/// every other warning that is due in slim lines and cells under it (`DriveSlot`). Once the car has left the route the old turn goes: the header says so until there is a new one.
/// Updates on every fix from `RouteModel.progress`.
struct ManeuverCard: View {
    var model: RouteModel
    @Environment(\.colorScheme) private var scheme
    @ScaledMetric(relativeTo: .body) private var textSize: CGFloat = 100  // 100 at the phone's usual text size

    var body: some View {
        let lost = model.lostRoute && !model.arrivalSession.latched, ahead = self.ahead
        VStack(spacing: 8) {
            Group {
                if lost { lostHeader } else { header(ahead) }
            }
            .padding(.horizontal, scheme == .dark ? 0 : 8)
            VStack(spacing: 8) { secondary(lost: lost, ahead: ahead) }.padding(.horizontal, 12)
        }
    }

    /// The turn the header shows, and what is to be looked for there.
    private struct Ahead {
        var route: Route, progress: GuidanceProgress, next: NextTurns
        var arrived: Bool
        var near: String?  // the words for any driver: the turn or exit is close
        var look: String?  // the "Look for" line, when it is shown
    }

    private var ahead: Ahead? {
        guard let r = model.route, let p = model.progress,
              let next = NextTurns.of(r.maneuvers, step: p.step, toStep_m: p.toStep_m, endIsDestination: !model.routeIsPartial) else { return nil }
        let arrived = (p.arrived || model.arrivalSession.latched) && !model.routeIsPartial  // NAV-24: stays once reached; NAV-1b: the end of a first stretch is not the end of the trip
        let near = nearLook(r, p: p, next: next, arrived: arrived)
        return Ahead(route: r, progress: p, next: next, arrived: arrived, near: near, look: lookFor(near, r.maneuvers[next.index]))
    }

    private typealias UpWarning = (chip: RoadWarning, selection: RoadWarnings.Selection)

    private var warning: UpWarning? {
        model.roadWarnings.flatMap { s in s.chip.map { (chip: $0, selection: s) } }
    }

    /// Everything that has something to say under the header now; `DriveSlot` picks.
    private func wanted(_ warning: UpWarning?, vehicle: Bool) -> Set<DriveSlot.Card> {
        var w: Set<DriveSlot.Card> = []
        if model.startCard != nil { w.insert(.setOff) }
        if let c = coachCard { if case .checks = c { w.insert(.checks) } else { w.insert(.coach) } }
        if model.lanesToMove != nil { w.insert(.moveLanes) }
        if let chip = warning?.chip, !vehicle { w.insert(chip.kind.isSlowDown ? .slowDown : chip.kind == .signals ? .signal : .warning) }
        if warning == nil && model.signalAhead != nil { w.insert(.signal) }
        if model.fasterRoute != nil { w.insert(.fasterRoute) }
        if WeatherAhead.shared.driving(model) != nil { w.insert(.weather) }
        return w
    }

    private func slot(_ ahead: Ahead?, warning: UpWarning?, vehicle: Bool, lost: Bool) -> DriveSlot.Shown {
        DriveSlot.pick(wanted(warning, vehicle: vehicle), toTurn_m: ahead?.next.toTurn_m ?? .infinity, speed_mps: model.speechSpeed ?? 0,
                       lookUp: ahead?.look != nil, offRoute: lost, warningStays: warning?.chip.kind.staysWithCards == true,
                       others: warning?.selection.others.count ?? 0)
    }

    /// Under the header: a truck that will not fit comes on top of anything; then one card, and under it every warning the
    /// card would hide (`DriveSlot`).
    @ViewBuilder private func secondary(lost: Bool, ahead: Ahead?) -> some View {
        let warning = self.warning
        let vehicle = warning.map { $0.chip.emphasis == .tight || $0.chip.emphasis == .exceeded } == true
        let shown = slot(ahead, warning: warning, vehicle: vehicle, lost: lost)
        if vehicle { RoadWarningSlot(model: model) }
        if let c = shown.card { card(c, warning: warning) }
        ForEach(shown.lines, id: \.self) { line in
            if line == .weather {
                WeatherDriveLine(model: model)
            } else if let w = warning {
                WarningRow(warning: w.chip, distance_m: w.selection.distance_m, country: model.country)
            }
        }
        // the other warnings due, none dropped for room
        if !lost, let others = warning?.selection.others, !others.isEmpty {
            WarningCells(warnings: others, traveled_m: model.traveled_m, country: model.country)
        }
    }

    @ViewBuilder private func card(_ kind: DriveSlot.Card, warning: UpWarning?) -> some View {
        switch kind {
        case .setOff:
            if let words = model.startCard { SetOffCard(words: words) }
        case .checks, .coach:
            if let c = coachCard { coach(c) }
        case .moveLanes:
            if let n = model.lanesToMove {  // amber is "act now"; only with a lane the estimate is sure of
                Label(LaneMove.phrase(n), systemImage: n > 0 ? "arrow.right.to.line" : "arrow.left.to.line")
                    .font(Theme.Text.instruction.weight(.bold)).foregroundStyle(Theme.lookInk.color)
                    .padding(.horizontal, 18).frame(minHeight: Theme.Size.minTap)
                    .background(Theme.lookFill.color, in: .capsule)
                    .shadow(color: .black.opacity(0.2), radius: 8, y: 3)
                    .accessibilityIdentifier("move-lanes")
            }
        case .slowDown:
            if let w = warning { SlowDownRow(warning: w.chip, distance_m: w.selection.distance_m, model: model) }
        case .warning:
            if let w = warning {
                if w.chip.emphasis == .normal && !w.chip.kind.isLimit {  // a limit keeps its line about the vehicle
                    WarningRow(warning: w.chip, distance_m: w.selection.distance_m, country: model.country)
                } else {
                    RoadWarningSlot(model: model)
                }
            }
        case .signal:
            if let w = warning {  // a small pill: "Traffic signals: Now" across the screen read as the turn being now
                LightAhead(warning: w.chip, distance_m: w.selection.distance_m, country: model.country)
            } else {
                SignalAheadPill(model: model)
            }
        case .fasterRoute:
            FasterRouteCard(model: model)
        case .weather:
            WeatherDriveCard(model: model)
        }
    }

    /// The "move 1 lane right" pill is what is under the header now.
    private var movePill: Bool {
        if let c = coachCard, case .checks = c { return false }
        return model.lanesToMove != nil
    }

    /// A Beginner's numbered checks are up.
    private var checking: Bool {
        if let c = coachCard, case .checks = c { return true }
        return false
    }

    /// Coached levels only, near a hard moment and just after a missed turn.
    private var coachCard: CoachCard? {
        guard let p = model.progress, !p.arrived, !model.arrivalSession.latched, p.stopArrival == nil else { return nil }
        return model.voice.player.card
    }
    private func coach(_ c: CoachCard) -> some View { CoachCardView(card: c, active: model.voice.player.active, country: model.country).transition(.opacity) }

    @ViewBuilder private func header(_ ahead: Ahead?) -> some View {
        if let a = ahead {
            let m = a.route.maneuvers[a.next.index]  // a road changing its name is not shown in place of the next turn
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    turn(m, p: a.progress, next: a.next, arrived: a.arrived)
                    extras(a.route, p: a.progress, next: a.next, arrived: a.arrived, looking: coachCard != nil || a.near != nil)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .environment(\.colorScheme, .dark)  // the header is navy day and night: what stands on it takes the dark values
                if let look = a.look { LookForLine(text: look) }
            }
            .background { HeaderShape() }
            .contentShape(Rectangle())
            .onTapGesture { model.sayAgain() }
            .accessibilityAction(named: "Say the next turns again") { model.sayAgain() }
        } else {
            Label("Waiting for your location…", systemImage: "location").font(Theme.Text.instruction)
                .foregroundStyle(Theme.driveHeaderInk.color).padding(.horizontal, 20).padding(.vertical, 18)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background { HeaderShape() }
        }
    }

    /// Off the route: no arrow or distance from the old one.
    private var lostHeader: some View {
        let new = model.voice.settings.level == .beginner ? "Finding a new way" : "Finding a new route"
        return HStack(spacing: 16) {
            Image(systemName: "arrow.triangle.2.circlepath").font(.system(size: 44, weight: .semibold)).frame(width: 66)
                .foregroundStyle(Theme.driveGlow.color).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.rerouting ? new : "Off the route").font(Theme.Text.turnRoad)
                if !model.rerouting {  // after a failed reroute the old line is not the advice: the reason is shown below
                    Text(model.rerouteError == nil ? "Head back to the line on the map." : "No new route yet. Drive on safely; I'll try again.").font(Theme.Text.cue)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 18).padding(.vertical, 14)
        .foregroundStyle(Theme.driveHeaderInk.color)
        .environment(\.colorScheme, .dark)
        .background { HeaderShape() }
        .accessibilityElement(children: .combine).accessibilityIdentifier("lost-route")
    }

    /// The "Look for" line (app/Guidance `LookLine`): for a driver with no picture card up, near the turn or exit. Not for a Beginner,
    /// who gets a card at every such place, and only where traffic keeps to the right (the words assume it).
    private func lookFor(_ near: String?, _ m: Maneuver) -> String? {
        // at a numbered exit the line only said to look for the sign that the green badge already shows
        if m.type == "off_ramp" && !m.exit_ref.isEmpty { return nil }
        return model.voice.settings.level == .beginner || coachCard != nil ? nil : near
    }

    /// The same words for any driver: not nil means the turn or exit is close, and the road ahead needs the room.
    private func nearLook(_ r: Route, p: GuidanceProgress, next: NextTurns, arrived: Bool) -> String? {
        guard !arrived, p.stopArrival == nil, next.toTurn_m <= LookLine.exitWithin_m,
              RoadWarningSettings.usStyle(model.country) else { return nil }
        return LookLine.text(moments: DriveMoment.all(maneuvers: r.maneuvers, warnings: model.roadWarningList), step: next.index, toStep_m: next.toTurn_m,
                             crosswalk: model.crosswalkID == "\(model.routeID)-\(next.index)")
    }

    /// A size of the turn card, grown with the phone's text.
    private func grown(_ points: CGFloat, _ weight: Font.Weight) -> Font {
        .system(size: points * DriveFont.growth(textSize), weight: weight)
    }

    /// The arrow, then the distance (and the exit's sign) over the instruction, with the road name large and only once.
    private func turn(_ m: Maneuver, p: GuidanceProgress, next: NextTurns, arrived: Bool) -> some View {
        HStack(alignment: .center, spacing: 16) {
            Image(systemName: arrived || p.stopArrival != nil ? "flag.checkered" : m.symbol)
                .font(.system(size: 52, weight: .semibold)).frame(width: 66)
                .foregroundStyle(Theme.driveGlow.color)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .center, spacing: 12) {
                    if arrived { Text("You have arrived").font(Theme.Text.distance).lineLimit(1).minimumScaleFactor(0.6) }
                    else if let s = p.stopArrival { Text("Stop \(s)").font(grown(46, .bold).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.6) }
                    else { distance(next.toTurn_m) }
                    if !arrived, p.stopArrival == nil, let exit = exitRef(m, step: next.index) { ExitBadge(ref: exit) }
                }
                if !arrived {
                    if p.stopArrival == nil { instruction(m) } else { Text(VoicePrompt.arrivalLine(m.instruction)).font(Theme.Text.instruction).fixedSize(horizontal: false, vertical: true) }
                }
                if arrived, let s = model.arrivalSession.side {
                    Label(ArrivalSide.sentence(s), systemImage: s == .right ? "arrow.turn.up.right" : "arrow.turn.up.left").font(Theme.Text.instruction)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityElement(children: .ignore).accessibilityLabel(ArrivalSide.sentence(s)).accessibilityIdentifier("arrival-side")  // NAV-24 (US-27)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 18).padding(.top, 8).padding(.bottom, 12)
        .foregroundStyle(Theme.driveHeaderInk.color)
    }

    /// "180 ft": the number large, the unit smaller.
    private func distance(_ meters: Double) -> some View {
        let parts = RoutePanel.distance(meters).split(separator: " ", maxSplits: 1)
        let unit = parts.count > 1 ? " " + parts[1] : ""
        return (Text(parts.first.map(String.init) ?? "").font(grown(46, .bold).monospacedDigit()) + Text(unit).font(grown(28, .semibold)))
            .lineLimit(1).minimumScaleFactor(0.6)
            .fixedSize(horizontal: false, vertical: true)  // a tall card under the header must not shrink the distance
    }

    /// "Turn right onto" small, the road's shields and "West Main Street" large. An instruction that does not name the road keeps its own words,
    /// with the road large under it.
    @ViewBuilder private func instruction(_ m: Maneuver) -> some View {
        let shields = RoadShield.from(ref: m.ref, destinationRef: m.destination_ref, country: model.country)
        if let range = Self.roadRange(m) {
            let lead = m.instruction[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
            let rest = m.instruction[range.upperBound...].trimmingCharacters(in: .whitespaces)
            VStack(alignment: .leading, spacing: 0) {
                if !lead.isEmpty { Text(lead).font(grown(17, .bold)) }
                HStack(spacing: 8) { Shields(shields: shields); roadName(String(m.instruction[range])) }
                if !rest.isEmpty { Text(rest).font(grown(17, .bold)) }
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .ignore).accessibilityLabel(m.instruction)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    if m.road.isEmpty { Shields(shields: shields) }  // an exit: the sign's route stands before the words
                    Text(m.instruction).font(grown(20, .semibold))
                }
                if !m.road.isEmpty { HStack(spacing: 8) { Shields(shields: shields); roadName(m.road).accessibilityLabel(m.road) } }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The road, large, on two lines at most: a long name is written as on its sign (`RoadName`), then set smaller. One still
    /// too long for that takes a third line rather than losing its end.
    private func roadName(_ name: String) -> some View {
        let short = RoadName.onCard(name)
        return Text(short).font(grown(25, .semibold)).lineLimit(short.count > 48 ? 3 : 2).minimumScaleFactor(0.7)
    }

    /// Where the road's name stands in the instruction, as whole words ("NC 1" is not found in "NC 147").
    private static func roadRange(_ m: Maneuver) -> Range<String.Index>? {
        guard !m.road.isEmpty, let r = m.instruction.range(of: m.road, options: .caseInsensitive) else { return nil }
        let joined = { (c: Character?) in c.map { $0.isLetter || $0.isNumber } ?? false }
        return joined(m.instruction[..<r.lowerBound].last) || joined(m.instruction[r.upperBound...].first) ? nil : r
    }

    /// The freeway exit's number: the maneuver's own, or the lane moment's at this maneuver.
    private func exitRef(_ m: Maneuver, step: Int) -> String? {
        if !m.exit_ref.isEmpty { return m.exit_ref }
        return model.laneMoments.first { $0.kind == "exit" && $0.maneuver_index == step && !$0.exit_ref.isEmpty }?.exit_ref
    }

    /// The lane line (map lane data, LB-029), the lane heads-up and "Then" with the following turn, when there are any.
    @ViewBuilder private func extras(_ r: Route, p: GuidanceProgress, next: NextTurns, arrived: Bool, looking: Bool) -> some View {
        let i = next.index, m = r.maneuvers[i]
        let lane = arrived ? nil : model.laneCue  // the one thing about lanes to show now (app/Guidance `LaneCue`)
        // With a Beginner's checks up, the turn after this one waits unless it comes right after.
        let after = !arrived && p.stopArrival == nil ? next.then.flatMap { checking && !$0.close ? nil : $0 } : nil
        let heads = arrived ? nil : model.laneHeadsUp
        let phrase = lane.flatMap { $0.warns || $0.cells.isEmpty ? nil : $0.words }  // words about the lanes of this very turn
        // One lane prompt: the "move lanes" pill under the header, or the lane line's own words about this same maneuver, replaces
        // "Exit 4A uses the right lane". Arrows without words, or a moment at a later maneuver, keep it.
        // Close to the turn or exit, or with a picture card up, the road ahead needs the room: a heads-up about a place well past it waits.
        // While a lane to get out of is up, nothing else about lanes: "right lane from 0.5 mi" beside it would read as its opposite.
        let momentRow = heads.map { h in h.inStage ? model.lanesToMove == nil && !(phrase != nil && h.moment.maneuver_index == i)
            : !(looking && h.moment.maneuver_index != i && h.distance_m - next.toTurn_m > NextTurns.closeWithin_m) } ?? false
        let headsRow = momentRow && lane?.warns != true
        if lane != nil || after != nil || headsRow {
            VStack(alignment: .leading, spacing: 8) {
                Rectangle().fill(Theme.driveHeaderInk.color.opacity(0.15)).frame(height: 1)
                if let c = lane { LaneCueRow(cue: movePill ? Self.arrowsOnly(c) : c) }
                if headsRow, let h = heads {
                    if h.inStage { LaneNowRow(heads: h) } else { LaneHeadsUpRow(heads: h, isCardManeuver: h.moment.maneuver_index == i) }
                }
                if let t = after { then(t, r.maneuvers[t.index]) }
            }
            .padding(.horizontal, 18).padding(.bottom, 10)
        }
    }

    /// The lane line without its words, for when the "move lanes" pill under the header says what to do: "Keep right" over
    /// "Move 1 lane right" was two instructions for one move. A lane to get out of keeps its words.
    private static func arrowsOnly(_ cue: LaneCue) -> LaneCue {
        guard !cue.warns, !cue.cells.isEmpty else { return cue }
        var c = cue
        c.words = nil
        return c
    }

    /// "Then ↰ Left on Oak Street · 0.6 mi later": violet when it comes so soon that both turns have to be planned together, quiet
    /// when there is time. When that does not fit on one line, the turn's words get the whole width and how much later goes under them,
    /// rather than a road name broken in two beside the distance.
    private func then(_ t: NextTurns.Then, _ n: Maneuver) -> some View {
        let gap = t.rightAway ? "right after" : "\(RoutePanel.distance(t.gap_m)) later"
        let fill = t.close ? Theme.thenFill.color : Color.white.opacity(0.1)
        let lead = Text("Then").fontWeight(.bold).lineLimit(1).fixedSize()  // never gives up room: a long road name squeezed it to "T…"
        let arrow = Image(systemName: n.symbol).frame(width: 24)
        let later = Text(gap).font(Theme.Text.thenGap).monospacedDigit().lineLimit(1).fixedSize().opacity(0.85)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                lead; arrow
                Text(t.words).lineLimit(1)
                Spacer(minLength: 8)
                later
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                lead; arrow
                VStack(alignment: .leading, spacing: 2) {
                    Text(NextTurns.wrapping(t.words)).lineLimit(2).minimumScaleFactor(0.8).fixedSize(horizontal: false, vertical: true)
                    later
                }
                Spacer(minLength: 0)
            }
        }
        .font(Theme.Text.cue).foregroundStyle(.white)
        .padding(.horizontal, 12).padding(.vertical, 6).frame(maxWidth: .infinity, minHeight: 38)
        .fixedSize(horizontal: false, vertical: true)  // squeezed by a tall card below, "Then" sat against its top edge
        .background(fill, in: .rect(cornerRadius: 12))
        .accessibilityElement(children: .ignore).accessibilityLabel("Then \(n.instruction), \(gap)").accessibilityIdentifier("then-turn")
    }
}

/// The navy ground of the header. In the dark appearance it runs from the top edge of the screen, behind the clock. In the light
/// one the clock is black and would not show on navy, so the header starts under the status bar, rounded all round.
private struct HeaderShape: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let top = scheme == .dark ? 0 : Theme.Size.headerRadius
        UnevenRoundedRectangle(topLeadingRadius: top, bottomLeadingRadius: Theme.Size.headerRadius,
                               bottomTrailingRadius: Theme.Size.headerRadius, topTrailingRadius: top, style: .continuous)
            .fill(Theme.driveHeader.color)
            .shadow(color: .black.opacity(0.22), radius: 10, y: 4)
            .ignoresSafeArea(edges: scheme == .dark ? .top : [])
    }
}

/// "Start toward Ninth Street": what to look for while the way the car faces is not known (app/Guidance `SetOffWords`).
private struct SetOffCard: View {
    var words: SetOffWords
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "signpost.right").font(.title2.weight(.semibold)).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(words.title).font(Theme.Text.instruction.weight(.bold))
                if let detail = words.detail { Text(detail).font(Theme.Text.cue) }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14).padding(.vertical, 10).frame(minHeight: 46)
        .drivePanel(radius: Theme.Size.cardRadius)
        .accessibilityElement(children: .combine).accessibilityIdentifier("set-off")
    }
}

/// "Look for people, then cars from the left": the amber foot of the header.
private struct LookForLine: View {
    var text: String
    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: "eye").accessibilityHidden(true)
            (Text("Look for ").bold() + Text(text)).fixedSize(horizontal: false, vertical: true)
        }
        .modifier(DriveFont(points: 17, weight: .medium))
        .foregroundStyle(Theme.lookLineInk.color)
        .padding(.horizontal, 16).padding(.vertical, 8)
        .frame(maxWidth: .infinity, minHeight: 50)
        .background(Theme.lookLine.color, in: UnevenRoundedRectangle(bottomLeadingRadius: Theme.Size.headerRadius, bottomTrailingRadius: Theme.Size.headerRadius, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Look for \(text)")
        .accessibilityIdentifier("look-for")
    }
}

/// The road's highway shields, the same pictures the map draws (`MapAssets/sprites`), with the number on them. The instruction
/// already names the road for VoiceOver.
private struct Shields: View {
    var shields: [RoadShield]
    var body: some View {
        ForEach(shields, id: \.number) { s in
            if let image = Self.image(s) {
                Image(uiImage: image).resizable().scaledToFit().frame(height: 28)
                    .overlay { Text(s.number).font(.system(size: 13, weight: .heavy)).minimumScaleFactor(0.7).foregroundStyle(Theme.shieldInk.color).padding(.horizontal, 3) }
                    .accessibilityHidden(true)
            }
        }
    }

    private static let sheet: (image: CGImage?, places: [String: [String: Any]]) = {
        let base = Bundle.main.bundlePath + "/MapAssets/sprites/light@2x"
        let json = FileManager.default.contents(atPath: base + ".json").flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: [String: Any]] }
        return (UIImage(contentsOfFile: base + ".png")?.cgImage, json ?? [:])
    }()

    static func image(_ s: RoadShield) -> UIImage? {
        let kind = switch s.family { case .interstate: "US:I-"; case .us: "US:US-"; case .state: "US:state-" }
        guard let p = sheet.places["\(kind)\(s.number.count)char"], let x = p["x"] as? Int, let y = p["y"] as? Int,
              let w = p["width"] as? Int, let h = p["height"] as? Int, let crop = sheet.image?.cropping(to: CGRect(x: x, y: y, width: w, height: h)) else { return nil }
        return UIImage(cgImage: crop, scale: 2, orientation: .up)
    }
}

/// The exit number as on the green freeway sign.
private struct ExitBadge: View {
    var ref: String
    var body: some View {
        Text("EXIT \(ref)").font(Theme.Text.cue).lineLimit(1).fixedSize()
            .foregroundStyle(Theme.signText.color)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(Theme.signGreen.color, in: .rect(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(Theme.signText.color, lineWidth: 1.5))
    }
}

/// The speaker button of a guided drive, at the map's edge above the bar. Three states for a coached driver: after a tap the new
/// one is said in words for a moment.
struct GuidanceSoundButton: View {
    var model: RouteModel
    @State private var modeNote = 0

    var body: some View {
        HStack(spacing: 8) {
            if modeNote > 0 {
                Text(model.voice.mode.title(model.voice.settings.level)).font(Theme.Text.cue).padding(.horizontal, 14).frame(minHeight: 34).background(.regularMaterial, in: .capsule)
            }
            Button {
                model.voice.mode = model.voice.mode.next(model.voice.settings.level)
                if model.voice.settings.level.coaches { modeNote += 1 }  // three states: say which
            } label: {
                Image(systemName: model.voice.mode.symbol).font(.title3).foregroundStyle(.primary)
                    .frame(width: 48, height: 48)
                    .dynamicTypeSize(...DynamicTypeSize.xLarge)
                    .background(Theme.panel.color, in: .circle)
                    .shadow(color: .black.opacity(0.22), radius: 6, y: 2)
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(model.voice.settings.level.coaches ? "Guidance sound" : model.voice.muted ? "Unmute voice prompts" : "Mute voice prompts")
            .accessibilityValue(model.voice.settings.level.coaches ? model.voice.mode.title(model.voice.settings.level) : "").accessibilityIdentifier("sound-mode")
        }
        .task(id: modeNote) { if modeNote > 0 { try? await Task.sleep(for: .seconds(1.8)); if !Task.isCancelled { modeNote = 0 } } }
    }
}

/// An ordinary road warning as one short row. Vehicle limits that are tight, exceeded or routed around keep the full chip.
private struct WarningRow: View {
    var warning: RoadWarning
    var distance_m: Double
    var country: String
    var body: some View {
        let imperial = RoadWarningSettings.imperial(country)
        let title = RoadWarningText.title(warning, imperial: imperial)
        let note = RoadWarningText.note(warning, imperial: imperial)
        HStack(spacing: 10) {
            WarningSign(warning: warning, us: RoadWarningSettings.usStyle(country), imperial: imperial).frame(width: 30, height: 30)
            Text(warning.kind == .curve ? [title, note].compactMap { $0 }.joined(separator: " · ") : title)
                .modifier(DriveFont(points: 17, weight: .bold)).lineLimit(2).minimumScaleFactor(0.7)
            Spacer(minLength: 0)
            Text(distance_m < 15 ? "Now" : RoutePanel.distance(distance_m)).font(Theme.Text.cue.monospacedDigit())
        }
        .padding(.horizontal, 12).frame(minHeight: 46)
        .drivePanel(radius: Theme.Size.cardRadius)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title) in \(RoutePanel.distance(distance_m)). \(note ?? "")")
    }
}

/// The warnings due besides the one with the card: one panel of cells, two across, so that all of them fit over the road.
/// A cell that has something to add (a report's age, a vehicle's limit, a curve's speed) takes the whole width.
private struct WarningCells: View {
    var warnings: [RoadWarning]
    var traveled_m: Double
    var country: String
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        let imperial = RoadWarningSettings.imperial(country)
        VStack(spacing: 4) {
            ForEach(rows(imperial), id: \.first?.id) { row in
                HStack(spacing: 8) { ForEach(row) { cell($0, imperial: imperial) } }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .drivePanel(radius: Theme.Size.cardRadius)
        .accessibilityElement(children: .contain).accessibilityIdentifier("warning-cells")
    }

    private func wide(_ w: RoadWarning, imperial: Bool) -> Bool {
        type.isAccessibilitySize || w.report != nil || w.emphasis != .normal || RoadWarningText.note(w, imperial: imperial) != nil
    }

    private func rows(_ imperial: Bool) -> [[RoadWarning]] {
        var rows: [[RoadWarning]] = []
        for w in warnings {
            if !wide(w, imperial: imperial), let last = rows.last, last.count == 1, !wide(last[0], imperial: imperial) { rows[rows.count - 1].append(w) }
            else { rows.append([w]) }
        }
        return rows
    }

    private func cell(_ w: RoadWarning, imperial: Bool) -> some View {
        let title = RoadWarningText.title(w, imperial: imperial), note = RoadWarningText.note(w, imperial: imperial)
        let d = max(w.at_m - traveled_m, 0), distance = d < 15 ? "Now" : RoutePanel.distance(d)
        return HStack(spacing: 8) {
            WarningSign(warning: w, us: RoadWarningSettings.usStyle(country), imperial: imperial).frame(width: 26, height: 26)
            Text([title, note].compactMap { $0 }.joined(separator: " · "))
                .modifier(DriveFont(points: 15, weight: .semibold)).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 2)
            Text(distance).modifier(DriveFont(points: 15, weight: .bold)).monospacedDigit().lineLimit(1).fixedSize()
        }
        .frame(maxWidth: .infinity, minHeight: 36)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title) in \(distance). \(note ?? "")")
    }
}

/// The driving screen's own sizes grow with the phone's text, up to where they would take the road.
struct DriveFont: ViewModifier {
    var points: CGFloat
    var weight: Font.Weight
    @ScaledMetric(relativeTo: .body) private var textSize: CGFloat = 100

    static func growth(_ textSize: CGFloat) -> CGFloat { min(max(textSize / 100, 1), 1.4) }

    func body(content: Content) -> some View { content.font(.system(size: points * Self.growth(textSize), weight: weight)) }
}

extension Theme.Text {
    /// Driving screen: the distance to the turn and the road to turn onto.
    static let turnDistance = Font.system(size: 46, weight: .bold).monospacedDigit()
    static let turnUnit = Font.system(size: 28, weight: .semibold)
    static let turnRoad = Font.system(size: 25, weight: .semibold)
    /// How much later the "Then" turn comes: smaller, so that the turn's own words keep their size.
    static let thenGap = Font.system(size: 14, weight: .medium)
    /// "Right turn lane", and the "Look for" line.
    static let laneWords = Font.system(size: 20, weight: .semibold)
    static let look = Font.system(size: 17, weight: .medium)
    /// The arrival time on the guidance bar.
    static let timeLeft = Font.system(size: 30, weight: .bold).monospacedDigit()
}

extension Maneuver {
    /// SF Symbol for the turn list and the guidance card.
    var symbol: String {
        switch (type, modifier ?? "") {
        case ("depart", _): return "location.circle"
        case ("arrive", _), ("arrive_waypoint", _): return "flag.checkered"
        case ("roundabout", _): return "arrow.triangle.turn.up.right.circle"
        case (_, "uturn"), ("u_turn", _): return "arrow.uturn.down"
        case (_, "sharp_left"), (_, "left"): return "arrow.turn.up.left"
        case (_, "sharp_right"), (_, "right"): return "arrow.turn.up.right"
        case (_, "slight_left"): return "arrow.up.left"
        case (_, "slight_right"): return "arrow.up.right"
        default: return "arrow.up"
        }
    }
}
