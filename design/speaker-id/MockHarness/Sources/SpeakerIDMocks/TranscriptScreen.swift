import SwiftUI

// Meetings › a meeting, after Speaker ID ran. The transcript looks like
// today's; recognition only adds a small seal (named automatically) or a
// question mark (suggested). Decisions happen in one popover on the name.

enum SpeakerKind { case me, auto, suggested, unknown }

struct SpeakerChipModel: Identifiable {
    let id = UUID()
    let name: String
    let share: Int
    let color: Color
    let kind: SpeakerKind
}

enum TranscriptData {
    static let maya = MockData.person("Maya Lin").color
    static let samira = Theme.speakerPalette[1]
    static let room3 = Theme.speakerPalette[2]

    static let chips: [SpeakerChipModel] = [
        SpeakerChipModel(name: "Maya Lin", share: 27, color: maya, kind: .auto),
        SpeakerChipModel(name: "Me", share: 31, color: Theme.Accent.primary, kind: .me),
        SpeakerChipModel(name: "Samira Chen", share: 24, color: samira, kind: .suggested),
        SpeakerChipModel(name: "Room 3", share: 18, color: room3, kind: .unknown),
    ]

    struct Turn: Identifiable {
        let id = UUID()
        let time: String
        let chip: Int
        let text: String
    }

    static let turns: [Turn] = [
        Turn(time: "0:04", chip: 0, text: "Yeah, it looked like he’s out of office until Thursday."),
        Turn(time: "0:41", chip: 2, text: "So we wanted to follow up from last week’s review—do you want to walk through the exact endpoints we need?"),
        Turn(time: "1:02", chip: 1, text: "Basically, we are migrating off the legacy search cluster. Good news is we have another quarter before the old index is retired, so there’s room to stage it."),
        Turn(time: "1:38", chip: 0, text: "If I remember right, the main goal today is to check query parity and see how we fill the gaps across those APIs."),
        Turn(time: "2:15", chip: 3, text: "Yes, Samira. Sorry, the previous call ran over. Most of the filter endpoints are ready, just two edge cases left—I’ll share the list."),
        Turn(time: "2:52", chip: 2, text: "Okay. For incremental re-indexing, that makes sense. What do you need from us to start testing?"),
        Turn(time: "3:20", chip: 1, text: "What would be the difference in your mind between hourly and nightly rebuilds?"),
    ]
}

struct SpeakerChip: View {
    let chip: SpeakerChipModel
    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(chip.color).frame(width: 9, height: 9)
            Text(chip.kind == .suggested ? "\(chip.name)?" : chip.name).font(.callout.weight(.semibold))
                .foregroundStyle(chip.kind == .suggested ? Theme.Text.secondary : Theme.Text.primary)
            Text("\(chip.share)%").font(.caption.monospacedDigit()).foregroundStyle(Theme.Text.secondary)
            switch chip.kind {
            case .auto:
                Image(systemName: "checkmark.seal.fill").font(.caption).foregroundStyle(Theme.Status.positive)
            case .suggested:
                Image(systemName: "questionmark.circle.fill").font(.caption).foregroundStyle(chip.color)
            default:
                Image(systemName: "pencil").font(.caption2).foregroundStyle(Theme.Text.muted)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Capsule().fill(chip.color.opacity(chip.kind == .suggested ? 0.06 : 0.12)))
        .overlay(
            Capsule().strokeBorder(chip.color.opacity(chip.kind == .suggested ? 0.7 : 0.3),
                                   style: StrokeStyle(lineWidth: 1, dash: chip.kind == .suggested ? [3, 2.5] : [])))
    }
}

struct TurnRowMock: View {
    let turn: TranscriptData.Turn
    var active = false
    var body: some View {
        let chip = TranscriptData.chips[turn.chip]
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(turn.time).font(.caption.monospacedDigit().weight(.medium)).foregroundStyle(Theme.Text.muted)
                .frame(width: 52, alignment: .trailing)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text(chip.kind == .suggested ? "\(chip.name)?" : chip.name).font(.callout.weight(.bold))
                        .foregroundStyle(chip.color.opacity(chip.kind == .suggested ? 0.75 : 1))
                    if chip.kind == .auto {
                        Image(systemName: "checkmark.seal.fill").font(.system(size: 9)).foregroundStyle(Theme.Status.positive.opacity(0.8))
                    }
                }
                Text(turn.text).font(.body).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 8)
    }
}

