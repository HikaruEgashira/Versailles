import Foundation
import Testing
import VersaillesCore
import VersaillesTestSupport
@testable import VersaillesRuntime

/// What this fork adds: Japanese texts, and the person's own oMLX server with no key (docs/fork.md).
@Suite("The fork")
struct ForkTests {
    @Test func textsInJapanese() {
        func say(_ english: String) -> String? { JapaneseText.translated(english) }
        #expect(say("Settings…") == "設定…")
        #expect(say("Open Index 01 Draft (3)…") == "Index 01 の下書きを開く（3件）…")
        #expect(appText("pt", "Settings…", preferredLanguages: ["en-US"]) == "Settings…")
        #expect(appText("pt", "Settings…", preferredLanguages: ["pt-BR"]) == "pt")
        #expect(JapaneseText.isSpoken(["ja-JP", "en-JP"]) && !JapaneseText.isSpoken(["en-US", "ja-JP"]))
        #expect(say("Use Whisper") == "Whisperを使う")
        #expect(say("Whisper, position 2 of 5") == "Whisper、5件中2番目")
        #expect(say("Request ") == "許可を求める: ")
        // Not written yet: the English one stays.
        #expect(say("A sentence of the next version.") == nil)
    }

    /// A line with a typing error would only show as an English sentence in the app.
    @Test func everySentenceIsWellWritten() {
        let lines = JapaneseText.sentences.split(separator: "\n")
        #expect(JapaneseText.pairs.count == lines.count)
        #expect(Set(JapaneseText.pairs.map(\.english)).count == lines.count)
        for (english, japanese) in JapaneseText.pairs {
            let holes = english.components(separatedBy: "{}").count - 1
            for index in 1...9 { #expect(!japanese.contains("{\(index)}") || index <= holes, "\(english)") }
            #expect(!japanese.contains("{}"), "\(english)")
        }
    }

    @Test func aNewInstallationUsesOnlyTheOwnServer() throws {
        let data = try JSONEncoder().encode(ProvidersConfiguration.oMLX)
        #expect(try ConfigurationStore.decode(data).providers == ProvidersConfiguration.oMLX.providers)
        #expect(ProvidersConfiguration.oMLX.providers.allSatisfy { $0.type == .apple || $0.isOwnServer })
    }

    @Test(arguments: [
        ("http://127.0.0.1:18372/v1", true), ("https://mac.tail1a2b3c.ts.net:18372/v1", true),
        ("https://api.openai.com/v1", false), ("https://example.com/x.ts.net", false), ("http://mac.tail1a2b3c.ts.net/v1", false),
    ])
    func whichServersNeedNoKey(address: String, isOwn: Bool) {
        #expect(ConfiguredProvider.oMLXDecision(at: URL(string: address)!).isOwnServer == isOwn)
    }
}
