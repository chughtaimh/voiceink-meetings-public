import SwiftUI

// Speaker ID inside a meeting (design screens 3 and 4): a seal on names given
// automatically, a "?" on suggestions answered in one popover, and the
// "Who was in this meeting?" sheet after transcription.

extension SpeakerIDStore {
    func decision(_ meeting: MeetingSummary, _ label: String) -> LabelDecision? {
        state(for: meeting)?.labels[label]
    }

    /// Chip / line name: a suggestion shows the suggested name with "?".
    func displayName(_ meeting: MeetingSummary, label: String, current: String) -> (name: String, kind: LabelKind?) {
        guard let d = decision(meeting, label) else { return (current, nil) }
        if d.kind == .suggested, let n = d.personName, SpeakerIDEngine.isGeneric(current) || current == "Me" {
            return (n + "?", .suggested)
        }
        if d.kind == .auto && current == d.personName { return (current, .auto) }
        if d.kind == .me { return (current, .me) }
        return (current, d.kind == .confirmed ? .confirmed : nil)
    }

    /// Meetings list: "Me, Maya Lin, Jordan Patel? +1".
    func listNames(_ m: MeetingSummary) -> String {
        let labels = m.speakers.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        let names = labels.map { displayName(m, label: $0, current: m.speakers[$0] ?? $0).name }
        return names.prefix(3).joined(separator: ", ") + (names.count > 3 ? " +\(names.count - 3)" : "")
    }

    var nameSuggestions: [String] {
        let fromPeople = data.people.filter { !$0.isMe }.map(\.name)
        let fromMeetings = Library.shared.meetings.flatMap { $0.speakers.values }.filter { !SpeakerIDEngine.isGeneric($0) }
        return Array(Set(fromPeople + fromMeetings)).sorted()
    }
}

/// The small sign after a chip's name.
struct SpeakerIDChipSign: View {
    let kind: LabelKind?
    let color: Color
    var body: some View {
        switch kind {
        case .auto, .me:
            Image(systemName: "checkmark.seal.fill").font(.caption).foregroundStyle(Theme.Status.positive)
                .help(kind == .me ? "Recognized by your voice" : "Named automatically by Speaker ID")
        case .suggested:
            Image(systemName: "questionmark.circle.fill").font(.caption).foregroundStyle(color)
                .help("A suggestion: click to confirm or correct")
        default:
            Image(systemName: "pencil").font(.caption2).foregroundStyle(Theme.Text.muted)
        }
    }
}

/// "Is “Room 2” Jordan Patel?" (or, for an automatic name, "Room 2 was named Maya Lin").
struct SuggestionPopover: View {
    let meeting: MeetingSummary
    let label: String
    let onClose: () -> Void
    @ObservedObject private var store = SpeakerIDStore.shared
    @State private var other = ""
    @State private var error: String?

