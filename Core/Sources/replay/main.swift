// Plays a WAV through the real pipeline at real speed and reports latency.
// replay <silero.mlmodelc> <live model dir> <final model dir> <wav> [interval]
import AVFoundation
import InterjectCore

let a = CommandLine.arguments
let live = try CohereEngine(folder: URL(fileURLWithPath: a[2]))
let final = a[3] == a[2] ? live : try CohereEngine(folder: URL(fileURLWithPath: a[3]))
final class Timed: SpeechEngine {
    let e: SpeechEngine; var ms: [Double] = []
    init(_ e: SpeechEngine) { self.e = e }
    func transcribe(_ s: [Float]) throws -> String { let t = Date(); defer { ms.append(-t.timeIntervalSinceNow * 1000) }; return try e.transcribe(s) }
}
let tl = Timed(live), tf = final === live ? tl : Timed(final)
let f = try AVAudioFile(forReading: URL(fileURLWithPath: a[4]), commonFormat: .pcmFormatFloat32, interleaved: false)
let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length))!
try f.read(into: b)
let pcm = Array(UnsafeBufferPointer(start: b.floatChannelData![0], count: Int(b.frameLength)))
var opt = LiveSession.Options(); if a.count > 5 { opt.interval = Double(a[5])! }
var doc = TranscriptDocument(); let t0 = Date()
func log(_ k: String) {
    let j = try! JSONSerialization.data(withJSONObject: ["t": -t0.timeIntervalSinceNow * 1000, "kind": k, "text": doc.text])
    print(String(data: j, encoding: .utf8)!)
}
let s = LiveSession(live: tl, final: tf, vad: try SileroDetector(url: URL(fileURLWithPath: a[1])), options: opt) { e in
    switch e {
    case let .began(id): doc.beginSegment(id)
    case let .partial(id, t, n): _ = doc.update(id, text: t, stableWords: n); log("partial")
    case let .final(id, t, j): _ = doc.finish(id, text: t, joinsNext: j); log("final")
    case let .failed(m): FileHandle.standardError.write(Data((m + "\n").utf8))
    case .speaking: break
    }
}
for i in stride(from: 0, to: pcm.count, by: 800) {
    let n = min(i + 800, pcm.count)
    Thread.sleep(until: t0 + Double(n) / 16000)
    s.append(Array(pcm[i..<n]))
}
let g = DispatchSemaphore(value: 0); s.stop { g.signal() }; g.wait()
func stat(_ n: String, _ m: [Double]) { let v = m.sorted(); if !v.isEmpty { FileHandle.standardError.write(Data(String(format: "%@: %d passes, median %.0f ms, p90 %.0f ms, busy %.0f%%\n", n, v.count, v[v.count / 2], v[v.count * 9 / 10], v.reduce(0, +) / (Double(pcm.count) / 16) * 100).utf8)) } }
stat("live", tl.ms); if tf !== tl { stat("final", tf.ms) }
