// fa-embed: one embedding per [start_s, end_s] span of a 16 kHz mono WAV, using FluidAudio models.
//
//   fa-embed --model wespeaker|campplus --wav in.wav --segments segs.json --out out.npy
//            [--models-dir DIR] [--compute all|cpu|gpu|ane] [--max-chunk-s 10] [--min-tile-s 0]
//
// wespeaker: OfflineDiarizerManager.embedSpans (the app's offline-diarizer embedder, pyannote
//   community-1 WeSpeaker ResNet34, 256-d raw, pre-PLDA). FluidAudio itself repeats ("tiles") each
//   span to fill the 10 s window with an all-ones frame mask, and splits spans > 10 s into the fewest
//   equal pieces <= 10 s, averaging raw piece embeddings. --max-chunk-s / --min-tile-s are ignored.
// campplus: CampPlusEmbedder (3D-Speaker CAM++, 192-d, L2-normalised per piece), dynamic length.
//   Spans > --max-chunk-s are split into equal pieces and the piece embeddings averaged; spans
//   shorter than --min-tile-s are tiled up to it (0 = embed as is; Kaldi fbank needs >= 400 samples).
// Output: float32 .npy [N, D], rows in input order; a row of NaN when a span could not be embedded.
// Timing / status JSON goes to stdout on the last line.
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
guard let modelName = args["model"], let wavPath = args["wav"], let segPath = args["segments"],
    let outPath = args["out"]
else { fail("usage: fa-embed --model wespeaker|campplus --wav W --segments S --out O.npy [--models-dir D]") }
let modelsDir = URL(fileURLWithPath: args["models-dir"] ?? "./models", isDirectory: true)
let maxChunkS = Double(args["max-chunk-s"] ?? "10") ?? 10
let minTileS = Double(args["min-tile-s"] ?? "0") ?? 0
let compute: MLComputeUnits = {
    switch args["compute"] ?? "all" {
    case "cpu": return .cpuOnly
    case "gpu": return .cpuAndGPU
    case "ane": return .cpuAndNeuralEngine
    default: return .all
    }
}()

// Segments: JSON array of [start, end] (or objects with "start"/"end").
let segData = try Data(contentsOf: URL(fileURLWithPath: segPath))
let segJSON = try JSONSerialization.jsonObject(with: segData)
var spans: [(Double, Double)] = []
if let arr = segJSON as? [Any] {
    for item in arr {
        if let pair = item as? [Double], pair.count >= 2 { spans.append((pair[0], pair[1])) }
        else if let pair = item as? [NSNumber], pair.count >= 2 { spans.append((pair[0].doubleValue, pair[1].doubleValue)) }
        else if let obj = item as? [String: Any], let s = (obj["start"] as? NSNumber)?.doubleValue,
            let e = (obj["end"] as? NSNumber)?.doubleValue { spans.append((s, e)) }
        else { fail("unparseable segment \(item)") }
    }
} else { fail("segments must be a JSON array") }

func writeNpy(_ rows: [[Float]], dim: Int, to path: String) throws {
    var header = "{'descr': '<f4', 'fortran_order': False, 'shape': (\(rows.count), \(dim)), }"
    let total = 10 + header.utf8.count + 1
    header += String(repeating: " ", count: (64 - total % 64) % 64) + "\n"
    var data = Data([0x93]) + "NUMPY".data(using: .ascii)! + Data([1, 0])
    var hlen = UInt16(header.utf8.count).littleEndian
    data.append(Data(bytes: &hlen, count: 2))
    data.append(header.data(using: .ascii)!)
    for r in rows {
        let row = r.count == dim ? r : [Float](repeating: .nan, count: dim)
        row.withUnsafeBufferPointer { data.append(Data(buffer: $0)) }
    }
    try data.write(to: URL(fileURLWithPath: path))
}

func now() -> Double { Date().timeIntervalSince1970 }

let t0 = now()
let audio = try AudioConverter(sampleRate: 16_000).resampleAudioFile(URL(fileURLWithPath: wavPath))
let tDecode = now() - t0
let sr = 16_000.0
let audioSeconds = Double(audio.count) / sr

