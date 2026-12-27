import CWinNative
import Foundation
import VersaillesCore
import VersaillesProviders
import VersaillesRuntime

/// A Parakeet model on this computer (`WindowsVoiceModel`): what is said never leaves it. It takes 800 MB to 1.2 GB of
/// memory and 1–3 s to load, so one engine serves every session.
final class WindowsParakeet: @unchecked Sendable {
    struct NativeResult: Sendable {
        var text: String
        var confidence: Double?
        var wordMarks: [Int]
        var wordMinLogProbs: [Float]?

        /// The engine's own is the mean over the pieces of words it wrote, so a longer text counts for more in several readings too.
        static func confidence(of readings: [(letters: Int, confidence: Double?)]) -> Double? {
            let said = readings.filter { $0.letters > 0 }, sure = said.compactMap { reading in reading.confidence.map { $0 * Double(reading.letters) } }
            guard !said.isEmpty, sure.count == said.count else { return nil }
            return sure.reduce(0, +) / Double(said.reduce(0) { $0 + $1.letters })
        }
    }

    struct Hooks: Sendable {
        var load: @Sendable (_ path: String, _ threads: Int32, _ blankPenalty: Float) -> UnsafeMutableRawPointer?
        var lastFault: @Sendable () -> UInt32
        var unload: @Sendable (UnsafeMutableRawPointer?) -> Void
        var read: @Sendable (_ handle: UnsafeMutableRawPointer, _ samples: [Float], _ sampleRate: Int32) -> NativeResult?
        /// The wait before the idle unload.
        var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }

