import Foundation
import VersaillesCore

/// Decided safety-gate input shape carrying raw observation facts and provenance only.
///
/// Every semantic flag (`isSecureTextField`, `isSystemSecurityDialog`, `isOwnConfirmationUI`,
/// `isShellSurface`, `isSystemSettingsSurface`, `isPasswordManagerSurface`) is derived inside
/// `SafetyStepGate` from these raw facts.
public struct SafetyStepGateInput: Sendable {
    public var snapshot: AccessibilitySnapshot? {
        didSet { reading = GateReading() }
    }
    var reading = GateReading()
    /// Raw observation facts collected by the observation layer's `ScreenObserver`.
    public var observationMetadata: ObservationMetadata?
    public var focusedApp: AppRef?
    public var elementOwner: AppRef?
    public var now: Date

    public var injectionProbability: Double?
    public var clipboard: ClipboardAssessment?
    /// True when the current turn's planner/decision prompt included text read from the screen.
    /// The gate records persistent session contamination from this provenance fact.
    public var screenTextInPrompt: Bool
    /// Optional explicit provenance source when `screenTextInPrompt` is true.
    /// Defaults to `observationMetadata?.screenTextSource ?? .screen`.
    public var screenTextSource: ExternalContentSource?
    /// Per-step provenance from Core (`ActionStep.provenance` / `StepGateContext.stepProvenance`).
    public var stepProvenance: StepProvenance?

    public var resolvedElement: ScreenElement?
    public var url: URL?
    public var effectiveInput: EffectiveInputState?
    public var sensitiveFlows: Set<SensitiveFlow>
    public var expectedConfirmationTerms: [String]
    /// Coordinator hit-test facts for `.point` click/scroll targets and both
    /// drag endpoints (origin and destination), gathered on the raw tree before
    /// gate evaluation. They only ever add conservative facts: a hit on a secure
    /// field or on the agent's own UI must never be dropped by this adapter.
    public var pointHitIsSecure: Bool
    public var pointHitIsOwnVersaillesUI: Bool
    public var resolvedApplicationBundleID: String?
    /// Catalog display name for `.openApplication`, when the step resolves to an installed app.
    public var resolvedApplicationDisplayName: String?
    /// True when the app named by `.openApplication` appears in the person's own request.
    public var applicationNameFromUserRequest: Bool
    /// The person's own words for this turn, for the confirmation preferences.
    public var userRequestText: String?
    /// The turn of those words (`StepGateContext.turnID`).
    public var turnID: UUID?
    /// Who may have said those words (`StepGateContext.speaker`).
    public var speaker: RequestSpeaker
    /// The enrichment's web-page signal: fields there count as connected even without an address.
    public var isWebPage: Bool
    /// `StepGateContext.frontApplicationWasOpenedByThisRequest`.
    public var frontApplicationWasOpenedByThisRequest = false
    /// `StepGateContext.frontApplicationWasCopiedFromByThisRequest`.
    public var frontApplicationWasCopiedFromByThisRequest = false
    /// `StepGateContext.frontApplicationWasNamedToClose`.
    public var frontApplicationWasNamedToClose = false
    /// `StepGateContext.dragStartElementID`, `dragDestination`, and `screens`.
    public var dragStartElementID: ElementID?
    public var dragDestination: ScreenElement?
    public var screens: [Rect] = []
    /// `StepGateContext.followsSensitiveApplication`.
    public var followsSensitiveApplication = false
    /// `StepGateContext.linkAddress`.
    public var linkAddress: URL?
    /// `StepGateContext.again`.
    public var again: StepReread?

    public init(
        snapshot: AccessibilitySnapshot? = nil,
        observationMetadata: ObservationMetadata? = nil,
        focusedApp: AppRef? = nil,
        elementOwner: AppRef? = nil,
        now: Date = Date(),
        injectionProbability: Double? = nil,
        clipboard: ClipboardAssessment? = nil,
        screenTextInPrompt: Bool = false,
        screenTextSource: ExternalContentSource? = nil,
        stepProvenance: StepProvenance? = nil,
        resolvedElement: ScreenElement? = nil,
        url: URL? = nil,
        effectiveInput: EffectiveInputState? = nil,
        sensitiveFlows: Set<SensitiveFlow> = [],
        expectedConfirmationTerms: [String] = [],
        pointHitIsSecure: Bool = false,
        pointHitIsOwnVersaillesUI: Bool = false,
        resolvedApplicationBundleID: String? = nil,
        resolvedApplicationDisplayName: String? = nil,
        applicationNameFromUserRequest: Bool = false,
        userRequestText: String? = nil,
        turnID: UUID? = nil,
        speaker: RequestSpeaker = .person,
        isWebPage: Bool = false
    ) {
        self.speaker = speaker
        self.isWebPage = isWebPage
        self.userRequestText = userRequestText
        self.turnID = turnID
        self.snapshot = snapshot
        self.observationMetadata = observationMetadata
        self.focusedApp = focusedApp
        self.elementOwner = elementOwner
        self.now = now
        self.injectionProbability = injectionProbability
        self.clipboard = clipboard
        self.screenTextInPrompt = screenTextInPrompt
        self.screenTextSource = screenTextSource
        self.stepProvenance = stepProvenance
        self.resolvedElement = resolvedElement
        self.url = url
        self.effectiveInput = effectiveInput
        self.sensitiveFlows = sensitiveFlows
        self.expectedConfirmationTerms = expectedConfirmationTerms
        self.pointHitIsSecure = pointHitIsSecure
        self.pointHitIsOwnVersaillesUI = pointHitIsOwnVersaillesUI
        self.resolvedApplicationBundleID = resolvedApplicationBundleID
        self.resolvedApplicationDisplayName = resolvedApplicationDisplayName
        self.applicationNameFromUserRequest = applicationNameFromUserRequest
    }
}

