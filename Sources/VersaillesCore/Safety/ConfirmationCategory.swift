import Foundation

/// The kinds of action the person can choose to be asked about, in the confirmation tab of Ajustes
/// (product decision, 20/12/2026 23h15).
///
/// The enum lives in Core because the safety gate classifies steps into these categories. The preferences
/// model, its store and the texts are in `VersaillesRuntime/Configuration`.
public enum ConfirmationCategory: String, CaseIterable, Codable, Sendable {
    /// Sending or publishing to other people: a message, an e-mail, a post, a comment.
    case sendOrPublish
    /// Paying or buying.
    case payOrBuy
    /// Deleting for good: emptying the Trash, "delete immediately", deleting without the Trash.
    case deletePermanently
    /// Deleting something that can still be recovered (to the Trash).
    case deleteRecoverably
    /// Closing a window or quitting an app (Cmd+W, Cmd+Q).
    case closeOrQuit
    /// Copying and pasting in ordinary fields.
    case copyAndPaste
    /// Opening Terminal (or another terminal), System Settings or Disk Utility. Off: asks only when the
    /// person did not ask for it in their own words. On: always asks.
    case terminalAndSystemSettings
    /// Opening a password manager or an installer, and installing software.
    case passwordManagersAndInstallers

    /// The four lines of the confirmation tab (product decision, 26/12/2026).
    public static let visible = [Self.payOrBuy, .sendOrPublish, .deletePermanently, .passwordManagersAndInstallers]

    /// Lines that had their own row before the four, and now appear only for those who had turned them on.
    public static let legacy = [Self.deleteRecoverably, .closeOrQuit, .copyAndPaste, .terminalAndSystemSettings]
}

/// Applies the person's confirmation preferences to one evaluation.
///
/// What never changes, whatever the preferences: blocks (secure fields, secrets, the agent's own UI, a
/// permission dialog, dangerous links), an untrusted step, an injection signal (score of the step or
/// recorded in the session), and anything that carries a reason outside the step's category (card or CPF
/// data, sharing, uploads, shell, an unknown target...). A planner step only follows the preferences when
/// the person's own request asks for that kind of action: the preferences cover what the person asked for,
/// not what text on the screen suggested.
public enum ConfirmationCategoryPolicy {
    /// The category of a step the gate wants to confirm or allow, or nil when it fits none.
    ///
    /// Every safety reason of the step must belong to the category; one reason outside it means nil.
    public static func category(
        of step: ActionStep,
        risk: RiskLevel,
        reasons: [SafetyReason],
        context: SafetyContext,
        bundleIdentifier: String?
    ) -> ConfirmationCategory? {
        let action = step.action
        // No words asked for it well enough, and no preference turns the question off.
        if ComputerPower.ended(by: action, context.target) != nil { return nil }
        var own = Set(reasons).subtracting(contextReasons)
        if closesFrontApplication(action), context.target.app != nil, !context.target.isShellSurface {
            // Cmd+W and Cmd+Q go to the application in front, wherever its focus is.
            own.remove(.unknownTarget)
        }

        if case let .openApplication(name) = action {
            if own == [.passwordManager] || own == [.install] { return .passwordManagersAndInstallers }
            // An app that was not resolved to a bundle identifier keeps its confirmation.
            if own.isSubset(of: [.remoteCodeExecution, .systemSettings]), risk == .low, bundleIdentifier != nil,
               let reason = RiskClassifier.explicitConfirmationReason(name: name, bundleIdentifier: bundleIdentifier) {
                switch reason {
                case .remoteCodeExecution, .systemSettings: return .terminalAndSystemSettings
                case .install: return .passwordManagersAndInstallers
                default: return nil
                }
            }
            return nil
        }
        if own == [.unknownTarget], copiesWithoutFocus(action, context.target) { return .copyAndPaste }
        if own.isEmpty {
            guard risk == .medium, isCopyOrPaste(action, context: context) else { return nil }
            return .copyAndPaste
        }
        if own == [.sensitiveDataInput], context.target.sensitiveFlows == [.messaging],
           SafetyTextAnalysis.isPasteInvocation(action, element: context.target.element),
           let clipboard = context.clipboard, !clipboard.containsSensitiveData {
            // Pasting plain text into a conversation writes it; sending it is another step.
            return .copyAndPaste
        }
        if own == [.send] { return .sendOrPublish }
        if own.isSubset(of: [.payment, .purchase]) { return .payOrBuy }
        if own == [.permanentDelete] { return .deletePermanently }
        if own == [.sensitiveFlow], isClickLike(action) {
            // A neutral button ("Continuar", "OK") inside a checkout or a conversation belongs to that flow.
            let flows = context.target.sensitiveFlows
            if !flows.isEmpty, flows.isSubset(of: [.checkout, .banking]) { return .payOrBuy }
            if flows == [.messaging] { return .sendOrPublish }
            return nil
        }
        if own == [.install], isClickLike(action) || RiskClassifier.isInstaller(context.target.app, window: context.target.windowTitle) { return .passwordManagersAndInstallers }
        if own == [.systemSettings], isClickLike(action), context.target.isSystemSettingsSurface { return .terminalAndSystemSettings }
        if own == [.possibleDataLoss] {
            if case let .press(combo) = action, combo.modifiers.isEmpty,
               combo.key == "delete" || combo.key == "forward-delete" {
                // Delete on a list item: Notes and Mail keep what it removes ("Apagadas Recentemente", Lixo).
                return .deleteRecoverably
            }
            if case let .performElementAction(_, name) = action, AskedDeletion.deletes(name) { return .deleteRecoverably }
            if case let .press(combo) = action, combo.modifiers == [.command] {
                switch combo.key {
                case "w", "q", "d": return .closeOrQuit   // Cmd+D is "Don't Save" in a save sheet.
                case "delete": return .deleteRecoverably
                default: return nil
                }
            }
            if isClickLike(action) {
                let label = SafetyTextAnalysis.elementText(context.target.element)
                if isDiscardLabel(label) || isCloseControl(context.target.element) { return .closeOrQuit }
                if isDeleteLabel(label) || ActionVerbs.opens(context.target.element, with: .delete)
                    || ActionVerbs.opens(context.target.element, with: .destroy) || PermanentErasure.clears(context.target.element)
                    || DeletionByOtherWords.isCommand(context.target.element) { return .deleteRecoverably }
            }
        }
        return nil
    }

