import Foundation
import Synchronization
import VersaillesCore

/// What this computer plays, taken out of what a microphone hears, and who said the words left in it: the canceller and the
/// proof of the Mac layer, joined here as its `MusicFilter` joins them there. The blocks come from one thread.
final class PlayedSound: @unchecked Sendable {
    static let block = EchoCanceller.blockSize

    /// Made when something plays for the first time.
    private lazy var room = EchoRoom(EchoCanceller())
    private let evidence = VoiceEvidence()
    /// While something plays.
    private var speech: CleanSpeech?
    private var loudspeaker = 0
    /// Zeros are only silence after a sound.
    private var hasPlayed = false
    /// When each block that is still in it was heard, the oldest first.
    private var inside: [UInt64] = []
    /// When something last came out in the room that is not in the reference.
    private let elsewhere = Mutex<UInt64?>(nil)

    /// A time with sound in the room, or with none, as far as was known of every block in it.
    private struct Stretch { var from: UInt64, to: UInt64, hasSound: Bool }
    /// The last minute, the oldest first. Of what is in no stretch nobody knows.
    private let stretches = Mutex<[Stretch]>([])

    /// One block of the microphone, and what comes out for it: itself with nothing playing, and otherwise one of some blocks
    /// before, clean, with the moment it was heard. `reference`, `volume`, `loudspeaker`, `comesOut`, `elsewhere` and `endedAt`:
    /// ``versailles_linux_audio_compared_callback``.
    func take(_ heard: UnsafeBufferPointer<Int16>, reference: (left: [Float], right: [Float])?, volume: Float, loudspeaker: Int,
              comesOut: Bool, elsewhere: Bool = false, endedAt: UInt64) -> (samples: [Float], endedAt: UInt64) {
        let samples = heard.map { Float($0) / 32_768 }
        if elsewhere { self.elsewhere.withLock { $0 = endedAt } }
        note(!comesOut ? elsewhere : elsewhere ? true : reference.map { ($0.left + $0.right).contains { $0 != 0 } }, endedAt: endedAt)
        guard loudspeaker != 0 else {
            return (finish().samples + samples, endedAt)
        }
        if loudspeaker != self.loudspeaker {
            if self.loudspeaker != 0 { room.forget() }
            self.loudspeaker = loudspeaker
        }
        if !hasPlayed, let reference { hasPlayed = reference.left.contains { $0 != 0 } || reference.right.contains { $0 != 0 } }
        let speech = speech ?? CleanSpeech(room: room, rehearses: false, evidence: evidence)
        self.speech = speech
        inside.append(endedAt)
        return out(speech.take(.init(microphone: samples, reference: reference, referenceWorks: hasPlayed, volume: volume)))
    }

    /// `hasSound`: nil when something is sent to the loudspeaker and what it is did not come.
    private func note(_ hasSound: Bool?, endedAt: UInt64) {
        guard let hasSound else { return }
        let from = endedAt - min(endedAt, Self.length)
        stretches.withLock {
            if let last = $0.last, last.hasSound == hasSound, last.to <= endedAt, last.to + Self.hole >= from {
                $0[$0.count - 1].to = endedAt
            } else {
                $0.append(Stretch(from: from, to: endedAt, hasSound: hasSound))
            }
            $0.removeAll { $0.to + Self.kept < endedAt }
        }
    }

    /// Whether something this computer played was heard in the room between two moments of `WindowsAudioInput.hostTimeNanos`, be it
    /// for a part of that time. Nil when nobody knows: the microphone was closed, or it is not known what played.
    func cameOut(from start: UInt64, to end: UInt64) -> Bool? {
        stretches.withLock { stretches in
            if stretches.contains(where: { $0.hasSound && $0.from < end && $0.to + Self.trail > start }) { return true }
            var known = start
            for stretch in stretches where stretch.to > start && stretch.from < end {
                guard stretch.from <= known + Self.hole else { return nil }
                known = max(known, stretch.to)
            }
            return known > start && known + Self.hole >= end ? false : nil
        }
    }

    /// What is still in it, when nothing more comes.
    func finish() -> (samples: [Float], endedAt: UInt64) {
        defer { speech = nil }
        return out(speech?.finish() ?? [])
    }

