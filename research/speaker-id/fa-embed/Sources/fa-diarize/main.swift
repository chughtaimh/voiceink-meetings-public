// fa-diarize: run FluidAudio's offline diarizer EXACTLY as VoiceInk Meetings does and dump what it computes.
//
//   fa-diarize --wav x.wav --out x.json [--models-dir DIR] [--expose 0|1] [--repeat N] [--compute default|ane]
//
// Mirrors Sources/VoiceInkMeetings/Pipeline.swift (read-only reference, rev at time of writing):
//   manager = OfflineDiarizerManager(config: .default); try await manager.prepareModels(); manager.process(url)
//   i.e. default config, default compute units (.all for segmentation/embedding/PLDA, FBank pinned to CPU by
//   FluidAudio), input = the track file URL. The app's GPU-timeout retry uses .cpuAndNeuralEngine: --compute ane.
// Differences from the app: models come from --models-dir (a copy of the app's cache, same revision) instead of
// ~/Library/Application Support/FluidAudio/Models; input is a decoded 16 kHz mono WAV of the track rather than
// the 48 kHz CAF itself; --expose 1 sets config.exposeChunkEmbeddings = true (the app leaves it false).
// Timing: model load is reported separately; each repeat calls process(url) on the same manager (repeat 1 is
// the cold call after load, later ones are warm), as the app reuses its cached manager across tracks/meetings.
import AVFoundation
import CoreML
import FluidAudio
import Foundation

func fail(_ msg: String) -> Never {
    FileHandle.standardError.write((msg + "\n").data(using: .utf8)!)
    exit(2)
}
var args = [String: String]()
var it = CommandLine.arguments.dropFirst().makeIterator()
while let k = it.next() {
    guard k.hasPrefix("--"), let v = it.next() else { fail("bad args near \(k)") }
    args[String(k.dropFirst(2))] = v
}
guard let wav = args["wav"], let outPath = args["out"] else {
    fail("usage: fa-diarize --wav x.wav --out x.json [--models-dir D] [--expose 0|1] [--repeat N] [--compute default|ane]")
}
let modelsDir = URL(fileURLWithPath: args["models-dir"] ?? "./models", isDirectory: true)
let expose = (args["expose"] ?? "1") == "1"
let repeats = max(1, Int(args["repeat"] ?? "1") ?? 1)
let computeAne = (args["compute"] ?? "default") == "ane"

func now() -> Double { Date().timeIntervalSince1970 }
func peakRSSMB() -> Double {
    var ru = rusage()
    getrusage(RUSAGE_SELF, &ru)
    return Double(ru.ru_maxrss) / 1e6  // bytes on macOS
}

var config = OfflineDiarizerConfig.default
config.exposeChunkEmbeddings = expose

func makeManager(ane: Bool) async throws -> OfflineDiarizerManager {
    let m = OfflineDiarizerManager(config: config)
    if ane {
        let c = MLModelConfiguration()
        c.computeUnits = .cpuAndNeuralEngine
        try await m.prepareModels(directory: modelsDir, configuration: c)
    } else {
        try await m.prepareModels(directory: modelsDir)
    }
    return m
}

let t0 = now()
var manager = try await makeManager(ane: computeAne)
let loadS = now() - t0
let rssAfterLoad = peakRSSMB()

var runs: [[String: Any]] = []
var last: DiarizationResult?
var usingAne = computeAne
for r in 0..<repeats {
    let t = now()
    var retried = false
    var retryError = ""
    let result: DiarizationResult
    do {
        result = try await manager.process(URL(fileURLWithPath: wav))
    } catch {
        // Same as Pipeline.diarize: the segmentation model can time out on a busy GPU
        // (kIOGPUCommandBufferCallbackErrorTimeout); retry once with fresh models on CPU + Neural Engine.
        retried = true
        retryError = String(describing: error)
        try await Task.sleep(for: .seconds(2))
        manager = try await makeManager(ane: true)
        usingAne = true
        result = try await manager.process(URL(fileURLWithPath: wav))
    }
    let wall = now() - t
    var row: [String: Any] = ["repeat": r, "process_wall_s": wall, "peak_rss_mb_so_far": peakRSSMB(),
                              "retried_on_cpu_ane": retried, "compute_after": usingAne ? "cpuAndNeuralEngine" : "default"]
    if retried { row["first_error"] = String(retryError.prefix(300)) }
    if let tm = result.timings {
        row["timings"] = [
            "audio_loading_s": tm.audioLoadingSeconds, "segmentation_s": tm.segmentationSeconds,
            "embedding_extraction_s": tm.embeddingExtractionSeconds, "clustering_s": tm.speakerClusteringSeconds,
            "post_processing_s": tm.postProcessingSeconds, "total_inference_s": tm.totalInferenceSeconds,
            "total_processing_s": tm.totalProcessingSeconds,
        ]
    }
    runs.append(row)
    last = result
}
guard let res = last else { fail("no result") }

let audioSeconds: Double = {
    guard let f = try? AVAudioFile(forReading: URL(fileURLWithPath: wav)) else { return 0 }
    return Double(f.length) / f.fileFormat.sampleRate
}()

var out: [String: Any] = [
    "wav": wav, "expose_chunk_embeddings": expose, "compute": computeAne ? "cpuAndNeuralEngine" : "default(.all; FBank cpu)",
    "load_s": loadS, "rss_after_load_mb": rssAfterLoad, "runs": runs, "peak_rss_mb": peakRSSMB(),
    "audio_s": audioSeconds,
    "segments": res.segments.map { s -> [String: Any] in
        ["speakerId": s.speakerId, "start": Double(s.startTimeSeconds), "end": Double(s.endTimeSeconds),
         "quality": Double(s.qualityScore), "embedding": s.embedding.map { Double($0) }]
    },
    "speakerDatabase": (res.speakerDatabase ?? [:]).mapValues { $0.map { Double($0) } },
]
if let ce = res.chunkEmbeddings {
    out["chunkEmbeddings"] = ce.map { c -> [String: Any] in
        ["speakerId": c.speakerId, "chunkIndex": c.chunkIndex, "speakerIndex": c.speakerIndex,
         "start": c.startTimeSeconds, "end": c.endTimeSeconds,
         "embedding256": c.embedding256.map { Double($0) }, "rho128": c.rho128]
    }
}
let data = try JSONSerialization.data(withJSONObject: out, options: [.sortedKeys])
try data.write(to: URL(fileURLWithPath: outPath))
var summary = out
summary.removeValue(forKey: "segments"); summary.removeValue(forKey: "speakerDatabase"); summary.removeValue(forKey: "chunkEmbeddings")
summary["n_segments"] = res.segments.count
summary["n_speakers"] = res.speakerDatabase?.count ?? Set(res.segments.map(\.speakerId)).count
summary["n_chunk_embeddings"] = res.chunkEmbeddings?.count ?? 0
print(String(data: try JSONSerialization.data(withJSONObject: summary, options: [.sortedKeys]), encoding: .utf8)!)
