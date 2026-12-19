import Accelerate
import Foundation

// Speaker ID: recognise people the user has named before, from the voice
// vectors FluidAudio's diarizer already computes (docs/SPEAKER_ID_RESEARCH.md).
// Everything here stays on this Mac, in Application Support. Voice vectors
// never go into the meetings library.

// MARK: - Config

/// Model, thresholds and readiness rules. Defaults are the research operating
/// point for the inline path (FluidAudio WeSpeaker ResNet34 cluster vectors
/// from `DiarizationResult.speakerDatabase`, centroid cosine). A
/// `config.json` in the Speaker ID folder overrides any key.
struct SpeakerIDConfig: Codable, Sendable, Equatable {
    var model = "fluidaudio-wespeaker-r34-c256"
    /// Auto: cosine >= tau and lead over the second-best person >= delta.
    var tau: Float = 0.6975
    var delta: Float = 0.2385
    /// Suggest: cosine >= suggestTau, or calibrated P(correct) >= suggestP.
    var suggestTau: Float = 0.7037
    var suggestP: Double = 0.80
    /// "Ready" (the app's recommendation to name someone automatically): a
    /// perfect record across at least this many meetings. Any wrong tag or
    /// "Not them" restarts the count.
    var readyMeetings = 10
    var minSpeechS: Double = 0
    /// Enrolled (suggestable): at least this many meetings and seconds of named speech.
    var enrolMeetings = 3
    var enrolSeconds: Double = 300
    /// Cluster -> transcript label mapping.
    var purity: Double = 0.8
    var minOverlapS: Double = 3
    /// A mic cluster that overlaps call-track speech this much is loudspeaker echo.
    var echoShare: Double = 0.5
    /// A prototype this far below its own voice print is flagged as a probable wrong label.
    var wrongClipCosine: Float = 0.35

    init() {}

    init(from decoder: Decoder) throws {
        // Every key optional: a partial config.json overrides only what it names.
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = SpeakerIDConfig()
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? d.model
        tau = try c.decodeIfPresent(Float.self, forKey: .tau) ?? d.tau
        delta = try c.decodeIfPresent(Float.self, forKey: .delta) ?? d.delta
        suggestTau = try c.decodeIfPresent(Float.self, forKey: .suggestTau) ?? d.suggestTau
        suggestP = try c.decodeIfPresent(Double.self, forKey: .suggestP) ?? d.suggestP
        readyMeetings = try c.decodeIfPresent(Int.self, forKey: .readyMeetings) ?? d.readyMeetings
        minSpeechS = try c.decodeIfPresent(Double.self, forKey: .minSpeechS) ?? d.minSpeechS
        enrolMeetings = try c.decodeIfPresent(Int.self, forKey: .enrolMeetings) ?? d.enrolMeetings
        enrolSeconds = try c.decodeIfPresent(Double.self, forKey: .enrolSeconds) ?? d.enrolSeconds
        purity = try c.decodeIfPresent(Double.self, forKey: .purity) ?? d.purity
        minOverlapS = try c.decodeIfPresent(Double.self, forKey: .minOverlapS) ?? d.minOverlapS
        echoShare = try c.decodeIfPresent(Double.self, forKey: .echoShare) ?? d.echoShare
        wrongClipCosine = try c.decodeIfPresent(Float.self, forKey: .wrongClipCosine) ?? d.wrongClipCosine
    }

    static func load(from dir: URL) -> SpeakerIDConfig {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("config.json")),
              let c = try? JSONDecoder().decode(SpeakerIDConfig.self, from: data)
        else { return SpeakerIDConfig() }
        return c
    }
}

/// Settings › Speaker ID › Name automatically.
enum AutoNamePolicy: String, CaseIterable, Identifiable, Codable, Sendable {
    case approved, anyoneReady, none
    var id: String { rawValue }
    var title: String {
        switch self {
        case .approved: return "People I approve"
        case .anyoneReady: return "Anyone who’s ready"
        case .none: return "No one, just suggest"
        }
    }
    var detail: String {
        switch self {
        case .approved: return "You switch it on per person"
        case .anyoneReady: return "Everyone with a perfect record"
        case .none: return "You confirm every name"
        }
    }
}

enum SpeakerIDSettings {
    static var enabled: Bool { UserDefaults.standard.object(forKey: "speakerIDEnabled") as? Bool ?? true }
    static var policy: AutoNamePolicy {
        AutoNamePolicy(rawValue: UserDefaults.standard.string(forKey: "speakerIDPolicy") ?? "") ?? .approved
    }
    static var askAfterMeeting: Bool { UserDefaults.standard.object(forKey: "speakerIDAsk") as? Bool ?? true }
}

// MARK: - Math

enum VoiceMath {
    static func dot(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var r: Float = 0
        vDSP_dotpr(a, 1, b, 1, &r, vDSP_Length(a.count))
        return r
    }

    static func normalized(_ v: [Float]) -> [Float] {
        let n = sqrt(dot(v, v))
        guard n > 1e-12, n.isFinite else { return v }
        return v.map { $0 / n }
    }

    /// Normalised mean of normalised vectors (the research's "m256" and centroid rule).
    static func centroid(_ vs: [[Float]]) -> [Float]? {
        guard let first = vs.first else { return nil }
        var sum = [Float](repeating: 0, count: first.count)
        for v in vs where v.count == sum.count {
            let u = normalized(v)
            vDSP_vadd(sum, 1, u, 1, &sum, 1, vDSP_Length(sum.count))
        }
        return normalized(sum)
    }
}

// MARK: - Voices of one meeting (cache)

