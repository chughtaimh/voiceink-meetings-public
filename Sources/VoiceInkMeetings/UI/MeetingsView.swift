import AppKit
import SwiftUI

enum MeetingFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case own = "VoiceInk Meetings"
    case scribe = "Meeting Scribe"
    case chatgpt = "ChatGPT"
    var id: String { rawValue }
}

struct MeetingsView: View {
    @EnvironmentObject var library: Library
    @EnvironmentObject var nav: Navigation
    @EnvironmentObject var state: AppState
    @AppStorage("meetingFilter") private var filter: MeetingFilter = .all

    private var filtered: [MeetingSummary] {
        let q = nav.searchText.trimmingCharacters(in: .whitespaces).lowercased()
        let terms = q.split(separator: " ").map(String.init)
        return library.meetings.filter { m in
            switch filter {
            case .all: break
            case .own: if !m.isOwn { return false }
            case .scribe: if m.isOwn || m.isChatGPT { return false }
            case .chatgpt: if !m.isChatGPT { return false }
            }
            return terms.allSatisfy { m.searchBlob.contains($0) }
        }
    }

    /// Day sections, newest first. While searching, meetings whose title
    /// matches come first in their own section.
    private var sections: [(key: String, title: String, items: [MeetingSummary])] {
        let cal = Calendar.current
        var items = filtered
        var out: [(String, String, [MeetingSummary])] = []
        let terms = nav.searchText.lowercased().split(separator: " ").map(String.init)
        if !terms.isEmpty {
            let titleHits = items.filter { m in terms.allSatisfy { m.title.lowercased().contains($0) } }
            if !titleHits.isEmpty {
                out.append(("titles", "Title matches", titleHits))
                let ids = Set(titleHits.map(\.id))
                items.removeAll { ids.contains($0.id) }
                if !items.isEmpty { out.append(("text", "Mentioned in the transcript", [])) }
            }
        }
        for m in items {
            let d = cal.startOfDay(for: m.createdAt)
            let key = "\(d.timeIntervalSince1970)"
            if let last = out.last, last.0 == key { out[out.count - 1].2.append(m) } else { out.append((key, Format.dayTitle(d), [m])) }
        }
        return out.filter { !$0.2.isEmpty || $0.0 == "text" }
    }

    var body: some View {
        HStack(spacing: 0) {
            list
                .frame(width: 330)
            Divider().opacity(0.5)
            Group {
                if let id = nav.selectedMeetingID, let m = library.meetings.first(where: { $0.id == id }) {
                    MeetingDetailView(meeting: m)
                        .id(m.id)
                } else {
                    EmptyState(
                        icon: "doc.text.magnifyingglass",
                        title: library.meetings.isEmpty ? "No meetings yet" : "Select a meeting",
                        detail: library.meetings.isEmpty
                            ? "Recordings appear here once transcribed. Saving to \(library.folder.path)."
                            : "\(library.meetings.count) meetings in \(library.folder.lastPathComponent).")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear {
            if nav.selectedMeetingID == nil { nav.selectedMeetingID = filtered.first?.id }
        }
    }

    private var list: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("Meetings").font(.largeTitle.weight(.bold))
                Spacer()
                GlassIconButton(systemImage: "arrow.clockwise", help: "Reload the meetings folder") { library.reload() }
            }
            .padding(.horizontal, 18)
            .padding(.top, 20)

            Picker("", selection: $filter) {
                ForEach(MeetingFilter.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 16)
            .padding(.top, 10)

            HStack {
                Text(summaryLine).font(.caption).foregroundStyle(Theme.Text.secondary)
                Spacer()
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 8)

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2, pinnedViews: [.sectionHeaders]) {
                        if let msg = state.processingMessage {
                            ProcessingRow(message: msg).padding(.horizontal, 10).padding(.bottom, 6)
                        }
                        ForEach(sections, id: \.key) { section in
                            Section {
                                ForEach(section.items) { m in
                                    MeetingRow(meeting: m, isSelected: nav.selectedMeetingID == m.id, query: nav.searchText)
                                        .id(m.id)
                                        .onTapGesture { nav.selectedMeetingID = m.id }
                                }
                            } header: {
                                DayHeader(title: section.title, items: section.items)
                            }
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 16)
                }
                .onAppear {
                    if let id = nav.selectedMeetingID { proxy.scrollTo(id, anchor: .center) }
                }
                .onChange(of: nav.selectedMeetingID) { _, id in
                    if let id { withAnimation { proxy.scrollTo(id) } }
                }
            }
        }
        .background(alignment: .center) { Color.clear }
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(.downArrow) { move(1) }
        .onKeyPress(.upArrow) { move(-1) }
    }

    private var summaryLine: String {
        let n = filtered.count
        if !nav.searchText.isEmpty { return "\(n) match\(n == 1 ? "" : "es") for “\(nav.searchText)”" }
        let total = filtered.reduce(0) { $0 + $1.duration }
        return "\(n) meeting\(n == 1 ? "" : "s") · \(Format.spokenDuration(total))"
    }

    private func move(_ delta: Int) -> KeyPress.Result {
        let items = sections.flatMap(\.items)
        guard !items.isEmpty else { return .ignored }
        let i = items.firstIndex { $0.id == nav.selectedMeetingID } ?? -1
        let j = max(0, min(items.count - 1, i + delta))
        nav.selectedMeetingID = items[j].id
        return .handled
    }
}

