import Foundation
import Testing
@testable import VersaillesCore

@Suite("CommandGrammarFuzzyAlias")
struct CommandGrammarFuzzyAliasTests {
    @Test func refusesTieBetweenDifferentAliasTargets() {
        let config = FastPathConfig(appAliases: [
            "notes": "Apple Notes",
            "botes": "Botes App",
        ])
        let grammar = CommandGrammar(config: config)
        // "dotes" is edit distance 1 from both "notes" and "botes".
        let match = grammar.parse(
            normalized: "abre o dotes",
            originalRemainder: nil,
            snapshot: nil,
            lastActionLine: nil
        )
        #expect(match == .decision(.unresolvedTarget))
    }

    @Test func acceptsTieWhenBothAliasKeysPointToSameTarget() {
        let config = FastPathConfig(appAliases: [
            "notes": "Notes",
            "botes": "Notes",
        ])
        let grammar = CommandGrammar(config: config)
        let match = grammar.parse(
            normalized: "abre o dotes",
            originalRemainder: nil,
            snapshot: nil,
            lastActionLine: nil
        )
        #expect(match == .local([.openApplication(name: "Notes")]))
    }

    @Test func resolvesUnambiguousFuzzyAlias() {
        let config = FastPathConfig(appAliases: [
            "chrome": "Google Chrome",
            "safari": "Safari",
        ])
        let grammar = CommandGrammar(config: config)
        let match = grammar.parse(
            normalized: "abre o chyrome",
            originalRemainder: nil,
            snapshot: nil,
            lastActionLine: nil
        )
        #expect(match == .local([.openApplication(name: "Google Chrome")]))
    }

    /// How far off a name may be heard goes with its length: "meu" is three letters from "mail".
    @Test(arguments: ["abre o meu", "open same", "abre o main", "abre o nail", "abre o wood", "abre o configure"])
    func aShortWordIsNoAlias(_ said: String) {
        let match = CommandGrammar().parse(normalized: said, originalRemainder: nil, snapshot: nil, lastActionLine: nil)
        if case .local = match { Issue.record("\(said): \(match)") }
    }

    @Test(arguments: [("abre o meil", "Mail"), ("abre o termimal", "Terminal"), ("abre o safary", "Safari"),
                      ("abre as configuracoe", "System Settings")])
    func aNameHeardAlmostRightStillResolves(_ said: String, _ app: String) {
        // The names are the Mac's: Windows calls the mail and the settings otherwise.
        let match = CommandGrammar(system: .mac).parse(normalized: said, originalRemainder: nil, snapshot: nil, lastActionLine: nil)
        #expect(match == .local([.openApplication(name: app)]))
    }
}
