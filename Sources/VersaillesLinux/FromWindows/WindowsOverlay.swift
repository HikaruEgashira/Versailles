// PORT: an older form of `VersaillesWindows/WindowsOverlay.swift`, until Linux has what that one asks of the system.
import CWinNative
import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime

/// One action delivered by the native Win32 shell (tray menu, global hotkey,
/// invocation bar, settings window, pill buttons).
public enum WindowsUIAction: Sendable, Equatable {
    /// Pill "Parar" button or tray "Parar agente".
    case stopRequested
    /// Pill confirmation card button; `requestID` matches `ConfirmationRequest.id`.
    case confirmationResolved(requestID: String, approved: Bool)
    /// The shortcut of the bar (`setShortcut`), or tray "Falar agora".
    case hotkeyPressed
    /// The keys of the shortcut as they move, for who holds them to talk. `at` is on the clock of `MicrophoneTail`.
    case shortcut(ShortcutPhase, at: UInt64)
    /// Text submitted in the invocation bar, and the programs tagged in it with `@`.
    case invocationTextSubmitted(String, mentioning: [MentionedApplication] = [], answering: QuestionOnScreen? = nil)
    /// Invocation bar "Falar" button.
    case invocationVoiceToggle
    /// Tray "Configurações…", or the app was opened again.
    case openSettings
    /// Tray "Assistente inicial…".
    case openOnboarding
    /// Tray "Sair".
    case quitRequested
    /// Invocation bar cancelled with Esc.
    case invocationCancelled
    /// The bar that was listening is typed into or closed.
    case invocationListeningStopped
    /// The bar came, by the shortcut or from the icon.
    case invocationOpened
    /// Nobody is at the computer any more: it was locked, went to sleep or has another user.
    case personLeft
    /// And is back, with what is shown on the screen again.
    case personReturned
    /// The screen only went dark: nobody locked it.
    case screenDarkened
    /// Something done in the Settings window: `"id\tvalue"`.
    case settingsChanged(String)
}


/// The agent's floating UI: status pill, highlights, pointer guide and
/// interactive confirmations, backed by `WindowsUIHost`.
///
/// In `headless` mode (or with no host) every visual call is a no-op, but
/// `requestConfirmation` still suspends until resolved or expired so the
/// coordinator's own timeout semantics are preserved.
public final class WindowsOverlay: Overlay, @unchecked Sendable {
    private let lock = NSLock()
    private let host: WindowsUIHost?
    private let headless: Bool
    /// Called when the pill's stop button (or tray "Parar agente") arrives
    /// through `handleAction`.
    public let onStop: (@Sendable () -> Void)?
    /// The Mac's gate, as it is: one question at a time, none expired, blocked or with nothing to ask, and only a yes in time.
    @MainActor private lazy var gate = ConfirmationGate()
    private var presentedQuestion: Foundation.UUID?
    /// Which showing of that question is on the screen.
    private var presentedToken: Foundation.UUID?
    /// Nothing else was drawn in its place since.
    private var isQuestionDrawn = false
    private var invitation: (question: Foundation.UUID, text: String)?
    private var currentHint: String?
    /// What the held shortcut hears, in the place of the hint.
    private var answerWords: String?
    /// When the answer on the screen will have been read, as the extension counts it.
    private var answerIsRead: ContinuousClock.Instant?

    public init(host: WindowsUIHost? = nil, headless: Bool = false, onStop: (@Sendable () -> Void)? = nil) {
        self.host = host
        self.headless = headless
        self.onStop = onStop
    }

    // MARK: - Overlay protocol

    public func show(state: AgentState, detail: String?) async {
        if state != .awaitingConfirmation { lock.withLock { isQuestionDrawn = false } }
        host?.overlayShow(stateCode: Self.stateCode(for: state), detail: detail.map { Self.drawn(Self.asCalledHere($0)) })
    }

    /// The shared texts call it as the Mac's menu does. The window here is "Configurações", and Ubuntu has another program called "Ajustes".
    static func asCalledHere(_ text: String) -> String { text.replacingOccurrences(of: "Ajustes › Provedores", with: "Configurações › Provedores") }

    public func highlight(_ rect: Rect, style: HighlightStyle) async {
        let styleCode: Int32
        switch style {
        case .outline: styleCode = 0
        case .fill: styleCode = 1
        case .pulse: styleCode = 2
        }
        host?.overlayHighlight(
            x: rect.origin.x, y: rect.origin.y,
            width: rect.size.width, height: rect.size.height,
            style: Int(styleCode)
        )
    }

    public func showPointerIntent(at point: Point) async {
        host?.overlayPointerIntent(x: point.x, y: point.y)
    }

    public func requestConfirmation(_ request: ConfirmationRequest) async -> Bool {
        await ask(request) {}
    }

    public func requestConfirmation(_ request: ConfirmationRequest, onScreen: @escaping @Sendable () -> Void) async -> Bool {
        await ask(request, onScreen: onScreen)
    }

