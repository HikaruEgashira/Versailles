import VersaillesRuntime

/// What the capsule of the microphone still open after a request says of what it hears: the words as they come, and why some of them
/// were no request. The rule and its times are the Mac's (`OpenWindowHearing`).
final class LinuxOpenWindow: Sendable {
    private struct State {
        var hearing = OpenWindowHearing()
        /// Nil: it is closed, and nothing judged late brings it back.
        var window: (until: ContinuousClock.Instant, total: Int, overlay: WindowsOverlay?)?
        var reading: Task<Void, Never>?
    }
    private let state = OSAllocatedUnfairLock(initialState: State())
    /// The phrase that calls, said in the reason that asks for it.
    private let name: @Sendable () -> String?
    private let sleep: @Sendable (Duration) async throws -> Void

    init(name: @escaping @Sendable () -> String? = { WakeSettings.load().phrases.first },
         sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        (self.name, self.sleep) = (name, sleep)
    }

    func opened(for seconds: Int, on overlay: WindowsOverlay?) {
        let until = ContinuousClock.now + .seconds(seconds)
        state.withLock {
            $0.window = (until, seconds, overlay)
            $0.hearing.windowOpened(until: until)
            draw($0)
        }
    }

    /// Whether it was open.
    @discardableResult
    func closed() -> Bool {
        state.withLock {
            defer { $0.window = nil }
            $0.reading?.cancel()
            return $0.window != nil
        }
    }

    func hear(_ heard: WakeHearing) {
        let name = name()
        state.withLock { state in
            guard state.window != nil else { return }
            let before = state.hearing.face
            let explains = state.hearing.hear(heard, name: name)
            if state.hearing.face != before { draw(state) }
            guard explains else { return }
            state.reading?.cancel()
            state.reading = Task { [weak self, sleep] in
                guard (try? await sleep(OpenWindowHearing.readingTime)) != nil else { return }
                self?.state.withLock {
                    guard !Task.isCancelled else { return }
                    $0.hearing.explanationRead()
                    self?.draw($0)
                }
            }
        }
    }

    /// With the lock held, so what is drawn last is what is so.
    private func draw(_ state: State) {
        guard let window = state.window else { return }
        let left = max(0, Int(((window.until - .now) / .seconds(1)).rounded(.up)))
        window.overlay?.showOpenMicrophone(remaining: min(left, window.total), total: window.total, face: state.hearing.face, ofTheSession: true)
    }
}
