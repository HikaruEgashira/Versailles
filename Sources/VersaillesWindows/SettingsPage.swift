import Foundation

/// The sections of Settings, in the order of the bar at the top: the ones the Mac has.
public enum SettingsSection: String, CaseIterable, Sendable {
    case providers, voice, shortcut, actions, confirmations, appearance, permissions, privacy, general
}

/// One line of what `win_settings.cpp` draws: a page, a row of it, or a control of that row, which comes right after it.
enum SettingsLine: Equatable, Sendable {
    struct Choice: Equatable, Sendable {
        /// What is saved. Never what is shown, which follows the language.
        let value: String
        let title: String
    }
    /// `add`: a plain one with a plus before its words.
    /// `quiet`: small words with a line under them, for the way that is not the one asked for.
    enum Look: String, Sendable { case plain, main, link, add, quiet }
    /// What is drawn on a button without words: a character of the icon font of Windows.
    /// `minus`: a small circle with a minus, that takes away the field or the words beside it.
    enum Icon: String, Sendable { case edit = "\u{E70F}", remove = "\u{E74D}", add = "\u{E710}", minus = "\u{E738}" }
    /// `key`: the key is there, with the drawing of one.
    /// `accent`: a small label in the colour of what is chosen, at the right end of its row.
    /// `small`: in the letters of a note, which a screen reader hears again when it changes.
    /// `current`: what is in force now, with a tick in the circle and words as strong as the title of its row.
    enum Tone: String, Sendable { case plain, ok, bad, key, accent, small, current }
    /// The drawing in a circle before the words. Only for the eye: the words of the line say the same.
    enum Mark: String, Sendable { case none = "", cloud, check, attention, words, voice, lock, microphone }
    /// What is under a row: its card, only a thin line below it, or nothing. `joined` and `parted`: the card of the row before goes on, and in
    /// `parted` a thin line comes between the two. `inline` goes on too, close to the words above: from the left, what its field is, the field,
    /// with what is typed in its middle, and the other words.
    /// `said` and `heard`: the card of the test by voice, always as tall. A screen reader hears each change of the first, and none of the second:
    /// it would talk over the person.
    enum Surface: String, Sendable { case card = "", line, bare, joined, parted, inline, said, heard }
    /// The bar with a theme, drawn beside its option.
    enum Sample: String, Sendable { case none = "", both, dark, light }
    /// Static illustration on a setup page (the last frame, as on the Mac with reduced motion).
    enum Scene: String, Sendable { case calendar, calculator, completion }
    /// Which side of the setup footer a button belongs to, of its row a switch, and of a setup page what comes after a `column`.
    enum Side: String, Sendable { case left, right }

    /// `at`: the id of a control of the page that is shown, or of the one it opens at, to take the keyboard to.
    case window(title: String, at: String = "")
    /// Turns the window into the step-by-step setup: hides the tabs and draws the header, story and fixed footer.
    case setup(step: Int, of: Int, label: String, storyWidth: Int, title: String, body: String, detail: String = "")
    /// Right after a `setup`: what to say, large, under its body, which is then how to say it.
    case request(String)
    case page(SettingsSection, title: String, detail: String = "")
    /// `detail`: a sentence under the title.
    case group(String, detail: String = "", mark: Mark = .none)
    /// Choices side by side in one capsule. In a row it is a control of it; before any row, it divides the page: the capsule is at the left and
    /// the button that comes right after it is at the other end of the same line. What comes back is the value of the choice.
    case tabs(String, value: String, [Choice])
    case row(String, String = "", mark: Mark = .none, on: Surface = .card)
    /// What a row is dragged by, before its words. With the keyboard on it the arrows move the row. The words are the two actions of a screen
    /// reader. What comes back is how many places the row moved: "-1" is one up.
    case handle(String, up: String, down: String)
    /// `word`: beside the switch, what it does when it is on. Its card is then marked as chosen.
    case toggle(String, Bool, enabled: Bool = true, word: String = "", side: Side = .right)
    case option(String, value: String, on: Bool, title: String, detail: String, badge: String = "", sample: Sample = .none, word: String = "")
    case list(String, value: String, width: Int, [Choice])
    /// Without words before it, in a card of many rows, it is as wide as the card. `name`: what a screen reader calls it, when its row does not say.
    case text(String, value: String, width: Int, hint: String = "", name: String = "", enabled: Bool = true)
    /// `typed`: something was typed in it and is not saved. What it was is never said back to the window.
    case secret(String, typed: Bool, hint: String)
    /// The `.main` one is what Enter does in a field: the one of its row, or else the first of the page.
    case button(String, String, Look = .plain, enabled: Bool = true)
    /// A button that takes what is in the field before it: off while there is nothing there.
    case adder(String, String)
    /// A word of a list, in a capsule with a cross that takes it away. They go side by side, and are one stop for Tab, with the arrows inside.
    /// `name`: what a screen reader says. `lit`: the word was written again.
    case chip(String, word: String, name: String, lit: Bool = false)
    /// A button with a drawing. The words are its name, and what is shown when the mouse stops over it.
    case icon(String, String, Icon, enabled: Bool = true)
    /// `wide`: a field as wide as the card, below the words of its row, with a keyboard in the circle and the `hint` under it.
    case recorder(String, String, recording: String, wide: Bool = false, hint: String = "")
    case status(Tone, String)
    /// The percentage under the words of its row.
    case progress(Int)
    /// How loud it is now, under the words of its row. It moves by `versailles_win_settings_level`, and only for the eye: the words say if it hears.
    case level

