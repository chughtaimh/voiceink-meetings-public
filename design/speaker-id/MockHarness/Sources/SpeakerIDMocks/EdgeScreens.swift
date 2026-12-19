import SwiftUI

// Edge and empty states: first run, building (skeleton loading), a person who
// needs more audio, and the one-at-a-time review queue (duplicates,
// sound-alikes, mislabeled clips).

// MARK: - Skeletons

struct SkeletonBar: View {
    var width: CGFloat
    var height: CGFloat = 9
    var shimmer: Double = 0.5
    var body: some View {
        Capsule()
            .fill(LinearGradient(colors: [Color.primary.opacity(0.07), Color.primary.opacity(0.13), Color.primary.opacity(0.07)],
                                 startPoint: UnitPoint(x: shimmer - 0.5, y: 0), endPoint: UnitPoint(x: shimmer + 0.5, y: 0)))
            .frame(width: width, height: height)
    }
}

struct SkeletonPersonRow: View {
    var w: CGFloat
    var shimmer: Double
    var body: some View {
        HStack(spacing: 10) {
            Circle().fill(Color.primary.opacity(0.08)).frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 6) {
                SkeletonBar(width: w, height: 10, shimmer: shimmer)
                SkeletonBar(width: w * 0.6, height: 7, shimmer: shimmer)
            }
            Spacer()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }
}

// MARK: - First run (empty)

struct EmptyPeopleScreen: View {
    var body: some View {
        MockWindow(page: .people, peopleBadge: nil) {
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    ColumnTitle(title: "People", icon: "arrow.triangle.2.circlepath")
                    HStack {
                        Text("No voice prints yet").font(.caption).foregroundStyle(Theme.Text.secondary)
                        Spacer()
                    }
                    .padding(.horizontal, 18).padding(.top, 6)
                    Spacer()
                }
                .frame(width: 300)
                Rectangle().fill(Theme.Border.control.opacity(0.5)).frame(width: 1)
                VStack(spacing: 18) {
                    ZStack {
                        Circle().fill(Theme.Accent.fill).frame(width: 84, height: 84)
                        Image(systemName: "person.wave.2.fill").font(.system(size: 34, weight: .regular)).foregroundStyle(Theme.Accent.primary)
                    }
                    VStack(spacing: 8) {
                        Text("Let it learn who’s speaking").font(.title2.weight(.semibold))
                        Text("You’ve already named 14 people in past meetings. Build voice prints from those names and new meetings can label them for you.")
                            .font(.callout).foregroundStyle(Theme.Text.secondary).multilineTextAlignment(.center)
                            .frame(maxWidth: 420)
                    }
                    MockButton(title: "Build Voice Prints", kind: .primary, large: true)
                    Text("About 2 minutes. Everything stays on this Mac.").font(.caption).foregroundStyle(Theme.Text.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .offset(y: -30)
            }
        }
    }
}

// MARK: - Building (skeleton loading)

