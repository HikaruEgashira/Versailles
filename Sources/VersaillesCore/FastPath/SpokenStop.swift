import Foundation

/// The full stop said by its name: "apaga o ponto", "apaga o ponto final", "delete the period", "delete the full stop". Other signs
/// said by name ("ponto e vírgula", "dois pontos") are not it.
enum SpokenStop {
    /// The words after the verb, without its article, that name it and nothing else.
    private static let names: Set<[String]> = [
        ["ponto"], ["ponto", "final"], ["ultimo", "ponto"], ["ponto", "ultimo"],
        ["period"], ["full", "stop"], ["full", "period"], ["last", "period"], ["period", "last"], ["dot"],
    ]

    static func isName(_ words: [String]) -> Bool { names.contains(words) }
}