    private func out(_ ready: [CleanSpeech.Ready]) -> (samples: [Float], endedAt: UInt64) {
        guard let last = inside.prefix(ready.count).last else { return ([], 0) }
        inside.removeFirst(ready.count)
        evidence.sent(ready.count, endingAt: Double(last))
        return (ready.flatMap(\.samples), last)
    }

    /// Who said `words`, heard over what this computer plays, by when each was (`Transcript.wordTimes`): first what the sound shows,
    /// and when that is not enough, whether they are the words that were playing, which `read` writes down. The rules are the ones
    /// of `MusicFilter.whoSaid` in the Mac layer. Nil when nobody can tell.
    func whoSaid(_ words: String, at times: [UInt64]?, read: ParakeetHearing?) async -> MeasuredVoice? {
        guard let times, let first = times.min() else { return nil }
        let measured = await compare(words, at: times, read: read)
        // What came out through another output is in nothing that was compared.
        guard measured?.isSomebodyNear == true, let last = elsewhere.withLock({ $0 }), last + Self.echo >= first else { return measured }
        return nil
    }

    private func compare(_ words: String, at times: [UInt64], read: ParakeetHearing?) async -> MeasuredVoice? {
        let reading = evidence.reading(ofWordsAt: times), knowsTheDelay = evidence.knowsTheDelay(ofWordsAt: times)
        // Of a sound that comes out later than the canceller follows, what is left is all of it.
        if let measured = reading.origin.measured, knowsTheDelay || measured == .silence { return measured }
        let known = knowsTheDelay ? reading.rhythm : nil
        let found = known == nil ? evidence.delay(ofWordsAt: times) : nil
        let late = knowsTheDelay ? 0 : found?.seconds, rhythm = known ?? found?.rhythm
        let before = late == nil ? PlayedWords.beforeWhenLate : PlayedWords.before
        guard let read, let played = evidence.played(around: times.map { $0 - min($0, UInt64((late ?? 0) * 1e9)) }, lead: before + Self.margin,
                                                     trail: PlayedWords.after, needsTheLead: late == nil),
              let said = try? await read(played.samples) else { return nil }
        let spoken = said.text.isEmpty ? [] : SpokenWord.words(
            of: said.text, times: said.wordMarks.map { played.start + (late ?? 0) + Double($0) / EchoCanceller.sampleRate })
        guard let comparison = PlayedWords.compare(SpokenWord.words(of: words, times: times.map { Double($0) / 1e9 }), played: spoken,
                                                   before: before) else { return nil }
        WindowsTrace.log("voice: words compared=\(comparison.compared) origin=\(comparison.origin) rhythm=\(rhythm.map { String(format: "%.2f", $0) } ?? "?")")
        switch comparison.origin {
        case .loudspeaker: return .loudspeaker
        case .partly: return .mixed
        // One word may be the played one written another way ("OK" for "Okay").
        case .room where comparison.compared < 2 && !comparison.isOneClearWord && !spoken.isEmpty: return .partly
        // Asked over what has no words too, unlike on the Mac: this reader wrote nothing of some pieces of a film, whose own words
        // had a rhythm of 0.7 to 0.9 with it. Nobody's over music went above 0.3.
        case .room: return VoiceEvidence.isSomebody(rhythm: rhythm, knowsTheDelay: knowsTheDelay, words: comparison.compared) ? .room : .partly
        }
    }

    /// Seconds more of what played: a word that starts right at its edge is not understood.
    private static let margin = 0.2
    /// What it left in the room may still be heard, and the moment of a word is not exact.
    private static let echo: UInt64 = 1_000_000_000

    /// How long a block is.
    private static let length = UInt64(block) * 1_000_000_000 / 16_000
    /// The question a "yes" answers was on the screen for less than this.
    private static let kept: UInt64 = 60_000_000_000
    /// Shorter than any word.
    private static let hole: UInt64 = 100_000_000
    /// What was sent to a loudspeaker still comes out for this long after it was silenced, and the slowest ones take half a second.
    private static let trail: UInt64 = 500_000_000
}