struct BuildingPeopleScreen: View {
    var body: some View {
        MockWindow(page: .people, peopleBadge: nil) {
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    ColumnTitle(title: "People", icon: "arrow.triangle.2.circlepath")
                    HStack {
                        Text("Building voice prints · 4 of 14").font(.caption).foregroundStyle(Theme.Text.secondary)
                        Spacer()
                    }
                    .padding(.horizontal, 18).padding(.top, 6).padding(.bottom, 10)
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(MockData.people.prefix(4))) { PersonRow(person: $0, selected: false) }
                        PersonRow(person: MockData.person("Samira Chen"), selected: true)
                        ForEach(Array([120.0, 96, 132, 104, 88, 118].enumerated()), id: \.offset) { i, w in
                            SkeletonPersonRow(w: w, shimmer: 0.2 + Double(i) * 0.12).opacity(1 - Double(i) * 0.12)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8)
                }
                .frame(width: 300)
                Rectangle().fill(Theme.Border.control.opacity(0.5)).frame(width: 1)
                VStack(alignment: .leading, spacing: 22) {
                    HStack(spacing: 14) {
                        Avatar(name: "Samira Chen", color: MockData.person("Samira Chen").color, size: 44)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Samira Chen").font(.title.weight(.bold))
                            HStack(spacing: 8) {
                                Spinner()
                                Text("Listening to 4 meetings…").font(.callout).foregroundStyle(Theme.Text.secondary)
                            }
                        }
                        Spacer()
                    }
                    .padding(.top, 2)
                    // Skeleton cards keep the page's final shape while it works.
                    HStack(spacing: 12) {
                        Circle().fill(Color.primary.opacity(0.08)).frame(width: 22, height: 22)
                        VStack(alignment: .leading, spacing: 7) {
                            SkeletonBar(width: 200, height: 11, shimmer: 0.3)
                            SkeletonBar(width: 320, height: 8, shimmer: 0.3)
                        }
                        Spacer()
                        Capsule().fill(Color.primary.opacity(0.08)).frame(width: 32, height: 19)
                    }
                    .padding(14)
                    .groupedCard()
                    VStack(alignment: .leading, spacing: 8) {
                        SkeletonBar(width: 110, height: 11, shimmer: 0.6).padding(.horizontal, 4)
                        VStack(spacing: 0) {
                            ForEach(0..<3, id: \.self) { i in
                                HStack(spacing: 12) {
                                    Circle().fill(Color.primary.opacity(0.08)).frame(width: 26, height: 26)
                                    VStack(alignment: .leading, spacing: 7) {
                                        SkeletonBar(width: [300, 260, 330][i], height: 10, shimmer: 0.4 + Double(i) * 0.15)
                                        SkeletonBar(width: [170, 140, 190][i], height: 7, shimmer: 0.4 + Double(i) * 0.15)
                                    }
                                    Spacer()
                                }
                                .padding(.horizontal, 14).padding(.vertical, 11)
                            }
                        }
                        .groupedCard()
                    }
                    Spacer()
                }
                .padding(.horizontal, 24)
                .padding(.top, 26)
            }
        }
    }
}

// MARK: - Needs more audio

struct ProgressRing: View {
    let value: Double
    let label: String
    var body: some View {
        ZStack {
            Circle().stroke(Color.primary.opacity(0.08), lineWidth: 5)
            Circle().trim(from: 0, to: value).stroke(Theme.Status.warning, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Text(label).font(.system(size: 13, weight: .bold, design: .rounded))
        }
        .frame(width: 46, height: 46)
    }
}

struct NeedsAudioScreen: View {
    var body: some View {
        let hannah = MockData.person("Hannah Cole")
        MockWindow(page: .people, reviewDot: true) {
            HStack(spacing: 0) {
                PeopleListColumn(selectedName: "Hannah Cole", scroll: 352)
                Rectangle().fill(Theme.Border.control.opacity(0.5)).frame(width: 1)
                VStack(spacing: 0) {
                    PersonHeader(person: hannah, meta: "2 meetings · last heard Tuesday, August 25")
                    VStack(alignment: .leading, spacing: 22) {
                        HStack(spacing: 14) {
                            ProgressRing(value: 2.0 / 3.0, label: "2/3")
                            RowLabel(title: "Still learning Hannah’s voice",
                                     detail: "Name her in one more meeting and she’ll start getting suggested. Or let it look for her in past meetings where she’s still “Speaker A”.")
                            Spacer(minLength: 12)
                            MockButton(title: "Find Hannah…")
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .groupedCard()
                        ClipsSection(firstName: "Hannah", clips: Array(MockData.hannahClips.prefix(2)), color: hannah.color,
                                     footer: "Checking clips now means fewer surprises once she’s recognized.")
                        Spacer()
                    }
                    .padding(.horizontal, 24)
                    .padding(.top, 2)
                }
            }
        }
    }
}

// MARK: - Review queue (one question at a time)

struct ReviewQueueScreen: View {
    enum Kind { case samePerson, soundAlike }
    let kind: Kind

    var body: some View {
        MockWindow(page: .people, reviewDot: true) {
            HStack(spacing: 0) {
                PeopleListColumn(selectedName: nil, reviewSelected: true)
                Rectangle().fill(Theme.Border.control.opacity(0.5)).frame(width: 1)
                VStack(spacing: 0) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Review").font(.title.weight(.bold))
                        Spacer()
                        Text(kind == .samePerson ? "1 of 5" : "2 of 5").font(.callout.monospacedDigit()).foregroundStyle(Theme.Text.secondary)
                    }
                    .padding(.horizontal, 24).padding(.top, 26).padding(.bottom, 18)
                    VStack(spacing: 0) {
                        if kind == .samePerson { samePerson } else { soundAlike }
                    }
                    .padding(22)
                    .groupedCard()
                    .padding(.horizontal, 24)
                    HStack {
                        Text(kind == .samePerson ? "Next: Jordan and Owen sound alike" : "Next: a clip labeled Devon Brooks says “I’m Ben Morales”")
                            .font(.callout).foregroundStyle(Theme.Text.secondary)
                        Spacer()
                        Text("Skip").font(.callout).foregroundStyle(Theme.Accent.primary)
                    }
                    .padding(.horizontal, 28).padding(.top, 14)
                    Spacer()
                }
            }
        }
    }

