import SwiftUI

// People page (design/speaker-id screens 1, 2, 6, 7, 8, 9, 10). Kept as calm
// as the rest of the app: one fact per row, one decision per card, details
// behind disclosure rows, rare actions behind a "…" menu.

struct PeopleView: View {
    @ObservedObject private var store = SpeakerIDStore.shared
    @EnvironmentObject var nav: Navigation

    var body: some View {
        HStack(spacing: 0) {
            PeopleList()
                .frame(width: 300)
            Divider().opacity(0.5)
            Group {
                if !store.hasVoicePrints && store.job == nil {
                    FirstRunView()
                } else if store.job?.kind == .build {
                    BuildingDetail()
                } else if nav.selectedPersonID == "review" {
                    ReviewQueueView()
                } else if let id = nav.selectedPersonID.flatMap(UUID.init(uuidString:)), let p = store.person(id) {
                    PersonDetailView(person: p).id(p.id)
                } else {
                    EmptyState(icon: "person.2", title: "Select a person",
                               detail: "\(store.recognized.count + store.learningShown.count + 1) people · voice prints stay on this Mac.")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear {
            if nav.selectedPersonID == nil { nav.selectedPersonID = store.data.me?.id.uuidString }
            if Library.shared.meetings.isEmpty { Library.shared.reload() }
        }
        .onChange(of: store.hasVoicePrints) { _, has in
            if has, nav.selectedPersonID == nil { nav.selectedPersonID = store.data.me?.id.uuidString }
        }
        .onDisappear { ClipPlayer.shared.stop() }
    }
}

// MARK: - List column

private struct PeopleList: View {
    @ObservedObject private var store = SpeakerIDStore.shared
    @EnvironmentObject var nav: Navigation
    @State private var showOnce = false
    @State private var confirmRebuild = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("People").font(.largeTitle.weight(.bold))
                Spacer()
                if store.hasVoicePrints || store.job != nil {
                    GlassIconButton(systemImage: "arrow.triangle.2.circlepath",
                                    help: store.job == nil ? "Rebuild voice prints from the names in your meetings" : "Stop listening") {
                        if store.job == nil { confirmRebuild = true } else { store.cancelJob() }
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 20)
            HStack {
                Text(subtitle).font(.caption).foregroundStyle(Theme.Text.secondary).lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, 18).padding(.top, 6).padding(.bottom, 10)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if let job = store.job, job.kind == .build {
                        buildingRows(job)
                    } else if store.hasVoicePrints {
                        rows
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 16)
            }
        }
        .confirmationDialog("Rebuild voice prints?", isPresented: $confirmRebuild) {
            Button("Rebuild") { store.buildVoicePrints() }
        } message: {
            Text("Listens again to meetings with names you typed. Meetings already heard are reused, so it’s quick unless there are new ones. Your approvals and ✓ / ✗ answers are kept.")
        }
    }

    private var subtitle: String {
        if let job = store.job {
            switch job.kind {
            case .build:
                return job.total == 0 ? "Reading the library…" : "Building voice prints · \(job.peopleDone.count) of \(job.peopleTotal)"
                    + (job.paused ? " · paused while recording" : "")
            case .scan, .find:
                return "Looking in past meetings · \(job.done) of \(job.total)" + (job.paused ? " · paused" : (job.minutesLeft.map { " · \($0) min left" } ?? ""))
            }
        }
        if !store.hasVoicePrints { return "No voice prints yet" }
        let n = store.recognized.count + store.learningShown.count + 1
        return "\(n) people · voice prints stay on this Mac"
    }

    @ViewBuilder private var rows: some View {
        if !store.reviewItems.isEmpty {
            ReviewRow(count: store.reviewItems.count, selected: nav.selectedPersonID == "review")
                .onTapGesture { nav.selectedPersonID = "review" }
                .padding(.bottom, 6)
        }
        if let me = store.data.me {
            row(me)
        }
        if !store.recognized.isEmpty {
            ListHeader(title: "Recognized", trailing: "\(store.recognized.count)")
            ForEach(store.recognized) { row($0) }
        }
        if !store.learningShown.isEmpty {
            ListHeader(title: "Still learning", trailing: "\(store.learningShown.count)")
            ForEach(store.learningShown) { row($0) }
        }
        let once = store.learning.count - store.learningShown.count
        if once > 0 {
            Button {
                withAnimation { showOnce.toggle() }
            } label: {
                HStack {
                    Text(showOnce ? "Hide people named once" : "\(once) more named in one meeting")
                        .font(.caption).foregroundStyle(Theme.Text.secondary)
                    Spacer()
                }
                .padding(.horizontal, 10).padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if showOnce {
                ForEach(store.learning.filter { store.data.meetingCount($0.id) < 2 }) { row($0) }
            }
        }
    }

    private func row(_ p: SpeakerPerson) -> some View {
        PersonRow(person: p, selected: nav.selectedPersonID == p.id.uuidString)
            .contentShape(Rectangle())
            .onTapGesture { nav.selectedPersonID = p.id.uuidString }
    }

    /// While building: people appear as their meetings finish; the rest are skeletons.
    @ViewBuilder private func buildingRows(_ job: SpeakerIDStore.Job) -> some View {
        ForEach(job.peopleDone, id: \.self) { name in
            HStack(spacing: 10) {
                PersonAvatar(name: name, color: Theme.speakerPalette[abs(name.hashValue) % Theme.speakerPalette.count])
                Text(name).font(.body.weight(.semibold)).lineLimit(1)
                Spacer()
                Image(systemName: "checkmark").font(.caption.weight(.bold)).foregroundStyle(Theme.Status.positive)
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .transition(.opacity)
        }
        ForEach(0..<max(0, min(8, job.peopleTotal - job.peopleDone.count)), id: \.self) { i in
            SkeletonPersonRow(w: [120, 96, 132, 104, 88, 118, 100, 126][i]).opacity(1 - Double(i) * 0.1)
        }
    }
}

extension SpeakerIDStore {
    /// "Still learning" shows people named in two meetings or more; the rest sit behind one row.
    var learningShown: [SpeakerPerson] { learning.filter { data.meetingCount($0.id) >= 2 } }
}

private struct ListHeader: View {
    let title: String
    var trailing: String?
    var body: some View {
        HStack {
            Text(title).font(.subheadline.weight(.semibold))
            Spacer()
            if let trailing { Text(trailing).font(.caption).foregroundStyle(Theme.Text.secondary) }
        }
        .padding(.horizontal, 10)
        .padding(.top, 10)
        .padding(.bottom, 4)
    }
}

private struct ReviewRow: View {
    let count: Int
    let selected: Bool
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "sparkle.magnifyingglass")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(selected ? Theme.Text.onAccent : Theme.Accent.primary)
                .frame(width: 28, height: 28)
            Text("\(count) to review").font(.body.weight(.semibold))
            Spacer()
            Circle().fill(selected ? Theme.Text.onAccent : Theme.Accent.primary).frame(width: 7, height: 7)
        }
        .foregroundStyle(selected ? Theme.Text.onAccent : Theme.Text.primary)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.medium, style: .continuous).fill(selected ? Theme.Accent.primary : Theme.Accent.fill))
        .contentShape(Rectangle())
    }
}

