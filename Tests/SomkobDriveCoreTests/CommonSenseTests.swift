import CoreGraphics
import Testing
@testable import SomkobDriveCore

/// The model writes calculator signs as keys. Each must press the sign, never Equals.
@Test func keySignsMeanTheSign() {
    #expect(Keys.parse("+") == ["shift", "="])
    #expect(Keys.parse(" plus ") == ["shift", "="])
    #expect(Keys.parse("*") == ["shift", "8"])
    #expect(Keys.parse("shift+equal") == ["shift", "="])
    #expect(Keys.parse("equals") == ["="])
    #expect(Step.parse("key +") == .key(["shift", "="]))
    #expect(Step.parse("key shift+equal") == .key(["shift", "="]))
    // With a modifier, plus is still the = key: cmd+plus zooms in.
    #expect(Keys.parse("cmd+plus") == ["cmd", "="])
    #expect(Keys.parse("cmd+=") == ["cmd", "="])
    #expect(Keys.parse("option+shift+s") == ["option", "shift", "s"])
}

/// A named place is clicked, and a missing one is looked for where a person would, never searched for first.
@Test func promptGoesWhereAPersonWould() {
    let rules = Prompt.system
    #expect(rules.contains("Go the way a person would."))
    #expect(rules.contains("A listed name beats a search."))
    #expect(rules.contains("After a few such tries, say in one short sentence what you could not find, then done."))
    #expect(!rules.contains("Never say it cannot be done"))
    // Only questions get a say: commands still end with done alone.
    #expect(rules.contains("When the owner asked a question, answer as say"))
    #expect(!rules.contains("Give every answer as say"))
    #expect(rules.contains("after their last step write done, with no read and no say"))
    #expect(!rules.contains("\u{2014}"))
}