/// The official `StepGate` implementation: adapts the deterministic `SafetyGate` to the
/// real-time loop port defined in `Loop/LoopPorts.swift`.
///
/// Anti-F1 architecture: `evaluate(step:input:)` and `evaluate(step:context:)` carry raw
/// observation facts and provenance only. Every semantic flag the safety policy needs — secure
/// fields, shell surfaces, system settings, password managers, system security dialogs and above
/// all the agent's own confirmation UI — is derived here, inside trusted safety code, by the
/// deterministic `SurfaceClassifier`. Wiring can starve the gate of evidence (which fails closed)
/// but can never silently disable a protection.
///
/// Additional responsibilities:
/// - resolves the target element from the snapshot (including `element.isFocused == true` fallback
///   when `snapshot.focusedElement == nil`, `input.resolvedElement?.id` for `.point` targets, and
///   the observation layer's raw `ObservationMetadata.focusedElement` when the focused element was pruned);
/// - evaluates system security dialogs, own confirmation UI, shell, settings and password-manager
///   surfaces conservatively across `elementOwner`, `focusedApp` and `snapshot?.app`;
/// - records prompt screen-text provenance and observed injection probability into the shared
///   `TaintTracker` *before* reading the taint state;
/// - treats planner steps whose textual payload came from screen text (`textFromScreen`) as
///   screen-read content for that evaluation only — synthesized contamination that never persists
///   in the tracker. Since 20/12/2026 22h20 a low-risk step on an ordinary surface (typing into a
///   note, a search field) then runs without asking; medium and high risk still need a physical
///   confirmation;
/// - re-redacts every string that leaves the adapter (defense in depth), derives deterministic
///   critical confirmation terms when the caller supplies none, and stamps the confirmation
///   expiration from the safety policy.
///
/// The adapter never cleans taint and never executes anything: it only evaluates.
public struct SafetyStepGate: StepGate {
    public let safetyGate: SafetyGate
    public let taintTracker: TaintTracker
    /// Identity used to recognize the agent's own UI. Injected in tests; in production it
    /// defaults to the current process plus the `dev.versailles` bundle family.
    public let ownProcessIdentity: AgentProcessIdentity
    /// The confirmation tab of Ajustes, read at every evaluation so a change applies to the next step.
    public let preferencesStore: any ConfirmationPreferencesStore
    private let requestFactory: ConfirmationRequestFactory
    private let requestLedger: RequestLedger
    private let redactor: PrivacyRedactor
    /// Gets one line when the gate asks or refuses (`SafetyLogFormatter.decisionLine`).
    private let diagnostics: (@Sendable (String) -> Void)?
    /// Reads again what is around one element, when the reading of the screen was cut (`AccessibilityReader.surroundings(of:)`).
    private let readAround: (@Sendable (ScreenElement) async -> AccessibilitySnapshot?)?
    /// How long what is around a button may take to be read again right before the press (`SecondLook`). Past it, the person is asked.
    private let longestSecondLook: Duration
    /// Whose keys, applications and dialogs the step is judged by.
    private let system: HostSystem

    public init(
        safetyGate: SafetyGate = SafetyGate(),
        taintTracker: TaintTracker = TaintTracker(),
        confirmationTimeout: Duration? = nil,
        ownProcessIdentity: AgentProcessIdentity = AgentProcessIdentity(),
        preferencesStore: any ConfirmationPreferencesStore = UserDefaultsConfirmationPreferencesStore(),
        diagnostics: (@Sendable (String) -> Void)? = nil,
        readAround: (@Sendable (ScreenElement) async -> AccessibilitySnapshot?)? = nil,
        longestSecondLook: Duration = .milliseconds(300),
        system: HostSystem = .current,
        requestLedger: RequestLedger = RequestLedger()
    ) {
        self.requestLedger = requestLedger
        self.system = system
        self.diagnostics = diagnostics
        self.readAround = readAround
        self.longestSecondLook = longestSecondLook
        self.preferencesStore = preferencesStore
        self.safetyGate = safetyGate
        self.taintTracker = taintTracker
        self.ownProcessIdentity = ownProcessIdentity
        self.requestFactory = ConfirmationRequestFactory(
            timeout: confirmationTimeout ?? safetyGate.policy.confirmationTimeout
        )
        self.redactor = PrivacyRedactor()
    }

    public func ran(_ step: ActionStep) async {
        await requestLedger.ran(step.id)
    }

    public func evaluate(step: ActionStep, context: StepGateContext) async -> StepGateDecision {
        await evaluate(step: step, input: Self.input(from: context))
    }

    public func lineBreaks(typedBy step: ActionStep, context: StepGateContext) async -> LineBreakRule {
        let input = Self.input(from: context), preferences = preferencesStore.load()
        let place = await safetyContext(for: step, input: input, preferences: preferences)
        // The words of the request may release one text, never each piece of it.
        let verdict = judge(step, in: place, input: input, taint: await taintTracker.state(), preferences: preferences, requestText: nil).verdict
        // A document that fills its page is known by what is around it, which only the judgement above believes or not.
        let isPlain = RiskClassifier.returnOnlyBreaksTheLine(in: place, policy: safetyGate.policy) || verdict == .allow && place.target.surroundings.isInADocument
        return LineBreakRule(isPlain: isPlain, isAsked: verdict != .allow)
    }

    public func runsUnseen(_ step: ActionStep, context: StepGateContext) async -> Bool {
        let input = Self.input(from: context)
        // On a page that seems to give orders, the model is asked again with the page in front of it.
        if let score = input.injectionProbability, !(score < safetyGate.policy.injectionLogThreshold) { return false }
        let asksAboutAll = ConfirmationPreferences(asksBefore: Set(ConfirmationCategory.allCases))
        let step = Self.checkingTheReply(step, on: input.snapshot)
        var taint = await taintTracker.state()
        // The model wrote it with a screen in its prompt.
        if case .clean = taint { taint = .contaminated(since: input.now, reasons: [.externalInstructions]) }
        let place = await safetyContext(for: step, input: input, preferences: asksAboutAll)
        let found = judge(step, in: place, input: input, taint: taint, preferences: asksAboutAll, requestText: nil)
        return found.verdict == .allow && found.risk <= .low
    }

    public func evaluateBeforePageWait(step: ActionStep, context: StepGateContext) async -> StepGateDecision? {
        guard step.origin == .planner || step.origin == .untrusted else { return await evaluate(step: step, context: context) }
        let input = Self.input(from: context)
        let step = Self.checkingTheReply(step, on: input.snapshot)
        let preferences = preferencesStore.load()
        let place = await safetyContext(for: step, input: input, preferences: preferences)
        let found = judge(step, in: place, input: input, taint: await taintTracker.state(), preferences: preferences,
                          requestText: input.userRequestText)
        // Blocked anyway, there is nothing to wait for.
        if found.verdict != .block && SuspiciousScreenTextPolicy.needsTheWholePage(
            step, found: found, context: place, applicationNamedByPerson: input.applicationNameFromUserRequest) { return nil }
        // No wait and no new observation: this is the same press, including what was just read around it.
        return await evaluate(step, input: input, preferences: preferences, place: place)
    }