private struct DayHeader: View {
    let title: String
    let items: [MeetingSummary]
    var body: some View {
        HStack {
            Text(title).font(.subheadline.weight(.semibold))
            Spacer()
            if !items.isEmpty {
                Text(Format.spokenDuration(items.reduce(0) { $0 + $1.duration }))
                    .font(.caption).foregroundStyle(Theme.Text.secondary)
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 10)
        .padding(.bottom, 4)
        .background(.bar.opacity(0.0001))
        .background(VisualEffectView(material: .headerView, blendingMode: .withinWindow).opacity(0.85))
    }
}

private struct MeetingRow: View {
    let meeting: MeetingSummary
    let isSelected: Bool
    let query: String
    @State private var hover = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(meeting.title)
                    .font(.body.weight(.semibold))
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(Format.time(meeting.createdAt))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(isSelected ? Theme.Text.onAccent.opacity(0.85) : Theme.Text.secondary)
            }
            HStack(spacing: 6) {
                Image(systemName: "clock").font(.caption2)
                Text(Format.spokenDuration(meeting.duration))
                if !meeting.speakers.isEmpty {
                    Image(systemName: "person.2").font(.caption2)
                    Text(SpeakerIDStore.shared.listNames(meeting))
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if meeting.isOwn {
                    Image(systemName: "waveform").font(.caption2).help("Recorded with VoiceInk Meetings")
                }
                if meeting.audioURL == nil {
                    Image(systemName: "speaker.slash").font(.caption2).help("No audio file")
                }
            }
            .font(.caption)
            .foregroundStyle(isSelected ? Theme.Text.onAccent.opacity(0.85) : Theme.Text.secondary)
            if let snippet = snippet {
                Text(snippet)
                    .font(.caption)
                    .lineLimit(2)
                    .foregroundStyle(isSelected ? Theme.Text.onAccent : Theme.Text.primary.opacity(0.8))
            }
        }
        .foregroundStyle(isSelected ? Theme.Text.onAccent : Theme.Text.primary)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: Theme.Radius.medium, style: .continuous)
                .fill(isSelected ? Theme.Accent.primary : (hover ? Theme.Surface.subtle : .clear)))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
    }

    /// Text around the first search hit, when the hit isn't in the title.
    private var snippet: String? {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty, let first = q.split(separator: " ").first.map(String.init),
              !meeting.title.lowercased().contains(first),
              let r = meeting.searchBlob.range(of: first)
        else { return nil }
        let start = meeting.searchBlob.index(r.lowerBound, offsetBy: -40, limitedBy: meeting.searchBlob.startIndex) ?? meeting.searchBlob.startIndex
        let end = meeting.searchBlob.index(r.upperBound, offsetBy: 80, limitedBy: meeting.searchBlob.endIndex) ?? meeting.searchBlob.endIndex
        return "…" + meeting.searchBlob[start..<end].replacingOccurrences(of: "\n", with: " ") + "…"
    }
}