    @MainActor
    private func ask(_ request: ConfirmationRequest, onScreen: @Sendable () -> Void) async -> Bool {
        var presentation: Foundation.UUID?
        let approved = await gate.ask(request) { token in
            presentation = token
            present(request, token)
            onScreen()
        }
        // A newer question may have taken this one's place: its card stays.
        let wasOnScreen = lock.withLock { () -> Bool in
            guard let presentation, presentedToken == presentation else { return false }
            (presentedQuestion, presentedToken, invitation) = (nil, nil, nil)
            (currentHint, answerWords) = (nil, nil)
            return isQuestionDrawn
        }
        if wasOnScreen { host?.overlayHide() }
        return approved
    }

    private func present(_ request: ConfirmationRequest, _ token: Foundation.UUID) {
        let invited = lock.withLock { () -> String? in
            (presentedQuestion, presentedToken, isQuestionDrawn) = (request.id, token, true)
            (currentHint, answerWords) = (nil, nil)
            return invitation?.question == request.id ? invitation?.text : nil
        }
        guard !headless else { return }
        host?.overlayConfirm(requestID: request.id.uuidString, summary: Self.drawn(request.onScreen), risk: Self.riskLabel(request.risk),
                             timeoutSeconds: max(1, Int(request.expiresAt.timeIntervalSinceNow.rounded(.up))))
        if let invited { host?.overlayConfirmInvitation(invited) }
    }

    public func showConfirmationHint(_ text: String) async {
        let shown = lock.withLock { () -> (token: Foundation.UUID, again: Bool)? in
            guard let presentedToken else { return nil }
            defer { (currentHint, answerWords) = (text, nil) }
            return (presentedToken, currentHint == text)
        }
        guard let shown else { return }
        // The same words again: the line goes out for a moment, or nobody would see that they were heard.
        if shown.again {
            host?.overlayConfirmHint(" ")
            try? await Task.sleep(for: ConfirmationGate.blink)
            guard lock.withLock({ presentedToken == shown.token && currentHint == text }) else { return }
        }
        host?.overlayConfirmHint(text)
    }

    public func giveMoreTime(to question: Foundation.UUID, until deadline: Date) async {
        guard let token = lock.withLock({ presentedQuestion == question ? presentedToken : nil }) else { return }
        await gate.giveMoreTime(until: deadline, token: token)
        guard !headless else { return }
        host?.overlayConfirmMoreTime(seconds: max(1, Int(deadline.timeIntervalSinceNow.rounded(.up))))
    }

    public func inviteSpokenAnswer(_ text: String?, to question: Foundation.UUID) async {
        let apply = lock.withLock { () -> Bool in
            invitation = text.map { (question, $0) }
            return presentedQuestion == question
        }
        guard apply, !headless else { return }
        host?.overlayConfirmInvitation(text)
    }

    /// A question waits for its answer on the pill.
    var isAsking: Bool { lock.withLock { presentedQuestion != nil } }

    /// What the held shortcut hears, under the question; nil gives the line back. The question itself does not move.
    func showAnswerWords(_ words: String?) {
        let line = lock.withLock { () -> String? in
            guard presentedQuestion != nil, answerWords != words else { return nil }
            answerWords = words
            return words.map(Self.drawn) ?? currentHint ?? ""
        }
        if let line, !headless { host?.overlayConfirmHint(line, isHeard: words != nil) }
    }

    /// What was said before is still becoming words.
    func showTranscribing() {
        host?.overlayShow(stateCode: Self.stateCode(for: .thinking),
                          title: appText("Ainda transcrevendo", "Still transcribing"),
                          detail: appText("Esc cancela", "Esc cancels"))
    }

    /// The line currently under the question (what is heard, then the hint, take precedence over the invitation).
    var presentedHint: String? {
        lock.withLock {
            guard let question = presentedQuestion else { return nil }
            if let answerWords { return answerWords }
            if let currentHint, !currentHint.isEmpty { return currentHint }
            return invitation?.question == question ? invitation?.text : nil
        }
    }

    public func showAnswer(_ text: String, isComplete: Bool) async {
        lock.withLock { answerIsRead = .now + (isComplete ? .milliseconds(min(max(text.count * 60, 6_000), 60_000)) : .seconds(60)) }
        host?.overlayAnswer(Self.asCalledHere(text), isComplete: isComplete)
    }

    /// "De nada!": seen at a glance.
    public func showCourtesy(_ text: String) async {
        host?.overlayAnswer(text, isComplete: true, isBrief: true)
    }

    public func hide() async {
        host?.overlayHide()
    }

    var hasAnAnswer: Bool { lock.withLock { answerIsRead.map { .now < $0 } == true } }

    /// The microphone still open after a request, under what the pill shows (`LinuxUIHost.overlayOpenMicrophone`).
    public func showOpenMicrophone(remaining: Int, total: Int, face: OpenWindowHearing.Face = .ready, ofTheSession: Bool = false) {
        guard !headless else { return }
        let face: OpenWindowHearing.Face = switch face {
        case .ready: .ready
        case let .words(words): .words(Self.drawn(words))
        case let .explanation(line): .explanation(Self.drawn(line))
        }
        host?.overlayOpenMicrophone(remaining: remaining, total: total, face: face, ofTheSession: ofTheSession)
    }