    /// Reasons that describe the session or the origin rather than the action. They are judged separately.
    private static let contextReasons: Set<SafetyReason> = [.contaminatedSession, .untrustedOrigin]

    /// The categories the person's own words ask for. Screen text never reaches this.
    public static func requestedCategories(in requestText: String?) -> Set<ConfirmationCategory> {
        RequestIntent(requestText).categories
    }

    /// Whether the person's own words ask to close or quit something (not negated, not quoted).
    package static func asksToCloseOrQuit(in requestText: String?) -> Bool {
        let intent = RequestIntent(requestText)
        return intent.categories.contains(.closeOrQuit) || intent.namesWhatToClose
    }

    /// The name of the one program the words in force ask to close, for the loop to find it (`RequestIntent.nameToClose`). None of a text with
    /// quotes, double or single ones that open a word: the words may be somebody else's.
    package static func nameToClose(in requestText: String?) -> String? {
        guard let requestText else { return nil }
        let characters = Array(requestText)
        let isQuoted = characters.indices.contains { index in
            if "\"\u{201C}\u{201D}\u{201E}\u{AB}\u{BB}".contains(characters[index]) { return true }
            guard "'\u{2018}\u{2019}".contains(characters[index]), index == 0 || !characters[index - 1].isLetter else { return false }
            return index + 1 < characters.count && characters[index + 1].isLetter
        }
        return isQuoted ? nil : RequestIntent(requestText).nameToClose
    }

    /// Applies the preferences to a verdict.
    ///
    /// - Parameters:
    ///   - asksBefore: The categories the person wants to be asked about.
    ///   - strongContamination: An injection signal or any contamination stronger than screen reading.
    ///   - requestText: The person's own words for this turn.
    ///   - applicationNameFromUserRequest: For terminals and System Settings, whether the person named the app.
    ///   - speaker: Who may have said those words.
    /// - Returns: The new verdict and whether it was changed by a preference.
    public static func adjustedVerdict(
        _ verdict: SafetyVerdictKind,
        step: ActionStep,
        risk: RiskLevel,
        reasons: [SafetyReason],
        context: SafetyContext,
        bundleIdentifier: String?,
        asksBefore: Set<ConfirmationCategory>,
        strongContamination: Bool,
        requestText: String?,
        applicationNameFromUserRequest: Bool,
        speaker: RequestSpeaker = .person
    ) -> (verdict: SafetyVerdictKind, changed: Bool) {
        if verdict != .block, asksBefore.contains(.sendOrPublish), reasons.contains(.send) {
            // On: whatever sends asks, also by a key and also when the step does something more.
            return (.confirm, verdict != .confirm)
        }
        // On: so does a button whose name says that it sends or shows to others as it pays ("Comprar e compartilhar").
        if verdict != .block, asksBefore.contains(.sendOrPublish), isClickLike(step.action), context.target.element.map(PurchaseClick.paysAndShares) == true {
            return (.confirm, verdict != .confirm)
        }
        // On: a page of the settings asks like the settings themselves. The address has no reason that says so.
        if verdict != .block, asksBefore.contains(.terminalAndSystemSettings), KnownPlace.isASettingsPage(step.action, on: context.target.system) {
            return (.confirm, verdict != .confirm)
        }
        if verdict != .block, context.target.goesToSomebodyNotHere, reasons.contains(.send) || reasons.contains(.submit) { return (.confirm, verdict != .confirm) }
        if verdict != .block, AnotherThing.isDone(by: step, context: context, requestText: requestText, asksBefore: asksBefore) { return (.confirm, verdict != .confirm) }
        // Before what lets a sending go: a button that sends and pays ("Enviar e pagar") is asked by this line, whatever the one above says.
        if verdict != .block, asksBefore.contains(.payOrBuy),
           PurchaseClick.mayClose(step, reasons: reasons, context: context, requestText: requestText) { return (.confirm, true) }
        if verdict == .confirm, speaker == .person, !asksBefore.contains(.sendOrPublish), !strongContamination,
           PlainForm.releases(step, reasons: reasons, context: context, requestText: requestText) { return (.allow, true) }
        if verdict == .confirm, speaker == .person, !strongContamination, let reach = PlainReach.releases(step, reasons: reasons, context: context, requestText: requestText),
           !asksBefore.contains(reach.category) { return (.allow, true) }
        guard verdict != .block,
              let category = category(of: step, risk: risk, reasons: reasons, context: context,
                                      bundleIdentifier: bundleIdentifier) else {
            return (verdict, false)
        }

        if category == .terminalAndSystemSettings, asksBefore.contains(category) {
            // On: always asks, also when the person named the app.
            return (.confirm, verdict != .confirm)
        }

        // "Comprar ou pagar" was asked above. What does not buy goes on as with that line off.
        guard verdict == .confirm, category == .payOrBuy || !asksBefore.contains(category),
              step.origin != .untrusted,
              !strongContamination,
              !reasons.contains(.injectionSuspected), !reasons.contains(.injectionObserved) else {
            return (verdict, false)
        }
        if category == .copyAndPaste, reasons.contains(.unknownTarget) {
            let asked = [.person, .caller, .anyone].contains(speaker) && RequestIntent(requestText).acts.contains(.copy)
            return asked ? (.allow, true) : (verdict, false)
        }
        // Return that the person asked for, in a field where it buys nothing.
        if category == .payOrBuy, case let .press(combo) = step.action, combo.key == "return", combo.modifiers.isEmpty,
           context.target.isDictated(combo, by: RequestIntent(requestText)), PurchaseClick.returnBuysNothing(context.target) { return (.allow, true) }
        // What no line asks runs when the person named it.
        if isNamedWithNoLineToAsk(category, step: step, context: context, requestText: requestText, asksBefore: asksBefore) { return (.allow, true) }
        let askedByPerson: Bool
        switch step.origin {
        case .user:
            askedByPerson = true
        case .fastPath where RiskClassifier.isAnItemWithAPrice(step, element: context.target.element):
            // "Segue a Ana", "salva esse": nobody asked for what the button costs.
            askedByPerson = false
        case .fastPath where !reasons.contains(.contaminatedSession) && DialogPurpose.of(step.action, target: context.target) == nil && !(category == .payOrBuy && !asksBefore.contains(category) && isClickLike(step.action) && (context.target.tellsItCharges || PaidFollow.pays(context.target))):
            // The local grammar turned the person's words into this step, in a clean session.
            askedByPerson = true
        case .fastPath, .planner:
            // A fast-path step in a session that has read the screen gets the same intent check
            // as the planner (defence in depth: the decision route marks its steps `.planner`).
            askedByPerson = askedFor(category, step: step, context: context, requestText: requestText,
                                     applicationNameFromUserRequest: applicationNameFromUserRequest)
        case .untrusted:
            askedByPerson = false
        }
        return askedByPerson ? (.allow, true) : (verdict, false)
    }