        static let live = Hooks(
            load: { versailles_win_parakeet_load($0, $1, $2) },
            lastFault: { versailles_win_parakeet_last_fault() },
            unload: { versailles_win_parakeet_unload($0) },
            read: { current, samples, sampleRate in
                var textPtr: UnsafeMutablePointer<CChar>?
                var confidence: Double = -1
                var marksPtr: UnsafeMutablePointer<Float>?
                var markCount: Int32 = 0
                var minLogsPtr: UnsafeMutablePointer<Float>?
                guard versailles_win_parakeet_read(current, samples, Int32(samples.count), sampleRate,
                                                   &textPtr, &confidence, &marksPtr, &markCount, &minLogsPtr) == 1,
                      let textPtr else {
                    return nil
                }
                defer {
                    versailles_win_free(textPtr)
                    if let marksPtr { versailles_win_free(marksPtr) }
                    if let minLogsPtr { versailles_win_free(minLogsPtr) }
                }
                let text = String(cString: textPtr).trimmingCharacters(in: .whitespacesAndNewlines)
                let marks: [Int]
                if let marksPtr, markCount > 0, sampleRate > 0 {
                    let rate = Double(sampleRate)
                    marks = UnsafeBufferPointer(start: marksPtr, count: Int(markCount)).map { seconds in
                        min(samples.count, max(0, Int((Double(seconds) * rate).rounded())))
                    }
                } else {
                    marks = []
                }
                let minLogs: [Float]? = minLogsPtr.flatMap { pointer in
                    guard markCount > 1 else { return nil }
                    return Array(UnsafeBufferPointer(start: pointer, count: Int(markCount - 1)))
                }
                return NativeResult(
                    text: text,
                    confidence: confidence >= 0 ? confidence : nil,
                    wordMarks: marks,
                    wordMinLogProbs: minLogs
                )
            }
        )
    }

    let folder: URL
    private let threads: Int32
    private let wholeSeconds: Int
    private let idleTimeout: Duration
    private let keepLoaded: @Sendable () -> Bool
    private let personalWords: @Sendable () -> PersonalWords
    private let verify: (@Sendable () -> Bool)?
    private let onLoadFailed: (@Sendable () -> Void)?
    private let hooks: Hooks
    private let queue = DispatchQueue(label: "versailles.parakeet", qos: .userInitiated)
    private let lock = NSLock()
    private var handle: UnsafeMutableRawPointer?
    private var failedToLoad = false
    private var pendingReads = 0
    private var idleTask: Task<Void, Never>?

    private final class LoadGate: @unchecked Sendable {
        private let lock = NSLock()
        private var activeLoads: [String: Int] = [:]
        private var removalBlocks: [String: Int] = [:]
        private var removalWaiters: [String: [CheckedContinuation<Void, Never>]] = [:]

        func enterLoad(key: String) -> Bool {
            lock.withLock {
                guard removalBlocks[key, default: 0] == 0 else { return false }
                activeLoads[key, default: 0] += 1
                return true
            }
        }

        func isRemovalBlocked(key: String) -> Bool {
            lock.withLock { removalBlocks[key, default: 0] > 0 }
        }

        func leaveLoad(key: String) {
            let waiters = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
                let remaining = activeLoads[key, default: 0] - 1
                if remaining > 0 {
                    activeLoads[key] = remaining
                    return []
                }
                activeLoads.removeValue(forKey: key)
                return removalWaiters.removeValue(forKey: key) ?? []
            }
            for waiter in waiters { waiter.resume() }
        }

        func beginRemoval(key: String) async {
            await withCheckedContinuation { continuation in
                let resumeNow = lock.withLock { () -> Bool in
                    removalBlocks[key, default: 0] += 1
                    guard activeLoads[key, default: 0] > 0 else { return true }
                    removalWaiters[key, default: []].append(continuation)
                    return false
                }
                if resumeNow { continuation.resume() }
            }
        }

        func endRemoval(key: String) {
            lock.withLock {
                let remaining = removalBlocks[key, default: 0] - 1
                if remaining > 0 { removalBlocks[key] = remaining } else { removalBlocks.removeValue(forKey: key) }
            }
        }
    }

    private static let loadGate = LoadGate()

    static func folderKey(_ folder: URL) -> String {
        folder.standardizedFileURL.path.replacingOccurrences(of: "/", with: "\\").lowercased()
    }

    static func enterLoad(key: String) -> Bool { loadGate.enterLoad(key: key) }

    private static func isRemovalBlocked(key: String) -> Bool { loadGate.isRemovalBlocked(key: key) }

    static func leaveLoad(key: String) { loadGate.leaveLoad(key: key) }

    /// Blocks new loads of `folder` and waits for any load already running to finish, so removal never races it.
    static func beginRemoval(of folder: URL) async {
        await loadGate.beginRemoval(key: folderKey(folder))
        // After the loads under way ended, so that none of them remembers a file again.
        WindowsVoiceModels.forgetPassedFiles(in: folder)
    }

    /// Allows future loads of `folder` again after removal or replacement finishes.
    static func endRemoval(of folder: URL) {
        loadGate.endRemoval(key: folderKey(folder))
    }

    var didFailToLoad: Bool { lock.withLock { failedToLoad } }
    var isLoaded: Bool { lock.withLock { handle != nil } }
    var hasUnloadScheduled: Bool { lock.withLock { idleTask != nil } }

    /// 16 kHz audio, only if the model is loaded. Nil if it is not, or on a failure.
    func readNow(_ samples: [Float]) async -> PlayedSpeech.Reading? {
        guard isLoaded, let reading = try? await read(samples) else { return nil }
        return .init(text: reading.text, times: reading.wordMarks.map { Double($0) / 16_000 })
    }

    /// Measured on Windows: 8 threads was slowest at every duration; 2–4 wins (1 s: 74 ms / 113 ms, 12 s: 639 ms / 520 ms).
    static func threadCount(cores: Int = ProcessInfo.processInfo.processorCount) -> Int32 {
        Int32(min(4, max(2, cores / 2)))
    }

    /// Starts loading at once, out of the way. Releases the ~700 MB model after `idleTimeout` unless `keepLoaded()` is true.
    /// `wholeSeconds`: up to this much sound is one reading, at the release. Of the lengths measured, 180 s is the first where
    /// the two engines that read in pieces took no more memory than that reading.
    init(
        folder: URL,
        threads: Int32 = WindowsParakeet.threadCount(),
        wholeSeconds: Int = 180,
        idleTimeout: Duration = .seconds(60),
        keepLoaded: @escaping @Sendable () -> Bool = { VoiceModelResidency.keepVoiceModelLoaded() },
        personalWords: @escaping @Sendable () -> PersonalWords = { .load() },
        verify: (@Sendable () -> Bool)? = nil,
        onLoadFailed: (@Sendable () -> Void)? = nil,
        hooks: Hooks = .live
    ) {
        self.folder = folder
        self.threads = threads
        self.wholeSeconds = wholeSeconds
        self.idleTimeout = idleTimeout
        self.keepLoaded = keepLoaded
        self.personalWords = personalWords
        self.verify = verify
        self.onLoadFailed = onLoadFailed
        self.hooks = hooks
        queue.async { [weak self] in
            guard let self else { return }
            if self.loadIfNeededOnQueue() != nil {
                self.scheduleUnloadIfNeeded()
            }
        }
    }

    deinit {
        idleTask?.cancel()
        hooks.unload(handle)
    }

    /// Applies a change to "Keep voice always ready" immediately (cancels or arms the one-shot idle unload).
    func residencyChanged() {
        scheduleUnloadIfNeeded()
    }

    /// Reloads the model when the shortcut is pressed after an idle unload and waits until it is ready.
    func prepareForListening() async {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                if self.loadIfNeededOnQueue() != nil { self.scheduleUnloadIfNeeded() }
                continuation.resume()
            }
        }
    }

    private func scheduleUnloadIfNeeded() {
        lock.withLock {
            idleTask?.cancel()
            idleTask = nil
            guard handle != nil, !keepLoaded() else { return }
            let timeout = idleTimeout
            idleTask = Task { [weak self, sleep = hooks.sleep] in
                do { try await sleep(timeout) } catch { return }
                self?.unloadIfIdle()
            }
        }
    }

    private func unloadIfIdle() {
        queue.async { [weak self] in
            guard let self else { return }
            let released = self.lock.withLock { () -> UnsafeMutableRawPointer? in
                self.idleTask = nil
                guard !self.keepLoaded(), self.pendingReads == 0, let current = self.handle else { return nil }
                self.handle = nil
                return current
            }
            guard let released else { return }
            self.hooks.unload(released)
            WindowsTrace.log("parakeet: released memory after idle")
        }
    }

    private var enginePath: String { folder.path.replacingOccurrences(of: "/", with: "\\") }

    /// Runs only on `queue`. Reloads after an idle unload; never retries after a real load failure.
    private func loadIfNeededOnQueue() -> UnsafeMutableRawPointer? {
        if let current = lock.withLock({ handle }) { return current }
        if lock.withLock({ failedToLoad }) { return nil }
        let key = Self.folderKey(folder)
        guard Self.enterLoad(key: key) else { return nil }
        defer { Self.leaveLoad(key: key) }
        let started = Date()
        if let verify, !verify() {
            lock.withLock { failedToLoad = true }
            WindowsTrace.log("parakeet: model files failed verification")
            if !Self.isRemovalBlocked(key: key) { onLoadFailed?() }
            return nil
        }
        guard let loaded = hooks.load(enginePath, threads, 0) else {
            let fault = hooks.lastFault()
            lock.withLock { failedToLoad = true }
            WindowsTrace.log(String(format: "parakeet: could not load the model fault=0x%08x", fault))
            // A file may be damaged in a way its stamp does not show: the next try reads them all.
            WindowsVoiceModels.forgetPassedFiles(in: folder)
            if !Self.isRemovalBlocked(key: key) { onLoadFailed?() }
            return nil
        }
        guard !Self.isRemovalBlocked(key: key) else {
            hooks.unload(loaded)
            return nil
        }
        lock.withLock { handle = loaded }
        WindowsTrace.log("parakeet: ready in \(Int(Date().timeIntervalSince(started) * 1000)) ms")
        return loaded
    }

    /// The model a second time, readier to write a word than nothing: it has the speech the first one left out, and also makes up
    /// words in noise, so it only reads again. It takes as much memory as the first: it is opened when a dictation needs it and closed with that dictation.
    /// `@unchecked Sendable`: `handle` never changes and is only used on `queue`.
    fileprivate final class SecondEngine: @unchecked Sendable {
        /// Nil when it could not be opened. It is not tried again for the same dictation.
        fileprivate let handle: UnsafeMutableRawPointer?
        private let queue: DispatchQueue
        private let unload: @Sendable (UnsafeMutableRawPointer?) -> Void

        fileprivate init(_ handle: UnsafeMutableRawPointer?, on queue: DispatchQueue, unload: @escaping @Sendable (UnsafeMutableRawPointer?) -> Void) {
            self.handle = handle
            self.queue = queue
            self.unload = unload
        }

        deinit {
            // The text of the dictation does not wait for it.
            nonisolated(unsafe) let handle = handle
            queue.async { [unload] in unload(handle) }
        }
    }

    private func openSecond() async -> SecondEngine {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                let key = Self.folderKey(folder), started = Date()
                var opened: UnsafeMutableRawPointer?
                if Self.enterLoad(key: key) {
                    defer { Self.leaveLoad(key: key) }
                    // The same checks as for the first one, but a failure here is not told: the words it read stay.
                    if verify?() ?? true { opened = hooks.load(enginePath, threads, 3) }
                    if opened != nil, Self.isRemovalBlocked(key: key) {
                        hooks.unload(opened)
                        opened = nil
                    }
                }
                WindowsTrace.log("parakeet: second engine \(opened == nil ? "not opened" : "opened") in \(Int(Date().timeIntervalSince(started) * 1000)) ms")
                continuation.resume(returning: SecondEngine(opened, on: queue, unload: hooks.unload))
            }
        }
    }

    /// Waits for the initial load attempt to finish.
    func waitUntilLoaded() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                continuation.resume(returning: lock.withLock { handle != nil })
            }
        }
    }

    /// The words in `chunks`; empty when there are none. While the model loads, it waits: the queue is the same.
    func words(in chunks: [AudioChunk]) async throws -> String {
        guard let format = chunks.first?.format else { return "" }
        guard chunks.allSatisfy({ $0.format == format }), format.encoding == .pcmInt16, format.channelCount > 0 else {
            throw VersaillesError.invalidInput("Parakeet cannot read this audio format")
        }
        let samples = Self.mono(chunks, channels: format.channelCount)
        return try await read(samples, sampleRate: Int32(format.sampleRate)).text
    }

    /// Up to `wholeSeconds`, one reading of all of it. Past that the time of a reading grows much faster than the sound: it is read
    /// in pieces (`nextPieceEnd`), and only the ones `progress` does not have.
    private func read(
        _ samples: [Float], sampleRate: Int32, progress: ParakeetProgress = ParakeetProgress()
    ) async throws -> ParakeetReading {
        guard !samples.isEmpty else { return ParakeetReading(text: "") }
        let words = personalWords()
        let whole: NativeResult
        if samples.count <= wholeSeconds * Int(sampleRate) {
            whole = try await readOnce(samples, sampleRate: sampleRate)
        } else {
            let window = Self.windowSeconds * Int(sampleRate)
            while samples.count - progress.pieces.end > window {
                try await readPiece(from: progress.pieces.end, of: samples, sampleRate: sampleRate, progress: progress)
            }
            var pieces = progress.pieces
            let last = try await readAll(pieces.end..<samples.count, of: samples, sampleRate: sampleRate, progress: progress)
            pieces.append(last, samples: samples.count - pieces.end)
            whole = pieces.joined
        }
        return ParakeetReading(
            text: words.isEmpty
                ? whole.text
                : PersonalWordsSoundFixer.fix(whole.text, words: words, wordMinLogProbs: whole.wordMinLogProbs),
            confidence: whole.confidence,
            wordMarks: whole.wordMarks
        )
    }

    /// Reads the piece of `samples` that begins at `start`, whose sound goes on after it, and keeps it in `progress`.
    private func readPiece(from start: Int, of samples: [Float], sampleRate: Int32, progress: ParakeetProgress) async throws {
        try Task.checkCancellation()
        let length = Self.nextPieceEnd(in: Array(samples[start..<start + Self.windowSeconds * Int(sampleRate)]), sampleRate: Int(sampleRate))
        let piece = try await readAll(start..<start + length, of: samples, sampleRate: sampleRate, progress: progress)
        progress.pieces.append(piece, samples: length)
    }

    /// One piece. Speech in it that came back with no words is looked for by the second engine: in the piece and, while some is
    /// still missing, in the 30 s that end with it and in the 30 s that begin with it. When that engine cannot be opened or
    /// fails, the piece stays as it was.
    private func readAll(
        _ piece: Range<Int>, of samples: [Float], sampleRate: Int32, progress: ParakeetProgress
    ) async throws -> NativeResult {
        let first = try await readOnce(Array(samples[piece]), sampleRate: sampleRate), window = Self.windowSeconds * Int(sampleRate)
        var speech = LostSpeech(samples[piece], reading: first, sampleRate: Int(sampleRate)), sounds = [piece]
        if piece.lowerBound > 0 { sounds.append(max(0, piece.upperBound - window)..<piece.upperBound) }
        if piece.upperBound < samples.count { sounds.append(piece.lowerBound..<min(samples.count, piece.lowerBound + window)) }
        for sound in sounds where speech.isMissing && !Task.isCancelled {
            let second = if let open = progress.pieces.second { open } else { await openSecond() }
            progress.pieces.second = second
            guard second.handle != nil, let again = try? await readOnce(Array(samples[sound]), sampleRate: sampleRate, with: second) else { break }
            speech.add(again, from: sound.lowerBound - piece.lowerBound)
        }
        return speech.whole
    }

    private static let windowSeconds = 30

    /// The middle of the quietest 0.3 s between 20 and 29 s, where a word is least likely to be cut. Only this window says
    /// where, so whoever reads it, ahead or at the end, cuts at the same sample; and more than a second is left after it.
    private static func nextPieceEnd(in window: [Float], sampleRate: Int) -> Int {
        func sample(_ hundredth: Int) -> Int { hundredth * sampleRate / 100 }
        let energy = (2_000..<2_900).map { at in window[sample(at)..<sample(at + 1)].reduce(Float(0)) { $0 + $1 * $1 } }
        let sums = (0...energy.count - 30).map { energy[$0..<$0 + 30].reduce(0, +) }
        let least = sums.min() ?? 0, first = sums.firstIndex(of: least) ?? 0
        // Exact silence is all as quiet: its middle is the farthest from the words around it.
        let equal = sums[first...].prefix { $0 == least }.count
        return sample(2_000 + first + (equal - 1) / 2 + 15)
    }

    /// One call of the engine, with no words of the person yet.
    private func readOnce(_ samples: [Float], sampleRate: Int32, with second: SecondEngine? = nil) async throws -> NativeResult {
        let filled = ParakeetReading.filledToOneSecond(samples, sampleRate: Int(sampleRate))
        lock.withLock {
            pendingReads += 1
            idleTask?.cancel()
            idleTask = nil
        }
        return try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                defer {
                    lock.withLock { pendingReads -= 1 }
                    scheduleUnloadIfNeeded()
                }
                guard let current = second?.handle ?? loadIfNeededOnQueue() else {
                    return continuation.resume(throwing: VersaillesError.providerUnavailable(
                        appText("Não deu para carregar esta voz. Abra Configurações › Voz e clique em Baixar de novo.",
                                "Could not load this voice. Open Settings › Voice and click Download again.")
                    ))
                }
                guard var result = hooks.read(current, filled, sampleRate) else {
                    return continuation.resume(throwing: VersaillesError.providerUnavailable(
                        appText("A voz não conseguiu ler o áudio. Tente baixar de novo em Configurações › Voz.",
                                "The voice could not read the audio. Try downloading it again in Settings › Voice.")
                    ))
                }
                result.wordMarks = result.wordMarks.map { min($0, samples.count) }
                continuation.resume(returning: result)
            }
        }
    }

    static func mono(_ chunks: [AudioChunk], channels: Int) -> [Float] {
        chunks.flatMap { chunk in
            chunk.data.withUnsafeBytes { bytes in
                let values = bytes.bindMemory(to: Int16.self)
                return stride(from: 0, to: values.count - channels + 1, by: channels).map { frame in
                    (0..<channels).reduce(Float(0)) { $0 + Float(values[frame + $1]) } / Float(channels) / 32_768
                }
            }
        }
    }
}