    public func hideOpenMicrophone() { host?.hideOpenMicrophone() }

    /// Something short from the app itself, with nothing going on: read once, it leaves by itself. False when the place is
    /// taken.
    public func showNotice(_ title: String, _ text: String) -> Bool {
        guard !isAsking, !headless else { return false }
        return host?.overlayNotice(title: Self.drawn(title), text: Self.drawn(text)) ?? false
    }

    // MARK: - Extras

    /// Live microphone level (0...1) for the pill's listening animation.
    public func setAudioLevel(_ level: Float) {
        host?.setAudioLevel(level)
    }

    /// True when the point is on our own overlay UI; used to filter
    /// `userActivityWithPoint` before it reaches the interrupt detector.
    public func isOwnPoint(_ point: Point) -> Bool {
        host?.isOwnPoint(x: point.x, y: point.y) ?? false
    }

    /// Resolves a pending `requestConfirmation`, exactly once. Called by the
    /// host action routing (`handleAction`) and directly by tests.
    public func resolveConfirmation(id: String, approved: Bool) {
        guard let token = lock.withLock({ presentedQuestion?.uuidString == id ? presentedToken : nil }) else { return }
        Task { @MainActor [weak self] in self?.gate.answer(approved, token: token) }
    }

    /// Routes one `WindowsUIAction` arriving from `WindowsUIHost.onAction`.
    /// Confirmation actions resolve the pending card; the stop action reaches
    /// `onStop`. Everything else is left for the caller's own switch.
    public func handleAction(_ action: WindowsUIAction) {
        switch action {
        case let .confirmationResolved(requestID, approved):
            resolveConfirmation(id: requestID, approved: approved)
        case .stopRequested:
            // At once, whatever the session is waiting for.
            declinePresentedConfirmation()
            onStop?()
        default:
            break
        }
    }

    /// Number of confirmations still waiting for a resolution (tests/diagnostics).
    public var pendingConfirmationCount: Int {
        lock.withLock { presentedToken == nil ? 0 : 1 }
    }

    /// Say no to the question on the screen, never yes. Nothing when there is none.
    public func declinePresentedConfirmation() {
        guard let id = lock.withLock({ presentedQuestion?.uuidString }) else { return }
        resolveConfirmation(id: id, approved: false)
    }

    // MARK: - Mapping helpers

    /// Words as they may be on the screen: with no key, password, card or identity number.
    static func drawn(_ text: String) -> String {
        PlainPassword.hidden(in: PrivacyRedactor().redactText(Redactor.redact(text)).text)
            .replacingOccurrences(of: "<redacted[a-z:-]*>", with: PlainPassword.mask, options: .regularExpression)
    }

    static func stateCode(for state: AgentState) -> Int {
        switch state {
        case .idle: return 0
        case .listening: return 1
        case .thinking: return 2
        case .acting: return 3
        case .awaitingConfirmation: return 4
        case .interrupted: return 6
        case .error: return 7
        }
    }

    static func riskLabel(_ risk: RiskLevel) -> String {
        switch risk {
        case .none: return "none"
        case .low: return "low"
        case .medium: return "medium"
        case .high: return "high"
        case .blocked: return "blocked"
        }
    }
}

/// The visible cursor that travels to each point before the real mouse acts. The extension moves it with the frames of the screen
/// (`cursor.js`), and says how long it takes.
public actor WindowsPointerGuide: PointerGuide {
    private let host: WindowsUIHost?
    private let clock: any Clock<Duration>
    private let now: @Sendable () -> Duration
    private var ringEnd: Duration?

    public init(host: WindowsUIHost? = nil, clock: some Clock<Duration> = ContinuousClock()) {
        self.host = host
        self.clock = clock
        let origin = clock.now
        now = { origin.duration(to: clock.now) }
    }

    public func travel(to point: Point) async {
        guard !Task.isCancelled else { return }
        ringEnd = nil
        guard let time = await host?.arrowTravels(to: point), time > .zero else { return }
        // One frame more, so it was drawn there when the click goes out.
        try? await clock.sleep(for: time + .milliseconds(16))
    }

    public func click() async {
        guard !Task.isCancelled, let host else { return }
        host.arrow(.click)
        ringEnd = now() + .milliseconds(200)
    }

    public func beginTyping(near point: Point?) async {
        guard !Task.isCancelled else { return }
        ringEnd = nil
        host?.arrow(.type, point)
    }

    public func waitForClickPulse() async {
        // The last step may finish well after the ring started.
        guard let ringEnd else { return }
        let left = ringEnd - now()
        if left > .zero { try? await clock.sleep(for: left) }
    }

    public func finish() async {
        ringEnd = nil
        host?.arrow(.leave)
    }
}
