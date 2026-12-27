import Foundation

/// Speech the engine leaves out: now and then a stretch of a piece, or all of it, comes back with no words, with no error and
/// whatever the cut was. The times of the words show it: a gap between them that has sound as loud as speech. Another reading
/// may have those words, and only what falls in a gap goes in, so no word already read is lost.
struct LostSpeech {
    private struct Word {
        var text: String
        var samples: Range<Int>
        var log: Float?
    }

    private let rate: Int
    private let count: Int
    /// Of each 10 ms.
    private let energy: [Float]
    private let loud: Float
    /// How sure of the words another reading has to be, on average.
    private let sure: Float
    private var words: [Word]
    /// What the first reading said, with what went in after.
    private(set) var whole: WindowsParakeet.NativeResult

    init(_ piece: ArraySlice<Float>, reading: WindowsParakeet.NativeResult, sampleRate: Int) {
        whole = reading
        rate = sampleRate
        count = piece.count
        let step = sampleRate / 100
        energy = stride(from: piece.startIndex, through: piece.endIndex - step, by: step).map { at in
            piece[at..<at + step].reduce(Float(0)) { $0 + $1 * $1 }
        }
        // 15 dB under the loud part of this piece: a pause is quieter, whatever the microphone.
        loud = energy.isEmpty ? 0 : energy.sorted()[energy.count * 9 / 10] * 0.03
        words = Self.words(of: reading, sampleRate: sampleRate)
        // Where the first one was less sure of its own words, the sound is worse for both.
        let logs = words.compactMap(\.log)
        sure = min(-0.5, logs.reduce(0, +) / Float(max(1, logs.count)) - 0.3)
    }

    /// Where there are 0.6 s of sound and no word. None when the engine does not say when the words were.
    private var gaps: [Range<Int>] {
        guard whole.text.isEmpty || !words.isEmpty else { return [] }
        return zip([0] + words.map(\.samples.upperBound), words.map(\.samples.lowerBound) + [count])
            .filter { $0 < $1 }.map { $0..<$1 }.filter { sound(in: $0) >= seconds(0.6) }
    }

    var isMissing: Bool { !gaps.isEmpty }

    /// Puts in what `reading` has in the gaps. `start`: where its sound begins in the piece, before it when negative.
    mutating func add(_ reading: WindowsParakeet.NativeResult, from start: Int) {
        let again = Self.words(of: reading, sampleRate: rate, from: start).filter { (0..<count).contains($0.samples.lowerBound) }
        for gap in gaps { add(again, in: gap, confidence: reading.confidence) }
    }

    private mutating func add(_ again: [Word], in gap: Range<Int>, confidence: Double?) {
        let place = words.firstIndex { $0.samples.lowerBound >= gap.upperBound } ?? words.count
        let before = words[..<place].suffix(4), after = words[place...].prefix(4)
        let near = gap.lowerBound - seconds(0.1)...gap.upperBound + seconds(0.1)
        var found = again.filter { near.contains(($0.samples.lowerBound + $0.samples.upperBound) / 2) }
        // The words on its sides may come again, not always written the same.
        if let same = (1...3).last(where: { $0 <= found.count && Self.ends(before, with: found.prefix($0)) }) { found.removeFirst(same) }
        if let same = (1...3).last(where: { $0 <= found.count && Self.starts(after, with: found.suffix($0)) }) { found.removeLast(same) }
        guard isSpeech(found, before: before.last, after: after.first) else { return }
        words.insert(contentsOf: found, at: place)
        let logs = words.compactMap(\.log), text = words.map(\.text).joined(separator: " ")
        whole = .init(
            text: text,
            confidence: WindowsParakeet.NativeResult.confidence(of: [
                (whole.text.count, whole.confidence), (max(0, text.count - whole.text.count), confidence),
            ]),
            wordMarks: words.map(\.samples.lowerBound) + [words[words.count - 1].samples.upperBound],
            wordMinLogProbs: logs.count == words.count ? logs : nil
        )
    }