extension WindowsParakeet: ParakeetTranscribing {
    func transcribe(_ samples: [Float]) async throws -> (text: String, confidence: Double?) {
        let reading = try await read(samples, sampleRate: 16_000)
        return (reading.text, reading.confidence)
    }

    func read(_ samples: [Float]) async throws -> ParakeetReading {
        try await read(samples, sampleRate: 16_000)
    }
}

/// `words` goes unused: the engine puts the saved ones in each reading by itself.
extension WindowsParakeet: ParakeetWindowReading {
    func read(_ samples: [Float], words _: PersonalWords, progress: ParakeetProgress) async throws -> ParakeetReading {
        try await read(samples, sampleRate: 16_000, progress: progress)
    }

    /// The first one waits until there is more sound than one reading takes. The others bring the sound before the piece too: with
    /// the shortest piece, 30 s in all.
    func nextWindow(after progress: ParakeetProgress) -> Range<Int> {
        let start = progress.pieces.end, end = start + Self.windowSeconds * 16_000
        return max(0, start - Self.soundBefore)..<(start == 0 ? max(end, wholeSeconds * 16_000) : end)
    }

    func readAhead(_ window: [Float], words _: PersonalWords, progress: ParakeetProgress) async throws {
        try await readPiece(from: min(progress.pieces.end, Self.soundBefore), of: window, sampleRate: 16_000, progress: progress)
    }