struct PersonRow: View {
    let person: SpeakerPerson
    var selected = false
    @ObservedObject private var store = SpeakerIDStore.shared
    @State private var hover = false

    var body: some View {
        let fg2: Color = selected ? Theme.Text.onAccent.opacity(0.85) : Theme.Text.secondary
        HStack(spacing: 10) {
            PersonAvatar(name: person.name, color: store.color(person), size: 28, isMe: person.isMe)
                .overlay(Circle().strokeBorder(selected ? Color.white.opacity(0.7) : .clear, lineWidth: 1.5))
            VStack(alignment: .leading, spacing: 2) {
                Text(person.isMe ? "Me" : person.name).font(.body.weight(.semibold)).lineLimit(1)
                Text(subtitle).font(.caption).foregroundStyle(fg2).lineLimit(1)
            }
            Spacer(minLength: 4)
            if person.isMe || store.snapshot.mayAutoName(person.id) {
                Image(systemName: "checkmark.seal.fill").font(.system(size: 14))
                    .foregroundStyle(selected ? Color.white : Theme.Status.positive)
                    .help("Named automatically on a strong match")
            }
        }
        .foregroundStyle(selected ? Theme.Text.onAccent : Theme.Text.primary)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.medium, style: .continuous)
            .fill(selected ? Theme.Accent.primary : (hover ? Theme.Surface.subtle : .clear)))
        .onHover { hover = $0 }
    }

    private var subtitle: String {
        if person.isMe { return "Your microphone" }
        let n = store.data.meetingCount(person.id)
        if store.readiness(person.id) == .learning {
            if n < store.enrolMeetings { return "\(n) of \(store.enrolMeetings) meetings" }
            return "\(Int(store.data.seconds(person.id) / 60)) of 5 minutes"
        }
        let last = store.data.lastHeard(person.id).map { " · " + PeopleFormat.shortDate($0) } ?? ""
        return "\(n) meeting\(n == 1 ? "" : "s")\(last)"
    }
}

