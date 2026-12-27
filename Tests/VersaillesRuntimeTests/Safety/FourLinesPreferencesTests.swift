import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime
import VersaillesTestSupport

/// The four lines of Ajustes → Confirmações (product decision, 26/12/2026).
@Suite("Four confirmation lines", .serialized)
struct FourLinesPreferencesTests {
    private func freshDefaults() -> (UserDefaults, String) {
        let suite = "versailles.tests.fourlines.\(UUID().uuidString)"
        return (TestDefaults.open(suite)!, suite)
    }

    @Test func defaultTurnsOnTheFourLinesAndSendsOnlyWithoutTheShortcut() {
        #expect(ConfirmationPreferences.default.asksBefore == [
            .payOrBuy, .deletePermanently, .passwordManagersAndInstallers,
        ])
        #expect(ConfirmationPreferences.default.asksWithoutShortcut)
        #expect(!ConfirmationPreferences.default.asks(before: .sendOrPublish))
    }

    /// A file saved by an older version keeps every choice, including "Comprar ou pagar" off.
    @Test(arguments: [
        #"{"asksBefore":[]}"#,
        #"{"asksBefore":["deletePermanently"]}"#,
        #"{"asksBefore":["deletePermanently","passwordManagersAndInstallers"],"asksWithoutShortcut":false}"#,
        #"{"asksBefore":["deletePermanently","passwordManagersAndInstallers","closeOrQuit"]}"#,
        #"{"asksBefore":["sendOrPublish"],"asksWithoutShortcut":false}"#,
        #"{"asksBefore":["payOrBuy","sendOrPublish","deletePermanently","passwordManagersAndInstallers","deleteRecoverably","closeOrQuit","copyAndPaste","terminalAndSystemSettings"]}"#,
        #"{"asksBefore":["deleteRecoverably","closeOrQuit","copyAndPaste","terminalAndSystemSettings"],"asksWithoutShortcut":false}"#,
    ])
    func savedFileIsReadAsIs(json: String) throws {
        let (defaults, suite) = freshDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(json, forKey: UserDefaultsConfirmationPreferencesStore.key)
        let read = UserDefaultsConfirmationPreferencesStore(defaults: defaults).load()
        let saved = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        #expect(Set(read.asksBefore.map(\.rawValue)) == Set(try #require(saved["asksBefore"] as? [String])))
        #expect(read.asksWithoutShortcut == (saved["asksWithoutShortcut"] as? Bool ?? true))
    }

    /// Whoever only pressed "Restaurar padrão" before had the old default saved, and counts as who never touched the page.
    @Test(arguments: [
        #"{"asksBefore":["deletePermanently","passwordManagersAndInstallers"]}"#, #"{"asksBefore":["passwordManagersAndInstallers","deletePermanently"],"asksWithoutShortcut":true}"#,
    ])
    func theOldDefaultSavedReadsAsTheNewOne(json: String) {
        let (defaults, suite) = freshDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(json, forKey: UserDefaultsConfirmationPreferencesStore.key)
        #expect(UserDefaultsConfirmationPreferencesStore(defaults: defaults).load() == .default)
    }

    /// The same three lines, left by turning "Comprar ou pagar" off now, are a choice.
    @Test func turningPayOrBuyOffNowIsKept() {
        let (defaults, suite) = freshDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = UserDefaultsConfirmationPreferencesStore(defaults: defaults)
        var chosen = store.load()
        chosen.asksBefore.remove(.payOrBuy)
        store.save(chosen)
        #expect(store.load() == chosen && !store.load().asks(before: .payOrBuy))
        chosen.asksBefore.insert(.payOrBuy)
        store.save(chosen)
        #expect(store.load() == .default)
    }

    @Test func payingAsksByDefaultAndStaysOffForThoseWhoTurnedItOff() async {
        let app = AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 501)
        let buy = ScreenElement(id: ElementID(rawValue: "eBuy"), role: .button, rawRole: "AXButton", title: "Comprar",
                                frame: Rect(x: 0, y: 0, width: 80, height: 30), isEnabled: true, actions: ["AXPress"], app: app)
        let step = ActionStep(id: UUID(), action: .click(target: .element(buy.id), button: .left, count: 1), origin: .planner)
        let context = StepGateContext(
            snapshot: AccessibilitySnapshot(app: app, windowTitle: "Loja", elements: [buy], capturedAt: Date()),
            focusedApp: app, screenTextInPrompt: true, sensitiveFlows: [.checkout], userRequestText: "compra isso"
        )
        let fresh = InMemoryConfirmationPreferencesStore()
        guard case .confirm = await SafetyStepGate(preferencesStore: fresh).evaluate(step: step, context: context) else {
            Issue.record("paying asks by default")
            return
        }
        // "Comprar ou pagar" off, saved before the new default: still off.
        let saved = InMemoryConfirmationPreferencesStore(.init(asksBefore: [
            .sendOrPublish, .deletePermanently, .passwordManagersAndInstallers,
        ]))
        guard case .allow = await SafetyStepGate(preferencesStore: saved).evaluate(step: step, context: context) else {
            Issue.record("the previous choice to not ask before paying is kept")
            return
        }
    }

    @Test func fourTitlesAndShortTextsInBothLanguages() {
        typealias Strings = ConfirmationPreferencesStrings
        let four: [ConfirmationCategory] = [.payOrBuy, .sendOrPublish, .deletePermanently, .passwordManagersAndInstallers]
        for locale in OnboardingLocale.allCases {
            for category in four {
                let title = Strings.title(category, locale: locale)
                #expect(!title.isEmpty && title.count <= 40, "\(category) \(locale)")
                let short = Strings.example(category, locale: locale)
                #expect(!short.isEmpty && short.count <= 110, "\(category) \(locale): \(short)")
            }
            #expect(!Strings.sendDetails(asksBeforeEverySend: true, locale: locale).isEmpty)
            #expect(!Strings.sendDetails(asksBeforeEverySend: false, locale: locale).isEmpty)
        }
        #expect(Strings.title(.payOrBuy, locale: .ptBR) == "Comprar ou pagar")
        #expect(Strings.title(.payOrBuy, locale: .en) == "Buy or pay")
        #expect(Strings.title(.sendOrPublish, locale: .ptBR) == "Enviar ou publicar")
        #expect(Strings.title(.deletePermanently, locale: .ptBR) == "Apagar para sempre")
        #expect(Strings.title(.passwordManagersAndInstallers, locale: .ptBR) == "Senhas e instaladores")
    }
}