private struct ProcessingRow: View {
    let message: String
    var body: some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            VStack(alignment: .leading, spacing: 2) {
                Text("New meeting").font(.body.weight(.semibold))
                Text(message).font(.caption).foregroundStyle(Theme.Text.secondary)
            }
            Spacer()
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.medium, style: .continuous).fill(Theme.Accent.fill))
    }
}

struct EmptyState: View {
    let icon: String
    let title: String
    let detail: String
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 40, weight: .light)).foregroundStyle(Theme.Text.muted)
            Text(title).font(.title3.weight(.semibold))
            Text(detail).font(.callout).foregroundStyle(Theme.Text.secondary).multilineTextAlignment(.center)
                .frame(maxWidth: 380)
        }
        .padding()
    }
}

// MARK: - Detail

struct MeetingDetailView: View {
    let meeting: MeetingSummary
    @EnvironmentObject var library: Library
    @EnvironmentObject var nav: Navigation
    @StateObject private var player = MeetingPlayer()
    @State private var detail: MeetingDetail?
    @State private var loadError: String?
    @State private var follow = true
    @State private var editingTitle = false
    @State private var titleDraft = ""
    @State private var renaming: String?
    @State private var nameDraft = ""
    @State private var confirmDelete = false
    @State private var actionError: String?
    @State private var showSummary = true
    @State private var copied = false
    @ObservedObject private var speakerID = SpeakerIDStore.shared
    @AppStorage("speakerIDAsk") private var askAfterMeeting = true
    @State private var sidPopover: String?
    @State private var showReview = false

    var body: some View {
        VStack(spacing: 0) {
            header
            if let detail {
                content(detail)
            } else if let loadError {
                EmptyState(icon: "exclamationmark.triangle", title: "Couldn't open this meeting", detail: loadError)
                    .frame(maxHeight: .infinity)
            } else {
                ProgressView().frame(maxHeight: .infinity)
            }
        }
        .background(alignment: .bottomTrailing) { WebAudioHost(player: player).frame(width: 2, height: 2).opacity(0.01) }
        .task(id: meeting.modified) { await load() }
        .onDisappear { player.unload() }
        .confirmationDialog("Move “\(meeting.title)” to the Trash?", isPresented: $confirmDelete) {
            Button("Move to Trash", role: .destructive) {
                do {
                    player.unload()
                    try library.moveToTrash(meeting)
                    nav.selectedMeetingID = library.meetings.first?.id
                } catch { actionError = error.localizedDescription }
            }
        } message: {
            Text("The whole folder (audio and transcript) goes to the Trash. You can put it back from there.")
        }
        .background(spaceToPlay)
        .sheet(isPresented: $showReview) {
            MeetingReviewSheet(meeting: meeting) { showReview = false }
        }
        .task(id: meeting.id) {
            // Speaker ID's "Who was in this meeting?": once, when there is something to decide.
            try? await Task.sleep(for: .milliseconds(400))
            if askAfterMeeting, speakerID.state(for: meeting)?.reviewPending == true { showReview = true }
        }
    }

    private var spaceToPlay: some View {
        Button("Play/Pause") { player.toggle() }
            .keyboardShortcut(.space, modifiers: [])
            .opacity(0)
            .allowsHitTesting(false)
            .disabled(editingTitle || renaming != nil || player.url == nil)
    }