    /// What a request called by name, with nothing playing on this Mac, asks about before it runs. A TV or somebody else
    /// in the room can say the name too, so sending, publishing, paying and buying wait. This is the only place that decides
    /// it: an empty set here makes such a call count as the person, like the shortcut.
    static let asksWhenCalledInSilence: Set<SafetyReason> = sendingAndPaying
    static let sendingAndPaying: Set<SafetyReason> = [.send, .submit, .sharing, .payment, .purchase]

    /// Whether a step that would run waits for a question because of who may have asked for it. `isSuspected`: the screen may be giving orders.
    static func asks(
        _ step: ActionStep, askedBy speaker: RequestSpeaker, reasons: [SafetyReason], context: SafetyContext,
        requestText: String? = nil, calledInSilence: Set<SafetyReason> = asksWhenCalledInSilence, asksWithoutShortcut: Bool = true,
        isSuspected: Bool = false
    ) -> Bool {
        // With something playing, the name of the button may be an advertisement's.
        if speaker != .loudspeaker, SubscriptionButton.onlyOpensThePlan(step, reasons: reasons, context: context, requestText: requestText) { return false }
        // "Fechar Outras Abas" in a menu closes tabs, like Cmd+W, and "fecha as outras" asked for exactly that.
        if speaker == .anyone, closesTheOthersAsAsked(step, reasons: reasons, target: context.target, requestText: requestText)
            || copiesOrPastesAsAsked(step, reasons: reasons, context: context, requestText: requestText) { return false }
        // The person chose not to be asked: somebody near the Mac sends and publishes like the shortcut.
        if !asksWithoutShortcut, speaker == .caller || speaker == .anyone, onlyReachesOthers(step, reasons: reasons, context: context) {
            return speaker == .anyone
                && asksWhenAnyoneMayHaveSpoken(
                    step, askedBy: speaker, reasons: reasons.filter { !reachingOthers.contains($0) }, context: context, requestText: requestText)
        }
        return switch speaker {
        case .person: false
        case .caller: !calledInSilence.isDisjoint(with: reasons)
        case .anyone, .overheard:
            asksWhenAnyoneMayHaveSpoken(step, askedBy: speaker, reasons: reasons, context: context, requestText: requestText, isSuspected: isSuspected)
        case .loudspeaker:
            asksWhenAnyoneMayHaveSpoken(step, askedBy: speaker, reasons: reasons, context: context, requestText: requestText)
                || mayCommitUnseen(step, context: context)
        }
    }

    private static let reachingOthers: Set<SafetyReason> = [.send, .submit]

    /// Whether a step sends, publishes or submits, and does nothing else that waits: it pays for nothing, accepts, deletes and
    /// installs nothing, lets nobody in, and the place is an ordinary page or a conversation.
    private static func onlyReachesOthers(_ step: ActionStep, reasons: [SafetyReason], context: SafetyContext) -> Bool {
        let own = Set(reasons).subtracting(contextReasons), target = context.target
        guard !own.isEmpty, own.isSubset(of: reachingOthers), target.sensitiveFlows.isSubset(of: [.messaging]), !target.mayDoMoreThanSend else { return false }
        // A button, pressed by a click or by a key: "Enviar pedido" and "Submit and delete" say more than that they send.
        return RiskClassifier.isTextInput(target.element) || !SendingPlace.doesMoreThanSend(button: context)
    }

    /// Whether a step waits for a question when its request may have come from a loudspeaker: it sends, publishes,
    /// pays, buys, approves, deletes, quits, signs out, leaves without saving, copies, cuts or pastes; it accepts,
    /// calls, joins, blocks or replaces; it types over what a field holds or into a payment's, or puts a text in the place of
    /// another, unless all of that one stays in it, or the words were for it and that one is the assistant's own or was to change;
    /// or it hands an address to an app that is no browser (`tel:`), other than a place of this app's own tables (`KnownPlace`). Clicking, typing, opening, scrolling, playing, searching and closing a window or a tab do not.
    ///
    /// Judged by what the step does, not by its category: a step of the local grammar runs with reasons that fit no
    /// category, and those are asked too.
    private static func asksWhenAnyoneMayHaveSpoken(
        _ step: ActionStep, askedBy speaker: RequestSpeaker, reasons: [SafetyReason], context: SafetyContext, requestText: String?, isSuspected: Bool = false
    ) -> Bool {
        let own = Set(reasons).subtracting(contextReasons)
        if !own.isDisjoint(with: lastingReasons) { return true }
        if own.contains(.possibleDataLoss) { return !closesOnlyASurface(step.action, target: context.target) }
        if SafetyTextAnalysis.isPasteInvocation(step.action, element: context.target.element) { return true }
        if changesWhatThePersonFilledIn(step, field: context.target.element, askedBy: speaker, requestText: requestText, isSuspected: isSuspected) { return true }
        if case let .openURL(url) = step.action {
            return !SafetyTextAnalysis.isOrdinaryWebURL(url) && !KnownPlace.isOpenedByTheGrammar(step)
        }
        if isClickLike(step.action), ActionVerbs.opens(context.target.element, with: .commit) { return true }
        if case let .press(combo) = step.action {
            return combo.modifiers == [.command] && ["c", "x", "q"].contains(combo.key)
        }
        return isCopyOrPaste(step.action, context: context)
    }