    private static let soundBefore = 10 * 16_000
}

/// What `ParakeetProgress` keeps for this engine: plain values, good after the model leaves the memory, and the second engine,
/// which goes with it.
private struct ParakeetPieces: Sendable {
    var second: WindowsParakeet.SecondEngine?
    private var read: [(start: Int, result: WindowsParakeet.NativeResult)] = []
    /// The first sample not read yet.
    private(set) var end = 0

    mutating func append(_ result: WindowsParakeet.NativeResult, samples: Int) {
        read.append((end, result))
        end += samples
    }

    /// One reading, before the words of the person: a name may have been said across a cut.
    var joined: WindowsParakeet.NativeResult {
        let spoken = read.filter { !$0.result.text.isEmpty }
        guard spoken.count > 1 else {
            var only = (spoken.first ?? read[0]).result
            only.wordMarks = only.wordMarks.map { $0 + (spoken.first?.start ?? 0) }
            return only
        }
        let marks = spoken.map { piece in piece.result.wordMarks.map { $0 + piece.start } }
        let logs = spoken.compactMap(\.result.wordMinLogProbs)
        return .init(
            text: spoken.map(\.result.text).joined(separator: " "),
            confidence: WindowsParakeet.NativeResult.confidence(of: spoken.map { ($0.result.text.count, $0.result.confidence) }),
            // Each ends with where its last word does, and only the last of all is an end.
            wordMarks: marks.contains(where: \.isEmpty) ? [] : marks.flatMap { $0.dropLast() } + marks[marks.count - 1].suffix(1),
            wordMinLogProbs: logs.count == spoken.count ? logs.flatMap { $0 } : nil
        )
    }
}

