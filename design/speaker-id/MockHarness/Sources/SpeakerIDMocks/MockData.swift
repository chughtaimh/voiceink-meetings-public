import SwiftUI

// Illustrative fictional content for the mocks. People, quotes, meeting counts,
// and confidence percentages are fictional sample data.

enum Readiness {
    case me, ready, suggest, needsAudio

    var title: String {
        switch self {
        case .me: return "You"
        case .ready: return "Auto-label ready"
        case .suggest: return "Suggest only"
        case .needsAudio: return "Needs more audio"
        }
    }
    var color: Color {
        switch self {
        case .me: return Theme.Accent.primary
        case .ready: return Theme.Status.positive
        case .suggest: return Color(nsColor: .systemBlue)
        case .needsAudio: return Theme.Status.warning
        }
    }
    var icon: String {
        switch self {
        case .me: return "mic.fill"
        case .ready: return "checkmark.seal.fill"
        case .suggest: return "questionmark.bubble.fill"
        case .needsAudio: return "waveform.badge.plus"
        }
    }
}

struct Person: Identifiable {
    let id = UUID()
    let name: String
    let meetings: Int
    let minutes: Int
    let lastHeard: String
    let readiness: Readiness
    let confidence: Double? // tested precision, 0...1
    var approved: Bool
    let color: Color
    var note: String? = nil
}

struct Clip: Identifiable {
    enum Verdict { case none, yes, no }
    let id = UUID()
    let quote: String
    let meeting: String
    let date: String
    let length: String
    let source: String
    var verdict: Verdict = .none
    var playing: Double? = nil // playback progress
    let seed: Int
}

enum MockData {
    static let p = Theme.speakerPalette

    static let people: [Person] = [
        Person(name: "Alex Rivera", meetings: 70, minutes: 1042, lastHeard: "Today", readiness: .me, confidence: 0.999, approved: true, color: Theme.Accent.primary,
               note: "Identified from your microphone"),
        Person(name: "Maya Lin", meetings: 7, minutes: 148, lastHeard: "Dec 11", readiness: .ready, confidence: 0.998, approved: true, color: p[0]),
        Person(name: "Jordan Patel", meetings: 11, minutes: 147, lastHeard: "Dec 10", readiness: .ready, confidence: 0.997, approved: true, color: p[1]),
        Person(name: "Devon Brooks", meetings: 6, minutes: 76, lastHeard: "Dec 10", readiness: .ready, confidence: 0.996, approved: false, color: p[2]),
        Person(name: "Samira Chen", meetings: 4, minutes: 67, lastHeard: "Aug 25", readiness: .suggest, confidence: 0.981, approved: false, color: p[3]),
        Person(name: "Marcus Webb", meetings: 3, minutes: 60, lastHeard: "Dec 10", readiness: .suggest, confidence: 0.984, approved: false, color: p[4]),
        Person(name: "Elena Novak", meetings: 8, minutes: 52, lastHeard: "Aug 14", readiness: .suggest, confidence: 0.972, approved: false, color: p[5]),
        Person(name: "Owen Park", meetings: 4, minutes: 44, lastHeard: "Aug 11", readiness: .suggest, confidence: 0.962, approved: false, color: p[6]),
        Person(name: "Priya Nair", meetings: 2, minutes: 37, lastHeard: "Oct 7", readiness: .needsAudio, confidence: nil, approved: false, color: p[7]),
        Person(name: "Nadia Okafor", meetings: 2, minutes: 36, lastHeard: "Dec 10", readiness: .needsAudio, confidence: nil, approved: false, color: p[8]),
        Person(name: "Hannah Cole", meetings: 2, minutes: 17, lastHeard: "Aug 25", readiness: .needsAudio, confidence: nil, approved: false, color: p[9]),
        Person(name: "Toby Grant", meetings: 2, minutes: 17, lastHeard: "Dec 11", readiness: .needsAudio, confidence: nil, approved: false, color: p[0]),
        Person(name: "Claire Ortiz", meetings: 2, minutes: 11, lastHeard: "Dec 11", readiness: .needsAudio, confidence: nil, approved: false, color: p[1]),
        Person(name: "Ben Morales", meetings: 2, minutes: 9, lastHeard: "Oct 5", readiness: .needsAudio, confidence: nil, approved: false, color: p[2]),
    ]

    static func person(_ name: String) -> Person { people.first { $0.name == name }! }