    /// Typing over what a field holds, or into one that says how much is paid and to whom: the person may send it later
    /// without seeing that it changed. A search is typed over all the time.
    private static func changesWhatThePersonFilledIn(
        _ step: ActionStep, field: ScreenElement?, askedBy speaker: RequestSpeaker, requestText: String?, isSuspected: Bool
    ) -> Bool {
        guard let field, !SafetyTextAnalysis.isSearchField(field) else { return false }
        let takesSome: Bool
        switch step.action {
        case .typeText: takesSome = step.replacesFieldText || step.replacedText != nil
        case .setValue: takesSome = step.replacesFieldText || step.takesOnlyItsOwnText
        default: return false
        }
        // What the assistant wrote is no work of the person's, was sent to nobody, and Undo brings it back: words that may be for somebody else
        // may change it too, unless the screen may be giving orders. A text of the person's is put as they ask, but not by those words. With
        // all of what was there still in it, nothing is taken away: that is writing. What may be a loudspeaker's changes nothing.
        let isItsOwn = step.takesOnlyItsOwnText && (speaker == .anyone || speaker == .overheard && !isSuspected)
        let isFree = isItsOwn || speaker == .anyone && WrittenOver.isAsked(step, requestText: requestText)
            || speaker != .loudspeaker && WrittenOver.keepsAll(step, field: field)
        // A value that was not read may be there.
        if takesSome, !isFree, field.value?.isEmpty != true { return true }
        return isPaymentDetail(field)
    }

    /// Whether a field says how much is paid, or to whom, by its own name.
    public static func isPaymentDetail(_ field: ScreenElement) -> Bool {
        let names = SafetyTextAnalysis.normalized([field.title, field.label, field.placeholder].compactMap { $0 }.joined(separator: " "))
        return SafetyTextAnalysis.containsAnyTerm(names, paymentFields)
    }

    private static let paymentFields = [
        "valor", "quantia", "montante", "lance", "pix", "agencia", "conta corrente", "numero da conta", "favorecido", "beneficiario",
        "amount", "bid", "account number", "routing number", "beneficiary", "payee",
    ]

    /// What a video could say on top of that: a button not known to be harmless (`HarmlessClick`), an installer, an archive.
    private static func mayCommitUnseen(_ step: ActionStep, context: SafetyContext) -> Bool {
        if case let .openURL(url) = step.action { return HarmlessClick.startsADownload(url) }
        guard isClickLike(step.action),
              !closesOnlyASurface(step.action, target: context.target) || HarmlessClick.closesToOthers(context.target.element),
              !isOnThePlayer(step, context: context) else { return false }
        return !HarmlessClick.isHarmless(context.target.element, isInsidePage: context.target.isInsidePage)
    }

    /// What the local grammar found in a player for a request about the media, whatever the player calls it. A point may have
    /// something else drawn over it by now: there, only the progress bar counts.
    private static func isOnThePlayer(_ step: ActionStep, context: SafetyContext) -> Bool {
        guard step.origin == .fastPath, step.movesThePlayer else { return false }
        if case .click(.point, _, _) = step.action { return context.target.element?.role == .slider }
        return true
    }

    /// Pressing a tab only shows what is in it, whatever its title says ("Pagamento", "Excluir conta - Ajuda"). A page draws
    /// anything as a tab, so one of its own that a video may have named counts as the button it may be.
    static func switchesTab(_ step: ActionStep, askedBy speaker: RequestSpeaker, context: SafetyContext) -> Bool {
        isClickLike(step.action) && RiskClassifier.isTab(context.target)
            && (speaker != .loudspeaker || !context.target.isInsidePage || !mayCommitUnseen(step, context: context))
    }

    /// Whether a press whose button says that it publishes only opens where to write, or finishes what the person has just approved:
    /// one act asks once, and for a comment that is when it is sent, with its whole text. Any other reason to ask still asks.
    static func publishesNothingNew(_ step: ActionStep, reasons: [SafetyReason], context: SafetyContext) -> Bool {
        guard step.origin == .fastPath && step.opensAReply || step.origin != .untrusted && step.finishesWhatWasApproved else { return false }
        guard isClickLike(step.action), Set(reasons).isSubset(of: [.send, .contaminatedSession]) else { return false }
        // "Responder e pagar" comes with the one reason that it sends, which hides the others. The place is the one of the yes, and
        // only what the button says counts.
        var alone = context
        alone.target.sensitiveFlows = []
        return !SendingPlace.doesMoreThanSend(button: alone, ignoring: [.send])
    }

    /// Reasons of a step that reaches other people, spends, or cannot be taken back.
    private static let lastingReasons: Set<SafetyReason> = [
        .send, .submit, .sharing, .payment, .purchase, .grantOrApprove, .permanentDelete, .massDelete, .install,
    ]