    var body: some View {
        let d = store.decision(meeting, label)
        let p = store.person(d?.personID)
        let first = p?.isMe == true ? "you" : (p?.firstName ?? "them")
        let isAuto = d?.kind == .auto
        let color = store.color(p)
        let here = store.clip(meeting: meeting, label: label)
        let theirs = d?.personID.flatMap { pid in store.clips(for: pid, includeExcluded: false).first { $0.1.meetingID != store.meetingID(meeting) }?.0 }
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(isAuto ? "“\(d?.original ?? label)” was named \(p?.name ?? "")" : "Is “\(d?.original ?? label)” \(p?.isMe == true ? "you" : (p?.name ?? "?"))?")
                    .font(.headline)
                Text(subtitle(d, p)).font(.caption).foregroundStyle(Theme.Text.secondary)
            }
            VStack(spacing: 8) {
                listen(here, "This meeting", color: color)
                listen(theirs, "\(p?.isMe == true ? "You" : (p?.firstName ?? "")), \(theirs.map { PeopleFormat.shortDate($0.date) } ?? "")", color: color)
            }
            HStack(spacing: 8) {
                TextField("Someone else…", text: $other).textFieldStyle(.roundedBorder)
                    .onSubmit(assignOther)
                if !other.trimmingCharacters(in: .whitespaces).isEmpty {
                    Button("Rename", action: assignOther).glassPrimaryButton()
                } else {
                    Button("Not \(p?.isMe == true ? "me" : first)") {
                        act { try store.reject(meeting, label: label) }
                    }
                    .glassSecondaryButton()
                    if !isAuto {
                        Button("Confirm") { act { try store.confirm(meeting, label: label) } }.glassPrimaryButton()
                    }
                }
            }
            if !other.isEmpty {
                let matches = store.nameSuggestions.filter { $0.lowercased().contains(other.lowercased()) && $0 != other }.prefix(4)
                if !matches.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(Array(matches), id: \.self) { n in Button(n) { other = n; assignOther() }.glassSecondaryButton() }
                    }
                }
            }
            if let error { Text(error).font(.caption).foregroundStyle(Theme.Status.error) }
            Text(isAuto
                 ? "“Not \(first)” puts back “\(d?.original ?? label)” and counts as a mistake on \(p?.isMe == true ? "your" : first + "’s") record."
                 : "Confirming names every “\(d?.original ?? label)” line and adds this speech to \(p?.isMe == true ? "your" : first + "’s") voice print.")
                .font(.caption).foregroundStyle(Theme.Text.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(width: 380)
        .onDisappear { ClipPlayer.shared.stop() }
    }

    private func subtitle(_ d: LabelDecision?, _ p: SpeakerPerson?) -> String {
        guard let d else { return "" }
        let pct = "\(Int((d.p * 100).rounded()))% sure"
        if d.kind == .auto { return "Named automatically · strong match · \(pct)" }
        guard let p else { return pct }
        if p.isMe { return "\(pct) · sounds like your voice" }
        if !store.snapshot.mayAutoName(p.id) { return "\(pct) · \(p.firstName) isn’t switched on to be named automatically" }
        return "\(pct) · not a strong enough match to name automatically"
    }

    private func listen(_ clip: ClipSource?, _ title: String, color: Color) -> some View {
        HStack(spacing: 10) {
            ClipPlayButton(clip: clip, size: 24, color: color)
            if let clip {
                ClipWaveform(id: clip.id, color: color, height: 16)
            } else {
                Text("No clean clip").font(.caption).foregroundStyle(Theme.Text.muted)
                Spacer()
            }
            Text(title).font(.caption).foregroundStyle(Theme.Text.secondary).frame(width: 92, alignment: .leading).lineLimit(1)
        }
    }

    private func assignOther() {
        let n = other.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return }
        act { try store.assign(meeting, label: label, name: n) }
    }

    private func act(_ f: () throws -> Void) {
        do { try f(); onClose() } catch { self.error = error.localizedDescription }
    }
}

/// "Who was in this meeting?" — only when there is a suggestion or a new voice.
struct MeetingReviewSheet: View {
    let meeting: MeetingSummary
    let onClose: () -> Void
    @ObservedObject private var store = SpeakerIDStore.shared
    @State private var answers: [String: Bool] = [:]  // label -> confirm (true) / not (false)
    @State private var names: [String: String] = [:]
    @State private var error: String?

    var body: some View {
        let s = store.state(for: meeting)
        let labels = (s?.labels.values.map { $0 } ?? []).sorted { $0.label < $1.label }
        let done = labels.filter { $0.kind == .auto || $0.kind == .me }
        let suggested = labels.filter { $0.kind == .suggested }
        let unknown = labels.filter { $0.kind == .unknown && $0.speechS >= 20 && $0.original != "Me" && SpeakerIDEngine.isGeneric(meeting.speakers[$0.label] ?? "") }
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Who was in this meeting?").font(.title3.weight(.semibold))
                Text("\(meeting.title) · \(Format.spokenDuration(meeting.duration))").font(.callout).foregroundStyle(Theme.Text.secondary)
            }
            .padding(.bottom, 14)

            VStack(spacing: 0) {
                if !done.isEmpty {
                    HStack(spacing: 12) {
                        HStack(spacing: -6) {
                            ForEach(done.prefix(3), id: \.label) { d in
                                let p = store.person(d.personID)
                                PersonAvatar(name: p?.name ?? "?", color: store.color(p), size: 26, isMe: d.kind == .me)
                            }
                        }
                        .frame(width: 46, alignment: .leading)
                        Text(doneLine(done))
                        Spacer()
                        Image(systemName: "checkmark.seal.fill").foregroundStyle(Theme.Status.positive)
                    }
                    .padding(.vertical, 10)
                    if !(suggested.isEmpty && unknown.isEmpty) { divider }
                }
                ForEach(Array(suggested.enumerated()), id: \.element.label) { i, d in
                    suggestionRow(d)
                    if i < suggested.count - 1 || !unknown.isEmpty { divider }
                }
                ForEach(Array(unknown.enumerated()), id: \.element.label) { i, d in
                    unknownRow(d)
                    if i < unknown.count - 1 { divider }
                }
            }
            .padding(.horizontal, 14)
            .groupedCard(cornerRadius: Theme.Radius.large)

