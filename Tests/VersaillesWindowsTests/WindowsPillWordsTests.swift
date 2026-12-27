import CWinNative
import Testing
import VersaillesPlatform
import VersaillesRuntime

/// The line under the title of the pill does not wrap: what a refusal says past its end is never read.
@Suite("The words of a refusal fit the pill")
struct WindowsPillWordsTests {
    @Test(arguments: ["pt-BR", "en-US"])
    func eachReasonOfTheScreenIsReadToItsEnd(language: String) {
        let sentences = [ScreenOutOfReach.locked, .systemWindow, .unknownScreen].map { $0.message(preferredLanguages: [language]) }
            + [InputFailureText.windowsAsksForPassword(preferredLanguages: [language])]
        for sentence in sentences {
            var room: Int32 = 0
            let width = versailles_win_ui_pill_line_width(sentence, &room)
            // Some to spare: a newer Windows writes the pill in a face a little wider than the one this may run on.
            #expect(width > 0 && width <= room * 95 / 100, "\(width) of \(room) points: \(sentence)")
        }
    }

    @Test func aSentenceTooLongForTheLineIsSeen() {
        var room: Int32 = 0
        let width = versailles_win_ui_pill_line_width(String(repeating: "more words ", count: 12), &room)
        #expect(room > 400 && width > room, "\(width) of \(room) points")
    }
}
