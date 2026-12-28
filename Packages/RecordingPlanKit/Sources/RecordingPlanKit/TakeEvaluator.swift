import Foundation

/// What a recorder measured for one take. Apps fill it; nothing here touches
/// audio or video.
public struct TakeMeasurement: Codable, Sendable, Equatable {
    public struct Segment: Codable, Sendable, Equatable {
        public var t: Double
        public var d: Double
        public var text: String
        public init(t: Double, d: Double, text: String) { self.t = t; self.d = d; self.text = text }
    }

    public var durationS: Double
    public var transcript: String
    public var segments: [Segment]
    /// Microphone loudness in dBFS, one value per 0.5 s of recording.
    public var loudnessDB: [Double]
    /// Peak sample level in dBFS over the take.
    public var peakDB: Double?
    /// False when speech recognition could not run (no permission or service).
    public var speechAvailable: Bool
    public var onDeviceSpeech: Bool

    public init(durationS: Double, transcript: String, segments: [Segment], loudnessDB: [Double], peakDB: Double? = nil,
                speechAvailable: Bool, onDeviceSpeech: Bool = true) {
        self.durationS = durationS; self.transcript = transcript; self.segments = segments
        self.loudnessDB = loudnessDB; self.peakDB = peakDB; self.speechAvailable = speechAvailable
        self.onDeviceSpeech = onDeviceSpeech
    }

    enum CodingKeys: String, CodingKey {
        case durationS = "duration_s", transcript, segments, loudnessDB = "loudness_db", peakDB = "peak_db"
        case speechAvailable = "speech_available", onDeviceSpeech = "on_device_speech"
    }
}

/// The verdict and feedback for one take: keep it, or record it again and why.
public struct TakeEvaluation: Codable, Sendable, Equatable {
    public struct Issue: Codable, Sendable, Equatable {
        /// must: the take should be recorded again. should: usable, but better next time.
        public var severity: String
        public var code: String
        public var text: String
        public var fix: String
    }
    public struct Metrics: Codable, Sendable, Equatable {
        public var durationS: Double
        public var targetS: Double?
        public var coverage: Double?
        public var lineCoverage: [Double]
        public var pace: Int?
        public var paceRange: [Int]
        public var fillersPerMin: Double?
        public var interjections: Int
        public var longPauses: Int
        public var startDelayS: Double?
        public var medianLoudnessDB: Double?

        enum CodingKeys: String, CodingKey {
            case durationS = "duration_s", targetS = "target_s", coverage, lineCoverage = "line_coverage", pace
            case paceRange = "pace_range", fillersPerMin = "fillers_per_min", interjections, longPauses = "long_pauses"
            case startDelayS = "start_delay_s", medianLoudnessDB = "median_loudness_db"
        }
    }

    /// keep or retake
    public var verdict: String
    public var score: Int
    public var summary: String
    public var issues: [Issue]
    public var strengths: [String]
    public var metrics: Metrics

    public var keep: Bool { verdict == "keep" }
}