    /// Cmd+W, a window's close button and "Fechar" on a window or a tab: the app itself asks when work would be lost.
    private static func closesOnlyASurface(_ action: Action, target: TargetContext) -> Bool {
        if case let .press(combo) = action { return combo.key == "w" && combo.modifiers == [.command] }
        guard isClickLike(action) else { return false }
        if target.element?.subrole == "AXCloseButton" { return true }
        let label = SafetyTextAnalysis.elementText(target.element)
        let words = RequestIntent.words(SafetyTextAnalysis.visibleName(target.element))
        guard !isDiscardLabel(label), !SafetyTextAnalysis.containsAnyTerm(label, RiskClassifier.signOutLabelTerms),
              words.contains(where: ActionVerbs.close.contains), !words.contains(where: ActionVerbs.quit.contains) else {
            return false
        }
        return RequestIntent.isSurface(Set(words.filter { !ActionVerbs.close.contains($0) }))
    }

    private static func closesTheOthersAsAsked(
        _ step: ActionStep, reasons: [SafetyReason], target: TargetContext, requestText: String?
    ) -> Bool {
        guard isClickLike(step.action), Set(reasons).subtracting(contextReasons) == [.possibleDataLoss],
              !isDiscardLabel(SafetyTextAnalysis.elementText(target.element)) else { return false }
        let words = RequestIntent.words(SafetyTextAnalysis.visibleName(target.element))
        guard words.contains(where: ActionVerbs.close.contains), !words.contains(where: ActionVerbs.quit.contains) else { return false }
        return RequestIntent(requestText).asksToCloseTheOthers(Set(words.filter { !ActionVerbs.close.contains($0) }))
    }

    /// Copy reads the selection in the front application even when no focused element is reported.
    private static func copiesWithoutFocus(_ action: Action, _ target: TargetContext) -> Bool {
        guard case .press(KeyCombo(.c, [.command])) = action, target.element == nil, let app = target.app else { return false }
        return !target.isPasswordManagerSurface && !KnownApplications.isPasswordManager(app.bundleID, name: app.name)
            && !target.isShellSurface && !target.isSystemSettingsSurface && !target.isFocusedElementSecure
            && !target.isSecureTextField && target.sensitiveFlows.isSubset(of: [.messaging])
    }

    /// "Recorta esse texto" in an ordinary field: the text goes to the clipboard, and Undo brings it back.
    static func cutsAsAsked(
        _ step: ActionStep, askedBy speaker: RequestSpeaker, reasons: [SafetyReason], target: TargetContext, requestText: String?
    ) -> Bool {
        guard case let .press(combo) = step.action, combo.key == "x",
              combo.modifiers == [.command] || target.system != .mac && combo.modifiers == [.control],
              [.person, .caller, .anyone].contains(speaker), Set(reasons).isSubset(of: [.contaminatedSession]),
              let app = target.app, !KnownApplications.isPasswordManager(app.bundleID, name: app.name), !target.isPasswordManagerSurface,
              RiskClassifier.isTextInput(target.element), !target.isSecureTextField, !target.isFocusedElementSecure,
              !target.isShellSurface, !target.isSystemSettingsSurface, target.sensitiveFlows.isSubset(of: [.messaging]) else { return false }
        return RequestIntent(requestText).asksToCut
    }

    /// "Tira um print", "abre o painel de emojis": only the system's own keys for just that, when the words ask for it.
    static func pressesTheAskedSystemKeys(
        _ step: ActionStep, askedBy speaker: RequestSpeaker, reasons: [SafetyReason], target: TargetContext, requestText: String?
    ) -> Bool {
        // They go to the system, so no field or button has to be known.
        guard case let .press(combo) = step.action, [.person, .caller, .anyone].contains(speaker), !target.isSystemSecurityDialog,
              Set(reasons).isSubset(of: [.contaminatedSession, .unknownTarget]) else { return false }
        func isOne(of commands: CommonCommand...) -> Bool { commands.contains { $0.keys(on: target.system) == [combo] } }
        let intent = RequestIntent(requestText)
        return isOne(of: .captureScreen, .captureArea) && intent.asksForAScreenshot
            || isOne(of: .emoji) && intent.asksForTheEmojiPanel
    }

    /// Whether a step copies or pastes, and the words asked for that very thing: "copia" releases no paste. In a terminal, near a
    /// password or a payment, and when the text to paste could send by itself, the words are not enough.
    private static func copiesOrPastesAsAsked(
        _ step: ActionStep, reasons: [SafetyReason], context: SafetyContext, requestText: String?
    ) -> Bool {
        let own = Set(reasons).subtracting(contextReasons), target = context.target
        let isAPaste = SafetyTextAnalysis.isPasteInvocation(step.action, element: target.element)
        guard isCopyOrPaste(step.action, context: context),
              own.isEmpty || own == [.unknownTarget] && copiesWithoutFocus(step.action, target)
                || isAPaste && own == [.sensitiveDataInput] && target.sensitiveFlows == [.messaging],
              !target.isShellSurface, !target.isPasswordManagerSurface, !SafetyTextAnalysis.isSecureTextField(target),
              !target.isFocusedElementSecure, target.sensitiveFlows.isSubset(of: [.messaging]),
              target.element.map(isPaymentDetail) != true else { return false }
        let asked = RequestIntent(requestText).acts
        guard isAPaste else { return asked.contains(.copy) }
        // "Colar" in a menu does not say which field takes the text.
        guard case let .press(combo) = step.action, asked.contains(.paste) || asked.contains(.copy) && finishesACopyOfAFile(combo, target),
              let clipboard = context.clipboard,
              !clipboard.containsSensitiveData, !clipboard.containsSecret else { return false }
        return !clipboard.hasLineBreak || !RiskClassifier.returnMayCommit(in: context)
    }

    /// In the Finder and in the Explorer, "faz uma cópia desse arquivo" is Cmd+C and then Cmd+V: the second puts there what this same request has just copied, as
    /// Cmd+D would. In a field it would write a name, a dialog may take the key, and with Option it moves the file.
    private static func finishesACopyOfAFile(_ combo: KeyCombo, _ target: TargetContext) -> Bool {
        combo.modifiers == [.command] && target.wasCopiedFromByThisRequest && KnownApplications.isFileManager(target.app?.bundleID)
            && target.dialogText == nil && !target.isInsideNotice && target.element.map { !writing.contains($0.role) } == true
    }