    private func load() async {
        let m = meeting
        do {
            let d = try await Task.detached { try Library.detail(for: m) }.value
            detail = d
            loadError = nil
            player.load(m.audioURL, expectedDuration: m.duration)
        } catch {
            loadError = error.localizedDescription
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                if editingTitle {
                    TextField("Title", text: $titleDraft)
                        .textFieldStyle(.roundedBorder)
                        .font(.title2.weight(.bold))
                        .onSubmit(saveTitle)
                        .onKeyPress(.escape) { editingTitle = false; return .handled }
                    Button("Save", action: saveTitle).glassPrimaryButton()
                    Button("Cancel") { editingTitle = false }.glassSecondaryButton()
                } else {
                    Text(meeting.title)
                        .font(.title.weight(.bold))
                        .lineLimit(2)
                        .textSelection(.enabled)
                        .onTapGesture(count: 2) { beginTitleEdit() }
                    GlassIconButton(systemImage: "pencil", help: "Rename meeting", size: 24) { beginTitleEdit() }
                    Spacer(minLength: 8)
                    actions
                }
            }
            HStack(spacing: 8) {
                Text(Format.dayTitle(meeting.createdAt) + " · " + Format.time(meeting.createdAt))
                Text("·")
                Text(Format.spokenDuration(meeting.duration))
                if !meeting.speakers.isEmpty {
                    Text("·")
                    Text("\(meeting.speakers.count) speaker\(meeting.speakers.count == 1 ? "" : "s")")
                }
                Pill(text: meeting.isOwn ? "VoiceInk Meetings" : (meeting.isChatGPT ? "ChatGPT" : "Meeting Scribe"),
                     color: meeting.isOwn ? Theme.Sidebar.record : (meeting.isChatGPT ? Color(nsColor: .systemGreen) : Theme.Status.neutral),
                     systemImage: meeting.isOwn ? "waveform" : (meeting.isChatGPT ? "bubble.left.and.text.bubble.right" : "doc.text"))
            }
            .font(.callout)
            .foregroundStyle(Theme.Text.secondary)
            if let actionError {
                Banner(icon: "xmark.octagon.fill", tint: Theme.Status.error, text: actionError) { self.actionError = nil }
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 22)
        .padding(.bottom, 12)
    }

    private var keepsTracks: Bool {
        ((detail?.engine?["tracks"] as? [String: Any])?["keep_tracks"] as? Bool) == true
    }

    private var actions: some View {
        HStack(spacing: 6) {
            if meeting.isOwn, Housekeeping.hasTracks(meeting.folder) {
                GlassIconButton(
                    systemImage: keepsTracks ? "pin.fill" : "pin",
                    help: keepsTracks ? "Separate mic and call tracks are kept. Click to let them expire."
                        : "Keep the separate mic and call tracks and full-quality audio (otherwise tracks expire and old meetings move to the archive tier, Settings › Storage)"
                ) {
                    do {
                        try Housekeeping.setKeepTracks(!keepsTracks, folder: meeting.folder)
                        library.reloadOne(meeting.folder)
                    } catch { actionError = error.localizedDescription }
                }
            }
            GlassIconButton(systemImage: copied ? "checkmark" : "doc.on.doc", help: "Copy transcript") { copyTranscript() }
            GlassIconButton(systemImage: "doc.richtext", help: "Open transcript.md") {
                NSWorkspace.shared.open(meeting.folder.appendingPathComponent("transcript.md"))
            }
            GlassIconButton(systemImage: "folder", help: "Show in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([meeting.folder])
            }
            GlassIconButton(systemImage: "trash", help: "Move to Trash") { confirmDelete = true }
        }
    }

    private func beginTitleEdit() {
        titleDraft = meeting.title
        editingTitle = true
    }