    /// Maps the loop' raw-fact `StepGateContext` port into `SafetyStepGateInput`.
    private static func input(from context: StepGateContext) -> SafetyStepGateInput {
        let metadata = ObservationMetadata(
            focusedApp: context.focusedApp,
            focusedElement: context.focusedElement,
            elementOwners: context.elementOwners,
            secureElementIDs: context.secureElementIDs,
            focusedElementIsSecure: context.focusedElementIsSecure,
            ownVersaillesElementIDs: context.ownVersaillesElementIDs,
            containsScreenReadText: context.containsScreenReadText,
            screenTextSource: context.screenTextSource
        )
        var input = SafetyStepGateInput(
            snapshot: context.snapshot,
            observationMetadata: metadata,
            focusedApp: context.focusedApp,
            elementOwner: context.elementOwner,
            now: context.now,
            injectionProbability: context.injectionProbability,
            clipboard: context.clipboard,
            screenTextInPrompt: context.screenTextInPrompt,
            screenTextSource: context.screenTextSource,
            stepProvenance: context.stepProvenance,
            resolvedElement: context.resolvedElement,
            url: context.url,
            effectiveInput: context.effectiveInput,
            sensitiveFlows: context.sensitiveFlows,
            expectedConfirmationTerms: context.expectedConfirmationTerms,
            pointHitIsSecure: context.pointHitIsSecure,
            pointHitIsOwnVersaillesUI: context.pointHitIsOwnVersaillesUI,
            resolvedApplicationBundleID: context.resolvedApplicationBundleID,
            resolvedApplicationDisplayName: context.resolvedApplicationDisplayName,
            applicationNameFromUserRequest: context.applicationNameFromUserRequest,
            userRequestText: context.userRequestText,
            turnID: context.turnID,
            speaker: context.speaker,
            isWebPage: context.isWebPage
        )
        input.reading = context.reading
        input.frontApplicationWasOpenedByThisRequest = context.frontApplicationWasOpenedByThisRequest
        input.frontApplicationWasCopiedFromByThisRequest = context.frontApplicationWasCopiedFromByThisRequest
        input.frontApplicationWasNamedToClose = context.frontApplicationWasNamedToClose
        input.dragStartElementID = context.dragStartElementID
        input.dragDestination = context.dragDestination
        input.screens = context.screens
        input.followsSensitiveApplication = context.followsSensitiveApplication
        input.linkAddress = context.linkAddress
        input.again = context.again
        return input
    }

    /// Whether a page holds `element`; true too when nothing in the snapshot holds it, since then nobody knows.
    private static func isInsidePage(_ element: ScreenElement?, in snapshot: AccessibilitySnapshot?) -> Bool { pages(around: element, in: snapshot) != 0 }

    /// How many pages hold `element`, one inside another; nil when nothing in the snapshot holds it.
    private static func pages(around element: ScreenElement?, in snapshot: AccessibilitySnapshot?) -> Int? {
        guard let element, let elements = snapshot?.elements, let place = elements.firstIndex(where: { $0.id == element.id }) else { return nil }
        let holders = UnreadParts.holders(of: place, in: elements)
        return holders.isEmpty ? nil : holders.count { elements[$0].rawRole == "AXWebArea" }
    }

    /// Whether the screen may be taking a payment. A part that was not read may be the one that does.
    private static func mayTakeAPayment(_ snapshot: AccessibilitySnapshot?) -> Bool {
        guard let snapshot, !snapshot.truncated, snapshot.offscreenLeftOut != true else { return true }
        // The fields of a payment are often in a page of their own, out of reach.
        if snapshot.windowTitle.map(SubscriptionButton.tellsOfAPayment) == true || !UnreadParts.silentFrames(snapshot.elements).isEmpty { return true }
        let hasPage = snapshot.elements.contains { $0.rawRole == "AXWebArea" }
        return snapshot.elements.contains { element in
            let texts = [element.title, element.label, element.value, element.placeholder, element.help].compactMap { $0 }
            if texts.contains(where: SubscriptionButton.tellsOfAPayment) { return true }
            switch element.role {
            case .textField, .textArea, .comboBox:
                return PaymentAndIdentityData.isBlockedField(element, flows: [.checkout]) || texts.contains(where: SubscriptionButton.isAWayToPay)
            case .radio, .checkbox, .popUpButton: return texts.contains(where: SubscriptionButton.isAWayToPay)
            // A bookmark called "PayPal", in the browser's own bar, pays nothing.
            case .staticText, .button: return texts.contains(where: SubscriptionButton.isOnlyAWayToPay) && (!hasPage || isInsidePage(element, in: snapshot))
            default: return false
            }
        }
    }

    /// Whether something is written in a field of the page, other than a search.
    private static func isFilledIn(_ snapshot: AccessibilitySnapshot) -> Bool {
        snapshot.elements.contains { [.textField, .textArea, .comboBox].contains($0.role) && !ItemFlow.isEmpty($0) && !SearchFieldTargeting.isSearchField($0) && isInsidePage($0, in: snapshot) }
    }

    /// Whether the page is a form and not a conversation, whose words have rules of their own.
    private static func isAForm(_ snapshot: AccessibilitySnapshot, _ flows: Set<SensitiveFlow>) -> Bool {
        !flows.contains(.messaging) || snapshot.elements.contains { PlainForm.asksForAName($0) || PlainForm.asksForAnEmail($0) }
    }

    /// Whether the screen is of whoever is called `name`: in its title, in the field of who receives, or on the button.
    private static func names(_ name: [String], on snapshot: AccessibilitySnapshot, button: ScreenElement?) -> Bool {
        let places = [snapshot.windowTitle, button?.title, button?.label] + snapshot.elements.filter(PlainForm.isARecipient).map(\.value)
        return places.contains { $0.map { Set(PlainForm.words($0)).isSuperset(of: name) } == true }
    }

    /// Whether the screen says the name of any of `people`.
    private static func mentions(_ people: Set<String>, on snapshot: AccessibilitySnapshot) -> Bool {
        guard !people.isEmpty else { return false }
        return ([snapshot.windowTitle] + snapshot.elements.flatMap { [$0.title, $0.label, $0.value] }).contains { $0.map { !people.isDisjoint(with: PlainForm.words($0)) } == true }
    }

    /// Whether what was read of the screen has a card or a price by the month in it. A long profile is never read whole, and is no reason to ask.
    private static func showsAPayment(_ snapshot: AccessibilitySnapshot?, beside button: ScreenElement?) -> Bool {
        guard let snapshot else { return false }
        // A shop has prices all over, and its newsletter is free.
        if let button, PlainForm.isForNews(button, in: snapshot.elements) { return PlainForm.maySell(button, near: nil, page: snapshot.elements, title: snapshot.windowTitle) }
        // In a form that was filled in, a price anywhere is the price of it.
        if snapshot.windowTitle.map(PaidFollow.sells) == true || isFilledIn(snapshot) && PlainForm.showsAPrice(snapshot.elements, title: snapshot.windowTitle) { return true }
        return snapshot.elements.contains { element in
            [element.title, element.label, element.value].contains { $0.map { PaidFollow.sells($0) || SubscriptionButton.isACard($0) } == true }
        }
    }