public enum TakeEvaluator {
    public static func evaluate(_ m: TakeMeasurement, shot: CaptureShot, language: String) -> TakeEvaluation {
        let lines = shot.scriptLines
        let screen = shot.recordsScreen
        var issues: [TakeEvaluation.Issue] = []
        var strengths: [String] = []
        func must(_ code: String, _ text: String, _ fix: String) { issues.append(.init(severity: "must", code: code, text: text, fix: fix)) }
        func should(_ code: String, _ text: String, _ fix: String) { issues.append(.init(severity: "should", code: code, text: text, fix: fix)) }

        let target = (shot.targetDurationS ?? 0) > 0 ? shot.targetDurationS : nil
        let transcript = m.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        let firstSpeech = m.segments.first?.t
        let lastSpeech = m.segments.last.map { $0.t + $0.d }
        let speakingSpan = (firstSpeech != nil && lastSpeech != nil) ? max(0, lastSpeech! - firstSpeech!) : 0
        let minutes = max(m.durationS, 1) / 60

        // Too short to judge at all.
        if m.durationS < 2 {
            must("too_short", "这一条只录了 \(format(m.durationS)) 秒。", "点开始后等倒数结束再说，说完再点停止。")
        }

        // Script coverage.
        var coverage: Double?
        var lineCoverage: [Double] = []
        if !lines.isEmpty {
            if !m.speechAvailable {
                should("speech_unavailable", "语音识别没有运行，没法核对台词。", "在系统设置 → 隐私与安全 → 语音识别里允许 Neo。")
            } else if transcript.isEmpty {
                must("no_speech", "没有听到你说话。", "检查麦克风是不是选对了，靠近一点再录。")
                coverage = 0
                lineCoverage = lines.map { _ in 0 }
            } else {
                let progress = SpeechMetrics.scriptProgress(lines: lines, transcript: transcript, language: language)
                lineCoverage = progress.coverage
                let all = SpeechMetrics.recall(reference: lines.joined(separator: "。"), transcript: transcript, language: language)
                coverage = all
                let missed = lineCoverage.enumerated().filter { $0.element < 0.45 }.map { $0.offset }
                if all < 0.6 || missed.count * 2 > lines.count {
                    must("script_missed", "台词只说到大约 \(percent(all))。\(missedText(missed, lines))", "对着提词一句一句说，可以用自己的话，但意思要到。")
                } else if !missed.isEmpty {
                    should("line_missed", missedText(missed, lines), "下一遍补上这句，或者在计划里删掉它。")
                } else {
                    strengths.append("台词都说到了。")
                }
            }
        }

        // Duration against the target.
        if let target, m.durationS >= 2 {
            if m.durationS < target * 0.5 {
                should("short", "只有 \(format(m.durationS)) 秒，计划是大约 \(format(target)) 秒。", "每个操作停一下，让观众看清结果再往下说。")
            } else if m.durationS > target * 1.8 {
                should("long", "录了 \(format(m.durationS)) 秒，比计划的 \(format(target)) 秒长不少。", "跳过等待的部分，或者后期剪掉空白。")
            } else {
                strengths.append("时长合适。")
            }
        }

        // Pace and fillers, only when there is enough speech.
        var pace: Int?
        var fillersPerMin: Double?
        var interjections = 0
        let range = SpeechMetrics.paceRange(language)
        if !transcript.isEmpty {
            // Fillers that are part of the script itself do not count.
            let said = SpeechMetrics.fillers(transcript, language: language)
            let written = SpeechMetrics.fillers(lines.joined(separator: " "), language: language)
            interjections = max(0, said.interjections - written.interjections)
            let habits = max(0, said.habits - written.habits)
            let habitRate = Double(habits) / minutes
            let counted = interjections + (habitRate >= 2 ? habits : 0)
            fillersPerMin = Double(counted) / minutes
            if speakingSpan >= 8 {
                let p = SpeechMetrics.pace(transcript, speakingSeconds: speakingSpan, language: language)
                pace = p
                // Screen demos have natural waits; judge pace only for talking shots.
                if !screen {
                    if p > Int(Double(range.upperBound) * 1.12) {
                        should("fast", "语速偏快（\(p) \(SpeechMetrics.paceUnit(language))）。", "每句话之间停半拍，重点词放慢。")
                    } else if p < Int(Double(range.lowerBound) * 0.85) {
                        should("slow", "语速偏慢（\(p) \(SpeechMetrics.paceUnit(language))）。", "先把台词顺一遍，录的时候一口气说完一句。")
                    } else {
                        strengths.append("语速自然。")
                    }
                }
            }
            if let rate = fillersPerMin, m.durationS >= 8 {
                if rate >= 5 {
                    must("fillers", "口头禅太多（每分钟大约 \(Int(rate.rounded())) 个）。", "想不起来的时候停一下，不要用“嗯”“然后”接。")
                } else if rate >= 2 {
                    should("fillers", "有一些口头禅（每分钟大约 \(Int(rate.rounded())) 个）。", "留意“嗯”“就是”“然后”，用停顿代替。")
                } else if interjections == 0 {
                    strengths.append("几乎没有口头禅。")
                }
            }
        }

        // Pauses and a slow start. Screen shots wait for the page, so allow more.
        let pauseLimit = screen ? 6.0 : 2.5
        var longPauses = 0
        if m.segments.count > 1 {
            for (a, b) in zip(m.segments, m.segments.dropFirst()) where b.t - (a.t + a.d) >= pauseLimit { longPauses += 1 }
            if longPauses >= 2 {
                should("pauses", "中间有 \(longPauses) 处停了 \(Int(pauseLimit)) 秒以上。", screen ? "等页面的时候可以说一句在做什么，或者后期剪掉。" : "先把下一句想好再开口。")
            }
        }
        if let firstSpeech, !lines.isEmpty {
            let limit = screen ? 6.0 : 3.0
            if firstSpeech > limit {
                should("slow_start", "开头等了 \(format(firstSpeech)) 秒才开口。", "倒数结束就说第一句，前面的空白后期会剪。")
            }
        }

        // Loudness.
        let speaking = m.loudnessDB.filter { $0 > -55 }
        let median = speaking.isEmpty ? nil : speaking.sorted()[speaking.count / 2]
        if !lines.isEmpty || shot.captureKind == "voice" {
            if let median {
                if median < -38 {
                    must("quiet", "声音太小（大约 \(Int(median)) dBFS）。", "靠近麦克风，或者在声音设置里调高输入音量。")
                } else if median < -32 {
                    should("quietish", "声音有点小。", "说话再大声一点。")
                } else {
                    strengths.append("声音清楚。")
                }
            } else if m.durationS >= 2 && m.speechAvailable && transcript.isEmpty == false {
                // Recognised speech but no level reading: say nothing about loudness.
            } else if m.durationS >= 2 && m.loudnessDB.isEmpty == false {
                must("silent", "几乎没有录到声音。", "检查麦克风权限和输入设备。")
            }
            if let peak = m.peakDB, peak > -0.5 {
                should("clipping", "有破音。", "离麦克风远一点，或者调低输入音量。")
            }
        }

        let musts = issues.filter { $0.severity == "must" }
        let shoulds = issues.count - musts.count
        let score = max(0, min(100, 100 - 25 * musts.count - 8 * shoulds))
        let keep = musts.isEmpty && score >= 70
        let summary: String
        if keep {
            summary = issues.isEmpty ? "可以用，这一条过了。" : "可以用。\(issues[0].text)"
        } else {
            summary = "建议重来：\((musts.first ?? issues.first)?.text ?? "效果不理想。")"
        }
        // must first, then should.
        let ordered = musts + issues.filter { $0.severity != "must" }
        return TakeEvaluation(
            verdict: keep ? "keep" : "retake", score: score, summary: summary, issues: ordered, strengths: strengths,
            metrics: .init(durationS: m.durationS, targetS: target, coverage: coverage, lineCoverage: lineCoverage, pace: pace,
                           paceRange: [range.lowerBound, range.upperBound], fillersPerMin: fillersPerMin.map { ($0 * 10).rounded() / 10 },
                           interjections: interjections, longPauses: longPauses, startDelayS: firstSpeech,
                           medianLoudnessDB: median.map { ($0 * 10).rounded() / 10 }))
    }

    static func format(_ s: Double) -> String { s >= 10 ? String(Int(s.rounded())) : String(format: "%.1f", s) }
    static func percent(_ v: Double) -> String { "\(Int((v * 100).rounded()))%" }
    static func missedText(_ missed: [Int], _ lines: [String]) -> String {
        guard let first = missed.first else { return "" }
        let quote = lines[first].count > 18 ? String(lines[first].prefix(18)) + "…" : lines[first]
        return missed.count == 1 ? "第 \(first + 1) 句没说到：“\(quote)”。" : "有 \(missed.count) 句没说到，比如第 \(first + 1) 句“\(quote)”。"
    }
}