/// Real round 2 of "open Spotify, search for Radiohead and open the artist page" from the on-screen bench (2026-12-21).
/// Round 1 had already searched, so typing again made "RadioheadRadiohead" and Return stopped at a question.
@Test func neverTypesASearchTwice() {
    let searched = ["open Spotify", #"web spotify "Radiohead""#, "look"].compactMap(Step.parse).compactMap { step -> String? in
        if case .web(_, let words) = step { words } else { nil }
    }
    #expect(searched == ["Radiohead"])
    let reply = ["The search field is listed, so I'll type there and go on from the results.", #"type 30 "Radiohead""#, "key return"].map(Step.parse)
    let box = Target(role: "field", label: "What do you want to play?")
    #expect(reply[0] == nil)
    #expect(reply.map { $0.map { Step.retypes($0, into: box, searched: searched) } ?? false } == [false, true, false])
    // Case, spaces and signs do not make it new. A native search field counts too.
    #expect(Step.retypes(.type(nil, " radiohead. "), into: Target(role: "search", label: "Search"), searched: searched))
    // Other words, a message, a page, a password and an unknown place are typed as always.
    #expect(!Step.retypes(.type(30, "Radiohead live"), into: box, searched: searched))
    #expect(!Step.retypes(.type(4, "Radiohead"), into: Target(role: "textarea", label: "Message"), searched: searched))
    #expect(!Step.retypes(.type(4, "Radiohead"), into: Target(role: "password", label: "Password"), searched: searched))
    #expect(!Step.retypes(.type(nil, "Radiohead"), into: nil, searched: searched))
    #expect(!Step.retypes(.type(30, "Radiohead"), into: box, searched: []))
    #expect(!Step.retypes(.type(30, ""), into: box, searched: [""]))
}

/// Two controls of one name that are not one thing, as in a list with no rows known.
@Test func aNameShownTwiceGoesToTheAIAtOnce() {
    let results = [Target(role: "row", label: "Radiohead"), Target(role: "row", label: "This Is Radiohead"), Target(role: "link", label: "Radiohead"),
                   Target(role: "popup", label: "More options for Radiohead"), Target(role: "button", label: "Follow Radiohead")]
    #expect(Step.find("Radiohead", in: results, typing: false) == nil && Step.several("Radiohead", in: results, typing: false))
    // One match is clicked, and none is not "several".
    #expect(Step.find("Follow Radiohead", in: results, typing: false) == 4 && !Step.several("Follow Radiohead", in: results, typing: false))
    #expect(!Step.several("Coldplay", in: results, typing: false) && !Step.several("", in: results, typing: false))
    // Two labels that only start with the name count too.
    #expect(Step.several("Anna Lee", in: [Target(role: "row", label: "Anna Lee, Lunch"), Target(role: "row", label: "Anna Lee, Dinner")], typing: false))
    // Two matches end the wait on a new, still screen. The old screen, or one still loading, gets its time.
    #expect(Step.stopLooking(several: true, still: true, changed: true, waited: false))
    #expect(!Step.stopLooking(several: true, still: false, changed: true, waited: false))
    #expect(!Step.stopLooking(several: true, still: true, changed: false, waited: false))
    #expect(!Step.stopLooking(several: false, still: true, changed: true, waited: false))
    #expect(Step.stopLooking(several: false, still: true, changed: false, waited: true))
}

/// The Spotify results of the bench (2026-12-21), numbers cut down. The artist is one list row, and the link, menu and Follow button sit in that row.
/// Every run that clicked the row stayed on the results. Every run that clicked the link got to the artist page.
private let results: [(target: Target, row: Int?)] = [
    (Target(role: "field", label: "What do you want to play?"), nil),
    (Target(role: "row", label: "Liked Songs"), nil),
    (Target(role: "row", label: "Radiohead"), nil),
    (Target(role: "row", label: "This Is Radiohead"), nil),
    (Target(role: "button", label: "Liked Songs Pinned Playlist \u{2022} Shrey"), 1),
    (Target(role: "link", label: "Radiohead"), 2),
    (Target(role: "popup", label: "More options for Radiohead"), 2),
    (Target(role: "button", label: "Follow Radiohead"), 2),
    (Target(role: "link", label: "This Is Radiohead"), 3),
    (Target(role: "button", label: "Add to Liked Songs"), 3),
]

/// A click on a row goes to the control in it that opens the thing.
@Test func aRowGoesToWhatOpensIt() {
    let all = results.map(\.target), rows = results.map(\.row)
    #expect(Step.opener(2, in: all, rows: rows) == 5)
    #expect(Step.opener(3, in: all, rows: rows) == 8)
    // Main clicked the row of Liked Songs too, and that page never opened.
    #expect(Step.opener(1, in: all, rows: rows) == 4)
    // Only rows are swapped, and only for something inside them.
    #expect(Step.opener(5, in: all, rows: rows) == nil && Step.opener(9, in: all, rows: rows) == nil && Step.opener(99, in: all, rows: rows) == nil)
    #expect(Step.opener(2, in: all, rows: all.map { _ in nil }) == nil && Step.opener(2, in: all, rows: []) == nil)
    func inside(_ row: String, _ parts: Target...) -> Int? { Step.opener(0, in: [Target(role: "row", label: row)] + parts, rows: [nil] + parts.map { _ in 0 }) }
    // A song, a mail and a file hold nothing of their own name: the row itself is clicked, as before.
    #expect(inside("1 Play Creep by Radiohead Creep", Target(role: "button", label: "Play Creep by Radiohead"), Target(role: "link", label: "Creep")) == nil)
    #expect(inside("Anna Lee, Lunch", Target(role: "button", label: "Archive"), Target(role: "checkbox", label: "Anna Lee, Lunch")) == nil)
    // A row without a name is called after its first button. That button is not an opener.
    #expect(inside("Star", Target(role: "button", label: "Star")) == nil)
    // Two buttons say nothing about which one opens it, and a risky one never replaces a harmless click.
    #expect(inside("Notes", Target(role: "button", label: "Notes details"), Target(role: "button", label: "Notes menu")) == nil)
    #expect(inside("Report", Target(role: "link", label: "Report delete")) == nil)
}

/// A row and its own link are one thing, so click 0 "Radiohead" needs no second AI turn. A real second match still does.
@Test func aRowAndItsLinkAreOneMatch() {
    let all = results.map(\.target), rows = results.map(\.row)
    #expect(Step.find("Radiohead", in: all, typing: false, rows: rows) == 5 && !Step.several("Radiohead", in: all, typing: false, rows: rows))
    #expect(Step.find("Liked Songs", in: all, typing: false, rows: rows) == 4)
    let more = all + [Target(role: "row", label: "Radiohead")], moreRows = rows + [nil]
    #expect(Step.find("Radiohead", in: more, typing: false, rows: moreRows) == nil && Step.several("Radiohead", in: more, typing: false, rows: moreRows))
}

/// A row click that only selected the row is no reason to say done.
@Test func aSelectedRowIsNotOpened() {
    let row = Target(role: "row", label: "Radiohead"), before = results.map(\.target)
    #expect(!Step.reacted(row, before: before, now: before))
    // The pointer brings up a button or two.
    #expect(!Step.reacted(row, before: before, now: before + [Target(role: "button", label: "Play Radiohead")]))
    // Moving things without changing them is not a new page either.
    #expect(!Step.reacted(row, before: before, now: before.map { Target(role: $0.role, label: $0.label, rect: CGRect(x: 0, y: 9, width: 5, height: 5)) }))
    #expect(Step.reacted(row, before: before, now: artist))
    #expect(Step.reacted(row, before: before, now: before + ["Wi-Fi", "Ask to join", "Hotspots"].map { Target(role: "button", label: $0) }))
    for words in ["open Spotify, search for Radiohead and open the artist page", "show me my Liked Songs", "Go to Wi-Fi", "play Creep"] { #expect(Step.opens(words)) }
    for words in ["select the first file", "click Radiohead", "reopened"] { #expect(!Step.opens(words)) }
    #expect(Step.selects("select the first file") && Step.selects("Highlight Radiohead") && !Step.selects("open the Selected Ambient Works album"))
}

private let artist = [Target(role: "row", label: "Liked Songs"), Target(role: "row", label: "1 Play Creep by Radiohead Creep Explicit Music video Radiohead"),
                      Target(role: "button", label: "Explore Radiohead"), Target(role: "button", label: "Enable Shuffle for Radiohead"), Target(role: "popup", label: "More options for Radiohead")]

/// The bench judges the page itself, so the results screen can never pass as the artist page again.
@Test func theBenchKnowsTheArtistPage() {
    #expect(Proof.opened("Radiohead", in: artist))
    #expect(!Proof.opened("Radiohead", in: results.map(\.target)))
    #expect(!Proof.opened("Radiohead", in: [Target(role: "button", label: "Enable Shuffle for This Is Radiohead"), Target(role: "button", label: "Enable shuffle")]))
    // The page a run was on while it reported Liked Songs as done.
    #expect(!Proof.opened("Liked Songs", in: artist + [Target(role: "button", label: "Play Liked Songs")]))
    #expect(Proof.opened("Liked Songs", in: [Target(role: "button", label: "Enable Smart Shuffle for Liked Songs")]))
}