// MARK: - First run and building

private struct FirstRunView: View {
    @ObservedObject private var store = SpeakerIDStore.shared
    @EnvironmentObject var library: Library

    var body: some View {
        VStack(spacing: 18) {
            ZStack {
                Circle().fill(Theme.Accent.fill).frame(width: 84, height: 84)
                Image(systemName: "person.wave.2.fill").font(.system(size: 34)).foregroundStyle(Theme.Accent.primary)
            }
            VStack(spacing: 8) {
                Text("Let it learn who’s speaking").font(.title2.weight(.semibold))
                Text("You’ve already named \(store.typedPeopleCount()) people in past meetings. Build voice prints from those names and new meetings can label them for you.")
                    .font(.callout).foregroundStyle(Theme.Text.secondary).multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
            }
            Button("Build Voice Prints") { store.buildVoicePrints() }
                .glassPrimaryButton(.large)
            Text(estimate).font(.caption).foregroundStyle(Theme.Text.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .offset(y: -30)
    }

    /// Measured: the diarizer re-listens at about one second per minute of audio on this Mac.
    private var estimate: String {
        let minutes = library.meetings.filter { m in
            m.audioURL != nil && m.speakers.contains { SpeakerIDEngine.typedName(app: m.app, key: $0.key, display: $0.value) != nil }
        }.reduce(0) { $0 + $1.duration } / 60
        let est = max(1, Int((minutes * 1.0 / 60).rounded()))
        return "About \(est) minutes, in the background. It pauses while you record or transcribe.\nEverything stays on this Mac."
    }
}

private struct BuildingDetail: View {
    @ObservedObject private var store = SpeakerIDStore.shared

    var body: some View {
        let job = store.job
        VStack(alignment: .leading, spacing: 22) {
            HStack(spacing: 14) {
                ZStack {
                    Circle().fill(Theme.Accent.fill).frame(width: 44, height: 44)
                    Image(systemName: "waveform").foregroundStyle(Theme.Accent.primary)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Building voice prints").font(.title.weight(.bold))
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(line(job)).font(.callout).foregroundStyle(Theme.Text.secondary).lineLimit(1)
                    }
                }
                Spacer()
                Button("Stop") { store.cancelJob() }.glassSecondaryButton()
            }
            .padding(.top, 2)
            // Skeleton cards in the page's final shape, so nothing jumps when it loads.
            HStack(spacing: 12) {
                Circle().fill(Color.primary.opacity(0.08)).frame(width: 22, height: 22)
                VStack(alignment: .leading, spacing: 7) {
                    SkeletonBar(width: 200, height: 11)
                    SkeletonBar(width: 320, height: 8)
                }
                Spacer()
                Capsule().fill(Color.primary.opacity(0.08)).frame(width: 32, height: 19)
            }
            .padding(14)
            .groupedCard()
            VStack(alignment: .leading, spacing: 8) {
                SkeletonBar(width: 110, height: 11).padding(.horizontal, 4)
                VStack(spacing: 0) {
                    ForEach(0..<3, id: \.self) { i in
                        HStack(spacing: 12) {
                            Circle().fill(Color.primary.opacity(0.08)).frame(width: 26, height: 26)
                            VStack(alignment: .leading, spacing: 7) {
                                SkeletonBar(width: [300, 260, 330][i], height: 10)
                                SkeletonBar(width: [170, 140, 190][i], height: 7)
                            }
                            Spacer()
                        }
                        .padding(.horizontal, 14).padding(.vertical, 11)
                    }
                }
                .groupedCard()
            }
            Text("Everything stays on this Mac. Meeting audio is only read, never changed.")
                .font(.caption).foregroundStyle(Theme.Text.secondary)
            Spacer()
        }
        .padding(.horizontal, 24)
        .padding(.top, 26)
    }

    private func line(_ job: SpeakerIDStore.Job?) -> String {
        guard let job, job.total > 0 else { return "Reading the meetings library…" }
        if job.paused { return "Paused while you record or transcribe · \(job.done) of \(job.total) meetings" }
        let left = job.minutesLeft.map { " · about \($0) min left" } ?? ""
        return "Listening to “\(job.current)” · \(job.done) of \(job.total) meetings\(left)"
    }
}

// MARK: - Person detail

struct PersonDetailView: View {
    let person: SpeakerPerson
    @ObservedObject private var store = SpeakerIDStore.shared
    @EnvironmentObject var nav: Navigation
    @State private var page = 0
    @State private var builtOpen = false
    @State private var sureOpen = false
    @State private var renaming = false
    @State private var nameDraft = ""
    @State private var merging = false
    @State private var confirmForget = false
    @State private var error: String?