private extension ParakeetProgress {
    var pieces: ParakeetPieces {
        get { kept as? ParakeetPieces ?? ParakeetPieces() }
        set { kept = newValue }
    }
}

/// Offline personal-words post-processor (V47) using the Mac's shared `SoundKey`.
/// sherpa-onnx greedy decoding takes no hotwords list, so uncertain 1–3 word stretches that sound closely like an entry
/// in `PersonalWords` are replaced after decoding while preserving surrounding punctuation.
enum PersonalWordsSoundFixer {
    private static let doubt: Float = -0.25
    private static let longestStretch = 3
    private static let tieMargin = 0.05

    private struct Token {
        let range: Range<String.Index>
        let normalized: String
    }

    static func fix(_ text: String, words: PersonalWords, wordMinLogProbs: [Float]? = nil) -> String {
        guard !words.isEmpty, !text.isEmpty else { return text }
        let entries = words.words.compactMap { word -> (text: String, words: [String], key: SoundKey, minSimilarity: Double)? in
            let parts = SoundKey.words(word)
            let key = SoundKey(words: parts)
            guard !parts.isEmpty, key.sounds.count > 1 else { return nil }
            let threshold = max(0.75, 0.6 + 0.2 * max(0, 4 - key.weight))
            return (word, parts, key, threshold)
        }
        guard !entries.isEmpty else { return text }

        let tokens = wordTokens(in: text)
        guard !tokens.isEmpty else { return text }
        let useLogProbs = wordMinLogProbs?.count == tokens.count

        struct Match { let tokenRange: Range<Int>; let charRange: Range<String.Index>; let replacement: String; let score: Double }
        var candidates: [Match] = []
        for first in tokens.indices {
            for last in first..<min(tokens.count, first + longestStretch) {
                let tokenRange = first..<(last + 1)
                if useLogProbs, let logs = wordMinLogProbs {
                    let worst = tokenRange.map { logs[$0] }.min() ?? 0
                    guard worst < doubt else { continue }
                }
                let heardWords = tokenRange.map { tokens[$0].normalized }
                if entries.contains(where: { $0.words.elementsEqual(heardWords) }) { continue }
                let key = SoundKey(words: heardWords)
                guard key.sounds.count > 1 else { continue }
                var best: (text: String, score: Double)?
                var tied = false
                for entry in entries {
                    let similarity = entry.key.similarity(to: key)
                    guard similarity >= entry.minSimilarity else { continue }
                    if let current = best {
                        if similarity > current.score + tieMargin {
                            best = (entry.text, similarity)
                            tied = false
                        } else if abs(similarity - current.score) <= tieMargin {
                            tied = true
                        }
                    } else {
                        best = (entry.text, similarity)
                    }
                }
                if let best, !tied {
                    let charRange = tokens[first].range.lowerBound..<tokens[last].range.upperBound
                    candidates.append(Match(tokenRange: tokenRange, charRange: charRange, replacement: best.text, score: best.score))
                }
            }
        }
        guard !candidates.isEmpty else { return text }

        var chosen: [Match] = []
        var taken: [Range<Int>] = []
        for candidate in candidates.sorted(by: { ($0.score, $0.tokenRange.count) > ($1.score, $1.tokenRange.count) }) {
            guard !taken.contains(where: { $0.overlaps(candidate.tokenRange) }) else { continue }
            taken.append(candidate.tokenRange)
            chosen.append(candidate)
        }
        var output = text
        for match in chosen.sorted(by: { $0.charRange.lowerBound > $1.charRange.lowerBound }) {
            output.replaceSubrange(match.charRange, with: match.replacement)
        }
        return output
    }