    private func saveTitle() {
        do { try library.renameTitle(meeting, to: titleDraft) } catch { actionError = error.localizedDescription }
        editingTitle = false
    }

    private func copyTranscript() {
        guard let detail else { return }
        let names = detail.meeting.speakers
        let text = detail.turns.map { t in
            let who = t.speaker.map { names[$0] ?? "Speaker \($0)" }
            return (who.map { "\($0) [\(Format.duration(t.start))]: " } ?? "") + t.text
        }.joined(separator: "\n\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copied = true
        Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
    }

    // MARK: Content

    private func content(_ d: MeetingDetail) -> some View {
        VStack(spacing: 12) {
            PlayerBar(player: player, follow: $follow, hasAudio: meeting.audioURL != nil)
                .padding(.horizontal, 24)
            speakers(d)
                .padding(.horizontal, 24)
            transcript(d)
        }
    }

    private func speakerColor(_ label: String, _ d: MeetingDetail) -> Color {
        if d.meeting.speakers[label] == "Me" { return Theme.Accent.primary }
        let i = d.speakerOrder.firstIndex(of: label) ?? 0
        return Theme.speakerPalette[i % Theme.speakerPalette.count]
    }

    private func speakers(_ d: MeetingDetail) -> some View {
        let words = d.turns.reduce(into: [String: Int]()) { acc, t in
            if let s = t.speaker { acc[s, default: 0] += t.text.split(separator: " ").count }
        }
        let total = max(1, words.values.reduce(0, +))
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(d.speakerOrder, id: \.self) { label in
                    let name = d.meeting.speakers[label] ?? "Speaker \(label)"
                    let sid = speakerID.displayName(meeting, label: label, current: name)
                    let suggested = sid.kind == .suggested
                    Button {
                        if sid.kind == .suggested || sid.kind == .auto {
                            sidPopover = label
                        } else {
                            nameDraft = name
                            renaming = label
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Circle().fill(speakerColor(label, d)).frame(width: 9, height: 9)
                            Text(sid.name).font(.callout.weight(.semibold))
                                .foregroundStyle(suggested ? Theme.Text.secondary : Theme.Text.primary)
                            Text("\(Int((Double(words[label] ?? 0) / Double(total) * 100).rounded()))%")
                                .font(.caption.monospacedDigit()).foregroundStyle(Theme.Text.secondary)
                            SpeakerIDChipSign(kind: sid.kind, color: speakerColor(label, d))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(speakerColor(label, d).opacity(suggested ? 0.06 : 0.12)))
                        .overlay(Capsule().strokeBorder(speakerColor(label, d).opacity(suggested ? 0.7 : 0.3),
                                                        style: StrokeStyle(lineWidth: 1, dash: suggested ? [3, 2.5] : [])))
                    }
                    .buttonStyle(.plain)
                    .help(suggested ? "Is this \(sid.name.dropLast())? Click to answer" : "Rename \(name) in this meeting")
                    .popover(isPresented: Binding(get: { sidPopover == label }, set: { if !$0 { sidPopover = nil } }), arrowEdge: .bottom) {
                        SuggestionPopover(meeting: meeting, label: label) { sidPopover = nil }
                    }
                    .popover(isPresented: Binding(get: { renaming == label }, set: { if !$0 { renaming = nil } })) {
                        RenamePopover(
                            original: name, draft: $nameDraft,
                            suggestions: Array(Set(library.meetings.flatMap { $0.speakers.values })).filter {
                                !$0.hasPrefix("Speaker ") && !$0.hasPrefix("Room ") && $0 != name
                            }.sorted()
                        ) { newName in
                            do {
                                try library.renameSpeaker(meeting, label: label, to: newName)
                                // A typed name teaches Speaker ID this voice.
                                speakerID.learnFromRename(meeting, label: label, name: newName)
                            } catch {
                                actionError = error.localizedDescription
                            }
                            renaming = nil
                        } onCancel: { renaming = nil }
                    }
                }
            }
        }
    }

    private func transcript(_ d: MeetingDetail) -> some View {
        let activeID = player.isPlaying || player.currentTime > 0
            ? d.turns.last(where: { $0.start <= player.currentTime + 0.05 })?.id : nil
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    NotesCard(meeting: meeting, markdown: d.summary, hasTurns: !d.turns.isEmpty, expanded: $showSummary)
                    if d.turns.isEmpty {
                        Text("This meeting has no transcript turns.").foregroundStyle(Theme.Text.secondary)
                    }
                    ForEach(d.turns) { t in
                        let sid = t.speaker.map { speakerID.displayName(meeting, label: $0, current: d.meeting.speakers[$0] ?? "Speaker \($0)") }
                        TurnRow(
                            turn: t, name: sid?.name,
                            color: t.speaker.map { speakerColor($0, d) } ?? Theme.Text.secondary,
                            isActive: t.id == activeID, query: nav.searchText, sid: sid?.kind
                        ) { player.seek(to: t.start, andPlay: true) }
                        .id(t.id)
                    }
                    if !d.postTurns.isEmpty {
                        Divider().padding(.vertical, 6)
                        Text("After the meeting").font(.headline)
                        Text("The recording kept running after the meeting ended. Meeting Scribe leaves these out of the summary.")
                            .font(.callout).foregroundStyle(Theme.Text.secondary)
                        ForEach(d.postTurns) { t in
                            TurnRow(
                                turn: t, name: t.speaker.map { d.meeting.speakers[$0] ?? "Speaker \($0)" },
                                color: Theme.Text.secondary, isActive: false, query: nav.searchText
                            ) { player.seek(to: t.start, andPlay: true) }
                        }
                    }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 12)
                .frame(maxWidth: 900, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onChange(of: activeID) { _, id in
                if follow, player.isPlaying, let id { withAnimation(.easeInOut(duration: 0.25)) { proxy.scrollTo(id, anchor: .center) } }
            }
            .onAppear {
                // Jump to the first search hit when arriving from a search.
                let q = nav.searchText.lowercased().split(separator: " ").first.map(String.init) ?? ""
                if !q.isEmpty, let hit = d.turns.first(where: { $0.text.lowercased().contains(q) }) {
                    proxy.scrollTo(hit.id, anchor: .center)
                }
            }
        }
    }
}

