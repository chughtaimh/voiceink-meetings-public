import SwiftUI

// "N to review" (design screens 9 and 10): clean-up questions one at a time
// instead of a dashboard of warnings. Same person? Sound alike? Wrong clip?
// And suggestions from the past-meeting scan.

struct ReviewQueueView: View {
    @ObservedObject private var store = SpeakerIDStore.shared
    @EnvironmentObject var nav: Navigation
    @State private var index = 0
    @State private var error: String?

    var body: some View {
        let items = store.reviewItems
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("Review").font(.title.weight(.bold))
                Spacer()
                if !items.isEmpty {
                    Text("\(min(index, items.count - 1) + 1) of \(items.count)").font(.callout.monospacedDigit()).foregroundStyle(Theme.Text.secondary)
                }
            }
            .padding(.horizontal, 24).padding(.top, 26).padding(.bottom, 18)
            if let error {
                Banner(icon: "xmark.octagon.fill", tint: Theme.Status.error, text: error) { self.error = nil }
                    .padding(.horizontal, 24).padding(.bottom, 10)
            }
            if let job = store.job, job.kind != .build {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Looking in past meetings · \(job.done) of \(job.total)\(job.paused ? " · paused while you record" : (job.minutesLeft.map { " · about \($0) min left" } ?? "")). Suggestions appear here as they’re found.")
                        .font(.callout).foregroundStyle(Theme.Text.secondary)
                    Spacer()
                    Button("Stop") { store.cancelJob() }.glassSecondaryButton()
                }
                .padding(.horizontal, 28).padding(.bottom, 12)
            }
            if items.isEmpty {
                EmptyState(icon: "checkmark.circle", title: "Nothing to review", detail: "Duplicates, sound-alikes and doubtful clips show up here, one at a time.")
                    .frame(maxHeight: .infinity)
            } else {
                let i = min(index, items.count - 1)
                let item = items[i]
                ReviewCard(item: item, onDone: { advance(items) }, onError: { error = $0 })
                    .id(item.id)
                    .padding(22)
                    .groupedCard()
                    .padding(.horizontal, 24)
                HStack {
                    if i + 1 < items.count {
                        Text("Next: \(Self.describe(items[i + 1], store))").font(.callout).foregroundStyle(Theme.Text.secondary).lineLimit(1)
                    }
                    Spacer()
                    Button("Skip") { ClipPlayer.shared.stop(); index = (i + 1) % max(1, items.count) }
                        .buttonStyle(.plain).font(.callout).foregroundStyle(Theme.Accent.primary)
                }
                .padding(.horizontal, 28).padding(.top, 14)
                Spacer()
            }
        }
        .onDisappear { ClipPlayer.shared.stop() }
    }

    private func advance(_ items: [ReviewItem]) {
        ClipPlayer.shared.stop()
        // The answered item leaves the list, so the same index shows the next one.
        if index >= store.reviewItems.count { index = 0 }
    }

    static func describe(_ item: ReviewItem, _ store: SpeakerIDStore) -> String {
        let a = store.person(item.personA)?.name ?? "?", b = store.person(item.personB)?.name ?? "?"
        switch item.kind {
        case .samePerson: return "\(a) and \(b): same person?"
        case .soundAlike: return "\(store.person(item.personA)?.firstName ?? a) and \(store.person(item.personB)?.firstName ?? b) sound alike"
        case .wrongClip: return "a clip labeled \(a) that may be someone else"
        case .pastMeeting: return "a past meeting that may include \(a)"
        }
    }
}

private struct ReviewCard: View {
    let item: ReviewItem
    let onDone: () -> Void
    let onError: (String) -> Void
    @ObservedObject private var store = SpeakerIDStore.shared
    @State private var gameIndex = 0
    @State private var renameDraft = ""

    var body: some View {
        switch item.kind {
        case .samePerson: samePerson
        case .soundAlike: soundAlike
        case .wrongClip: wrongClip
        case .pastMeeting: pastMeeting
        }
    }

