import CohereMetal
import CoreML
import Foundation

public protocol SpeechEngine: AnyObject {
    /// 16 kHz mono in, text out. Called from one queue at a time.
    func transcribe(_ samples: [Float]) throws -> String
}

public final class CohereEngine: SpeechEngine, @unchecked Sendable {
    private let engine: Engine
    private let lock = NSLock()   // the engine handles one clip at a time, and a discarded session may still be finishing
    public var language: String
    public var clean: Bool

    public init(folder: URL, language: String = "en", clean: Bool = true) throws {
        engine = try Engine(folder: folder)
        self.language = language
        self.clean = clean
        for _ in 0..<2 { try engine.keepWarm() }   // compiles the GPU kernels now rather than on the first words
    }

    public func transcribe(_ samples: [Float]) throws -> String {
        lock.lock(); defer { lock.unlock() }
        return try engine.transcribe(samples, mode: clean ? .clean : .verbatim, language: language).text
    }

    /// Lightly warms GPU clocks when idle, without ever delaying a real transcription.
    public func warmIfIdle() {
        guard lock.try() else { return }
        defer { lock.unlock() }
        try? engine.keepWarm()
    }

    private var canTime = true   // only Nano has the word timing heads, and not for Chinese or Japanese

    public func transcribeTimed(_ samples: [Float]) throws -> (text: String, ends: [Double]?) {
        lock.lock(); defer { lock.unlock() }
        let mode: Engine.Mode = clean ? .clean : .verbatim
        guard canTime, language != "zh", language != "ja" else { return (try engine.transcribe(samples, mode: mode, language: language).text, nil) }
        let t: Engine.Transcript
        do { t = try engine.transcribe(samples, mode: mode, language: language, timestamps: true) }
        catch EngineError.badModel { canTime = false; return (try engine.transcribe(samples, mode: mode, language: language).text, nil) }
        // Timed words are the words of the text that have a letter or digit; the others take the time before them.
        var ends: [Double] = [], i = 0, last = 0.0
        for w in t.text.split(whereSeparator: \.isWhitespace) {
            if w.contains(where: { $0.isLetter || $0.isNumber }) {
                guard i < t.words.count else { return (t.text, nil) }
                last = t.words[i].end; i += 1
            }
            ends.append(last)
        }
        return (t.text, t.alignmentError == nil && i == t.words.count ? ends : nil)
    }
}

public protocol SpeechEngineTiming {
    /// The text, and when each of its space-separated words ends, in seconds from the start; nil if not known.
    func transcribeTimed(_ samples: [Float]) throws -> (text: String, ends: [Double]?)
}
extension CohereEngine: SpeechEngineTiming {}

public protocol VoiceDetector: AnyObject {
    /// Probability of speech in the next `VoiceActivity.frame` samples.
    func probability(_ frame: ArraySlice<Float>) throws -> Float
    func reset()
}

/// Silero VAD v6 through Core ML, on the CPU: about 32 ms of audio per call.
public final class SileroDetector: VoiceDetector {
    private let model: MLModel
    private let input: MLMultiArray
    private var hidden: MLMultiArray, cell: MLMultiArray
    private var context = [Float](repeating: 0, count: 64)

    public init(url: URL) throws {
        let c = MLModelConfiguration(); c.computeUnits = .cpuOnly
        model = try MLModel(contentsOf: url, configuration: c)
        input = try MLMultiArray(shape: [1, 576], dataType: .float32)
        hidden = try MLMultiArray(shape: [1, 128], dataType: .float32)
        cell = try MLMultiArray(shape: [1, 128], dataType: .float32)
        reset()
    }

    public func reset() {
        for m in [hidden, cell] { for i in 0..<m.count { m[i] = 0 } }
        context = [Float](repeating: 0, count: 64)
    }

    public func probability(_ frame: ArraySlice<Float>) throws -> Float {
        let x = context + frame
        input.withUnsafeMutableBufferPointer(ofType: Float.self) { p, _ in for i in 0..<576 { p[i] = x[i] } }
        context = Array(x.suffix(64))
        let out = try model.prediction(from: MLDictionaryFeatureProvider(dictionary: [
            "audio_input": input, "hidden_state": hidden, "cell_state": cell]))
        hidden = out.featureValue(for: "new_hidden_state")!.multiArrayValue!
        cell = out.featureValue(for: "new_cell_state")!.multiArrayValue!
        return out.featureValue(for: "vad_output")!.multiArrayValue![0].floatValue
    }
}