/// "Is this Samira Chen?" popover on a suggested speaker (Evernote-style
/// assign-speaker popover, plus a side-by-side listen).
struct SuggestionPopover: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Is “Room 2” Samira Chen?").font(.headline)
                Text("93% sure · not enough to name her automatically").font(.caption).foregroundStyle(Theme.Text.secondary)
            }
            VStack(spacing: 8) {
                listen("This meeting", seed: 61, progress: 0.35, playing: true)
                listen("Samira, Aug 25", seed: 7, progress: 0, playing: false)
            }
            HStack(spacing: 8) {
                MockTextField(text: "", placeholder: "Someone else…")
                MockButton(title: "Not Samira")
                MockButton(title: "Confirm", kind: .primary)
            }
            Text("Confirming names every “Room 2” line and adds this speech to Samira’s voice print.")
                .font(.caption).foregroundStyle(Theme.Text.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(width: 360)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(white: 0.985)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.black.opacity(0.12), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.18), radius: 16, y: 6)
        .overlay(alignment: .top) {
            PopoverArrow().fill(Color(white: 0.985)).frame(width: 18, height: 9).offset(y: -8)
        }
    }

    private func listen(_ label: String, seed: Int, progress: Double, playing: Bool) -> some View {
        HStack(spacing: 10) {
            PlayButton(playing: playing, size: 24, color: TranscriptData.samira)
            Waveform(seed: seed, bars: 44, progress: progress, color: TranscriptData.samira, height: 16)
            Text(label).font(.caption).foregroundStyle(Theme.Text.secondary).frame(width: 86, alignment: .leading)
        }
    }
}

struct PopoverArrow: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.midX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
        p.closeSubpath()
        return p
    }
}

struct MeetingDetailMock: View {
    var showPopover = true
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text("Search Index Migration & API Planning").font(.title.weight(.bold)).lineLimit(2)
                    GlassIconButton(systemImage: "pencil", size: 24)
                    Spacer(minLength: 8)
                    HStack(spacing: 6) {
                        GlassIconButton(systemImage: "pin")
                        GlassIconButton(systemImage: "doc.on.doc")
                        GlassIconButton(systemImage: "doc.richtext")
                        GlassIconButton(systemImage: "folder")
                        GlassIconButton(systemImage: "trash")
                    }
                }
                HStack(spacing: 8) {
                    Text("Today · 10:03 AM")
                    Text("·")
                    Text("27 min")
                    Text("·")
                    Text("4 speakers")
                    Pill(text: "VoiceInk Meetings", color: Theme.Sidebar.record, systemImage: "waveform")
                }
                .font(.callout)
                .foregroundStyle(Theme.Text.secondary)
            }
            .padding(.horizontal, 24)
            .padding(.top, 22)
            .padding(.bottom, 12)

            VStack(alignment: .leading, spacing: 12) {
                PlayerBarMock(total: "27:14")
                    .padding(.horizontal, 24)
                HStack(spacing: 8) {
                    ForEach(TranscriptData.chips) { SpeakerChip(chip: $0) }
                }
                .padding(.horizontal, 24)
                ScrollClip {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(spacing: 8) {
                            Image(systemName: "sparkles").foregroundStyle(.purple)
                            Text("Meeting notes").font(.headline)
                            Image(systemName: "chevron.down").rotationEffect(.degrees(-90))
                                .font(.caption.weight(.semibold)).foregroundStyle(Theme.Text.secondary)
                            Spacer()
                            GlassIconButton(systemImage: "doc.on.doc", size: 24)
                            MockButton(title: "Rewrite")
                        }
                        .padding(16)
                        .groupedCard(cornerRadius: Theme.Radius.large)
                        ForEach(TranscriptData.turns) { TurnRowMock(turn: $0) }
                    }
                    .padding(.horizontal, 24)
                    .padding(.vertical, 12)
                }
            }
        }
        .overlay(alignment: .topLeading) {
            if showPopover {
                SuggestionPopover().padding(.leading, 186).padding(.top, 214)
            }
        }
    }
}