    private static func wordTokens(in text: String) -> [Token] {
        var tokens: [Token] = []
        var start: String.Index?
        var index = text.startIndex
        while index < text.endIndex {
            let char = text[index]
            if char.isLetter || char.isNumber {
                if start == nil { start = index }
            } else if let begin = start {
                let normalized = SoundKey.words(String(text[begin..<index])).joined()
                if !normalized.isEmpty { tokens.append(Token(range: begin..<index, normalized: normalized)) }
                start = nil
            }
            index = text.index(after: index)
        }
        if let begin = start {
            let normalized = SoundKey.words(String(text[begin..<text.endIndex])).joined()
            if !normalized.isEmpty { tokens.append(Token(range: begin..<text.endIndex, normalized: normalized)) }
        }
        return tokens
    }
}

/// Adapts a chunk closure (tests) to `ParakeetTranscribing` so every provider path shares `ParakeetSpeechSession`.
private struct ClosureTranscriber: ParakeetTranscribing {
    let hear: @Sendable ([AudioChunk]) async throws -> String

    func transcribe(_ samples: [Float]) async throws -> (text: String, confidence: Double?) {
        let format = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)
        var data = Data(capacity: samples.count * 2)
        for sample in samples {
            let scaled = max(-1, min(1, sample)) * 32_767
            let value = Int16(scaled.rounded()).littleEndian
            withUnsafeBytes(of: value) { data.append(contentsOf: $0) }
        }
        return (try await hear([AudioChunk(format: format, data: data, hostTimeNanos: 0)]), nil)
    }
}

/// Local-only Parakeet provider (V22b): never falls back to a network recognizer.
/// Conforms to `OnDeviceSpeechRecognizing` so wake listening, "pare" and open conversation accept only this form.
struct WindowsOnDeviceParakeetProvider: OnDeviceSpeechRecognizing {
    let id = ProviderID(rawValue: "windows-parakeet")
    let kind = ProviderKind.speechToText
    let displayName = "Parakeet (local)"
    let capabilities: Set<Capability> = [.speechToText, .audioInput]

    private let inference: any ParakeetTranscribing
    private let partials: ParakeetPartialPolicy?