private struct RenamePopover: View {
    let original: String
    @Binding var draft: String
    let suggestions: [String]
    let onSave: (String) -> Void
    let onCancel: () -> Void
    @FocusState private var focused: Bool

    private var matches: [String] {
        let q = draft.lowercased()
        guard !q.isEmpty, q != original.lowercased() else { return Array(suggestions.prefix(6)) }
        return Array(suggestions.filter { $0.lowercased().contains(q) }.prefix(6))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Rename “\(original)”").font(.headline)
            TextField("Name", text: $draft)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit { onSave(draft) }
                .frame(width: 240)
            if !matches.isEmpty {
                Text("People from other meetings").font(.caption).foregroundStyle(Theme.Text.secondary)
                FlowChips(items: matches) { draft = $0; onSave($0) }
            }
            Text("Changes this meeting only. Saved to transcript.json and transcript.md.")
                .font(.caption).foregroundStyle(Theme.Text.secondary).frame(width: 240, alignment: .leading)
            HStack {
                Spacer()
                Button("Cancel", action: onCancel).glassSecondaryButton()
                Button("Rename") { onSave(draft) }.glassPrimaryButton()
                    .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(16)
        .onAppear { focused = true }
    }
}

private struct FlowChips: View {
    let items: [String]
    let onPick: (String) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(stride(from: 0, to: items.count, by: 2)), id: \.self) { i in
                HStack(spacing: 6) {
                    ForEach(items[i..<min(i + 2, items.count)], id: \.self) { name in
                        Button(name) { onPick(name) }.glassSecondaryButton()
                    }
                }
            }
        }
    }
}

