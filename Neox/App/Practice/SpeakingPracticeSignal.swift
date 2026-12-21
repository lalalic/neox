import Foundation

/// Pure signal measurements for 口播 practice. Native code only measures;
/// scoring and advice live in the OTA-updatable React Native bundle.
enum SpeakingPracticeSignal {
    static let sampleRate: Double = 16_000

    /// dBFS per window (default 0.5 s). Silence floors at -100.
    static func loudness(_ samples: [Float], window: Double = 0.5) -> [Double] {
        let size = max(1, Int(sampleRate * window))
        return stride(from: 0, to: samples.count, by: size).map { start in
            let end = min(samples.count, start + size)
            var sum: Double = 0
            for i in start..<end { sum += Double(samples[i]) * Double(samples[i]) }
            let rms = (sum / Double(max(1, end - start))).squareRoot()
            return rms > 0.00001 ? max(-100, 20 * log10(rms)) : -100
        }
    }

    /// Fundamental frequency (Hz) per hop using normalized autocorrelation.
    /// Returns 0 for unvoiced or silent frames. Searches 60–500 Hz.
    static func pitch(_ samples: [Float], hop: Double = 0.1, frame: Double = 0.04) -> [Double] {
        let hopSize = Int(sampleRate * hop), frameSize = Int(sampleRate * frame)
        let minLag = Int(sampleRate / 500), maxLag = Int(sampleRate / 60)
        guard samples.count >= frameSize + maxLag else { return [] }
        var out: [Double] = []
        out.reserveCapacity(samples.count / hopSize)
        var start = 0
        while start + frameSize + maxLag <= samples.count {
            out.append(framePitch(samples, start: start, size: frameSize, minLag: minLag, maxLag: maxLag))
            start += hopSize
        }
        return out
    }

    private static func framePitch(_ x: [Float], start: Int, size: Int, minLag: Int, maxLag: Int) -> Double {
        var energy: Float = 0
        for i in start..<(start + size) { energy += x[i] * x[i] }
        // About -45 dBFS RMS: quieter frames are treated as silence.
        guard energy / Float(size) > 0.00003 else { return 0 }
        var best: Float = 0, bestLag = 0
        var scores = [Float](repeating: 0, count: maxLag + 2)
        for lag in minLag...maxLag {
            var acc: Float = 0, lagEnergy: Float = 0
            for i in start..<(start + size) {
                acc += x[i] * x[i + lag]
                lagEnergy += x[i + lag] * x[i + lag]
            }
            let norm = acc / max(0.000001, (energy * lagEnergy).squareRoot())
            scores[lag] = norm
            if norm > best { best = norm; bestLag = lag }
        }
        guard best > 0.5, bestLag > minLag, bestLag < maxLag else { return 0 }
        // Prefer the shortest lag close to the best peak to avoid octave errors.
        for lag in minLag..<bestLag where scores[lag] > best * 0.9 && scores[lag] >= scores[lag - 1] && scores[lag] >= scores[lag + 1] {
            bestLag = lag
            break
        }
        let a = scores[bestLag - 1], b = scores[bestLag], c = scores[bestLag + 1]
        let denom = a - 2 * b + c
        let shift = denom != 0 ? Double(0.5 * (a - c) / denom) : 0
        return sampleRate / (Double(bestLag) + max(-0.5, min(0.5, shift)))
    }
}

/// Live counters shown on the recording overlay. The filler list and pace
/// range come from the JS plan, so thresholds stay OTA-owned.
struct SpeakingPracticeLiveCounter: Equatable {
    var fillers: [String]
    var english: Bool

    func units(_ text: String) -> Int {
        let latin = text.split { !($0.isLetter && $0.isASCII) && !$0.isNumber && $0 != "'" }
            .filter { $0.allSatisfy { $0.isASCII } }.count
        if english { return latin }
        let cjk = text.unicodeScalars.filter { (0x3400...0x9FFF).contains($0.value) }.count
        return cjk + latin
    }

    func fillerCount(_ text: String) -> Int {
        var rest = english ? " " + text.lowercased().map { $0.isLetter || $0 == "'" ? String($0) : " " }.joined() + " " : text
        var count = 0
        for word in fillers.sorted(by: { $0.count > $1.count }) where !word.isEmpty {
            let needle = english ? " \(word) " : word
            while let range = rest.range(of: needle) {
                count += 1
                rest.replaceSubrange(range, with: english ? " § " : "§")
            }
        }
        return count
    }

    func pace(_ text: String, speakingSeconds: Double) -> Int {
        guard speakingSeconds >= 3 else { return 0 }
        return Int((Double(units(text)) / speakingSeconds * 60).rounded())
    }
}
