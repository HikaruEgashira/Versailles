import Foundation
import Testing
@testable import VersaillesCore

@Suite("A place on the screen for a window")
struct WindowPlaceTests {
    /// A screen of 1001 × 801 points, with a menu bar of 25 and a Dock of 60 at the left.
    private static let area = Rect(x: 60, y: 25, width: 941, height: 775)

    @Test("Halves and quarters of what is free on the screen, with nothing left between them", arguments: [
        (.left, Rect(x: 60, y: 25, width: 470, height: 775)), (.right, Rect(x: 530, y: 25, width: 471, height: 775)),
        (.top, Rect(x: 60, y: 25, width: 941, height: 387)), (.bottom, Rect(x: 60, y: 412, width: 941, height: 388)),
        (.topLeft, Rect(x: 60, y: 25, width: 470, height: 387)), (.topRight, Rect(x: 530, y: 25, width: 471, height: 387)),
        (.bottomLeft, Rect(x: 60, y: 412, width: 470, height: 388)), (.bottomRight, Rect(x: 530, y: 412, width: 471, height: 388)),
    ] as [(WindowPlace, Rect)])
    func frame(_ place: WindowPlace, _ expected: Rect) {
        #expect(place.frame(in: Self.area) == expected)
        // One that took that size stays there.
        #expect(place.frame(in: Self.area, keeping: expected.size) == expected)
        // The screen at the left of the main one, and one above it.
        let other = Rect(x: -1920, y: -1080, width: 1920, height: 1080)
        let there = place.frame(in: other)
        #expect(there.minX >= other.minX && there.maxX <= other.maxX && there.minY >= other.minY && there.maxY <= other.maxY)
    }

    @Test("A window as large as the screen is in no place", arguments: WindowPlace.allCases)
    func tooLarge(_ place: WindowPlace) {
        #expect(!place.isPossible(for: Self.area.size, in: Self.area))
        #expect(!place.isPossible(for: Size(width: 2000, height: 1500), in: Self.area))
        #expect(place.isPossible(for: place.frame(in: Self.area).size, in: Self.area) && place.isPossible(for: Size(width: 800, height: 700), in: Self.area))
        #expect(place.isPossible(for: Size(width: 400, height: Self.area.size.height), in: Self.area) == [.left, .right].contains(place))
    }

    @Test("A window of one size leans on the edges it was asked for", arguments: [
        (.left, 60, 208), (.right, 771, 208), (.top, 415, 25), (.bottom, 415, 392), (.topLeft, 60, 25), (.topRight, 771, 25), (.bottomLeft, 60, 392),
        (.bottomRight, 771, 392),
    ] as [(WindowPlace, Double, Double)])
    func ownSize(_ place: WindowPlace, _ x: Double, _ y: Double) {
        #expect(place.frame(in: Self.area, keeping: Size(width: 230, height: 408)) == Rect(x: x, y: y, width: 230, height: 408))
        // Larger than the screen, its title bar can still be reached.
        #expect(place.frame(in: Self.area, keeping: Size(width: 2000, height: 1500)).origin == Point(x: 60, y: 25))
    }

    @Test("One name for each, and its step is read back on both systems", arguments: WindowPlace.allCases, HostSystem.allCases)
    func step(_ place: WindowPlace, _ system: HostSystem) throws {
        let keys = try #require(place.keys(on: system)), action = Action.press(keys)
        #expect(place.command.keys(on: system) == [keys] && WindowPlace(keys) == place)
        #expect(Action(line: try action.line(on: system), on: system) == action)
        #expect(CommonCommand.onlyMovesTheWindow(keys, on: system))
        #expect(!keys.written(on: system, english: false).isEmpty)
    }

    @Test("On a Mac only the places have a name", arguments: WindowsCommand.allCases)
    func namesOnAMac(_ command: WindowsCommand) {
        let isPlace = WindowPlace(command).map { ![.left, .right].contains($0) } ?? false
        #expect((Action(line: "press \(command.rawValue)", on: .mac) != nil) == isPlace)
        #expect(Action(line: "press shift+\(command.rawValue)", on: .mac) == nil)
    }

    // MARK: The words

    private func said(_ text: String) -> (place: WindowPlace, before: String, after: String)? {
        let words = TextNormalizer.normalize(text).split(separator: " ").map(String.init)
        return WindowPlace.said(in: words).map { ($0.place, words[..<$0.words.lowerBound].joined(separator: " "), words[$0.words.upperBound...].joined(separator: " ")) }
    }

    @Test("Each place, as people say it", arguments: [
        ("na esquerda", .left), ("à direita", .right), ("do lado esquerdo", .left), ("na metade direita", .right), ("on the left", .left), ("to the right", .right),
        ("em cima", .top), ("na parte de cima", .top), ("na metade de cima", .top), ("no topo", .top), ("na metade superior", .top), ("do lado de cima", .top),
        ("embaixo", .bottom), ("em baixo", .bottom), ("na parte de baixo", .bottom), ("na metade de baixo", .bottom), ("na parte inferior", .bottom),
        ("at the top", .top), ("on the top half", .top), ("on the top", .top), ("in the upper half", .top), ("at the bottom", .bottom), ("on the bottom half", .bottom),
        ("in the lower part", .bottom),
        ("no canto superior direito", .topRight), ("no canto de cima à direita", .topRight), ("no canto inferior esquerdo", .bottomLeft),
        ("no canto de baixo da direita", .bottomRight), ("no canto direito de cima", .topRight), ("no canto esquerdo inferior", .bottomLeft),
        ("em cima à esquerda", .topLeft), ("embaixo na direita", .bottomRight), ("na parte de baixo à esquerda", .bottomLeft), ("na direita em cima", .topRight),
        ("à esquerda embaixo", .bottomLeft), ("no canto superior da esquerda", .topLeft),
        ("in the top right corner", .topRight), ("in the bottom left corner", .bottomLeft), ("in the upper left corner", .topLeft), ("at the top left", .topLeft),
        ("in the lower right quarter", .bottomRight), ("at the top on the right", .topRight), ("on the right at the bottom", .bottomRight),
    ] as [(String, WindowPlace)])
    func places(_ words: String, _ place: WindowPlace) throws {
        let found = try #require(said("o safari " + words))
        #expect(found.place == place && found.after.isEmpty)
        #expect(["o safari", "safari"].contains(found.before) || found.before == "o safari")
        #expect(WindowPlace.said(in: LiveSpeechTokens("terminal \(words)").words)?.place == place)
    }

    @Test("No place of a window", arguments: [
        "o link de cima", "o botão de baixo", "lá de cima", "a de baixo", "por cima", "pra cima", "pra baixo", "safari on top", "on top of notes", "the top one", "the upper one",
        "o canto direito", "no canto direito", "in the right corner", "no canto de cima", "no canto", "superior", "o chefe superior", "the bottom line", "topo", "do topo",
        "de cima a baixo", "",
    ])
    func noPlace(_ words: String) { #expect(said(words) == nil) }

    @Test("What a step says is read back as the same place", arguments: WindowPlace.allCases, [false, true])
    func readBack(_ place: WindowPlace, _ english: Bool) { #expect(said("safari " + place.said(english: english))?.place == place) }

    @Test("Only the top and the bottom may be of something else")
    func waits() {
        for place in WindowPlace.allCases {
            for english in [false, true] {
                let words = TextNormalizer.normalize(place.said(english: english)).split(separator: " ").map(String.init)
                #expect(WindowPlace.said(in: words)?.mayBeOfSomething == [.top, .bottom].contains(place))
            }
        }
    }
}