    /// `target` with what is around it that may decide about `step`: the button its key stands for and, where the person chose not to be
    /// asked, whether sending may do something else too.
    private func lookingAround(
        _ target: TargetContext, for step: ActionStep, on snapshot: AccessibilitySnapshot, focused: ScreenElement?, maySendUnasked: Bool, reading: PaymentReading?
    ) async -> TargetContext {
        var target = target
        // The address of the page is the outer one's: a link of a page inside it may lead to that same page.
        if (Self.pages(around: target.element, in: snapshot) ?? 1) > 1 { (target.opensAnotherPage, target.leadsToAnotherPage) = (false, false) }
        func reasons(_ step: ActionStep, _ target: TargetContext) -> [SafetyReason] {
            RiskClassifier.classify(step: step, context: SafetyContext(target: target, now: .distantPast)).reasons
        }
        if let button = target.element, button.role == .button, KeyOnAButton.click(for: step, on: target, requestText: nil) != nil {
            target.dialogOnlyTells = DialogText.onlyTells(around: button, in: snapshot)
        }
        var own = reasons(step, target)
        // Where the key is known to send nothing, no button is its own. In a list of choices it may only choose, or send the form.
        let maySend = KeyOnAButton.typesReturn(step.action) && (!own.isEmpty || KeyOnAButton.sendsItsForm(target.element))
        var around = reading.map { PaymentReading.Around($0, target: target) }
        func charges(_ button: ScreenElement) -> Bool { around?.charges(button) == true }
        if maySend { target.returnButton = ComposerNeighborhood.returnButton(for: target, in: snapshot, charges: charges) }
        // What was left out may be that button, or be beside it. Only what is around the element is read again, once, and only where it
        // may decide: for the button of a field, whoever speaks.
        let isCut = snapshot.truncated || snapshot.offscreenLeftOut == true
        let isLookingForIt = isCut && maySend && target.returnButton == nil && target.element.map(ComposerNeighborhood.mayHaveAButton) == true
        var piece = isLookingForIt ? await look(around: target.element) : nil
        if let piece { target.returnButton = ComposerNeighborhood.returnButton(for: target, in: piece, charges: charges) }
        if let click = KeyOnAButton.click(for: step, on: target, requestText: nil) { own += reasons(click.step, click.target) }
        let before = KeyOnAButton.clickBeforeTyping(step, on: target)
        if let before { own += reasons(before.step, before.target) }
        guard maySendUnasked, own.contains(.send) || own.contains(.submit) else { return target }

        target.mayDoMoreThanSend = target.returnButton != nil || Self.sendingMayDoMore(around: target.element, on: snapshot, focused: focused)
        guard isCut, !target.mayDoMoreThanSend else { return target }
        if !isLookingForIt { piece = await look(around: target.element) }
        // In doubt about something in sight it asks. What is out of sight never comes whole in a heavy page: only what was read of it counts.
        target.mayDoMoreThanSend = snapshot.truncated && piece?.truncated != false
            || piece.map { Self.sendingMayDoMore(around: target.element, on: $0, focused: nil) } == true
        return target
    }

    /// Whether pressing what is at `target` may charge. A page that was cut is read again around it, and what still nobody sees may charge where one
    /// pays, or beside half of a payment.
    private func tellsItCharges(_ target: TargetContext, byReturn: Bool, reading: PaymentReading?, of seen: [ScreenElement]?, input: SafetyStepGateInput) async -> Bool {
        var first = PaymentReading.Answer.no
        if let snapshot = input.snapshot, let reading {
            first = reading.answer(at: target, byReturn: byReturn)
            if first == .charges { return true }
            // The fields of a card are often in a page of their own, that nobody reads.
            guard snapshot.truncated && reading.mayHideAPayment(at: target, byReturn: byReturn) || first == .half && (snapshot.offscreenLeftOut == true || UnreadParts.areWith(target.element, in: snapshot)) else { return false }
        }
        let checkout = !target.sensitiveFlows.isDisjoint(with: [.checkout, .banking]) && PaymentReading.matters(at: target, byReturn: byReturn)
        if let piece = await look(around: target.element), !piece.truncated {
            let nearby = PaymentReading(seen ?? [], again: piece.elements)
            if first == .half || nearby.answer(at: target, byReturn: byReturn) == .charges { return true }
            // A complete reading of the neighborhood is still only part of the checkout.
            return checkout && input.snapshot?.truncated == true && nearby.mayFinishCheckout(at: target, byReturn: byReturn)
        }
        return first == .half || PaymentReading.isATrial(target) || checkout
    }

    private func around(_ element: ScreenElement?) async -> AccessibilitySnapshot? {
        guard let element, let readAround else { return nil }
        return await readAround(element)
    }

    /// What is around `button`, read again now, whole and in time. Nil when it is not, or when the screen was not read whole before.
    private func secondLook(around button: ScreenElement, after snapshot: AccessibilitySnapshot) async -> AccessibilitySnapshot? {
        guard !snapshot.truncated, snapshot.offscreenLeftOut != true else { return nil }
        return Self.whole(await look(around: button), after: snapshot)
    }

    private func look(around button: ScreenElement?) async -> AccessibilitySnapshot? {
        let look = await SecondLook.read(within: longestSecondLook) { await around(button) }
        diagnostics?(look.logLine)
        return look.piece
    }

    private static func whole(_ now: AccessibilitySnapshot?, after snapshot: AccessibilitySnapshot) -> AccessibilitySnapshot? {
        guard let now, !snapshot.truncated, snapshot.offscreenLeftOut != true, !now.truncated, now.offscreenLeftOut != true, [snapshot, now].allSatisfy({ UnreadParts.silentFrames($0.elements).isEmpty }) else { return nil }
        return now
    }

    /// The plain form that `button` sends. `now`: what is around it, read again.
    private static func plainForm(sentBy button: ScreenElement, on snapshot: AccessibilitySnapshot, now: AccessibilitySnapshot?) -> PlainForm? {
        guard !DialogText.holds(button, in: snapshot), let now = whole(now, after: snapshot), !DialogText.holds(button, in: now) else { return nil }
        return PlainForm.around(button, near: now.elements, page: snapshot.elements, title: snapshot.windowTitle)
    }

    /// What `button` shares, attaches or clears, when its window says so, before and now.
    private func plainReach(of button: ScreenElement, for order: ReachOrder, on snapshot: AccessibilitySnapshot, url: URL?) async -> PlainReach? {
        let isABrowser = KnownApplications.isBrowser(snapshot.app.bundleID), isItsOwnPage = url?.scheme.map { Self.browserSchemes.contains($0.lowercased()) } == true
        func reach(_ screen: AccessibilitySnapshot) -> PlainReach.Found? {
            PlainReach.of(button, for: order, in: DialogText.contents(around: button, in: screen), screen: screen.elements, title: snapshot.windowTitle,
                          isTheBrowsers: isABrowser && (isItsOwnPage || Self.pages(around: button, in: screen) == 0))
        }
        guard let before = reach(snapshot), let now = await secondLook(around: button, after: snapshot), reach(now) == before else { return nil }
        return before.reach
    }

    /// Of the pages a browser makes itself, like its settings and its history.
    private static let browserSchemes: Set<String> = ["chrome", "edge", "brave", "vivaldi", "opera", "arc", "about"]