    private static let writing: Set<ElementRole> = [.textField, .textArea, .comboBox]

    /// What the person may call the control to ask for what it does. A control with two names ("Próximo" for the screen reader,
    /// "Comprar agora" on it) is asked for by the one that says so; when neither does, the place makes it serious, and both count.
    private static func committingNames(of step: ActionStep, category wanted: ConfirmationCategory, context: SafetyContext) -> [String] {
        guard let element = context.target.element else { return [] }
        let names = [element.title, element.label].compactMap { $0.map(ShortcutHint.removed) }.filter { !$0.isEmpty }
        guard Set(names.map(SafetyTextAnalysis.normalized)).count > 1 else { return names }
        let committing = names.filter { name in
            var alone = context
            alone.target.element?.title = name
            alone.target.element?.label = nil
            alone.target.element?.help = nil
            alone.target.sensitiveFlows = []
            let (risk, reasons) = RiskClassifier.classify(step: step, context: alone)
            return category(of: step, risk: risk, reasons: reasons, context: alone, bundleIdentifier: nil) == wanted
        }
        return committing.isEmpty ? names : committing
    }

    /// Whether no line of Ajustes asks and the person named what is done: the button by its name, which may lack its price, or the keys.
    /// A button that sends and pays is of two lines, and both have to let it go.
    private static func isNamedWithNoLineToAsk(
        _ category: ConfirmationCategory, step: ActionStep, context: SafetyContext, requestText: String?, asksBefore: Set<ConfirmationCategory>
    ) -> Bool {
        switch category {
        case .payOrBuy:
            // With the line on, this is only what does not charge: the last step of a purchase was asked above.
            break
        case .deletePermanently:
            guard !asksBefore.contains(category) else { return false }
        case .sendOrPublish:
            guard !asksBefore.contains(.payOrBuy), context.target.element.map(PurchaseClick.sendsAndPays) == true else { return false }
        default: return false
        }
        let intent = RequestIntent(requestText)
        if category == .payOrBuy, !asksBefore.contains(category), step.origin == .planner {
            let target = context.target
            if target.isTheForwardStep, intent.asksToStepForward { return true }
            // The person dictated the key in this field, and the line of paying is off. A dialog can do more than that.
            if case let .press(combo) = step.action, combo.key == "return", combo.modifiers.isEmpty,
               target.sensitiveFlows == [.checkout], target.element?.role == .textField, target.element?.isFocused == true,
               target.dialogText == nil, target.isDictated(combo, by: intent) { return true }
        }
        // Return and space alone say nothing of what the window does.
        if case let .press(combo) = step.action { return category == .deletePermanently && !combo.modifiers.isEmpty && context.target.isDictated(combo, by: intent) }
        guard isClickLike(step.action), let element = context.target.element,
              !DialogPurpose.agreeing.isSuperset(of: RequestIntent.words(SafetyTextAnalysis.visibleLabel(element))) else { return false }
        if category == .payOrBuy, !asksBefore.contains(category), PaidFollow.isAPaidSubscription(context.target), intent.asksToSubscribe { return true }
        var names = committingNames(of: step, category: category, context: context)
        // "Clica em responder" on "Responder e pagar": with both lines off, what it does first names it.
        if category == .sendOrPublish || !asksBefore.contains(.payOrBuy) && PurchaseClick.paysAndShares(element) { names += names.compactMap { $0.split(separator: /\s(?:e|and|&)\s/).first.map(String.init) } }
        return intent.asksToPress(names, orWithoutItsPrice: true)
    }

    /// Whether the person's own words ask for this step's kind of action (clause-initial verbs,
    /// not negated; quitting names the app; closing without saving is said).
    static func askedFor(
        _ category: ConfirmationCategory,
        step: ActionStep,
        context: SafetyContext,
        requestText: String?,
        applicationNameFromUserRequest: Bool
    ) -> Bool {
        let intent = RequestIntent(requestText)
        if case let .openApplication(name) = step.action {
            // The person named the app and asked to open it (not "não abre o Terminal", not "lê sobre atalhos").
            return applicationNameFromUserRequest && intent.asksToOpen && !intent.isNegated(name)
        }
        // "Avança" is that button by another name, and only the local grammar knows which one it is.
        if category == .payOrBuy, isClickLike(step.action),
           step.origin == .fastPath && intent.asksToStepForward
            || intent.namesPaymentButton(committingNames(of: step, category: category, context: context)) { return true }
        // For deletion and group messages the request must also name the act.
        switch DialogPurpose.of(step.action, target: context.target) {
        case .erase: return intent.acts.contains(.deletePermanently)
        case .pay: return intent.asksToPay
        case .sendToMany: return intent.acts.isSuperset(of: [.send, .toEveryone])
        case nil: break
        }
        // "Aperta command w": whoever says the keys knows what these do.
        if case let .press(combo) = step.action, [.closeOrQuit, .copyAndPaste, .passwordManagersAndInstallers].contains(category),
           context.target.isDictated(combo, by: intent) { return true }
        // With the question for installers turned off, "clica em continuar" is enough there.
        if isClickLike(step.action), category == .passwordManagersAndInstallers, RiskClassifier.isInstaller(context.target.app, window: context.target.windowTitle),
           intent.asksToPress(committingNames(of: step, category: category, context: context)) { return true }
        if isClickLike(step.action), [.sendOrPublish, .deleteRecoverably, .closeOrQuit, .copyAndPaste].contains(category),
           intent.asksToPress(committingNames(of: step, category: category, context: context)) { return true }
        if category == .payOrBuy, isClickLike(step.action), intent.asksForTheSame(as: context.target.element) { return true }
        if isClickLike(step.action), category != .deletePermanently {
            // The words are the name of the thing to open, not a command.
            if context.target.sensitiveFlows.isDisjoint(with: [.checkout, .banking]) || !intent.asksToOpenAResult,
               ItemName.isCited(context.target.element, in: intent) { return true }
            if category == .terminalAndSystemSettings, context.target.isSystemSettingsSurface {
                return intent.asksAbout(SafetyTextAnalysis.visibleLabel(context.target.element))
            }
        }
        switch category {
        case .sendOrPublish:
            if context.target.sensitiveFlows.isEmpty, pressesReturn(step),
               intent.asksForReturn(inTallBox: (context.target.element?.frame?.size.height ?? 0) >= RiskClassifier.tallBox,
                                    mayHoldATask: SafetyTextAnalysis.mayHoldATask(context.target)) { return true }
            return messageActs(of: step.action, element: context.target.element).isSubset(of: intent.acts)
        case .closeOrQuit:
            return asksToClose(step, target: context.target, intent: intent)
        case .deleteRecoverably where intent.deletesOnlyWords:
            return intent.categories.contains(category) && context.target.element.map { writing.contains($0.role) } == true
        case .deleteRecoverably where intent.asksToDeleteAll && deletesAnItem(step.action, context.target.element):
            // "Apaga todas as notas" may take more than whoever says it has in mind, one after another.
            return false
        case .deleteRecoverably where !intent.acts.contains(.deleteRecoverably):
            return intent.acts.contains(.clear) && PermanentErasure.clears(context.target.element)
        case .payOrBuy where !intent.asksToPay && PaidFollow.pays(context.target):
            // "Se inscreve" and "subscribe" are to follow somebody, until what is pressed says that it charges.
            return false
        case .payOrBuy, .deletePermanently, .deleteRecoverably, .copyAndPaste, .terminalAndSystemSettings,
             .passwordManagersAndInstallers:
            return intent.categories.contains(category)
        }
    }