    // These take the whole width, below the words of their row and what is beside them.
    /// Text of many lines. Enter begins another one.
    case paragraph(String, value: String, lines: Int, hint: String = "")
    /// Text to read, to select and to copy, not to change: what is about to be sent.
    case preview(String, lines: Int)
    /// A field that searches a list, and the list. The window finds by itself, and says beside the title how many there are: "3 `of` 40", or
    /// `none`. What comes back is the choice, `id`, or that Esc gave it up, `id.close`.
    case search(String, value: String, hint: String, of: String, none: String, rows: Int = 7, [Choice])

    case keys([String])
    /// Words outside the cards, under what came before them. `explains`: they say what the switch before them does, and a screen reader says them with it.
    case note(String, explains: Bool = false)
    /// On a setup page: what comes next goes under the story, at the left, or back to the page.
    case column(Side)
    /// How many are done, in a ring with one arc for each. `label` is what a screen reader says.
    case ring(Int, of: Int, label: String)
    /// Static artwork on a setup page. `label`: screen reader name (empty hides it). `extra`: scene-specific detail.
    case scene(Scene, label: String, extra: String = "")
    /// Fixed in the setup footer (child of the main window, after page items so Enter in a field still prefers the page's main button).
    case footerButton(String, String, Look = .plain, side: Side = .right, enabled: Bool = true)
    case footerStatus(Tone, String)
    case footerHint([String], String)

    private var lines: [[String]] {
        switch self {
        case let .window(title, at): [["window", title, at]]
        case let .setup(step, of, label, storyWidth, title, body, detail):
            [["setup", String(step), String(of), label, String(storyWidth), title, body, detail]]
        case let .request(text): [["request", text]]
        case let .page(section, title, detail): [["page", section.rawValue, title, detail]]
        case let .group(title, detail, mark): [["group", title] + Self.ifAny(detail, mark.rawValue)]
        case let .tabs(id, value, choices): [["tabs", id, value] + choices.flatMap { [$0.value, $0.title] }]
        case let .row(title, detail, mark, surface): [["row", title, detail] + Self.ifAny(mark.rawValue, surface.rawValue)]
        case let .handle(id, up, down): [["handle", id, up, down]]
        case let .toggle(id, on, enabled, word, side):
            [["switch", id, on ? "1" : "0", enabled ? "" : "off", word] + Self.ifAny(side == .left ? side.rawValue : "")]
        case let .option(id, value, on, title, detail, badge, sample, word):
            [["option", id, value, on ? "1" : "0", title, detail, badge, sample.rawValue, word]]
        case let .list(id, value, width, choices): [["list", id, value, String(width)]] + choices.map { ["item", $0.value, $0.title] }
        case let .text(id, value, width, hint, name, enabled): [["text", id, value, String(width), hint] + Self.ifAny(name, enabled ? "" : "off")]
        case let .secret(id, typed, hint): [["secret", id, typed ? "1" : "0", hint]]
        case let .button(id, title, look, enabled): [["button", id, title, look.rawValue, enabled ? "" : "off"]]
        case let .adder(id, title): [["button", id, title, Look.plain.rawValue, "typed"]]
        case let .chip(id, word, name, lit): [["button", id, name, "chip", "", word, lit ? "1" : ""]]
        case let .icon(id, title, icon, enabled): [["button", id, title, "icon", enabled ? "" : "off", icon.rawValue]]
        case let .recorder(id, title, recording, wide, hint): [["recorder", id, title, recording] + Self.ifAny(wide ? "wide" : "", hint)]
        case let .status(tone, text): [["status", tone.rawValue, text]]
        case let .progress(percent): [["progress", String(percent)]]
        case .level: [["level"]]
        case let .paragraph(id, value, lines, hint): [["paragraph", id, Self.inOneLine(value), String(lines), hint]]
        case let .preview(text, lines): [["preview", Self.inOneLine(text), String(lines)]]
        case let .search(id, value, hint, of, none, rows, choices):
            [["search", id, value, hint, of, none, String(rows)]] + choices.map { ["item", $0.value, $0.title] }
        case let .keys(names): [["keys"] + names]
        case let .note(text, explains): [["note", text] + (explains ? ["switch"] : [])]
        case let .column(side): [["column", side.rawValue]]
        case let .ring(done, of, label): [["ring", String(done), String(of), label]]
        case let .scene(kind, label, extra): [["scene", kind.rawValue, label, Self.inOneLine(extra)]]
        case let .footerButton(id, title, look, side, enabled):
            [["footer_button", id, title, look.rawValue, enabled ? "" : "off", side.rawValue]]
        case let .footerStatus(tone, text): [["footer_status", tone.rawValue, text]]
        case let .footerHint(keys, text): [["footer_hint", text] + keys]
        }
    }

    /// The fields a line has only when they say something, so that one without them is what it always was.
    private static func ifAny(_ fields: String...) -> [String] { Array(fields[..<((fields.lastIndex { !$0.isEmpty } ?? -1) + 1)]) }

    /// Where a line of the text ends, for a field that may have more than one.
    private static func inOneLine(_ text: String) -> String { String(text.map { $0.isNewline ? "\u{1F}" : $0 }) }

    /// One line each, its fields apart by a tab. Inside a field, what would end it becomes a space.
    static func encode(_ page: [SettingsLine]) -> String {
        page.flatMap(\.lines)
            .map { $0.map { String($0.map { $0.isNewline || $0 == "\t" || $0 == "\0" ? " " : $0 }) }.joined(separator: "\t") }
            .joined(separator: "\n")
    }
}