    /// Whether what is around `element` says that sending pays, erases, accepts or lets somebody in, or was not read beside it.
    private static func sendingMayDoMore(around element: ScreenElement?, on snapshot: AccessibilitySnapshot, focused: ScreenElement?) -> Bool {
        let place = DialogText.withoutTheDraft(in: focused, of: snapshot)
        return SendingPlace.doesMoreThanSend(dialog: DialogText.around(element, in: place), elements: place.elements)
            || DialogText.ownWords(around: element, in: place).map(SendingPlace.letsSomebodyIn) == true || UnreadParts.areWith(element, in: snapshot)
    }

    /// `step` as one that only opens a reply, if on this screen the press can send nothing: no dialog is open, nothing is attached or
    /// picked beside the button, and no field shows something written. The address in a browser's bar and the words of a search are no
    /// draft. A part in sight that was not read may be a field with one; what goes on below the view, as in any feed, is not beside the
    /// button.
    private static func checkingTheReply(_ step: ActionStep, on snapshot: AccessibilitySnapshot?) -> ActionStep {
        guard step.opensAReply else { return step }
        var step = step
        guard let snapshot, !snapshot.truncated, case let .performElementAction(id, _) = step.action,
              let button = snapshot.elements.first(where: { $0.id == id }),
              ItemButtonWords.reading(of: button)?.action == .comment,
              !StepSurroundingsReader.isSomethingChosen(for: button, by: step, in: snapshot) else {
            step.opensAReply = false
            return step
        }
        let hasPage = snapshot.elements.contains { $0.rawRole == "AXWebArea" }
        step.opensAReply = !snapshot.elements.contains { element in
            if ItemButtonFinder.isDialog(element) { return true }
            guard [.textField, .textArea, .comboBox].contains(element.role), !ItemFlow.isEmpty(element),
                  !SearchFieldTargeting.isSearchField(element) else { return false }
            return !hasPage || isInsidePage(element, in: snapshot)
        }
        return step
    }

    /// Evaluates one step against the decided raw-fact input shape.
    public func evaluate(step: ActionStep, input: SafetyStepGateInput) async -> StepGateDecision {
        let step = Self.checkingTheReply(step, on: input.snapshot)
        return await evaluate(step, input: input, preferences: preferencesStore.load(), place: nil)
    }

    private func evaluate(
        _ step: ActionStep, input: SafetyStepGateInput, preferences: ConfirmationPreferences, place: SafetyContext?
    ) async -> StepGateDecision {
        // 1. Ingestion and injection evidence is recorded before the taint read, so this very
        //    evaluation already sees a poisoned screen or a prompt built from screen text.
        //    Both recordings are monotonic and idempotent.
        if input.screenTextInPrompt {
            let source = input.screenTextSource ?? input.observationMetadata?.screenTextSource ?? .screen
            _ = await taintTracker.record(.externalInstructionsUsed(source: source))
        }
        if let probability = input.injectionProbability {
            _ = await taintTracker.record(.injectionObserved(probability: probability))
        }
        var taint = await taintTracker.state()

        // 2. Screen-derived planner payloads are screen-read content for this evaluation only. The
        //    tracker is not touched: one step must not permanently contaminate the session. The reason
        //    is screen reading, not an untrusted step: typing text the model took from the screen into an
        //    ordinary field is common and reversible (product decision, 20/12/2026 22h20), while every
        //    medium or high risk step still asks, physically.
        if Self.stepTextFromScreen(step, provenance: input.stepProvenance), case .clean = taint {
            taint = .contaminated(since: input.now, reasons: [.externalInstructions])
        }

        let current = if let place { place } else { await safetyContext(for: step, input: input, preferences: preferences) }
        return await decide(step, in: current, input: input, taint: taint, preferences: preferences)
    }