var rows: [[Float]] = []
var dim = 0
var tLoad = 0.0
var tEmbed = 0.0
var failed = 0

switch modelName {
case "wespeaker", "wespeaker-plda":
    let t1 = now()
    let cfg = MLModelConfiguration()
    cfg.computeUnits = compute
    let models = try await OfflineDiarizerModels.load(from: modelsDir, configuration: cfg)
    let manager = OfflineDiarizerManager(config: .default)
    manager.initialize(models: models)
    tLoad = now() - t1
    let source = ArrayAudioSampleSource(samples: audio)
    // embedSpans throws for the whole call on one bad span, so drop spans it would reject.
    var okIdx: [Int] = []
    var okSpans: [Range<TimeInterval>] = []
    for (i, (s, e)) in spans.enumerated() {
        let a = Int((max(s, 0) * sr).rounded()), b = Int((min(e, audioSeconds) * sr).rounded())
        if s.isFinite, e.isFinite, b > a, s < audioSeconds { okIdx.append(i); okSpans.append(s..<e) }
    }
    let t2 = now()
    let embs = try await manager.embedSpans(audioSource: source, spans: okSpans)
    var outEmbs = embs
    if modelName == "wespeaker-plda" {
        // The diarizer's own scoring space: x-vector transform + PLDA -> 128-d rho (VBx input).
        let plda = PLDATransform(pldaRhoModel: models.pldaRhoModel, psi: models.pldaPsi)
        outEmbs = try await plda.transform(embs).map { $0.map(Float.init) }
    }
    tEmbed = now() - t2
    dim = outEmbs.first?.count ?? (modelName == "wespeaker" ? 256 : 128)
    rows = [[Float]](repeating: [], count: spans.count)
    for (j, i) in okIdx.enumerated() { rows[i] = outEmbs[j] }
    failed = spans.count - okIdx.count
case "campplus":
    let t1 = now()
    let dir = modelsDir.appendingPathComponent(Repo.campPlus.folderName, isDirectory: true)
    if !CampPlusModels.modelsExist(at: dir) { try await ModelHub.download(.campPlus, to: modelsDir) }
    let embedder = CampPlusEmbedder(models: try CampPlusModels.load(from: dir))
    tLoad = now() - t1
    dim = CampPlusEmbedder.embeddingDim
    let t2 = now()
    for (s, e) in spans {
        let a = Int((max(s, 0) * sr).rounded()), b = min(Int((e * sr).rounded()), audio.count)
        guard s.isFinite, e.isFinite, b - a >= 400 else { rows.append([]); failed += 1; continue }
        let n = b - a
        let window = max(1, Int(maxChunkS * sr))
        let count = maxChunkS > 0 ? (n + window - 1) / window : 1
        var sum = [Float](repeating: 0, count: dim)
        do {
            for p in 0..<count {
                var piece = Array(audio[(a + n * p / count)..<(a + n * (p + 1) / count)])
                let minLen = Int(minTileS * sr)
                if piece.count < minLen, !piece.isEmpty {
                    var t = [Float](); t.reserveCapacity(minLen)
                    while t.count < minLen { t.append(contentsOf: piece.prefix(minLen - t.count)) }
                    piece = t
                }
                let v = try await embedder.embed(audio: piece)
                for k in 0..<dim { sum[k] += v[k] / Float(count) }
            }
            rows.append(sum)
        } catch {
            rows.append([]); failed += 1
        }
    }
    tEmbed = now() - t2
default:
    fail("unknown model \(modelName)")
}

try writeNpy(rows, dim: dim, to: outPath)
let speech = spans.reduce(0.0) { $0 + max(0, min($1.1, audioSeconds) - max($1.0, 0)) }
let report: [String: Any] = [
    "model": modelName, "n": spans.count, "failed": failed, "dim": dim,
    "audio_s": audioSeconds, "speech_s": speech,
    "decode_s": tDecode, "load_s": tLoad, "embed_s": tEmbed,
    "ms_per_min_speech": speech > 0 ? tEmbed * 1000 / (speech / 60) : 0,
]
let json = try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys])
print(String(data: json, encoding: .utf8)!)