    /// Whether what goes is a thing kept on its own, and not some text: by the key, or by a way of its own. A button is pressed by its name.
    private static func deletesAnItem(_ action: Action, _ element: ScreenElement?) -> Bool {
        switch action {
        case .press: element.map { !writing.contains($0.role) } == true
        case let .performElementAction(_, name): AskedDeletion.deletes(name)
        default: false
        }
    }

    /// Whether the person's words lead to the page that a link opens: they name the link, ask to send, or to write what others read.
    static func asksForAPageToWriteOn(_ step: ActionStep, context: SafetyContext, requestText: String?) -> Bool {
        askedFor(.sendOrPublish, step: step, context: context, requestText: requestText, applicationNameFromUserRequest: false)
            || RequestIntent(requestText).asksToWriteForOthers
    }

    /// Return, alone or as a line break of a text. Cmd+Return is a shortcut to send.
    private static func pressesReturn(_ step: ActionStep) -> Bool {
        switch step.action {
        case let .press(combo): return combo.key == "return" && !combo.modifiers.contains(.command)
        case .typeText, .setValue: return SafetyTextAnalysis.returnKeyCount(of: step) > 0
        default: return false
        }
    }

    /// What the words must ask for a step that sends: passing on someone else's message, and writing to
    /// everyone, need their own words.
    private static func messageActs(of action: Action, element: ScreenElement?) -> Set<RequestIntent.Act> {
        guard isClickLike(action) else { return [.send] }
        let label = SafetyTextAnalysis.elementText(element)
        var acts: Set<RequestIntent.Act> = [.send]
        let words = RequestIntent.words(label)
        if !ActionVerbs.forward.isDisjoint(with: words) { acts.insert(.forward) }
        if SafetyTextAnalysis.containsAnyTerm(label, ["todos", "todas", "all", "everyone"]) { acts.insert(.toEveryone) }
        return acts
    }

    /// Whether the words ask for what this step closes: a window, the application, a session, or a window
    /// without saving. One does not stand for another ("fecha a janela" does not sign out).
    private static func asksToClose(_ step: ActionStep, target: TargetContext, intent: RequestIntent) -> Bool {
        let action = step.action
        if case let .press(combo) = action {
            switch combo.key {
            case "q": return intent.asksToQuit(app: target.app)
            case "d": return intent.asksToDiscard
            default:
                if intent.asksToClose(app: target.app) { return true }
                // "Fecha o X": the local path found it by that name and saw it in front.
                if step.origin == .fastPath, [NamedClose.rationale, NamedClose.inFrontRationale, TabCommands.closeRationale].contains(step.rationale),
                   intent.namesWhatToClose { return true }
                // Whoever chose the step, the page in front is the one named.
                return combo.key == "w" && KnownApplications.isBrowser(target.app?.bundleID)
                    && intent.asksToClose(anyOf: PageName.names(title: target.windowTitle, address: target.url, app: target.app))
            }
        }
        let label = SafetyTextAnalysis.elementText(target.element)
        if isDiscardLabel(label) { return intent.asksToDiscard }
        if target.element?.subrole == "AXCloseButton" { return intent.asksToClose(app: target.app) }
        if SafetyTextAnalysis.containsAnyTerm(label, RiskClassifier.signOutLabelTerms) {
            return intent.acts.contains(.signOut)
        }
        let words = RequestIntent.words(SafetyTextAnalysis.visibleName(target.element))
        let object = Set(words.filter { !ActionVerbs.close.contains($0) && !ActionVerbs.quit.contains($0) })
        if words.contains(where: ActionVerbs.quit.contains) {
            // "Sair" quits an app or leaves an account; the words say which, or say just "sai".
            return intent.acts.contains(.signOut) || intent.asksToQuit(app: target.app)
        }
        // "Fechar conta" is not "Fechar".
        return RequestIntent.isSurface(object) ? intent.asksToClose(app: target.app)
            : intent.asksToClose(named: object) || intent.asksToCloseTheOthers(object)
    }