    private func personColumn(_ id: UUID?) -> some View {
        let p = store.person(id)
        let clip = id.flatMap { store.clips(for: $0, includeExcluded: false).first?.0 }
        let n = id.map { store.data.meetingCount($0) } ?? 0
        let last = id.flatMap { store.data.lastHeard($0) }
        return VStack(spacing: 10) {
            PersonAvatar(name: p?.name ?? "?", color: store.color(p), size: 56, isMe: p?.isMe ?? false)
            VStack(spacing: 2) {
                Text(p?.name ?? "?").font(.headline)
                Text("\(n) meeting\(n == 1 ? "" : "s")" + (n == 1 ? (last.map { " · " + PeopleFormat.shortDate($0) } ?? "") : ""))
                    .font(.caption).foregroundStyle(Theme.Text.secondary)
            }
            HStack(spacing: 8) {
                ClipPlayButton(clip: clip, size: 24, color: store.color(p))
                if let clip { ClipWaveform(id: clip.id, color: store.color(p), height: 16).frame(width: 120) }
            }
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: Same person?

    private var samePerson: some View {
        let a = store.person(item.personA), b = store.person(item.personB)
        let spellingOnly = item.similarity < store.snapshot.config.tau
        return VStack(spacing: 20) {
            VStack(spacing: 4) {
                Text("Same person?").font(.title3.weight(.semibold))
                Text(spellingOnly ? "These two names look like the same person." : "These two names have very similar voices.")
                    .font(.callout).foregroundStyle(Theme.Text.secondary)
            }
            HStack(alignment: .top, spacing: 0) {
                personColumn(item.personA)
                Image(systemName: "equal.circle").font(.system(size: 20)).foregroundStyle(Theme.Text.muted).padding(.top, 18)
                personColumn(item.personB)
            }
            HStack(spacing: 10) {
                Button("Different People") { store.dismiss(item); onDone() }.glassSecondaryButton(.large)
                Button("Merge into \(a?.name ?? "")") {
                    guard let from = item.personB, let to = item.personA else { return }
                    do { try store.merge(from, into: to); onDone() } catch { onError(error.localizedDescription) }
                }
                .glassPrimaryButton(.large)
            }
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: Sound alike

    private var soundAlike: some View {
        let a = store.person(item.personA), b = store.person(item.personB)
        // A few clips from each, alternating, for "Whose voice is this?".
        let ca = item.personA.map { store.clips(for: $0, includeExcluded: false).prefix(2) } ?? []
        let cb = item.personB.map { store.clips(for: $0, includeExcluded: false).prefix(2) } ?? []
        var game: [(ClipSource, VoicePrototype)] = []
        for i in 0..<max(ca.count, cb.count) {
            if i < ca.count { game.append(ca[ca.startIndex + i]) }
            if i < cb.count { game.append(cb[cb.startIndex + i]) }
        }
        return VStack(spacing: 20) {
            VStack(spacing: 4) {
                Text("\(a?.firstName ?? "") and \(b?.firstName ?? "") sound alike").font(.title3.weight(.semibold))
                Text("When either could be speaking, you’ll get a suggestion rather than an automatic name. Telling a few clips apart sharpens both.")
                    .font(.callout).foregroundStyle(Theme.Text.secondary).multilineTextAlignment(.center).frame(maxWidth: 440)
            }
            HStack(alignment: .top, spacing: 0) {
                personColumn(item.personA)
                Image(systemName: "waveform.path.ecg").font(.system(size: 18)).foregroundStyle(Theme.Text.muted).padding(.top, 18)
                personColumn(item.personB)
            }
            if gameIndex < game.count, let a, let b {
                let (clip, proto) = game[gameIndex]
                VStack(spacing: 0) {
                    HStack(spacing: 12) {
                        ClipPlayButton(clip: clip, size: 24, color: Theme.Text.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(clip.quote.isEmpty ? "(no words)" : "“\(clip.quote)”").lineLimit(1)
                            Text("\(clip.meetingTitle) · \(PeopleFormat.shortDate(clip.date))").font(.caption).foregroundStyle(Theme.Text.secondary)
                        }
                        Spacer()
                        Button(a.firstName) { answer(proto, a.id) }.glassSecondaryButton()
                        Button(b.firstName) { answer(proto, b.id) }.glassSecondaryButton()
                    }
                    .padding(.vertical, 8)
                }
                .padding(.horizontal, 12)
                .background(RoundedRectangle(cornerRadius: Theme.Radius.medium, style: .continuous).fill(Theme.Surface.subtle))
                Text("Whose voice is this? \(gameIndex + 1) of \(game.count) clips").font(.caption).foregroundStyle(Theme.Text.secondary)
            } else {
                Button("Done") { store.dismiss(item); onDone() }.glassPrimaryButton(.large)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func answer(_ proto: VoicePrototype, _ who: UUID) {
        ClipPlayer.shared.stop()
        if who == proto.personID { store.pinQuietly(proto.id) } else { store.reassign(proto.id, to: who) }
        gameIndex += 1
    }

    // MARK: Wrong clip?

    private var wrongClip: some View {
        let proto = store.data.prototypes.first { $0.id == item.prototypeID }
        let p = store.person(item.personA)
        let clip = proto.flatMap { pr in store.clips(for: pr.personID).first { $0.1.id == pr.id }?.0 }
        let meeting = proto.flatMap { store.meeting(id: $0.meetingID, folderName: $0.folderName) }
        let suggestions = store.data.people.map(\.name).filter { $0 != p?.name }.sorted()
        let matches = renameDraft.isEmpty ? [] : Array(suggestions.filter { $0.lowercased().contains(renameDraft.lowercased()) }.prefix(4))
        return VStack(spacing: 18) {
            VStack(spacing: 4) {
                Text("Is this \(p?.name ?? "them")?").font(.title3.weight(.semibold))
                Text(wrongClipLine(proto, p))
                    .font(.callout).foregroundStyle(Theme.Text.secondary).multilineTextAlignment(.center).frame(maxWidth: 460)
            }
            if let clip {
                HStack(spacing: 12) {
                    ClipPlayButton(clip: clip, size: 28, color: store.color(p))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(clip.quote.isEmpty ? "(no words)" : "“\(clip.quote)”").lineLimit(2)
                        Text("\(clip.meetingTitle) · label \(proto?.label ?? "") · \(PeopleFormat.shortDate(clip.date))")
                            .font(.caption).foregroundStyle(Theme.Text.secondary)
                    }
                    Spacer()
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: Theme.Radius.medium, style: .continuous).fill(Theme.Surface.subtle))
            }
            HStack(spacing: 10) {
                Button("Yes, it’s \(p?.firstName ?? "them")") {
                    if let proto { store.setIncluded(proto.id, true); store.pinQuietly(proto.id) }
                    store.dismiss(item); onDone()
                }
                .glassSecondaryButton(.large)
                Button("Not \(p?.firstName ?? "them")") {
                    if let proto { store.excludeClip(proto.id) }
                    store.dismiss(item); onDone()
                }
                .glassSecondaryButton(.large)
                TextField("Rename to…", text: $renameDraft).textFieldStyle(.roundedBorder).frame(width: 170)
                    .onSubmit { rename(meeting, proto) }
                Button("Rename") { rename(meeting, proto) }.glassPrimaryButton(.large)
                    .disabled(renameDraft.trimmingCharacters(in: .whitespaces).isEmpty || meeting == nil)
            }
            if !matches.isEmpty {
                HStack(spacing: 6) {
                    Text("Suggestions").font(.caption).foregroundStyle(Theme.Text.secondary)
                    ForEach(matches, id: \.self) { n in Button(n) { renameDraft = n; rename(meeting, proto) }.glassSecondaryButton() }
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func wrongClipLine(_ proto: VoicePrototype?, _ p: SpeakerPerson?) -> String {
        let who = p?.firstName ?? "them"
        let reason = proto?.excludeReason ?? ""
        if reason.hasPrefix("You said") { return "You said this clip isn’t \(who). Who is it?" }
        if let r = reason.range(of: ", not them"), reason.hasPrefix("Probably ") {
            let other = String(reason[reason.index(reason.startIndex, offsetBy: 9)..<r.lowerBound])
            let o = store.data.person(named: other)
            return "This label is named \(who), but the voice sounds like \(o?.isMe == true ? "you" : other). It may hold two people, or the name may be a slip. It’s left out of \(who)’s voice print until you decide."
        }
        return "This voice sounds unlike \(who) in other meetings, so it was left out of the voice print."
    }

    private func rename(_ meeting: MeetingSummary?, _ proto: VoicePrototype?) {
        guard let meeting, let proto else { return }
        do {
            try store.assign(meeting, label: proto.label, name: renameDraft)
            store.dismiss(item)
            onDone()
        } catch { onError(error.localizedDescription) }
    }

    // MARK: Past meeting suggestion

    private var pastMeeting: some View {
        let p = store.person(item.personA)
        let state = item.meetingID.flatMap { store.data.meetings[$0] }
        let d = item.label.flatMap { state?.labels[$0] }
        let meeting = state.flatMap { store.meeting(for: $0) }
        let here = meeting.flatMap { m in item.label.flatMap { store.clip(meeting: m, label: $0) } }
        let theirs = item.personA.flatMap { store.clips(for: $0, includeExcluded: false).first?.0 }
        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Is “\(d?.original ?? "")” \(p?.isMe == true ? "you" : (p?.name ?? "?"))?").font(.title3.weight(.semibold))
                Text("\(state?.title ?? "") · \(state.map { PeopleFormat.shortDate($0.date) } ?? "") · \(Int(((d?.p ?? 0) * 100).rounded()))% sure")
                    .font(.callout).foregroundStyle(Theme.Text.secondary)
            }
            listen(here, "This meeting", color: store.color(p))
            listen(theirs, "\(p?.firstName ?? ""), \(theirs.map { PeopleFormat.shortDate($0.date) } ?? "")", color: store.color(p))
            HStack(spacing: 8) {
                Spacer()
                Button("Not \(p?.firstName ?? "them")") {
                    guard let meeting, let label = item.label else { return }
                    do { try store.reject(meeting, label: label); onDone() } catch { onError(error.localizedDescription) }
                }
                .glassSecondaryButton(.large)
                Button("Confirm") {
                    guard let meeting, let label = item.label else { return }
                    do { try store.confirm(meeting, label: label); onDone() } catch { onError(error.localizedDescription) }
                }
                .glassPrimaryButton(.large)
                .disabled(meeting == nil)
            }
            Text("Confirming renames “\(d?.original ?? "")” in that meeting and adds this speech to \(p?.isMe == true ? "your" : (p?.firstName ?? "their") + "’s") voice print. Nothing else in the meeting changes.")
                .font(.caption).foregroundStyle(Theme.Text.secondary)
        }
    }

    private func listen(_ clip: ClipSource?, _ label: String, color: Color) -> some View {
        HStack(spacing: 10) {
            ClipPlayButton(clip: clip, size: 24, color: color)
            if let clip {
                ClipWaveform(id: clip.id, color: color, height: 16)
            } else {
                Text("No clean clip").font(.caption).foregroundStyle(Theme.Text.muted)
                Spacer()
            }
            Text(label).font(.caption).foregroundStyle(Theme.Text.secondary).frame(width: 120, alignment: .leading)
        }
    }
}

extension SpeakerIDStore {
    /// "Whose voice is this?" answered with the other person: the clip moves to them.
    func reassign(_ protoID: UUID, to person: UUID) {
        guard let i = data.prototypes.firstIndex(where: { $0.id == protoID }) else { return }
        let p = data.prototypes[i]
        data.prototypes[i].personID = person
        data.prototypes[i].pinned = true
        data.prototypes[i].source = "confirmed"
        if let m = meeting(id: p.meetingID, folderName: p.folderName), let name = data.person(person)?.name {
            try? Library.shared.renameSpeaker(m, label: p.label, to: name)
        }
        try? data.save()
        data.evaluate(config: config)
        publish()
    }

    func pinQuietly(_ protoID: UUID) {
        guard let i = data.prototypes.firstIndex(where: { $0.id == protoID }) else { return }
        data.prototypes[i].pinned = true
        try? data.save()
        publish()
    }
}