struct TranscriptScreen: View {
    var showPopover = true
    var body: some View {
        MockWindow(page: .meetings, reviewDot: false) {
            HStack(spacing: 0) {
                MeetingsListMock(selectedTitle: "Search Index Migration & API Planning")
                Rectangle().fill(Theme.Border.control.opacity(0.5)).frame(width: 1)
                MeetingDetailMock(showPopover: showPopover)
            }
        }
    }
}

// MARK: - After-transcription review sheet

struct ReviewSheet: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Who was in this meeting?").font(.title3.weight(.semibold))
                Text("Search Index Migration & API Planning · 27 min").font(.callout).foregroundStyle(Theme.Text.secondary)
            }
            .padding(.bottom, 14)

            VStack(spacing: 0) {
                // Already done: collapsed to one line.
                HStack(spacing: 12) {
                    HStack(spacing: -6) {
                        Avatar(name: "Me", color: Theme.Accent.primary, size: 26, isMe: true)
                        Avatar(name: "Maya Lin", color: TranscriptData.maya, size: 26)
                    }
                    .frame(width: 46, alignment: .leading)
                    Text("Me and Maya Lin were named automatically.").foregroundStyle(Theme.Text.primary)
                    Spacer()
                    Image(systemName: "checkmark.seal.fill").foregroundStyle(Theme.Status.positive)
                }
                .padding(.vertical, 10)
                divider
                // Needs a decision.
                HStack(spacing: 12) {
                    PlayButton(size: 26, color: TranscriptData.samira).frame(width: 46, alignment: .leading)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("“Room 2” sounds like Samira Chen")
                        Text("93% sure · 7 min of speech").font(.subheadline).foregroundStyle(Theme.Text.secondary)
                    }
                    Spacer()
                    MockButton(title: "Not Samira")
                    MockButton(title: "Confirm", kind: .primary)
                }
                .padding(.vertical, 10)
                divider
                HStack(spacing: 12) {
                    PlayButton(size: 26, color: TranscriptData.room3).frame(width: 46, alignment: .leading)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("“Room 3” isn’t someone it knows yet")
                        Text("5 min of speech").font(.subheadline).foregroundStyle(Theme.Text.secondary)
                    }
                    Spacer()
                    MockTextField(text: "Marc", focused: true, width: 150)
                }
                .padding(.vertical, 10)
                HStack(spacing: 6) {
                    Spacer()
                    Text("Suggestions").font(.caption).foregroundStyle(Theme.Text.secondary)
                    MockButton(title: "Marcus Webb", kind: .plainAccent)
                }
                .padding(.top, -4)
                .padding(.bottom, 10)
            }
            .padding(.horizontal, 14)
            .groupedCard(cornerRadius: Theme.Radius.large)

            HStack {
                Text("Names you confirm help it recognize them next time.").font(.caption).foregroundStyle(Theme.Text.secondary)
                Spacer()
                MockButton(title: "Later", large: true)
                MockButton(title: "Done", kind: .primary, large: true)
            }
            .padding(.top, 16)
        }
        .padding(22)
        .frame(width: 560)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color(white: 0.965)))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.black.opacity(0.12), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.3), radius: 30, y: 12)
    }

    private var divider: some View {
        Rectangle().fill(Theme.Border.control.opacity(0.55)).frame(height: 1)
    }
}

struct ReviewSheetScreen: View {
    var body: some View {
        ZStack(alignment: .top) {
            TranscriptScreen(showPopover: false)
            Color.black.opacity(0.16)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            ReviewSheet().padding(.top, 70)
        }
        .frame(width: WindowSize.width, height: WindowSize.height)
    }
}