    /// What the policy has to know of the place where `step` acts. It records nothing.
    private func safetyContext(for step: ActionStep, input: SafetyStepGateInput, preferences: ConfirmationPreferences) async -> SafetyContext {
        // 3. Resolve the target element and derive every semantic flag from raw facts.
        let metadata = input.observationMetadata
        let focusedID = input.snapshot?.focusedElement
            ?? input.snapshot?.elements.first(where: { $0.isFocused })?.id
            ?? metadata?.focusedElement?.id
        let focusedSnapshotElement = focusedID.flatMap { id in
            input.snapshot?.elements.first { $0.id == id }
        }
        let focusedElementIsSecure: Bool =
            SurfaceClassifier.isSecureTextField(focusedSnapshotElement)
            || SurfaceClassifier.isSecureFocusedElement(metadata?.focusedElement)
            || metadata?.focusedElementIsSecure == true
            || (focusedID.map { metadata?.secureElementIDs.contains($0) == true } ?? false)
        let focusedElementFrame = focusedSnapshotElement?.frame

        // N4: detect when a drag originates on a secure element (either via coordinator hit-test
        // or by checking element frames in the snapshot).
        let dragSecureHit: ScreenElement? = {
            guard case let .drag(from, _) = step.action else { return nil }
            if let resolved = input.resolvedElement,
               SurfaceClassifier.isSecureTextField(resolved)
                || metadata?.secureElementIDs.contains(resolved.id) == true {
                return resolved
            }
            return input.snapshot?.elements.first { candidate in
                guard let frame = candidate.frame, frame.contains(from) else { return false }
                return SurfaceClassifier.isSecureTextField(candidate)
                    || metadata?.secureElementIDs.contains(candidate.id) == true
            }
        }()

        let targetID = Self.targetElementID(for: step, in: input.snapshot)
            ?? input.resolvedElement?.id
            ?? dragSecureHit?.id
        let targetsFocus = Self.isFocusedTarget(for: step)
        let element = input.resolvedElement
            ?? dragSecureHit
            ?? Self.resolveElement(for: step, in: input.snapshot)
        let focusedMetadata = targetsFocus ? metadata?.focusedElement : nil

        let metadataOwner = (targetID.flatMap { metadata?.elementOwners[$0] }) ?? focusedMetadata?.owner
        let elementOwner = input.elementOwner ?? element?.app ?? metadataOwner
        let focusedApp = input.focusedApp ?? metadata?.focusedApp
        let surfaceApp = focusedApp ?? input.snapshot?.app

        // For openURL, always display and evaluate the action's own normalized URL, never a stale input.url.
        let targetURL: URL?
        if case let .openURL(url) = step.action {
            targetURL = url.standardized
        } else {
            targetURL = input.url
        }

        let metadataSecure: Bool = {
            if let targetID, metadata?.secureElementIDs.contains(targetID) == true {
                return true
            }
            if targetsFocus {
                return focusedElementIsSecure
            }
            return false
        }()

        // The coordinator hit-test facts are OR-ed in, never dropped: `pointHitIsSecure`
        // covers `.point` click/scroll targets and both drag endpoints, so a drag whose
        // destination (or origin) hit a secure field is classified secure here and the
        // N4 drag rule in AbsoluteBlockDetector blocks it.
        let isSecureTextField = SurfaceClassifier.isSecureTextField(element)
            || dragSecureHit != nil
            || metadataSecure
            || input.pointHitIsSecure

        // Conservative OR across all known owners so missing or mismatched metadata cannot hide
        // a privileged system dialog, the agent's own UI, or another app's sensitive surface.
        let candidateApps: [AppRef?] = [elementOwner, focusedApp, input.snapshot?.app]
        let isSystemSecurityDialog = candidateApps.contains { owner in
            SurfaceClassifier.isSystemSecurityDialog(
                owner: owner,
                snapshot: input.snapshot,
                targetElement: element,
                isSecureField: isSecureTextField,
                on: system
            )
        }
        let isOwnConfirmationUI = candidateApps.contains { ownProcessIdentity.matches($0) }
            || input.pointHitIsOwnVersaillesUI
        let isShellSurface = SurfaceClassifier.isShellSurface(app: elementOwner, on: system)
            || SurfaceClassifier.isShellSurface(app: surfaceApp, on: system)
            || SurfaceClassifier.typesInATerminal(
                step, element: element, focused: focusedSnapshotElement, metadata: metadata?.focusedElement, in: input.snapshot)
        let isSystemSettingsSurface = SurfaceClassifier.isSystemSettingsSurface(app: elementOwner, on: system)
            || SurfaceClassifier.isSystemSettingsSurface(app: surfaceApp, on: system)
            || SurfaceClassifier.showsTheControlPanel(input.snapshot, on: system)
        let isPasswordManagerSurface = SurfaceClassifier.isPasswordManagerSurface(app: elementOwner)
            || SurfaceClassifier.isPasswordManagerSurface(app: surfaceApp)

        var target = TargetContext(
            app: elementOwner ?? surfaceApp,
            windowTitle: input.snapshot?.windowTitle,
            url: targetURL,
            element: element,
            effectiveInput: input.effectiveInput,
            sensitiveFlows: input.sensitiveFlows,
            isSecureTextField: isSecureTextField,
            isSystemSecurityDialog: isSystemSecurityDialog,
            isOwnConfirmationUI: isOwnConfirmationUI,
            isShellSurface: isShellSurface,
            isSystemSettingsSurface: isSystemSettingsSurface,
            isPasswordManagerSurface: isPasswordManagerSurface,
            isFocusedElementSecure: focusedElementIsSecure,
            focusedElementFrame: focusedElementFrame,
            isWebPage: input.isWebPage
        )
        target.wasOpenedByThisRequest = input.frontApplicationWasOpenedByThisRequest
        target.wasCopiedFromByThisRequest = input.frontApplicationWasCopiedFromByThisRequest
        target.isNamedToClose = input.frontApplicationWasNamedToClose
        target.dragMovesTheFrontWindow = Self.movesTheFrontWindow(step.action, input: input)
        target.followsSensitiveApplication = input.followsSensitiveApplication
        target.isInsidePage = input.isWebPage && Self.isInsidePage(element, in: input.snapshot)
        target.mayShowADialog = input.snapshot.map { $0.truncated || input.reading.hasDialog(in: $0) } ?? true
        if target.mayShowADialog { target.dialogText = input.snapshot.flatMap { DialogText.around(element, in: $0) } }
        target.opensAnotherPage = input.isWebPage && element?.role == .link && PageLink.opensAnotherPage(input.linkAddress, from: input.url)
        target.leadsToAnotherPage = target.opensAnotherPage && !PageLink.leadsToAPayment(input.linkAddress)
        target.system = system
        // What is looked for around a key is what the key does there.
        let known = step.read(at: target)
        // On Windows the Explorer runs what is written in its address bar.
        if [elementOwner, surfaceApp].contains(where: { SurfaceClassifier.runs(known.action, in: element, of: $0, window: target.windowTitle, on: system) }) {
            target.isShellSurface = true
            if case .press = known.action, target.effectiveInput == nil, let written = element?.value, !isSecureTextField {
                target.effectiveInput = EffectiveInputState(text: written, isComplete: true)
            }
        }
        target.surroundings = StepSurroundingsReader.read(
            known, target: element, focus: focusedSnapshotElement, flows: input.sensitiveFlows, again: input.again, in: input.snapshot, reading: input.reading)
        if case .drag = step.action {
            target.surroundings.dragDestination = input.dragDestination.map { ListItemName.named($0, in: input.snapshot) }
        }
        if SubscriptionButton.opensAPlan(element) { target.mayTakeAPayment = Self.mayTakeAPayment(input.snapshot) }
        if PaidFollow.mayFollow(element) { target.showsAPayment = Self.showsAPayment(input.snapshot, beside: element) }
        let asksToPay = preferences.asks(before: .payOrBuy)
        if !asksToPay, step.origin == .planner, input.speaker == .person, let element, let snapshot = input.snapshot,
           !snapshot.truncated, snapshot.offscreenLeftOut != true, CommandGrammar.asksToStepForward(input.userRequestText),
           CommandGrammar.stepForward(on: snapshot) == .local([.click(target: .element(element.id), button: .left, count: 1)]) {
            // A second take on "avança" has to name the very same button as the grammar, not just one with a similar label.
            switch step.action {
            case let .click(.element(id), .left, 1): target.isTheForwardStep = id == element.id
            case let .performElementAction(id, "AXPress"): target.isTheForwardStep = id == element.id
            default: break
            }
        }
        if asksToPay, ChargeNotice.asksToPay(target.dialogText), let snapshot = input.snapshot {
            target.paysOnlyInTheDraft = !ChargeNotice.asksToPay(DialogText.around(element, in: DialogText.withoutTheDraft(in: focusedSnapshotElement, of: snapshot)))
        }
        if input.isWebPage, let snapshot = input.snapshot {
            // Whoever wants to be asked before all that is sent is asked by "Cadastre-se" too, filled in or not.
            target.isInAFilledForm = preferences.asks(before: .sendOrPublish) || preferences.asksWhenSaidWithoutShortcut && Self.isFilledIn(snapshot)
            // On a page that already speaks of whoever it is for, "Compartilhar" may share at once instead of asking with whom.
            if OpeningButton.kind(of: element) == .sharing, Self.mentions(ReachOrder.people(in: input.userRequestText), on: snapshot) { target.surroundings.onlyOpens = false }
            target.goesToSomebodyNotHere = Self.isAForm(snapshot, input.sensitiveFlows)
                && (PlainForm.recipient(in: input.userRequestText).map { !Self.names($0, on: snapshot, button: element) } == true || PlainForm.waits(in: input.userRequestText))
        }
        let typesReturn = KeyOnAButton.typesReturn(known.action), isPressed = typesReturn || element.map { KeyOnAButton.presses(known.action, $0) } == true || Self.isAClick(known.action)
        // What the person is writing says nothing of the page.
        let mayPay = isPressed && PaymentReading.matters(at: target, byReturn: typesReturn)
        let payment = mayPay ? input.snapshot.map { input.reading.payment(in: $0, focus: focusedSnapshotElement) } : nil
        let hasBill = !typesReturn && target.isInsidePage && !target.editsDocuments && target.sensitiveFlows.isDisjoint(with: [.messaging])
            && payment?.group != nil && payment?.group == element?.parent && !PaymentReading.onlyAdds(target)
            && element.map(PurchaseClick.isFreeBesideABill) != true
        let reading = hasBill ? nil : payment?.reading, seen = payment?.elements
        // The rest of the screen is worth reading only when it may decide: for a step that sends, with the question off.
        if let snapshot = input.snapshot {
            target = await lookingAround(target, for: known, on: snapshot, focused: focusedSnapshotElement,
                                         maySendUnasked: !preferences.asksWhenSaidWithoutShortcut && [.caller, .anyone].contains(input.speaker), reading: reading)
            // The words that send, share, attach or clear are read against the window itself.
            if input.speaker == .person, !focusedElementIsSecure, metadata?.secureElementIDs.isEmpty != false, let element {
                let reasons = RiskClassifier.classify(step: known, context: SafetyContext(target: target, now: .distantPast)).reasons
                if PlainForm.mayRelease(known, reasons: reasons, button: element, requestText: input.userRequestText) {
                    let now = await look(around: element)
                    if !preferences.asks(before: .sendOrPublish) { target.plainForm = Self.plainForm(sentBy: element, on: snapshot, now: now) }
                    // "Inscrever-se" follows for free, unless it may be paid, or the page was not read whole.
                    if Self.whole(now, after: snapshot) == nil || PlainForm.maySell(element, near: now?.elements, page: snapshot.elements, title: snapshot.windowTitle) { target.showsAPayment = true }
                } else if let order = PlainReach.order(for: known, reasons: reasons, requestText: input.userRequestText, asksBefore: Set(ConfirmationCategory.allCases.filter(preferences.asks(before:)))) {
                    target.plainReach = await plainReach(of: element, for: order, on: snapshot, url: input.url)
                }
            }
        }
        // A page that nobody read whole may hold the card.
        if input.isWebPage, let element, let reading, CartPage.matters(for: element), let snapshot = input.snapshot, !snapshot.truncated, snapshot.offscreenLeftOut != true, UnreadParts.silentFrames(snapshot.elements).isEmpty {
            target.onlyLeavesTheCart = CartPage.isLeft(by: element, url: input.url, title: snapshot.windowTitle, elements: seen ?? snapshot.elements, reading: reading)
        }
        // Return in a field presses its button. When none is known, or it says nothing of paying, the form may still be the one that pays.
        if hasBill { target.tellsItCharges = true }
        else if mayPay, !target.onlyLeavesTheCart {
            if let button = target.returnButton {
                var there = target
                there.element = button
                target.tellsItCharges = await tellsItCharges(there, byReturn: false, reading: reading, of: seen, input: input)
            }
            if !target.tellsItCharges { target.tellsItCharges = await tellsItCharges(target, byReturn: typesReturn, reading: reading, of: seen, input: input) }
        }
        return SafetyContext(
            target: target,
            clipboard: input.clipboard,
            injectionProbability: input.injectionProbability,
            now: input.now
        )
    }