private struct TurnRow: View {
    let turn: DetailTurn
    let name: String?
    let color: Color
    let isActive: Bool
    let query: String
    var sid: LabelKind? = nil
    let onSeek: () -> Void
    @State private var hover = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Button(action: onSeek) {
                Text(Format.duration(turn.start))
                    .font(.caption.monospacedDigit().weight(.medium))
                    .foregroundStyle(hover || isActive ? Theme.Accent.primary : Theme.Text.muted)
                    .frame(width: 52, alignment: .trailing)
            }
            .buttonStyle(.plain)
            .help("Play from here")

            VStack(alignment: .leading, spacing: 3) {
                if let name {
                    HStack(spacing: 4) {
                        Text(name).font(.callout.weight(.bold)).foregroundStyle(color.opacity(sid == .suggested ? 0.75 : 1))
                        if sid == .auto || sid == .me {
                            Image(systemName: "checkmark.seal.fill").font(.system(size: 9)).foregroundStyle(Theme.Status.positive.opacity(0.8))
                                .help(sid == .me ? "Recognized by your voice" : "Named automatically by Speaker ID")
                        }
                    }
                }
                Text(highlighted)
                    .font(.body)
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 8)
        .background(
            RoundedRectangle(cornerRadius: Theme.Radius.medium, style: .continuous)
                .fill(isActive ? Theme.Accent.fill : (hover ? Theme.Surface.subtle.opacity(0.6) : .clear)))
        .onHover { hover = $0 }
    }

    private var highlighted: AttributedString {
        var a = AttributedString(turn.text)
        for term in query.lowercased().split(separator: " ").map(String.init) where !term.isEmpty {
            var searchStart = a.startIndex
            while let r = a[searchStart...].range(of: term, options: .caseInsensitive) {
                a[r].backgroundColor = Color.yellow.opacity(0.45)
                searchStart = r.upperBound
            }
        }
        return a
    }
}

private struct NotesCard: View {
    let meeting: MeetingSummary
    let markdown: String
    let hasTurns: Bool
    @Binding var expanded: Bool
    @EnvironmentObject var library: Library
    @State private var confirmReplace = false
    @State private var copied = false

    private var progress: String? { library.notesInProgress[meeting.id] }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { expanded.toggle() }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "sparkles").foregroundStyle(.purple)
                        Text("Meeting notes").font(.headline)
                        if !markdown.isEmpty {
                            Image(systemName: "chevron.down").rotationEffect(.degrees(expanded ? 0 : -90))
                                .font(.caption.weight(.semibold)).foregroundStyle(Theme.Text.secondary)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Spacer()
                if let progress {
                    ProgressView().controlSize(.small)
                    Text(progress).font(.caption).foregroundStyle(Theme.Text.secondary)
                } else if !markdown.isEmpty {
                    GlassIconButton(systemImage: copied ? "checkmark" : "doc.on.doc", help: "Copy notes", size: 24) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(markdown, forType: .string)
                        copied = true
                        Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
                    }
                    Button("Rewrite") { meeting.isOwn ? library.writeNotes(meeting) : (confirmReplace = true) }
                        .glassSecondaryButton()
                        .disabled(NotesWriter.unavailableReason != nil || !hasTurns)
                        .help("Write these notes again with Apple's on-device model")
                }
            }
            if let err = library.notesErrors[meeting.id] {
                Text(err).font(.callout).foregroundStyle(Theme.Status.error)
            }
            if markdown.isEmpty && progress == nil {
                HStack(alignment: .center, spacing: 12) {
                    Text(NotesWriter.unavailableReason
                         ?? "Overview, key points, decisions and action items, written on this Mac by Apple Intelligence. Nothing is uploaded.")
                        .font(.callout).foregroundStyle(Theme.Text.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Write Notes") { library.writeNotes(meeting) }
                        .glassPrimaryButton()
                        .disabled(NotesWriter.unavailableReason != nil || !hasTurns)
                }
            } else if expanded && !markdown.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(markdown.components(separatedBy: "\n").enumerated()), id: \.offset) { _, line in
                        summaryLine(line)
                    }
                }
                .textSelection(.enabled)
                .opacity(progress == nil ? 1 : 0.5)
            }
        }
        .padding(16)
        .groupedCard(cornerRadius: Theme.Radius.large)
        .confirmationDialog("Replace Meeting Scribe’s notes?", isPresented: $confirmReplace) {
            Button("Replace Notes") { library.writeNotes(meeting) }
        } message: {
            Text("These notes came from OpenAI via Meeting Scribe. New ones are written on this Mac and replace them in transcript.json and transcript.md.")
        }
    }

    @ViewBuilder
    private func summaryLine(_ raw: String) -> some View {
        let line = raw.trimmingCharacters(in: .whitespaces)
        if line.hasPrefix("## ") || line.hasPrefix("# ") {
            Text(line.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces))
                .font(.subheadline.weight(.bold)).foregroundStyle(Theme.Text.secondary)
                .padding(.top, 6)
        } else if line.hasPrefix("- ") || line.hasPrefix("* ") {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("•").foregroundStyle(Theme.Text.secondary)
                Text(inline(String(line.dropFirst(2))))
            }
        } else if !line.isEmpty {
            Text(inline(line))
        }
    }

    private func inline(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    }
}