    /// Avoids firing a pause partial at 200 ms right before `WakeVoiceGate`'s 500 ms hangover calls `finishInput()`:
    /// on a serial non-cancellable queue, that discarded partial stalls the final against `finalDrain` (800 ms).
    /// Periodic partials remain enabled so utterances longer than `verifyWindow` (3 s) are not dropped without text.
    static let wakePartials: ParakeetPartialPolicy = {
        var policy = ParakeetPartialPolicy.standard
        policy.interval = .milliseconds(1_500)
        policy.pause = .seconds(10)
        return policy
    }()

    init(inference: any ParakeetTranscribing, livePartials: Bool = true, partials: ParakeetPartialPolicy? = nil) {
        self.inference = inference
        self.partials = partials ?? (livePartials ? .standard : nil)
    }

    func supportedLocales() async -> [String] { WindowsParakeetProvider.languages.sorted() }

    func makeSession(locale: String, format: AudioFormat) async throws -> any SpeechToTextSession {
        guard WindowsParakeetProvider.knows(locale) else {
            throw VersaillesError.unsupported(appText(
                "Este modelo de voz não conhece o idioma \(locale)",
                "This voice model does not know the language \(locale)"
            ))
        }
        return ParakeetSpeechSession(
            locale: locale, format: format, providerID: id.rawValue,
            inference: inference, partials: partials
        )
    }
}

extension WindowsOnDeviceParakeetProvider: PlayedSpeechReading {
    func readNow(_ samples: [Float]) async -> PlayedSpeech.Reading? {
        await (inference as? WindowsParakeet)?.readNow(samples)
    }

    func read(_ sound: [AudioChunk]) async -> SecondReader.Reading? {
        guard let first = sound.first, first.format.sampleRate == 16_000, first.format.encoding == .pcmInt16 else { return nil }
        let samples = WindowsParakeet.mono(sound, channels: first.format.channelCount)
        guard !samples.isEmpty, let reading = try? await inference.read(samples) else { return nil }
        var heardAt = UtteranceClock(rate: 16_000)
        let bytesPerFrame = 2 * first.format.channelCount
        for chunk in sound {
            heardAt.append(chunk.data.count / bytesPerFrame, endingAt: chunk.hostTimeNanos)
        }
        return .init(text: reading.text, wordTimes: heardAt.times(ofSamples: reading.wordMarks))
    }
}

extension WindowsParakeetProvider: PlayedSpeechReading {
    func readNow(_ samples: [Float]) async -> PlayedSpeech.Reading? {
        await (inference as? WindowsParakeet)?.readNow(samples)
    }

    func read(_ sound: [AudioChunk]) async -> SecondReader.Reading? {
        await onlyHere.read(sound)
    }
}

/// Parakeet first (with the Mac's `ParakeetSpeechSession` for live partials and word times); the recognizer set up in
/// Settings, when there is one, takes the same audio only when Parakeet fails or does not know the language.
struct WindowsParakeetProvider: SpeechToTextProvider, SpeechPrewarming {
    let id = ProviderID(rawValue: "windows-parakeet")
    let kind = ProviderKind.speechToText
    let displayName = "Parakeet (local)"
    let capabilities: Set<Capability> = [.speechToText, .audioInput]
    /// The languages the model was trained on; it tells them apart by itself.
    static let languages: Set<String> = [
        "bg", "hr", "cs", "da", "nl", "en", "et", "fi", "fr", "de", "el", "hu", "it", "lv", "lt", "mt", "pl", "pt", "ro",
        "sk", "sl", "es", "sv", "ru", "uk",
    ]

    static func knows(_ locale: String) -> Bool { languages.contains(String(locale.prefix(2)).lowercased()) }

    private let inference: any ParakeetTranscribing
    let reserve: (any SpeechToTextProvider)?
    private let partials: ParakeetPartialPolicy?

    init(inference: any ParakeetTranscribing, reserve: (any SpeechToTextProvider)?, livePartials: Bool = true) {
        self.inference = inference
        self.reserve = reserve
        self.partials = livePartials ? .standard : nil
    }

    init(hear: @escaping @Sendable ([AudioChunk]) async throws -> String, reserve: (any SpeechToTextProvider)?, livePartials: Bool = false) {
        self.init(inference: ClosureTranscriber(hear: hear), reserve: reserve, livePartials: livePartials)
    }

    /// The same model, with nobody to take its place.
    var onlyHere: WindowsOnDeviceParakeetProvider { .init(inference: inference, livePartials: partials != nil) }

    func supportedLocales() async -> [String] { await reserve?.supportedLocales() ?? Self.languages.sorted() }

    func prepareForListening(locale _: String) async {
        await (inference as? WindowsParakeet)?.prepareForListening()
    }