    /// What the policy says of `step` there. It records nothing.
    private func judge(
        _ step: ActionStep, in safetyContext: SafetyContext, input: SafetyStepGateInput, taint: TaintState, preferences: ConfirmationPreferences,
        requestText: String?
    ) -> SafetyEvaluation {
        safetyGate.evaluate(step: step, context: safetyContext, taint: taint,
            bundleIdentifier: input.resolvedApplicationBundleID,
            applicationDisplayName: input.resolvedApplicationDisplayName,
            applicationNameFromUserRequest: input.applicationNameFromUserRequest,
            asksBefore: preferences.asksBefore,
            requestText: requestText,
            speaker: input.speaker,
            asksWithoutShortcut: preferences.asksWhenSaidWithoutShortcut)
    }

    private func decide(
        _ step: ActionStep, in observed: SafetyContext, input: SafetyStepGateInput, taint: TaintState, preferences: ConfirmationPreferences
    ) async -> StepGateDecision {
        var read = observed
        let terminal = read.target.isShellSurface ? read.target.app?.bundleID : nil
        if let terminal, let line = await requestLedger.shellLine(in: terminal) {
            read.target.shellLine = line.text
            read.target.shellLineIsUnread = line.holdsWhatNobodyRead
            read.target.shellLineIsFromThisRequest = input.turnID != nil && line.releasedTurn == input.turnID
        }
        let safetyContext = read
        let evaluate = { (requestText: String?) in
            judge(step, in: safetyContext, input: input, taint: taint, preferences: preferences, requestText: requestText)
        }
        var evaluation = evaluate(input.userRequestText)
        // What runs only because the application was named is counted by itself: one closing for each request.
        var unnamed = safetyContext
        unnamed.target.isNamedToClose = false
        let without = safetyContext.target.isNamedToClose && evaluation.verdict == .allow
            ? judge(step, in: unnamed, input: input, taint: taint, preferences: preferences, requestText: input.userRequestText) : nil
        if let without, without.verdict == .confirm {
            var isTheFirst = false
            if let turnID = input.turnID { isTheFirst = await requestLedger.coversNamedClose(step.id, turnID: turnID) }
            if !isTheFirst { evaluation = without }
        } else if evaluation.verdict == .allow, step.origin == .planner || safetyContext.target.plainForm != nil || safetyContext.target.plainReach != nil, let turnID = input.turnID {
            // Allowed only because the person asked: the words release one action of the kind, not several.
            let unasked = evaluate(nil)
            // Words that only made the address of a link believed released a page to write on, not the sending.
            let onlyOpensAPage = unasked.reasons.contains(.send) && !evaluation.reasons.contains(.send)
            // The click before a text is what the words released, unless the text has a Return of its own.
            let known = step.read(at: safetyContext.target)
            let released = KeyOnAButton.typesReturn(known.action) ? known : KeyOnAButton.clickBeforeTyping(known, on: safetyContext.target)?.step ?? known
            if unasked.verdict == .confirm, !onlyOpensAPage,
               await !requestLedger.covers(released, context: safetyContext, unasked: unasked, turnID: turnID,
                                           requestText: input.userRequestText) {
                evaluation = unasked
            }
        }
        if evaluation.verdict != .block, let turnID = input.turnID, case let .press(combo) = step.read(at: safetyContext.target).action,
           combo.modifiers == [.command], combo.key == "q" || combo.key == "w" {
            await requestLedger.noteClosing(step.id, turnID: turnID)
        }
        if let terminal, evaluation.verdict != .block {
            await requestLedger.judged(step.id, step.read(at: safetyContext.target).action, in: terminal, turnID: input.turnID,
                                       allowed: evaluation.verdict == .allow)
        }
        if evaluation.verdict != .allow {
            diagnostics?(SafetyLogFormatter.decisionLine(for: evaluation, step: step, element: safetyContext.target.element))
        }
        // With "Comprar ou pagar" off, who asked only to follow is told that it is paid, as on the path with no model.
        // The same when the screen says beside the button that pressing it charges.
        if evaluation.verdict == .confirm || evaluation.verdict == .allow && safetyContext.target.tellsItCharges,
           input.speaker == .person, !preferences.asks(before: .payOrBuy), let element = safetyContext.target.element,
           PaidFollow.chargesWhoOnlyAskedToFollow(safetyContext.target, requestText: input.userRequestText) {
            return .block(reason: redactor.redactText(SpokenMessages.itemCharges(element)).text)
        }
        switch evaluation.verdict {
        case .allow:
            return .allow
        case .confirm:
            let request = requestFactory.makeRequest(step: step, evaluation: evaluation, now: input.now)
            let terms = input.expectedConfirmationTerms.isEmpty
                ? Self.derivedConfirmationTerms(for: evaluation, asksToPay: preferences.asks(before: .payOrBuy))
                : input.expectedConfirmationTerms
            return .confirm(
                request: redacted(request),
                evaluation: evaluation,
                voiceConfirmationAllowed: evaluation.voiceConfirmationAllowed,
                expectedTerms: terms
            )
        case .block:
            // The person reads this (pill, voice, journal): say what happened, not the gate's technical label.
            let message = SafetyBlockMessage.message(
                for: evaluation, step: step, applicationDisplayName: input.resolvedApplicationDisplayName, on: system)
            return .block(reason: redactor.redactText(message).text)
        }
    }