    private var readiness: Readiness { store.readiness(person.id) }
    private var stats: PersonStats { store.stats(person.id) }
    private var first: String { person.isMe ? "you" : person.firstName }
    private var color: Color { store.color(person) }

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    if let error {
                        Banner(icon: "xmark.octagon.fill", tint: Theme.Status.error, text: error) { self.error = nil }
                    }
                    decisionCard
                    clips
                    if readiness != .learning || person.isMe { details }
                }
                .padding(.horizontal, 24)
                .padding(.top, 2)
                .padding(.bottom, 24)
            }
        }
        .alert("Rename \(person.name) everywhere", isPresented: $renaming) {
            TextField("Name", text: $nameDraft)
            Button("Rename") {
                do { try store.renameEverywhere(person.id, to: nameDraft) } catch { self.error = error.localizedDescription }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Changes the name in all of their meetings and in future ones.")
        }
        .sheet(isPresented: $merging) {
            MergeSheet(person: person) { target in
                do {
                    try store.merge(person.id, into: target)
                    nav.selectedPersonID = target.uuidString
                } catch { self.error = error.localizedDescription }
            }
        }
        .confirmationDialog("Forget \(person.name)’s voice print?", isPresented: $confirmForget) {
            Button("Forget Voice Print", role: .destructive) {
                store.forget(person.id)
                nav.selectedPersonID = store.data.me?.id.uuidString
            }
        } message: {
            Text("Deletes what the app learned about their voice. Names already in transcripts stay, and their name won’t be used to learn their voice again.")
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 14) {
            PersonAvatar(name: person.name, color: color, size: 44, isMe: person.isMe)
            VStack(alignment: .leading, spacing: 4) {
                Text(person.isMe ? "Me" : person.name).font(.title.weight(.bold)).lineLimit(1)
                Text(meta).font(.callout).foregroundStyle(Theme.Text.secondary)
            }
            Spacer(minLength: 8)
            Menu {
                Button { nameDraft = person.name; renaming = true } label: { Label("Rename Everywhere…", systemImage: "pencil") }
                Button { merging = true } label: { Label("Merge With…", systemImage: "arrow.triangle.merge") }
                Button { store.find(person.id); nav.selectedPersonID = "review" } label: {
                    Label("Find in Past Meetings…", systemImage: "magnifyingglass")
                }
                .disabled(store.job != nil)
                Divider()
                Button(role: .destructive) { confirmForget = true } label: { Label("Forget Voice Print…", systemImage: "trash") }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Theme.Text.secondary)
                    .frame(width: 28, height: 28)
                    .modifier(GlassCircleBackground(isActive: false))
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("More")
        }
        .padding(.horizontal, 24)
        .padding(.top, 26)
        .padding(.bottom, 16)
    }

    private var meta: String {
        let n = store.data.meetingCount(person.id)
        var s = person.isMe ? "\(person.name) · " : ""
        s += "\(n) meeting\(n == 1 ? "" : "s")"
        if let d = store.data.lastHeard(person.id) { s += " · last heard \(PeopleFormat.longDay(d))" }
        return s
    }

    // MARK: The one decision

    @ViewBuilder private var decisionCard: some View {
        if person.isMe {
            HStack(spacing: 12) {
                Image(systemName: "checkmark.seal.fill").font(.system(size: 20)).foregroundStyle(Theme.Status.positive)
                RowLabel(title: "Recognized from your microphone",
                         detail: (readiness == .ready ? "Ready: \(stats.streak) meetings in a row, no mistakes. " : "\(stats.streak) of \(store.readyMeetings) meetings so far. ")
                            + "“Me” is picked by your voice, so call audio echoing into your mic isn’t labeled as you.")
                Spacer(minLength: 12)
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            .groupedCard()
        } else if readiness == .learning {
            let n = store.data.meetingCount(person.id)
            let enough = n >= store.enrolMeetings
            HStack(spacing: 14) {
                ProgressRing(value: enough ? store.data.seconds(person.id) / 300 : Double(n) / Double(store.enrolMeetings),
                             label: enough ? "\(Int(store.data.seconds(person.id) / 60))m" : "\(n)/\(store.enrolMeetings)")
                RowLabel(title: "Still learning \(person.firstName)’s voice",
                         detail: (enough ? "Needs about 5 minutes of named speech; it has \(Int(store.data.seconds(person.id) / 60))." :
                                    "Name \(person.firstName) in \(store.enrolMeetings - n) more meeting\(store.enrolMeetings - n == 1 ? "" : "s") and they’ll start getting suggested.")
                            + " Or let it look for them in past meetings where they’re still “Speaker A”.")
                Spacer(minLength: 12)
                Button("Find \(person.firstName)…") { store.find(person.id); nav.selectedPersonID = "review" }
                    .glassSecondaryButton()
                    .disabled(store.job != nil)
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            .groupedCard()
        } else {
            let on = Binding(get: { person.autoLabel }, set: { store.setAutoLabel(person.id, $0) })
            HStack(spacing: 12) {
                Image(systemName: "checkmark.seal.fill").font(.system(size: 20))
                    .foregroundStyle(person.autoLabel ? Theme.Status.positive : Theme.Text.muted)
                RowLabel(title: "Name \(person.firstName) automatically", detail: approvalLine)
                Spacer(minLength: 12)
                Toggle("", isOn: on).toggleStyle(.switch).labelsHidden().controlSize(.small)
                    .disabled(SpeakerIDSettings.policy == .none)
                    .help(SpeakerIDSettings.policy == .none ? "Settings › Speaker ID is set to suggest only" : "")
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            .groupedCard()
        }
    }

    private var approvalLine: String {
        let need = store.readyMeetings
        var s: String
        if readiness == .ready {
            s = "Ready: right in \(stats.streak) meetings in a row, no mistakes."
        } else if person.autoLabel {
            s = "Fewer than \(need) meetings so far, so mistakes are more likely."
        } else {
            s = "\(stats.streak) of \(need) meetings without a mistake. Until then you get a suggestion to confirm."
        }
        if let d = stats.lastMistake, readiness != .ready {
            s += " A mistake on \(PeopleFormat.shortDate(d)) restarted the count."
        }
        s += " A weak match is always a suggestion."
        return s
    }

    // MARK: Clips

    private var clips: some View {
        let all = store.clips(for: person.id)
        let pages = max(1, Int(ceil(Double(all.count) / 3)))
        let shown = Array(all.dropFirst((page % pages) * 3).prefix(3))
        return SettingsSection(
            title: person.isMe ? "Is this you?" : "Is this \(person.firstName)?",
            footer: readiness == .learning && !person.isMe
                ? "Checking clips now means fewer surprises once they’re recognized."
                : "✓ keeps a clip in the voice print. ✗ takes it out and flags that line for a new name.",
            content: {
                if shown.isEmpty {
                    Text("No clean clips yet: every stretch overlaps someone else.").foregroundStyle(Theme.Text.secondary)
                }
                ForEach(shown, id: \.0.id) { clip, proto in
                    ClipRow(clip: clip, color: color, pinned: proto.pinned, excluded: proto.excluded,
                            note: proto.excluded ? proto.excludeReason : nil,
                            onYes: { proto.excluded ? store.setIncluded(proto.id, true) : store.pin(proto.id) },
                            onNo: { store.excludeClip(proto.id) })
                }
            },
            accessory: {
                if pages > 1 {
                    Button("Other clips") { ClipPlayer.shared.stop(); page += 1 }
                        .buttonStyle(.plain)
                        .font(.callout)
                        .foregroundStyle(Theme.Accent.primary)
                }
            })
    }

    // MARK: Details

    private var details: some View {
        let protos = store.data.prototypes.filter { $0.personID == person.id }.sorted { $0.meetingDate > $1.meetingDate }
        let pron = person.isMe ? "your" : "their"
        return SettingsSection("Details") {
            DisclosureRow(title: "How \(pron) voice print was built",
                          summary: "\(store.data.meetingCount(person.id)) meetings · \(Int(store.data.seconds(person.id) / 60)) min",
                          expanded: $builtOpen)
            if builtOpen {
                ForEach(protos) { p in
                    HStack(spacing: 10) {
                        Toggle("", isOn: Binding(get: { !p.excluded }, set: { store.setIncluded(p.id, $0) }))
                            .toggleStyle(.checkbox).labelsHidden()
                            .padding(.leading, 22)
                        Text(p.meetingTitle).lineLimit(1).foregroundStyle(p.excluded ? Theme.Text.secondary : Theme.Text.primary)
                        if let r = p.excludeReason {
                            Text(r).font(.subheadline).foregroundStyle(Theme.Status.warning).lineLimit(1)
                        }
                        Spacer()
                        Text(p.excluded ? "" : "\(max(1, Int(p.speechS / 60))) min").font(.callout.monospacedDigit()).foregroundStyle(Theme.Text.secondary)
                        Text(PeopleFormat.shortDate(p.meetingDate)).font(.callout).foregroundStyle(Theme.Text.secondary)
                            .frame(width: 58, alignment: .trailing)
                    }
                }
            }
            DisclosureRow(title: "How sure it has to be", summary: "\(stats.rightMeetings) right · \(stats.wrongTags) wrong", expanded: $sureOpen)
            if sureOpen {
                VStack(alignment: .leading, spacing: 10) {
                    TierScale(marker: typicalMatch, markerLabel: person.isMe ? "You" : person.firstName)
                    Text(surePara)
                        .font(.subheadline).foregroundStyle(Theme.Text.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.leading, 22)
                .padding(.vertical, 4)
            }
        }
    }

    /// How strongly their own meetings match their voice print (median).
    private var typicalMatch: Double? {
        guard let c = store.data.centroid(person.id) else { return nil }
        let s = store.data.included(person.id).map { Double(VoiceMath.dot($0.vector, c)) }.sorted()
        return s.isEmpty ? nil : s[s.count / 2]
    }

    private var surePara: String {
        let n = person.isMe ? "you" : person.firstName
        return "A voice is named \(n) automatically only when it’s a strong match: clearly closer to \(n) than to anyone else, "
            + "and only while the switch is on. A closer-but-not-certain match is a suggestion you confirm; anything weaker stays “Speaker A”. "
            + "Tested on your past meetings, each one against voice prints from earlier meetings only: right in \(stats.rightMeetings), wrong in \(stats.wrongTags). "
            + "“Ready” means a perfect record across \(store.readyMeetings) meetings or more."
    }
}

/// Three bands of match strength with a marker for this person's typical match.
struct TierScale: View {
    var marker: Double?
    var markerLabel: String

    private func x(_ v: Double, _ w: CGFloat) -> CGFloat {
        let tau = Double(SpeakerIDEngine.snapshot.config.tau)
        let low = tau - 0.15
        if v < low { return w * 0.40 * max(0, v) / low }
        if v < tau { return w * (0.40 + 0.38 * (v - low) / 0.15) }
        return w * (0.78 + 0.22 * min(1, (v - tau) / (1 - tau)))
    }

    var body: some View {
        GeometryReader { g in
            let w = g.size.width
            ZStack(alignment: .topLeading) {
                HStack(spacing: 2) {
                    UnevenRoundedRectangle(topLeadingRadius: 4, bottomLeadingRadius: 4).fill(Color.primary.opacity(0.10)).frame(width: w * 0.40 - 2)
                    Rectangle().fill(Color(nsColor: .systemBlue).opacity(0.45)).frame(width: w * 0.38 - 2)
                    UnevenRoundedRectangle(bottomTrailingRadius: 4, topTrailingRadius: 4).fill(Theme.Status.positive.opacity(0.8))
                }
                .frame(height: 8)
                .offset(y: 20)
                Text("Stays “Speaker A”").font(.caption2).foregroundStyle(Theme.Text.secondary).fixedSize().offset(x: 0, y: 32)
                Text("Suggested").font(.caption2).foregroundStyle(Theme.Text.secondary).fixedSize().offset(x: w * 0.40, y: 32)
                Text("Named · strong match").font(.caption2).foregroundStyle(Theme.Text.secondary).fixedSize().offset(x: w * 0.78, y: 32)
                if let marker {
                    VStack(spacing: 1) {
                        Text(markerLabel).font(.caption.weight(.semibold)).fixedSize()
                        Image(systemName: "arrowtriangle.down.fill").font(.system(size: 7))
                    }
                    .frame(width: 120)
                    .offset(x: max(-40, min(w - 120, x(marker, w) - 60)), y: 0)
                }
            }
        }
        .frame(height: 46)
    }
}

private struct MergeSheet: View {
    let person: SpeakerPerson
    let onMerge: (UUID) -> Void
    @ObservedObject private var store = SpeakerIDStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var target: UUID?

    var body: some View {
        let others = store.data.people.filter { $0.id != person.id && (query.isEmpty || $0.name.lowercased().contains(query.lowercased())) }
            .sorted { SpeakerIDStore.spellingClose($0.name, person.name) && !SpeakerIDStore.spellingClose($1.name, person.name) || $0.name < $1.name }
        VStack(alignment: .leading, spacing: 12) {
            Text("Merge \(person.name) with…").font(.title3.weight(.semibold))
            Text("For duplicates such as a misspelled name. Their voice prints, answers and names in transcripts all move to the person you pick.")
                .font(.callout).foregroundStyle(Theme.Text.secondary).fixedSize(horizontal: false, vertical: true)
            TextField("Search people", text: $query).textFieldStyle(.roundedBorder)
            List(others, selection: $target) { p in
                HStack(spacing: 8) {
                    PersonAvatar(name: p.name, color: store.color(p), size: 22, isMe: p.isMe)
                    Text(p.isMe ? "Me (\(p.name))" : p.name)
                    Spacer()
                    Text("\(store.data.meetingCount(p.id)) meetings").font(.caption).foregroundStyle(Theme.Text.secondary)
                }
                .tag(p.id)
            }
            .frame(height: 220)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.glassSecondaryButton(.regular)
                Button("Merge") {
                    if let target { onMerge(target) }
                    dismiss()
                }
                .glassPrimaryButton(.regular)
                .disabled(target == nil)
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}
