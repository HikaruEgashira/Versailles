import Foundation
import Testing
@testable import VersaillesRuntime

@Suite("Input failure text")
struct InputFailureTextTests {
    @Test func everyReasonIsReadInPortugueseAndEnglish() {
        let reasons = [
            InputFailureText.administratorWindow(preferredLanguages: ["pt-BR"]),
            InputFailureText.textDidNotAppear(preferredLanguages: ["pt-BR"]),
            InputFailureText.fieldRefusedText(preferredLanguages: ["pt-BR"]),
            InputFailureText.fieldTookPartOfText(preferredLanguages: ["pt-BR"]),
        ]
        #expect(reasons[0] == "Esse programa foi aberto como administrador, e o Versailles não alcança ele.")
        #expect(reasons[1] == "O texto foi enviado, mas o campo não mostrou ele.")
        #expect(reasons[2] == "O campo não aceitou o texto.")
        #expect(reasons[3] == "Coube só uma parte do texto no campo.")

        let english = [
            InputFailureText.administratorWindow(preferredLanguages: ["en-US"]),
            InputFailureText.textDidNotAppear(preferredLanguages: ["en-US"]),
            InputFailureText.fieldRefusedText(preferredLanguages: ["en-US"]),
            InputFailureText.fieldTookPartOfText(preferredLanguages: ["en-US"]),
        ]
        #expect(english[0] == "That program was opened as administrator, and Versailles cannot reach it.")
        #expect(english[1] == "The text was sent but the field did not show it.")
        #expect(english[2] == "The field did not accept the text.")
        #expect(english[3] == "Only part of the text fit in the field.")
    }
}