    /// How far down from the top of a window its bar is taken to go.
    private static let titleBarHeight = 40.0

    /// A drag that only moves the window in front: it starts on that window itself, at its bar, where nothing else that was read is but a
    /// toolbar, and ends on a screen. With anything missing from the reading it is not known to be.
    private static func movesTheFrontWindow(_ action: Action, input: SafetyStepGateInput) -> Bool {
        guard case let .drag(from, to) = action, let snapshot = input.snapshot, !snapshot.truncated, let start = input.dragStartElementID else { return false }
        let windows = snapshot.elements.filter { $0.role == .window && $0.parent == nil }
        guard windows.count == 1, let window = windows.first, window.id == start, let frame = window.frame, frame.contains(from),
              from.y - frame.minY <= titleBarHeight, snapshot.elements.contains(where: { $0.parent == window.id }) else { return false }
        // Something with no frame may be at the point too, unless it only holds others.
        return !snapshot.elements.contains {
            guard $0.id != window.id else { return false }
            guard let frame = $0.frame else { return ![.group, .toolbar, .scrollArea].contains($0.role) }
            return $0.role != .toolbar && frame.contains(from)
        } && input.screens.contains { $0.contains(to) }
    }

    /// Resolves the step's target element inside the snapshot.
    ///
    /// Explicit targets (`.element`) are looked up by identifier; that includes
    /// `performElementAction` and `setValue`, which address elements without clicking.
    /// Implicit keyboard input — `press` and `typeText(into: nil)` — lands wherever focus is,
    /// so it resolves through `snapshot.focusedElement`, falling back to the first element with
    /// `isFocused == true` (matching `ObservationMetadataExtractor`). Point targets and non-input
    /// actions resolve to nothing here; hit-tested `.point` elements enter via `input.resolvedElement`.
    public static func resolveElement(for step: ActionStep, in snapshot: AccessibilitySnapshot?) -> ScreenElement? {
        guard let snapshot, let id = targetElementID(for: step, in: snapshot) else { return nil }
        return snapshot.elements.first { $0.id == id }
    }

    private static func isAClick(_ action: Action) -> Bool {
        switch action {
        case .click, .performElementAction: true
        default: false
        }
    }

    /// Returns whether the step targets accessibility focus (explicitly or implicitly).
    static func isFocusedTarget(for step: ActionStep) -> Bool {
        switch step.action {
        case .click(target: .focused, button: _, count: _): true
        case .scroll(target: .focused, dx: _, dy: _): true
        case let .typeText(text: _, into: target): target == nil || target == .focused
        case .press: true
        default: false
        }
    }

    private static func targetElementID(for step: ActionStep, in snapshot: AccessibilitySnapshot?) -> ElementID? {
        let target: ActionTarget?
        switch step.action {
        case let .click(target: t, button: _, count: _): target = t
        case let .scroll(target: t, dx: _, dy: _): target = t
        case let .typeText(text: _, into: t): target = t ?? .focused
        case let .setValue(id, value: _): target = .element(id)
        case let .performElementAction(id, name: _): target = .element(id)
        case .press: target = .focused
        default: target = nil
        }
        switch target {
        case let .element(id):
            return id
        case .focused:
            return snapshot?.focusedElement ?? snapshot?.elements.first(where: { $0.isFocused })?.id
        case .point, .none:
            return nil
        }
    }

    /// Deterministic pt-BR critical terms derived from the evaluation reasons. The voice
    /// approval of a high-risk step must repeat them, tying the spoken authorization to the
    /// specific operation. Operations outside this vocabulary keep an empty list, which makes
    /// them impossible to approve by voice at high risk — fail-closed by construction. `asksToPay`: whether the question is the one of "Comprar ou
    /// pagar", where "pagar" is the word for what sends the payment too.
    public static func derivedConfirmationTerms(for evaluation: SafetyEvaluation, asksToPay: Bool = false) -> [String] {
        var terms: [String] = []
        for reason in evaluation.reasons {
            switch reason {
            case .permanentDelete, .massDelete, .catastrophicDestruction:
                terms.append("apagar")
            case .send, .submit:
                terms.append("enviar")
            case .payment, .purchase:
                terms.append("pagar")
            case .shellWrite, .shellNetwork, .remoteCodeExecution, .install:
                terms.append("comando")
            case .sharing:
                terms.append("compartilhar")
            default:
                continue
            }
        }
        var seen: Set<String> = []
        if asksToPay, terms.contains("pagar") { terms.removeAll { $0 == "enviar" } }
        return terms.filter { seen.insert($0).inserted }
    }

    /// Reads per-step provenance from `ActionStep.provenance` (Core) or `input.stepProvenance` /
    /// `context.stepProvenance` via conservative OR.
    private static func stepTextFromScreen(_ step: ActionStep, provenance: StepProvenance?) -> Bool {
        step.provenance?.textFromScreen == true || provenance?.textFromScreen == true
    }

    /// Defense-in-depth redaction: the gate already redacts at source, and the adapter
    /// re-applies the redactor so the contract "nothing secret ever reaches overlay or voice"
    /// does not depend on a single layer.
    private func redacted(_ request: ConfirmationRequest) -> ConfirmationRequest {
        var clean = ConfirmationRequest(
            id: request.id,
            summary: redactor.redactText(request.summary).text,
            risk: request.risk,
            step: request.step,
            expiresAt: request.expiresAt
        )
        clean.shown = request.shown.map { redactor.redactText($0).text }
        return clean
    }
}
