import Accelerate
import Foundation

/// Tells a voice from other sounds. A click, a hum or an empty room can be as loud as
/// a word, and a recognizer that is given one writes "no" or "yeah".
///
/// This is Silero VAD 6 for 16 kHz (MIT, see NOTICE), worked out here on the processor.
/// It looks at 32 ms at a time and takes well under a millisecond for it.
/// `SpeechSense.bin` has its numbers as 32-bit floats, in the order they are read below.
/// Not thread safe: `VoiceActivityGate` uses it under its lock.
final class SpeechSense {
    private struct Layer { let weight: [Float], bias: [Float], inputs: Int, outputs: Int, stride: Int }
    private final class Net: Sendable {
        let basis: [Float], layers: [Layer]
        let fromInput: [Float], fromState: [Float], gateBias: [Float], last: [Float], lastBias: Float

        init?(_ file: Data) {
            let count = 309_633
            guard file.count == count * 4 else { return nil }
            var all = [Float](repeating: 0, count: count)
            file.withUnsafeBytes { raw in
                for i in 0..<count { all[i] = Float(bitPattern: UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self))) }
            }
            var at = 0
            func next(_ size: Int) -> [Float] { defer { at += size }; return Array(all[at..<at + size]) }
            basis = next(258 * 256)
            layers = [(129, 128, 1), (128, 64, 2), (64, 64, 2), (64, 128, 1)].map { inputs, outputs, stride in
                Layer(weight: next(outputs * inputs * 3), bias: next(outputs), inputs: inputs, outputs: outputs, stride: stride)
            }
            fromInput = next(512 * 128); fromState = next(512 * 128)
            let first = next(512), second = next(512)
            gateBias = zip(first, second).map(+)
            last = next(128); lastBias = next(1)[0]
        }
    }
    private static let net: Net? = {
        var places = [Bundle.main.url(forResource: "SpeechSense", withExtension: "bin")]
        #if DEBUG
        // Checks run without an app around them.
        places.append(URL(fileURLWithPath: #filePath).resolvingSymlinksInPath().deletingLastPathComponent().appending(path: "SpeechSense.bin"))
        #endif
        return places.lazy.compactMap { $0 }.compactMap { try? Data(contentsOf: $0) }.compactMap(Net.init).first
    }()

    static let window = 512
    private let net: Net
    private var before = [Float](repeating: 0, count: 64), waiting = [Float]()
    private var state = [Float](repeating: 0, count: 128), cell = [Float](repeating: 0, count: 128)
    /// The latest answers, newest last.
    private var chances = [Float]()

    /// Nil when its numbers aren't there. The gate then goes by loudness alone.
    init?() { guard let net = Self.net else { return nil }; self.net = net }

    /// Somebody started to speak: three of the last six answers, so about a tenth of a second of voice.
    var starts: Bool { chances.lazy.filter { $0 > 0.5 }.count >= 3 }
    /// Somebody is still speaking. Easier to meet, or soft ends of words would be lost.
    var goesOn: Bool { chances.suffix(2).contains { $0 > 0.35 } }

    func reset() {
        for i in 0..<64 { before[i] = 0 }
        for i in 0..<128 { state[i] = 0; cell[i] = 0 }
        waiting.removeAll(keepingCapacity: true)
        chances.removeAll(keepingCapacity: true)
    }
    /// 16 kHz mono Int16, any length.
    func hear(_ pcm16: Data) {
        pcm16.withUnsafeBytes { raw in
            for i in 0..<raw.count / 2 { waiting.append(Float(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: i * 2, as: Int16.self))) / 32_768) }
        }
        while waiting.count >= Self.window {
            if chances.count == 6 { chances.removeFirst() }
            chances.append(chance(waiting[..<Self.window]))
            waiting.removeFirst(Self.window)
        }
    }

    /// How likely the next 512 samples are to have a voice in them.
    func chance(_ sound: ArraySlice<Float>) -> Float {
        var input = before + sound
        before = Array(input.suffix(64))
        // Mirrored at the end, without the last sample itself.
        for i in 0..<64 { input.append(input[574 - i]) }
        // Four spectra of 129 bands.
        var values = [Float](repeating: 0, count: 129 * 4), length = 4
        var parts = [Float](repeating: 0, count: 258)
        for t in 0..<4 {
            input.withUnsafeBufferPointer { cblas_sgemv(CblasRowMajor, CblasNoTrans, 258, 256, 1, net.basis, 256, $0.baseAddress! + t * 128, 1, 0, &parts, 1) }
            for band in 0..<129 { values[band * 4 + t] = (parts[band] * parts[band] + parts[band + 129] * parts[band + 129]).squareRoot() }
        }
        for layer in net.layers {
            let steps = (length - 1) / layer.stride + 1
            var out = [Float](repeating: 0, count: layer.outputs * steps)
            var patch = [Float](repeating: 0, count: layer.inputs * 3), sums = [Float](repeating: 0, count: layer.outputs)
            for step in 0..<steps {
                for i in 0..<layer.inputs {
                    for k in 0..<3 {
                        let t = step * layer.stride + k - 1
                        patch[i * 3 + k] = t >= 0 && t < length ? values[i * length + t] : 0
                    }
                }
                cblas_sgemv(CblasRowMajor, CblasNoTrans, Int32(layer.outputs), Int32(layer.inputs * 3), 1, layer.weight, Int32(layer.inputs * 3), patch, 1, 0, &sums, 1)
                for o in 0..<layer.outputs { out[o * steps + step] = max(0, sums[o] + layer.bias[o]) }
            }
            values = out
            length = steps
        }
        // One LSTM step. Its gates come as input, forget, new, output.
        var gates = net.gateBias
        cblas_sgemv(CblasRowMajor, CblasNoTrans, 512, 128, 1, net.fromInput, 128, values, 1, 1, &gates, 1)
        cblas_sgemv(CblasRowMajor, CblasNoTrans, 512, 128, 1, net.fromState, 128, state, 1, 1, &gates, 1)
        func open(_ x: Float) -> Float { 1 / (1 + exp(-x)) }
        var sum = net.lastBias
        for i in 0..<128 {
            cell[i] = open(gates[128 + i]) * cell[i] + open(gates[i]) * tanh(gates[256 + i])
            state[i] = open(gates[384 + i]) * tanh(cell[i])
            sum += max(0, state[i]) * net.last[i]
        }
        return open(sum)
    }
}
