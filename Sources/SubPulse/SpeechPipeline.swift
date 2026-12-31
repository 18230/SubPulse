import Foundation

struct AudioFrame: Sendable {
    let samples: [Float]
    let rms: Float

    init(_ samples: [Float]) {
        self.samples = samples
        rms = sqrt(samples.reduce(Float.zero) { $0 + $1 * $1 } / Float(max(1, samples.count)))
    }
}

struct SpeechSegment {
    let id: Int
    let start: Double
    let samples: [Float]
    let isFinal: Bool
    var end: Double { start + Double(samples.count) / 16000 }
}

/// The sample clock includes silence. A pre-roll never crosses a committed boundary.
struct SpeechSegmenter {
    private var cursor = 0
    private var preRoll: [Float] = []
    private var speech: [Float] = []
    private var silence = 0
    private var floor: Float = 0.004
    private var lastDraft = 0
    private var punctuationAt = -1

    mutating func updateHint(id: Int, text: String, end: Double) {
        guard active, self.id == id else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        punctuationAt = trimmed.last.map { ".!?。！？".contains($0) } == true ? Int(end * 16000) : -1
    }
    private(set) var id = 0
    var active: Bool { !speech.isEmpty }
    var time: Double { Double(cursor) / 16000 }

    mutating func skip(_ count: Int) { cursor += count }

    mutating func push(_ frame: AudioFrame, mode: LatencyMode, draftInterval: Double, probability: Double? = nil) -> SpeechSegment? {
        guard !frame.samples.isEmpty else { return nil }
        cursor += frame.samples.count
        if !active { floor = floor * 0.96 + min(frame.rms, 0.02) * 0.04 }
        let voiced = probability.map { $0 >= (active ? 0.32 : 0.54) } ?? (frame.rms >= max(0.0085, floor * 2.6))
        if !active {
            if !voiced {
                preRoll.append(contentsOf: frame.samples)
                if preRoll.count > 4000 { preRoll.removeFirst(preRoll.count - 4000) }
                return nil
            }
            id += 1
            punctuationAt = -1
            speech = preRoll
            preRoll = []
            lastDraft = cursor - frame.samples.count
        }
        speech.append(contentsOf: frame.samples)
        silence = voiced ? 0 : silence + frame.samples.count
        let duration = Double(speech.count) / 16000
        let pause = Double(silence) / 16000
        let recentStop = punctuationAt >= 0 && cursor - silence - punctuationAt < 8000
        let nearLimit = duration >= mode.maxUtteranceSec
        let requiredPause = nearLimit ? 0.16 : (recentStop ? mode.pauseSilenceSec * 0.68 : mode.pauseSilenceSec)
        // Allow a phrase to finish beyond the soft limit. Hard cut bounds memory on nonstop speech.
        if pause >= requiredPause || duration >= mode.hardLimit {
            return flush()
        }
        // Avoid starting speculative work immediately before a pause or forced cut.
        if voiced, duration >= mode.minDraftAudioSec, duration + 0.25 < mode.hardLimit,
           Double(cursor - lastDraft) / 16000 >= draftInterval {
            lastDraft = cursor
            return snapshot(final: false)
        }
        return nil
    }

    mutating func flush(minSamples: Int = 5600) -> SpeechSegment? {
        defer { speech = []; silence = 0; preRoll = [] }
        return speech.count >= minSamples ? snapshot(final: true) : nil
    }

    private func snapshot(final: Bool) -> SpeechSegment {
        SpeechSegment(id: id, start: Double(cursor - speech.count) / 16000, samples: speech, isFinal: final)
    }
}

/// Only one request enters the serial MLX worker at a time.
struct SpeechQueue {
    private var finals: [SpeechSegment] = []
    private var draft: SpeechSegment?
    private(set) var active: (seq: Int, segment: SpeechSegment)?
    var hasFinal: Bool { !finals.isEmpty || active?.segment.isFinal == true }

    static let maxPendingFinals = 16

    // A resumed stream gets a new sequence number. Ignore callbacks from before the switch.
    func suspended() -> SpeechQueue {
        var copy = self
        if let segment = active?.segment, segment.isFinal { copy.finals.insert(segment, at: 0) }
        copy.active = nil
        return copy
    }

    @discardableResult mutating func offer(_ segment: SpeechSegment, capacity: Int = Self.maxPendingFinals) -> Bool {
        var dropped = false
        if segment.isFinal {
            draft = nil
            if finals.count >= capacity {
                finals.removeFirst()
                dropped = true
            }
            finals.append(segment)
        } else {
            draft = segment
        }
        return !dropped
    }

    mutating func take(seq: Int) -> SpeechSegment? {
        guard active == nil else { return nil }
        let segment: SpeechSegment
        if !finals.isEmpty { segment = finals.removeFirst() }
        else if let next = draft { segment = next; draft = nil }
        else { return nil }
        active = (seq, segment)
        return segment
    }

    @discardableResult mutating func finish(_ seq: Int) -> Bool {
        guard active?.seq == seq else { return false }
        active = nil
        return true
    }
}

extension Array where Element == SubtitleEntry {
    /// Insert delayed API translations in audio order. Only the newest may replace the overlay.
    mutating func record(_ entry: SubtitleEntry) -> Bool {
        let index = firstIndex { $0.startOffsetSec > entry.startOffsetSec } ?? count
        insert(entry, at: index)
        if count > 200 { removeFirst() }
        return last?.id == entry.id
    }
}

struct Glossary {
    let pairs: [(String, String)]
    init(_ raw: String) {
        pairs = raw.components(separatedBy: .newlines).compactMap { line -> (String, String)? in
            let parts = line.components(separatedBy: "=").map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
            return (parts[0], parts[1])
        }.sorted { $0.0.count > $1.0.count }
    }

    var prompt: String { String(pairs.map { $0.0 }.joined(separator: ", ").prefix(180)) }

    func apply(_ text: String) -> String {
        var result = text
        for (key, value) in pairs {
            let pattern = "(?<![A-Za-z0-9_])" + NSRegularExpression.escapedPattern(for: key) + "(?![A-Za-z0-9_])"
            guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { continue }
            result = regex.stringByReplacingMatches(in: result, range: NSRange(result.startIndex..., in: result),
                                                    withTemplate: NSRegularExpression.escapedTemplate(for: value))
        }
        return result
    }
}