            if let error { Text(error).font(.caption).foregroundStyle(Theme.Status.error).padding(.top, 8) }
            HStack {
                Text("Names you confirm help it recognize them next time.").font(.caption).foregroundStyle(Theme.Text.secondary)
                Spacer()
                Button("Later") {
                    store.finishReview(meeting)
                    onClose()
                }
                .glassSecondaryButton(.regular)
                Button("Done") { apply(suggested, unknown) }
                    .glassPrimaryButton(.regular)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 16)
        }
        .padding(22)
        .frame(width: 560)
        .onDisappear { ClipPlayer.shared.stop() }
    }

    private var divider: some View { Rectangle().fill(Theme.Border.control.opacity(0.55)).frame(height: 1) }

    private func doneLine(_ done: [LabelDecision]) -> String {
        let names = done.map { $0.kind == .me ? "Me" : ($0.personName ?? "") }
        let joined = names.count <= 2 ? names.joined(separator: " and ") : names.dropLast().joined(separator: ", ") + " and " + names.last!
        return "\(joined) \(names.count == 1 ? "was" : "were") named automatically."
    }

    private func suggestionRow(_ d: LabelDecision) -> some View {
        let p = store.person(d.personID)
        let first = p?.isMe == true ? "me" : (p?.firstName ?? "them")
        let answer = answers[d.label]
        return HStack(spacing: 12) {
            ClipPlayButton(clip: store.clip(meeting: meeting, label: d.label), size: 26, color: store.color(p)).frame(width: 46, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text("“\(d.original)” sounds like \(p?.isMe == true ? "you" : (p?.name ?? "?"))")
                Text("\(Int((d.p * 100).rounded()))% sure · \(Format.spokenDuration(d.speechS)) of speech").font(.subheadline).foregroundStyle(Theme.Text.secondary)
            }
            Spacer()
            Button("Not \(first)") { answers[d.label] = answer == false ? nil : false }
                .glassSecondaryButton()
                .overlay { if answer == false { Capsule().strokeBorder(Theme.Status.error, lineWidth: 1.5) } }
            Button(answer == true ? "Confirmed" : "Confirm") { answers[d.label] = answer == true ? nil : true }
                .glassPrimaryButton()
                .opacity(answer == false ? 0.5 : 1)
        }
        .padding(.vertical, 10)
    }

    private func unknownRow(_ d: LabelDecision) -> some View {
        let typed = names[d.label] ?? ""
        let matches = typed.isEmpty ? [] : Array(store.nameSuggestions.filter { $0.lowercased().contains(typed.lowercased()) && $0 != typed }.prefix(3))
        return VStack(spacing: 0) {
            HStack(spacing: 12) {
                ClipPlayButton(clip: store.clip(meeting: meeting, label: d.label), size: 26, color: Theme.Text.secondary).frame(width: 46, alignment: .leading)
                VStack(alignment: .leading, spacing: 2) {
                    Text("“\(d.original)” isn’t someone it knows yet")
                    Text("\(Format.spokenDuration(d.speechS)) of speech").font(.subheadline).foregroundStyle(Theme.Text.secondary)
                }
                Spacer()
                TextField("Name", text: Binding(get: { names[d.label] ?? "" }, set: { names[d.label] = $0 }))
                    .textFieldStyle(.roundedBorder).frame(width: 150)
            }
            .padding(.vertical, 10)
            if !matches.isEmpty {
                HStack(spacing: 6) {
                    Spacer()
                    Text("Suggestions").font(.caption).foregroundStyle(Theme.Text.secondary)
                    ForEach(matches, id: \.self) { n in Button(n) { names[d.label] = n }.glassSecondaryButton() }
                }
                .padding(.top, -4).padding(.bottom, 10)
            }
        }
    }

    private func apply(_ suggested: [LabelDecision], _ unknown: [LabelDecision]) {
        do {
            for d in suggested {
                if answers[d.label] == true { try store.confirm(meeting, label: d.label) }
                if answers[d.label] == false { try store.reject(meeting, label: d.label) }
            }
            for d in unknown {
                let n = (names[d.label] ?? "").trimmingCharacters(in: .whitespaces)
                if !n.isEmpty { try store.assign(meeting, label: d.label, name: n) }
            }
            store.finishReview(meeting)
            onClose()
        } catch { self.error = error.localizedDescription }
    }
}