    /// Noise comes back as words the engine is not sure of, or as a single one it may be sure of.
    private func isSpeech(_ found: [Word], before: Word?, after: Word?) -> Bool {
        let logs = found.compactMap(\.log)
        guard found.count > 1, logs.count == found.count, logs.reduce(0, +) / Float(logs.count) >= sure else { return false }
        // "36" takes longer to say than its letters: it would come again as "thirty six".
        let besideNumber = before?.text.last { $0.isLetter || $0.isNumber }?.isNumber == true || after?.text.first?.isNumber == true
        return found.count > 3 || !besideNumber
    }

    private static func ends(_ words: ArraySlice<Word>, with again: ArraySlice<Word>) -> Bool {
        let again = SoundKey.words(again.map(\.text).joined(separator: " "))
        return isSame(SoundKey.words(words.map(\.text).joined(separator: " ")).suffix(again.count), again)
    }

    private static func starts(_ words: ArraySlice<Word>, with again: ArraySlice<Word>) -> Bool {
        let again = SoundKey.words(again.map(\.text).joined(separator: " "))
        return isSame(SoundKey.words(words.map(\.text).joined(separator: " ")).prefix(again.count), again)
    }

    private static func isSame(_ some: ArraySlice<String>, _ others: [String]) -> Bool {
        let one = some.joined(), other = others.joined()
        guard !one.isEmpty, !other.isEmpty else { return false }
        return one == other || min(one.count, other.count) > 3
            && SoundKey(words: Array(some)).similarity(to: SoundKey(words: others)) >= 0.75
    }

    private func seconds(_ seconds: Double) -> Int { Int(seconds * Double(rate)) }

    /// How many samples of `range` are as loud as speech.
    private func sound(in range: Range<Int>) -> Int {
        let step = rate / 100
        return energy[min(energy.count, range.lowerBound / step)..<min(energy.count, range.upperBound / step)].count { $0 > loud } * step
    }

    /// The words of each mark of `reading`. A number has no mark of its own, nor have a few words that start with an accent: they
    /// go with the word before. Only the end of the last word is known; the others last what their letters take to say.
    private static func words(of reading: WindowsParakeet.NativeResult, sampleRate: Int, from offset: Int = 0) -> [Word] {
        let texts = reading.text.split(whereSeparator: \.isWhitespace).map(String.init), marks = reading.wordMarks.dropLast()
        guard let end = reading.wordMarks.last, !marks.isEmpty else { return [] }
        func letter(_ index: Int) -> Character? { texts[index].first { $0.isLetter || $0.isNumber } }
        var firsts = texts.indices.filter { letter($0) != nil }
        firsts = firsts.prefix(1) + firsts.dropFirst().filter { letter($0)?.isNumber == false }
        for index in firsts.dropFirst().filter({ letter($0)?.isASCII == false }) + firsts.dropFirst().reversed() where firsts.count > marks.count {
            firsts.removeAll { $0 == index }
        }
        // They do not match: one stretch of words, with no place in it to put others.
        guard firsts.count == marks.count else {
            return [Word(text: reading.text, samples: marks[0] + offset..<max(marks[0], end) + offset, log: reading.wordMinLogProbs?.min())]
        }
        let logs = reading.wordMinLogProbs.flatMap { $0.count == marks.count ? $0 : nil }
        return marks.indices.map { index in
            let text = texts[(index == 0 ? 0 : firsts[index])..<(index + 1 < firsts.count ? firsts[index + 1] : texts.count)].joined(separator: " ")
            let said = marks[index] + Int((0.1 + 0.06 * Double(letters(text))) * Double(sampleRate))
            let stop = index + 1 < marks.count ? min(marks[index + 1], said) : end
            return Word(text: text, samples: marks[index] + offset..<max(marks[index], stop) + offset, log: logs?[index])
        }
    }

    /// A figure, or a letter of an acronym, takes as long to say as seven letters.
    private static func letters(_ text: String) -> Int {
        text.split(separator: " ").reduce(0) { sum, word in
            let word = word.filter { $0.isLetter || $0.isNumber || $0 == "%" }, isCapital = word.map(\.isUppercase)
            return sum + zip(word, isCapital.indices).reduce(0) { sum, letter in
                let (letter, at) = letter
                let isInitial = isCapital[at] && (at > 0 && isCapital[at - 1] || at + 1 < isCapital.count && isCapital[at + 1])
                return sum + (letter.isNumber || letter == "%" || isInitial ? 7 : 1)
            }
        }
    }
}
