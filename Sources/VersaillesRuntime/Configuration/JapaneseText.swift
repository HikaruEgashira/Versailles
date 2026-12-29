import Foundation

/// The app's sentences in Japanese, found by the English one, so that each place in the code keeps its two languages as in the original
/// app and new sentences from there still show, in English, until they are written here.
public enum JapaneseText {
    /// `english` in Japanese on a Mac whose first language is Japanese, or `english` itself.
    public static func of(_ english: String, preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        guard !isOff, isSpoken(preferredLanguages) else { return english }
        return translated(english) ?? english
    }

    /// The tests of the original app look for its English sentences, on a Mac in any language (`scripts/test.sh`).
    private static let isOff = ProcessInfo.processInfo.environment["VERSAILLES_TESTS_IN_ENGLISH"] != nil

    public static func isSpoken(_ preferredLanguages: [String] = Locale.preferredLanguages) -> Bool {
        preferredLanguages.first?.lowercased().hasPrefix("ja") ?? false
    }

    static func translated(_ english: String) -> String? {
        if let whole = table.whole[english] { return whole }
        let range = NSRange(english.startIndex..., in: english)
        for template in table.templates {
            guard let found = template.english.firstMatch(in: english, range: range) else { continue }
            var said = template.japanese
            for index in 1..<found.numberOfRanges {
                guard let part = Range(found.range(at: index), in: english) else { continue }
                said = said.replacingOccurrences(of: "{\(index)}", with: String(english[part]))
            }
            return said
        }
        return nil
    }

    private struct Template: @unchecked Sendable {
        let english: NSRegularExpression
        let japanese: String
    }

    private static let table: (whole: [String: String], templates: [Template]) = {
        var whole: [String: String] = [:], templates: [Template] = []
        for (english, japanese) in pairs {
            guard english.contains("{}") else { whole[english] = japanese; continue }
            let parts = english.components(separatedBy: "{}").map(NSRegularExpression.escapedPattern(for:))
            if let regex = try? NSRegularExpression(pattern: "^" + parts.joined(separator: "(.+?)") + "$", options: [.dotMatchesLineSeparators]) {
                templates.append(Template(english: regex, japanese: japanese))
            }
        }
        return (whole, templates)
    }()

    /// One sentence to a line: the English, " => ", the Japanese. "{}" is what the English puts there, and "{1}" where it goes. A "_" at an
    /// end stands for a space, for the sentences that go on.
    static let pairs: [(english: String, japanese: String)] = sentences.split(separator: "\n").compactMap { line in
        let sides = line.components(separatedBy: " => ")
        guard sides.count == 2 else { return nil }
        func spaced(_ text: String) -> String {
            var text = text
            if text.hasPrefix("_") { text = " " + text.dropFirst() }
            if text.hasSuffix("_") { text = text.dropLast() + " " }
            return text
        }
        return (spaced(sides[0]), spaced(sides[1]))
    }
}