    /// Cmd+W or Cmd+Q.
    private static func closesFrontApplication(_ action: Action) -> Bool {
        guard case let .press(combo) = action else { return false }
        return combo.modifiers == [.command] && ["w", "q"].contains(combo.key)
    }

    /// Whether the personal data a step types (e-mail addresses, phone, CPF or other long numbers) is all in
    /// the person's own words, so it was dictated, not taken from a page. An address and a phone number said aloud ("arroba", "ponto",
    /// "nove oito…") count in the field for them, in an ordinary form, and never with this Mac playing something.
    public static func isDictatedPersonalData(
        _ step: ActionStep, reasons: [SafetyReason], requestText: String?, target: TargetContext? = nil, speaker: RequestSpeaker = .loudspeaker
    ) -> Bool {
        let own = Set(reasons).subtracting(contextReasons)
        guard let requestText, let payload = SafetyTextAnalysis.typedPayload(step.action) else { return false }
        // Eleven digits in a row look like a CPF. A valid one was refused long before this.
        if own == [.personalDataInput] || own == [.sensitiveDataInput], speaker != .loudspeaker, target?.sensitiveFlows.isEmpty == true,
           SpokenData.isSaid(payload, for: target?.element, in: requestText) { return true }
        guard own == [.personalDataInput] else { return false }
        let pieces = personalDataPieces(in: payload)
        guard !pieces.emails.isEmpty || !pieces.numbers.isEmpty else { return false }
        // Compared piece by piece (a number must be a whole number of the request, not a run of
        // digits glued from several), and a piece the person said not to use ("não envia para ana@…") is not
        // dictated.
        let said = personalDataPieces(in: requestText)
        let intent = RequestIntent(requestText)
        return pieces.emails.allSatisfy { said.emails.contains($0) && !intent.isNegated($0) }
            && pieces.numbers.allSatisfy { said.numbers.contains($0) }
    }

    private static let emailRegex = try? NSRegularExpression(
        pattern: #"[A-Z0-9._%+\-]+@[A-Z0-9.\-]+\.[A-Z]{2,}"#, options: [.caseInsensitive])
    private static let numberRegex = try? NSRegularExpression(pattern: #"\+?\d[\d .()\-]{6,}\d"#)

    private static func personalDataPieces(in text: String) -> (emails: [String], numbers: [String]) {
        let range = NSRange(text.startIndex..., in: text)
        func matches(_ regex: NSRegularExpression?) -> [String] {
            (regex?.matches(in: text, range: range) ?? []).compactMap { match in
                Range(match.range, in: text).map { String(text[$0]) }
            }
        }
        let emails = matches(emailRegex).map { $0.lowercased() }
        let numbers = matches(numberRegex).map { $0.filter(\.isNumber) }.filter { $0.count >= 8 }
        return (emails, numbers)
    }

    static func isClickLike(_ action: Action) -> Bool {
        switch action {
        case .click: return true
        case let .performElementAction(_, name): return SafetyTextAnalysis.normalized(name) == "axpress"
        default: return false
        }
    }

    private static func isCopyOrPaste(_ action: Action, context: SafetyContext) -> Bool {
        if SafetyTextAnalysis.isPasteInvocation(action, element: context.target.element) {
            // An unreadable clipboard could not be checked for secrets; the paste keeps asking.
            return context.clipboard != nil
        }
        if case let .press(combo) = action {
            return combo.key == "c" && combo.modifiers == [.command]
        }
        // A "Copiar"/"Copy" button or menu item.
        return isClickLike(action) && SafetyTextAnalysis.containsAnyTerm(
            SafetyTextAnalysis.elementText(context.target.element), ["copiar", "copy"])
            || (isClickLike(action) && ActionVerbs.opens(context.target.element, with: .copy))
    }

    private static func isDiscardLabel(_ text: String) -> Bool {
        SafetyTextAnalysis.containsAnyTerm(SafetyTextAnalysis.normalized(text), [
            "don't save", "dont save", "do not save", "nao salvar", "sem salvar", "discard", "descartar",
        ])
    }

    private static func isDeleteLabel(_ text: String) -> Bool {
        SafetyTextAnalysis.containsAnyTerm(SafetyTextAnalysis.normalized(text), RiskClassifier.deleteLabelTerms)
    }

    /// Closing without saving: Cmd+D or a button that says so.
    static func discards(_ action: Action, element: ScreenElement?) -> Bool {
        if case let .press(combo) = action { return combo.key == "d" }
        return isDiscardLabel(SafetyTextAnalysis.elementText(element))
    }

    /// Whether what is pressed says that it deletes, whatever else it does.
    static func deletes(_ action: Action, target: TargetContext) -> Bool {
        if case let .performElementAction(_, name) = action, ["delete", "remove"].contains(where: name.lowercased().contains) { return true }
        // A key that nobody knows what it deletes, and "Don't Save" by its key.
        if case let .press(combo) = action, target.element == nil {
            if combo.key.hasSuffix("delete") || combo.key == "d" && combo.modifiers == [.command] { return true }
        }
        guard presses(action, target.element), !ItemName.isName(target.element) else { return false }
        return isDeleteLabel(SafetyTextAnalysis.elementText(target.element)) || ActionVerbs.opens(target.element, with: .delete)
            || DeletionByOtherWords.isCommand(target.element)
    }

    static let acceptingTerms = ["aceitar", "aceito", "concordar", "concordo", "termos", "accept", "agree", "terms"]

    /// A click, or a key on a button.
    private static func presses(_ action: Action, _ element: ScreenElement?) -> Bool {
        if case .press = action { return element?.role == .button }
        return isClickLike(action)
    }

    private static func isCloseControl(_ element: ScreenElement?) -> Bool {
        element?.subrole == "AXCloseButton" || ActionVerbs.opens(element, with: .close)
            || SafetyTextAnalysis.containsAnyTerm(SafetyTextAnalysis.elementText(element), RiskClassifier.closeLabelTerms)
    }
}