    func makeSession(locale: String, format: AudioFormat) async throws -> any SpeechToTextSession {
        guard Self.knows(locale) else {
            guard let reserve else {
                throw VersaillesError.unsupported(appText(
                    "Este modelo de voz não conhece o idioma \(locale)",
                    "This voice model does not know the language \(locale)"
                ))
            }
            return try await reserve.makeSession(locale: locale, format: format)
        }
        let inner = ParakeetSpeechSession(
            locale: locale, format: format, providerID: id.rawValue,
            inference: inference, partials: partials, raisesAQuietVoice: true
        )
        let session = ReservedParakeetSession(inner: inner, locale: locale, format: format, reserve: reserve)
        await session.begin()
        return session
    }
}

/// Wraps the shared `ParakeetSpeechSession` so a failed local transcription falls back to `reserve` with the same audio,
/// while live partials, pause marks, word times and silence (empty final) stay untouched.
private actor ReservedParakeetSession: SpeechToTextSession {
    private let inner: ParakeetSpeechSession
    private let locale: String
    private let format: AudioFormat
    private let reserve: (any SpeechToTextProvider)?
    private var chunks: [AudioChunk] = []
    private var cancelled = false
    private var innerFailed = false
    private var innerStreamClosed = false
    private var expectedFinals = 0
    private var seenFinals = 0
    private var finalWaiters: [CheckedContinuation<Void, Never>] = []
    private var forwardingTask: Task<Void, Never>?
    nonisolated let marksPauses: Bool
    private let pair = AsyncThrowingStream<Transcript, Error>.makeStream(bufferingPolicy: .bufferingOldest(64))
    nonisolated var transcripts: AsyncThrowingStream<Transcript, Error> { pair.stream }

    init(inner: ParakeetSpeechSession, locale: String, format: AudioFormat, reserve: (any SpeechToTextProvider)?) {
        self.inner = inner
        self.locale = locale
        self.format = format
        self.reserve = reserve
        self.marksPauses = inner.marksPauses
    }

    func begin() {
        forwardingTask = Task { [weak self, stream = inner.transcripts] in
            do {
                for try await transcript in stream {
                    guard let self else { break }
                    await self.forwarded(transcript)
                }
            } catch {
                // `finishInput()` handles reserve fallback or surfaces the error.
            }
            await self?.innerStreamEnded()
        }
    }

    private func forwarded(_ transcript: Transcript) {
        if !cancelled && (!transcript.isFinal || !transcript.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
            pair.continuation.yield(transcript)
        }
        if transcript.isFinal {
            seenFinals += 1
            resumeFinalWaitersIfReady()
        }
    }

    private func innerStreamEnded() {
        innerStreamClosed = true
        resumeFinalWaitersIfReady()
    }

    private func resumeFinalWaitersIfReady() {
        guard innerStreamClosed || seenFinals >= expectedFinals else { return }
        let waiters = finalWaiters
        finalWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }

    private func waitForForwardedFinal() async {
        guard !innerStreamClosed, seenFinals < expectedFinals, !cancelled else { return }
        await withCheckedContinuation { continuation in
            finalWaiters.append(continuation)
        }
    }

    func append(_ chunk: AudioChunk) async throws {
        guard !cancelled else { throw VersaillesError.invalidInput("Speech session is cancelled") }
        guard chunk.format == format else { throw VersaillesError.invalidInput("Audio chunk format changed") }
        chunks.append(chunk)
        if !innerFailed {
            try await inner.append(chunk)
        }
    }

    func finishInput() async throws {
        guard !cancelled else { throw VersaillesError.invalidInput("Speech session is cancelled") }
        let buffered = chunks
        chunks = []
        if !innerFailed {
            let expectsFinal = !buffered.isEmpty
            if expectsFinal { expectedFinals += 1 }
            do {
                try await inner.finishInput()
                // Honor the SpeechToTextSession contract: return only after the final was yielded (or dropped if empty).
                if expectsFinal { await waitForForwardedFinal() }
                return
            } catch {
                if expectsFinal { expectedFinals -= 1 }
                WindowsTrace.log("parakeet: \(error); other recognizer: \(reserve != nil)")
                guard !cancelled else { return }
                innerFailed = true
                guard reserve != nil else {
                    pair.continuation.finish(throwing: error)
                    cancelled = true
                    throw error
                }
            }
        }
        guard let reserve else { return }
        let audio = OpenAISpeechToTextSession.withoutLeadingSilence(buffered)
        guard !audio.isEmpty else { return }
        do {
            let session = try await reserve.makeSession(locale: locale, format: format)
            for chunk in audio { try await session.append(chunk) }
            try await session.finishInput()
            await session.cancel()
            for try await transcript in session.transcripts where !cancelled {
                pair.continuation.yield(transcript)
            }
        } catch {
            guard !cancelled else { return }
            pair.continuation.finish(throwing: error)
            cancelled = true
            throw error
        }
    }

    func cancel() async {
        guard !cancelled else { return }
        cancelled = true
        chunks = []
        let waiters = finalWaiters
        finalWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
        await inner.cancel()
        await forwardingTask?.value
        forwardingTask = nil
        pair.continuation.finish()
    }
}
