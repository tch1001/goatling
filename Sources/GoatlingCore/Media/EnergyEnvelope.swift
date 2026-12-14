import Foundation
/// Streaming 16 kHz mono PCM accumulator. Memory is proportional to envelope frames,
/// never to decoded sample count. Buffer timestamps place delayed/discontinuous audio.
struct EnergyEnvelope {
    let duration: Double
    private var energy: [Double]
    init(duration: Double) {
        self.duration = duration
        energy = .init(repeating: 0, count: max(1, Int(ceil(duration / 0.01))) + 1)
    }
    mutating func append(_ samples: UnsafeBufferPointer<Int16>, at timestamp: Double) {
        let firstSample = Int((timestamp * 16000).rounded())
        for i in samples.indices {
            let position = firstSample + i
            guard position >= 0 else { continue }
            let bin = position / 160
            if bin < energy.count {
                let value = Double(Int16(littleEndian: samples[i])) / 32768
                energy[bin] += value * value
            }
        }
    }
    func finish() -> [UInt8] {
        (0..<(energy.count - 1)).map { i in
            let samples = min(320, max(1, Int((duration * 16000).rounded()) - i * 160))
            let rms = sqrt((energy[i] + energy[i + 1]) / Double(samples))
            return UInt8(max(0, min(100, (20 * log10(max(0.00001, rms)) + 100).rounded())))
        }
    }
}
