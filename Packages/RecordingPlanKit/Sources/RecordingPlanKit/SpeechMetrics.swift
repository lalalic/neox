import Foundation

/// Text measures shared by the live overlay and the after-take review. The
/// thresholds match the 口播 practice defaults (docs/speaking-practice.md).
public enum SpeechMetrics {
    public static let zhInterjections = ["嗯", "呃", "额", "哎"]
    public static let zhHabits = ["就是", "然后", "那个", "这个", "其实", "对吧", "的话"]
    public static let enInterjections = ["um", "uh", "er", "erm"]
    public static let enHabits = ["like", "you know", "basically", "actually", "i mean"]

    /// Spoken-pace range per minute: zh in characters, en in words.
    public static func paceRange(_ language: String) -> ClosedRange<Int> { language == "en" ? 120...175 : 190...280 }
    public static func paceUnit(_ language: String) -> String { language == "en" ? "词/分" : "字/分" }

    /// zh: CJK characters plus Latin words; en: words.
    public static func units(_ text: String, language: String) -> Int {
        if language == "en" { return words(text).count }
        var count = 0
        var inWord = false
        for scalar in text.unicodeScalars {
            if isCJK(scalar) { count += 1; inWord = false }
            else if CharacterSet.alphanumerics.contains(scalar) { if !inWord { count += 1; inWord = true } }
            else { inWord = false }
        }
        return count
    }

    public static func pace(_ text: String, speakingSeconds: Double, language: String) -> Int {
        guard speakingSeconds >= 3 else { return 0 }
        return Int((Double(units(text, language: language)) / speakingSeconds * 60).rounded())
    }

    public struct Fillers: Equatable, Sendable {
        public var interjections: Int
        public var habits: Int
        public var total: Int { interjections + habits }
    }

    public static func fillers(_ text: String, language: String) -> Fillers {
        if language == "en" {
            let w = words(text)
            let joined = " " + w.joined(separator: " ") + " "
            let inter = w.filter { enInterjections.contains($0) }.count
            let habits = enHabits.reduce(0) { $0 + occurrences(of: " \($1) ", in: joined) }
            return Fillers(interjections: inter, habits: habits)
        }
        let inter = zhInterjections.reduce(0) { $0 + occurrences(of: $1, in: text) }
        let habits = zhHabits.reduce(0) { $0 + occurrences(of: $1, in: text) }
        return Fillers(interjections: inter, habits: habits)
    }

    /// How much of `reference` was said in `transcript`, 0...1. zh compares
    /// character bigrams (recognisers split words differently); en words.
    public static func recall(reference: String, transcript: String, language: String) -> Double {
        let ref = grams(reference, language: language)
        guard !ref.isEmpty else { return 1 }
        let said = Set(grams(transcript, language: language))
        let hit = ref.filter { said.contains($0) }.count
        return Double(hit) / Double(ref.count)
    }

    /// Per-line coverage and the line to say next (first under 0.6).
    public static func scriptProgress(lines: [String], transcript: String, language: String) -> (current: Int, coverage: [Double]) {
        guard !lines.isEmpty else { return (0, []) }
        let said = Set(grams(transcript, language: language))
        let coverage = lines.map { line -> Double in
            let ref = grams(line, language: language)
            guard !ref.isEmpty else { return 1 }
            return Double(ref.filter { said.contains($0) }.count) / Double(ref.count)
        }
        // The furthest line already said well marks where the speaker is.
        let last = coverage.lastIndex { $0 >= 0.6 }
        let current = last.map { min($0 + 1, lines.count - 1) } ?? 0
        return (current, coverage)
    }

    // MARK: helpers

    static func isCJK(_ s: Unicode.Scalar) -> Bool {
        (0x4E00...0x9FFF).contains(s.value) || (0x3400...0x4DBF).contains(s.value) || (0xF900...0xFAFF).contains(s.value)
    }

    static func words(_ text: String) -> [String] {
        text.lowercased().components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "'")).inverted)
            .filter { !$0.isEmpty }
    }

    static func grams(_ text: String, language: String) -> [String] {
        if language == "en" { return words(text) }
        // Normalise to CJK characters and lower-cased Latin words as tokens.
        var tokens: [String] = []
        var word = ""
        for scalar in text.lowercased().unicodeScalars {
            if isCJK(scalar) {
                if !word.isEmpty { tokens.append(word); word = "" }
                tokens.append(String(scalar))
            } else if CharacterSet.alphanumerics.contains(scalar) {
                word.unicodeScalars.append(scalar)
            } else if !word.isEmpty { tokens.append(word); word = "" }
        }
        if !word.isEmpty { tokens.append(word) }
        guard tokens.count > 1 else { return tokens }
        return (0..<(tokens.count - 1)).map { tokens[$0] + tokens[$0 + 1] }
    }

    static func occurrences(of needle: String, in haystack: String) -> Int {
        guard !needle.isEmpty else { return 0 }
        return haystack.components(separatedBy: needle).count - 1
    }
}
