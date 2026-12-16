// Plays a WAV through the real pipeline at real speed. Prints the text that would be typed, with the time of each piece.
// replay <silero.mlmodelc> <live model dir> <final model dir> <wav> [interval] [holdBack]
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
extension Timed: SpeechEngineTiming {
    func transcribeTimed(_ s: [Float]) throws -> (text: String, ends: [Double]?) {
        let t = Date(); defer { ms.append(-t.timeIntervalSinceNow * 1000) }
        return try (e as? SpeechEngineTiming)?.transcribeTimed(s) ?? (e.transcribe(s), nil)
    }
}
let tl = Timed(live), tf = final === live ? tl : Timed(final)
let f = try AVAudioFile(forReading: URL(fileURLWithPath: a[4]), commonFormat: .pcmFormatFloat32, interleaved: false)
let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length))!
try f.read(into: b)
let pcm = Array(UnsafeBufferPointer(start: b.floatChannelData![0], count: Int(b.frameLength)))
var opt = LiveSession.Options(), wopt = Weaver.Options()
if a.count > 5 { opt.interval = Double(a[5])! }
let env = ProcessInfo.processInfo.environment
if let v = env["PAUSE"].flatMap(Double.init) { opt.pause = v }
if let v = env["TAIL"].flatMap(Double.init) { opt.tail = v }
if let v = env["SETTLE"].flatMap(Double.init) { opt.settle = v }
if env["AGREE"] == "0" { opt.agree = false }
if let v = env["MAXLEN"].flatMap(Double.init) { opt.maxLength = v }
if a.count > 6 { wopt.holdBack = Int(a[6])! }
var weaver = Weaver(options: wopt), finals: [String] = []; let t0 = Date()
weaver.setContext("")
func note(_ s: String) { FileHandle.standardError.write(Data((s + "\n").utf8)) }
func log(_ kind: String, _ text: String) {
    let j = try! JSONSerialization.data(withJSONObject: ["t": -t0.timeIntervalSinceNow * 1000, "kind": kind, "text": text])
    print(String(data: j, encoding: .utf8)!)
}
let s = LiveSession(live: tl, final: tf, vad: try SileroDetector(url: URL(fileURLWithPath: a[1])), options: opt) { e in
    switch e {
    case let .partial(_, t, _): log("partial", t)
    case let .final(_, t, _): finals.append(t)
    case let .failed(m): note(m)
    default: break
    }
    weaver.receive(e)
    for case let .type(t) in weaver.advance(to: ProcessInfo.processInfo.systemUptime) { log("type", t) }
}
for i in stride(from: 0, to: pcm.count, by: 800) {
    let n = min(i + 800, pcm.count)
    Thread.sleep(until: t0 + Double(n) / 16000)
    s.append(Array(pcm[i..<n]))
}
let g = DispatchSemaphore(value: 0); s.stop { g.signal() }; g.wait()
for case let .type(t) in weaver.finish() { log("type", t) }
log("typed", weaver.spoken); log("final", finals.joined(separator: " "))
func stat(_ n: String, _ m: [Double]) { let v = m.sorted(); if !v.isEmpty { note(String(format: "%@: %d passes, median %.0f ms, p90 %.0f ms, busy %.0f%%", n, v.count, v[v.count / 2], v[v.count * 9 / 10], v.reduce(0, +) / (Double(pcm.count) / 16) * 100)) } }
stat("live", tl.ms); if tf !== tl { stat("final", tf.ms) }