struct PlayerBar: View {
    @ObservedObject var player: MeetingPlayer
    @Binding var follow: Bool
    let hasAudio: Bool
    @State private var scrub: Double?

    var body: some View {
        HStack(spacing: 12) {
            Button { player.toggle() } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(Theme.Accent.primary))
            }
            .buttonStyle(.plain)
            .disabled(!hasAudio)
            .help("Play or pause (Space)")

            GlassIconButton(systemImage: "gobackward.15", help: "Back 15 seconds", size: 26) { player.skip(-15) }
                .disabled(!hasAudio)
            GlassIconButton(systemImage: "goforward.15", help: "Forward 15 seconds", size: 26) { player.skip(15) }
                .disabled(!hasAudio)

            Text(Format.duration(scrub ?? player.currentTime))
                .font(.caption.monospacedDigit()).foregroundStyle(Theme.Text.secondary)
                .frame(width: 56, alignment: .trailing)
            Slider(
                value: Binding(get: { scrub ?? player.currentTime }, set: { scrub = $0 }),
                in: 0...max(1, player.duration)
            ) { editing in
                if !editing, let s = scrub { player.seek(to: s); scrub = nil }
            }
            .controlSize(.small)
            .disabled(!hasAudio)
            Text(Format.duration(player.duration))
                .font(.caption.monospacedDigit()).foregroundStyle(Theme.Text.secondary)
                .frame(width: 56, alignment: .leading)

            Menu {
                ForEach([0.75, 1, 1.25, 1.5, 1.75, 2], id: \.self) { r in
                    Button(String(format: "%g×", r)) { player.rate = Float(r) }
                }
            } label: {
                Text(String(format: "%g×", player.rate)).font(.caption.weight(.semibold).monospacedDigit())
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .disabled(!hasAudio)

            Toggle(isOn: $follow) { Image(systemName: "text.line.first.and.arrowtriangle.forward") }
                .toggleStyle(.button)
                .help("Follow along: keep the playing line in view")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .groupedCard(cornerRadius: Theme.Radius.large)
        .overlay(alignment: .center) {
            if !hasAudio {
                Text("No audio file in this meeting's folder").font(.caption).foregroundStyle(Theme.Text.secondary)
                    .padding(.horizontal, 8).background(Capsule().fill(Theme.Surface.window))
            }
        }
    }
}