    private func personColumn(_ name: String, _ meta: String, color: Color, seed: Int, playing: Bool) -> some View {
        VStack(spacing: 10) {
            Avatar(name: name, color: color, size: 56)
            VStack(spacing: 2) {
                Text(name).font(.headline)
                Text(meta).font(.caption).foregroundStyle(Theme.Text.secondary)
            }
            HStack(spacing: 8) {
                PlayButton(playing: playing, size: 24, color: color)
                Waveform(seed: seed, bars: 36, progress: playing ? 0.5 : 0, color: color, height: 16).frame(width: 120)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var samePerson: some View {
        VStack(spacing: 20) {
            VStack(spacing: 4) {
                Text("Same person?").font(.title3.weight(.semibold))
                Text("These two names have very similar voices.").font(.callout).foregroundStyle(Theme.Text.secondary)
            }
            HStack(alignment: .top, spacing: 0) {
                personColumn("Devon Brooks", "6 meetings", color: MockData.person("Devon Brooks").color, seed: 13, playing: false)
                Image(systemName: "equal.circle").font(.system(size: 20)).foregroundStyle(Theme.Text.muted).padding(.top, 18)
                personColumn("Devon Weekly", "1 meeting · Aug 18", color: Theme.speakerPalette[5], seed: 19, playing: true)
            }
            HStack(spacing: 10) {
                MockButton(title: "Different People", large: true)
                MockButton(title: "Merge into Devon Brooks", kind: .primary, large: true)
            }
        }
    }

    private var soundAlike: some View {
        VStack(spacing: 20) {
            VStack(spacing: 4) {
                Text("Jordan and Owen sound alike").font(.title3.weight(.semibold))
                Text("When either could be speaking, you’ll get a suggestion rather than an automatic name. Telling a few clips apart sharpens both.")
                    .font(.callout).foregroundStyle(Theme.Text.secondary).multilineTextAlignment(.center).frame(maxWidth: 440)
            }
            HStack(alignment: .top, spacing: 0) {
                personColumn("Jordan Patel", "11 meetings", color: MockData.person("Jordan Patel").color, seed: 41, playing: false)
                Image(systemName: "waveform.path.ecg").font(.system(size: 18)).foregroundStyle(Theme.Text.muted).padding(.top, 18)
                personColumn("Owen Park", "4 meetings", color: MockData.person("Owen Park").color, seed: 53, playing: false)
            }
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    PlayButton(playing: true, size: 24, color: Theme.Text.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("“It’s all about the pacing; batching the retries makes the whole pipeline steadier.”").lineLimit(1)
                        Text("Billing Webhook Reliability · Aug 11").font(.caption).foregroundStyle(Theme.Text.secondary)
                    }
                    Spacer()
                    MockButton(title: "Jordan")
                    MockButton(title: "Owen", kind: .plainAccent)
                }
                .padding(.vertical, 8)
            }
            .padding(.horizontal, 12)
            .background(RoundedRectangle(cornerRadius: Theme.Radius.medium, style: .continuous).fill(Theme.Surface.subtle))
            Text("Whose voice is this? 1 of 4 clips").font(.caption).foregroundStyle(Theme.Text.secondary)
        }
    }
}

/// Drawn stand-in for a small ProgressView.
struct Spinner: View {
    var body: some View {
        ZStack {
            ForEach(0..<8, id: \.self) { i in
                Capsule().fill(Theme.Text.secondary.opacity(0.25 + Double(i) * 0.09))
                    .frame(width: 1.8, height: 4)
                    .offset(y: -4.5)
                    .rotationEffect(.degrees(Double(i) * 45))
            }
        }
        .frame(width: 14, height: 14)
    }
}
