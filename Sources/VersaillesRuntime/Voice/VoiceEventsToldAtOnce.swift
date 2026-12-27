import VersaillesCore

public extension AsyncStream where Element == VoiceEvent {
    /// The same events, with the words told to `heard` as they come, whatever the reader is still doing with the ones before: a "não"
    /// must not wait behind the "sim" being weighed. One reader, like the stream it wraps: when it stops, this one is let go too.
    /// `words`: told once `heard` knows of each.
    func telling(_ words: WordsOnTheirWay? = nil, _ heard: @escaping @Sendable (Transcript) async -> Void) -> AsyncStream<VoiceEvent> {
        let (events, line) = AsyncStream<VoiceEvent>.makeStream()
        let reading = Task {
            for await event in self {
                if case let .transcript(said) = event {
                    words?.came(said)
                    await heard(said)
                    words?.isRead(said)
                }
                line.yield(event)
            }
            line.finish()
        }
        line.onTermination = { _ in reading.cancel() }
        return events
    }
}