/// One diarizer cluster: its inline voice vector and where it speaks, in
/// meeting time. Kept in Application Support only.
struct VoiceCluster: Codable, Sendable, Hashable {
    var track: String  // "mic", "system" or "mix"
    var id: String  // diarizer speaker id ("S1", ...)
    var vector: [Float]
    var speechS: Double
    /// Flat [start, end, start, end, ...] in meeting time.
    var spans: [Float]
    /// Transcript label this cluster became ("A", "B", ...), when known.
    var label: String?
    var echo: Bool = false

    var key: String { "\(track):\(id)" }
    var segments: [(Double, Double)] {
        stride(from: 0, to: spans.count - 1, by: 2).map { (Double(spans[$0]), Double(spans[$0 + 1])) }
    }
}

struct MeetingVoices: Codable, Sendable {
    var meetingID: String
    var folderName: String
    var title: String
    var date: Date
    var duration: Double
    var clusters: [VoiceCluster]
    var model: String
    var diarizeSeconds: Double?
}

// MARK: - People and voice prints

struct SpeakerPerson: Codable, Identifiable, Hashable, Sendable {
    var id: UUID
    var name: String
    var aliases: [String] = []
    var isMe = false
    /// Approved for automatic naming (Settings: "People I approve").
    var autoLabel = false
    var colorIndex = 0
    var createdAt = Date()

    var firstName: String { name.split(separator: " ").first.map(String.init) ?? name }
}

/// One (meeting, cluster) the user named or confirmed: a building block of a
/// person's voice print, and a clip source.
struct VoicePrototype: Codable, Identifiable, Hashable, Sendable {
    var id: UUID
    var personID: UUID
    var meetingID: String
    /// Duplicate imports of one meeting share a group; counts and testing treat them as one meeting.
    var group: String
    var folderName: String
    var meetingTitle: String
    var meetingDate: Date
    var track: String
    var cluster: String
    var label: String
    var vector: [Float]
    var speechS: Double
    /// "typed" (a name the user typed in a transcript) or "confirmed" (a suggestion they accepted).
    var source: String
    var excluded = false
    var excludeReason: String?
    var pinned = false
    /// Candidate clip spans (meeting time) where this cluster speaks alone.
    var clips: [ClipRef] = []
}

struct ClipRef: Codable, Hashable, Sendable {
    var start: Double
    var end: Double
    var quote: String
}

/// "This cluster is not that person": never suggest it again, and a wrong
/// answer for that person's tested precision.
struct VoiceNegative: Codable, Hashable, Sendable {
    var meetingID: String
    var label: String
    var personID: UUID
    var vector: [Float]?
    var date: Date
}

// MARK: - Per-meeting decisions

enum LabelKind: String, Codable, Sendable {
    case me  // the microphone owner, identified by voice
    case auto  // named automatically
    case suggested  // waits for the user
    case confirmed  // the user accepted a suggestion
    case rejected  // the user said no
    case unknown  // no match: a new voice
}

struct LabelDecision: Codable, Hashable, Sendable {
    var label: String
    var track: String
    var cluster: String
    /// The name the label had before Speaker ID touched it ("Room 2").
    var original: String
    var kind: LabelKind
    var personID: UUID?
    var personName: String?
    var score: Float = 0
    var margin: Float = 0
    var p: Double = 0
    var speechS: Double = 0
}

struct MeetingSpeakerState: Codable, Sendable {
    var meetingID: String
    var folderName: String
    var title: String
    var date: Date
    var labels: [String: LabelDecision]
    /// The after-meeting sheet still has something to ask.
    var reviewPending: Bool
    /// "new" (decided while transcribing) or "scan" (past-meeting suggestions).
    var source: String

    var pending: [LabelDecision] {
        labels.values.filter { $0.kind == .suggested }.sorted { $0.label < $1.label }
    }
}

// MARK: - Testing results

/// How a person fared when each past meeting was tested against voice
/// prints built only from earlier meetings.
struct PersonStats: Codable, Hashable, Sendable {
    var autoRight = 0
    var autoWrong = 0
    var suggestRight = 0
    var suggestWrong = 0
    /// Clusters of theirs that were tested at all.
    var tested = 0
    /// Of those, how often their name was the top guess.
    var topRight = 0
    var bestScore: Float = 0
    /// Meetings where they were tagged (named or suggested) correctly.
    var rightMeetings = 0
    /// Tags of their name that were wrong, plus every "Not them".
    var wrongTags = 0
    /// Correct meetings since the last mistake: "Ready" at config.readyMeetings.
    var streak = 0
    var lastMistake: Date?
}

struct Calibration: Codable, Hashable, Sendable {
    var w0: Double
    var wScore: Double
    var wMargin: Double
    var trials: Int

    /// Before any testing: a steep logistic centred near the auto threshold.
    static let fallback = Calibration(w0: -12, wScore: 14, wMargin: 8, trials: 0)

    func p(score: Float, margin: Float) -> Double {
        let z = w0 + wScore * Double(score) + wMargin * Double(min(margin, 0.5))
        return 1 / (1 + exp(-z))
    }
}

enum Readiness: String, Codable, Sendable {
    case ready  // may be named automatically
    case suggest  // enrolled, below the bar: suggestions only
    case learning  // not enough named audio yet
}

// MARK: - Review queue

enum ReviewKind: String, Codable, Sendable { case samePerson, soundAlike, wrongClip, pastMeeting }

struct ReviewItem: Identifiable, Hashable, Sendable {
    var id: String
    var kind: ReviewKind
    var personA: UUID?
    var personB: UUID?
    var prototypeID: UUID?
    var meetingID: String?
    var label: String?
    var similarity: Float = 0
}