    static let mayaClips: [Clip] = [
        Clip(quote: "Are we seeing the latency spike only on cold cache lookups or across all search shards?",
             meeting: "Weekly Design Critique", date: "Aug 26", length: "0:07", source: "Meeting Scribe", verdict: .yes, seed: 3),
        Clip(quote: "Right, so the webhook payload needs to include the workspace ID before we can route retries.",
             meeting: "Billing Webhook Reliability", date: "Sep 15", length: "0:06", source: "Meeting Scribe", playing: 0.42, seed: 11),
        Clip(quote: "There's a bit of cleanup left on the migration script, so let's sync again on Friday.",
             meeting: "1:1 Maya + Alex", date: "Dec 9", length: "0:05", source: "VoiceInk import", seed: 23),
        Clip(quote: "Both of those edge cases happen during initial sync, right after a user signs back in.",
             meeting: "Mobile Offline Sync Architecture", date: "Sep 22", length: "0:05", source: "Meeting Scribe", verdict: .yes, seed: 31),
        Clip(quote: "Packed afternoon today—back-to-back reviews, so I'll push the notes right after this call.",
             meeting: "Onboarding Flow Walkthrough", date: "Aug 4", length: "0:06", source: "Meeting Scribe", seed: 47),
    ]

    static let hannahClips: [Clip] = [
        Clip(quote: "Does the offline queue replay edits in timestamp order, or do we merge conflicts on the server?",
             meeting: "Mobile Offline Sync Architecture", date: "Aug 25", length: "0:05", source: "Meeting Scribe", verdict: .yes, seed: 5),
        Clip(quote: "The onboarding checklist shows up in three places, so we should unify the empty state first.",
             meeting: "Onboarding Flow Walkthrough", date: "Jul 28", length: "0:06", source: "Meeting Scribe", seed: 17),
        Clip(quote: "Will this schema change require a backfill for older workspaces, or only new projects?",
             meeting: "Search Index Migration & API Planning", date: "Aug 25", length: "0:06", source: "Meeting Scribe", seed: 29),
    ]

    struct Source: Identifiable {
        let id = UUID()
        let meeting: String
        let date: String
        let minutes: Int
        let source: String
        var included = true
        var reason: String? = nil
    }

    static let mayaSources: [Source] = [
        Source(meeting: "2026-12-11 Claire + Maya + Alex Roadmap Sync", date: "Dec 11", minutes: 0, source: "VoiceInk · mic", included: false,
               reason: "Skipped: call echo on your mic"),
        Source(meeting: "1:1 Maya + Alex", date: "Dec 9", minutes: 15, source: "VoiceInk import"),
        Source(meeting: "Release 2.4 Launch Readiness", date: "Sep 22", minutes: 8, source: "Meeting Scribe"),
        Source(meeting: "Search Index Migration & API Planning", date: "Sep 15", minutes: 29, source: "Meeting Scribe"),
        Source(meeting: "Q2 Roadmap Review", date: "Sep 3", minutes: 38, source: "Meeting Scribe"),
        Source(meeting: "Weekly Design Critique", date: "Aug 26", minutes: 18, source: "Meeting Scribe"),
        Source(meeting: "Onboarding Flow Walkthrough", date: "Aug 4", minutes: 26, source: "Meeting Scribe"),
        Source(meeting: "Mobile Offline Sync Architecture", date: "Jul 29", minutes: 14, source: "Meeting Scribe"),
    ]

    static let todayMeetings: [MockMeeting] = [
        MockMeeting(title: "Search Index Migration & API Planning", time: "10:03 AM", duration: "27 min", speakers: "Me, Maya Lin, Samira Chen? +1"),
        MockMeeting(title: "Mobile Offline Sync Architecture", time: "8:04 AM", duration: "28 min", speakers: "Me, Speaker 1, Speaker 2"),
    ]
    static let fridayMeetings: [MockMeeting] = [
        MockMeeting(title: "2026-12-11 Claire + Maya + Alex Roadmap Sync", time: "2:03 PM", duration: "36 min", speakers: "Maya Lin, Alex Rivera, Claire Ortiz"),
        MockMeeting(title: "Q2 Roadmap Review", time: "1:02 PM", duration: "27 min", speakers: "Speaker 1, Me, Room 1 +1"),
        MockMeeting(title: "Billing Webhook Reliability", time: "12:42 PM", duration: "4 min", speakers: "Room 1, Speaker 1, Me"),
        MockMeeting(title: "Release 2.4 Launch Readiness", time: "11:48 AM", duration: "12 min", speakers: "Speaker 1, Speaker 2, Speaker 3 +5"),
        MockMeeting(title: "2026-12-11 Onboarding Flow Walkthrough", time: "10:34 AM", duration: "1 h 13 min", speakers: "Devon Brooks, Elena Novak, Owen…"),
        MockMeeting(title: "Customer Support Triage", time: "10:00 AM", duration: "11 min", speakers: "Me, Speaker 1, Room 1"),
        MockMeeting(title: "2026-12-11 Toby + Alex", time: "9:03 AM", duration: "18 min", speakers: "Toby Grant, Alex Rivera"),
    ]
}
