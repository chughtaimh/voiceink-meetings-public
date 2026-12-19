import Foundation

/// Speaker ID inside transcription: decides each label of a new meeting from
/// the voice vectors the diarizer already produced, before the transcript is
/// written, so automatic names land in the first save. Pure arithmetic on a
/// few vectors: it adds no measurable time.
struct SpeakerIDMatch {
    var decisions: [LabelDecision] = []
    var voices: [VoiceCluster] = []
    var model: String

    var provenance: JSON? {
        decisions.isEmpty ? nil : SpeakerIDStore.provenance(decisions.sorted { $0.label < $1.label }, model: model)
    }

    static func run(_ result: inout PipelineResult, meetingID: String) -> SpeakerIDMatch {
        let t = Date()
        let snap = SpeakerIDEngine.snapshot
        var out = SpeakerIDMatch(voices: result.voiceClusters, model: snap.config.model)
        guard snap.isUsable, !result.voiceClusters.isEmpty else { return out }
        let names = Dictionary(result.speakers.map { ($0.label, $0.name) }, uniquingKeysWith: { a, _ in a })
        out.decisions = SpeakerIDEngine.decide(
            clusters: result.voiceClusters, names: names, meetingID: meetingID, in: snap,
            allowAuto: true, meLabel: result.labelFor[Pipeline.micSpeaker], meByVoice: result.meByVoice)
        for d in out.decisions where d.kind == .auto {
            guard let name = d.personName, let i = result.speakers.firstIndex(where: { $0.label == d.label }) else { continue }
            result.speakers[i].name = name
        }
        result.timings["speaker_id_s"] = Date().timeIntervalSince(t)
        return out
    }

    /// Keeps the meeting's voice vectors (Application Support only) and hands
    /// the decisions to the app, after the transcript is on disk.
    func save(folder: URL, info: RecordingInfo, title: String, duration: Double) {
        guard !voices.isEmpty else { return }
        let v = MeetingVoices(
            meetingID: info.id, folderName: folder.lastPathComponent, title: title, date: info.createdAt,
            duration: duration, clusters: voices, model: model, diarizeSeconds: nil)
        try? VoicePrintData.saveVoices(v)
        let ds = decisions
        Task { @MainActor in SpeakerIDStore.shared.recordNewMeeting(voices: v, decisions: ds) }
    }
}
