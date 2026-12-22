import Foundation
import Testing
@testable import SomkobDriveCore

/// The commands as split at the end of talk.
private func parts(_ s: String) -> [String] { Clauses.split(s, paused: true).map(\.text) }
/// The commands that are closed while the owner may still be talking.
private func closed(_ s: String) -> [String] { Clauses.split(s).filter(\.closed).map(\.text) }

@Test func splitsCommands() {
    let cases: [(String, [String])] = [
        // After a message verb everything is the message until "also".
        ("open Mail, reply to Anna and say I'll be late, then open Notes", ["open Mail", "reply to Anna and say I'll be late, then open Notes"]),
        ("Open Mail. Reply to Anna and say I'll be late. Then open Notes.", ["Open Mail", "Reply to Anna and say I'll be late. Then open Notes"]),
        ("open mail then reply to anna then open notes", ["open mail", "reply to anna then open notes"]),
        ("open Mail, check the inbox, then open Notes", ["open Mail", "check the inbox", "open Notes"]),
        ("open Safari and go to YouTube", ["open Safari", "go to YouTube"]),
        ("send Anna a message and also start a timer for 10 minutes", ["send Anna a message", "start a timer for 10 minutes"]),
        ("play some jazz and set a timer for five minutes", ["play some jazz", "set a timer for five minutes"]),
        ("open Spotify, play Daft Punk", ["open Spotify", "play Daft Punk"]),
        ("please open Calendar and then create an event called standup", ["please open Calendar", "create an event called standup"]),
        ("can you open Notes and after that turn on dark mode", ["can you open Notes", "turn on dark mode"]),
        ("hey, open Mail, then check the weather", ["hey, open Mail", "check the weather"]),
        ("type hello then open Notes", ["type hello", "open Notes"]),
        ("type hello then send it", ["type hello then send it"]),
    ]
    for (said, want) in cases { #expect(parts(said) == want, "\(said)") }
}

@Test func keepsOneCommandTogether() {
    // "and" inside names, titles and search words is not a new command.
    for said in ["play Tom and Jerry", "search for rock and roll", "play Simon and Garfunkel on Spotify", "search for salt and pepper grinders",
                 "find black and white photos", "search for hide and seek", "play Now and Then by the Beatles", "search for now and then",
                 "look up Pride and Prejudice", "search for show and tell", "open Notes and type hello and goodbye",
                 "reply to Anna and say I'll be late and send the report tomorrow", "tell Anna I'll call her then", "message Athena then",
                 "text Ben that I'm running late and will call him", "remind me to call Mom and buy milk",
                 "write a note saying open the door and play music", "search for open and close", "play stop and go",
                 "search for Then and Now", "email Thena about the trip", "create a folder called photos and videos",
                 "open Notes and write a shopping list", "open Messages and tell Anna hi", "set an alarm for 7 and 8", "hey, open Mail and", "can you, open Mail"] {
        #expect(parts(said).count == 1, "\(said): \(parts(said))")
    }
}

@Test func splitsAfterDictationOnlyOnClearWords() {
    #expect(parts("text Anna saying I'll be late and also start a timer") == ["text Anna saying I'll be late", "start a timer"])
    #expect(parts("tell Anna I'm late, then open Notes").count == 1)
    #expect(parts("tell Anna I'm late and also open Notes") == ["tell Anna I'm late", "open Notes"])
    #expect(parts("say we need milk and also buy eggs").count == 1)
    #expect(parts("reply to Anna saying call me then send the file").count == 1)   // "then send" can be the message
    #expect(parts("say thanks, then open Notes").count == 2)
    #expect(parts("find and open the budget file").count == 1)
    // Inside a message, a comma and a verb is still the message.
    #expect(parts("tell Anna hi, call me back later").count == 1)
    #expect(parts("type hello. Thanks.").count == 1)
}

@Test func findsCorrections() {
    let fix = Clauses.split("open Mail. Actually, Notes", paused: true)
    #expect(fix.map(\.text) == ["open Mail", "Actually, Notes"] && fix[1].corrects && !fix[0].corrects)
    #expect(Clauses.split("open mail actually notes").last?.corrects == true)
    #expect(Clauses.split("open Mail, no, Notes").last?.corrects == true)
    #expect(Clauses.split("open Mail, no wait, open Notes").contains { $0.corrects })
    #expect(Clauses.split("click the first link, stop").last?.corrects == true)
    #expect(Clauses.split("open Safari, then open Notes instead").last?.corrects == true)
    // Ordinary words.
    #expect(!Clauses.split("open No Man's Sky").contains { $0.corrects })
    #expect(!Clauses.split("say I actually liked it").contains { $0.corrects })
    #expect(!Clauses.split("open Safari and wait for it to load").contains { $0.corrects })
}

@Test func closesOnlyWhenMoreWordsFollow() {
    #expect(closed("open Mail, reply to Anna") == ["open Mail"])
    #expect(closed("open Mail, reply to Anna and") == ["open Mail"])
    #expect(closed("open Mail and reply").isEmpty)        // "reply" may be the first word of a name
    #expect(closed("open Mail and reply to") == ["open Mail"])
    #expect(closed("search for rock and").isEmpty)
    #expect(closed("search for rock and roll").isEmpty)
    // The last command waits for the end of talk.
    #expect(Clauses.split("open Mail, reply to Anna").last?.closed == false)
}

@Test func pauseClosesOnlySafeEnds() {
    #expect(Clauses.split("close this window", paused: true).last?.closer == .pause)
    #expect(Clauses.split("mute", paused: true).last?.closer == .pause)
    // A search, a message, a click, a number or a place can go on after a breath.
    for said in ["search for rock", "reply to Anna and say I'll be", "set a timer for 10", "click the blue", "open Microsoft", "go to", "turn on", "close",
                 "go back", "go back to the top", "turn on dark mode", "switch to Safari"] {
        #expect(Clauses.split(said, paused: true).last?.closer == nil, "\(said)")
    }
    #expect(Clauses.split("close this window").last?.closer == nil)
}

@Test func startsEarlyOnlySafeClauses() {
    let a = Clauses.split("open Mail, reply to Anna and say I'll be late, then open Notes")
    #expect(a.map { Clauses.early($0) } == [true, false])
    #expect(Clauses.split("open Mail, check the inbox, then open Notes").map { Clauses.early($0) } == [true, true, false])
    #expect(!Clauses.early(Clauses.split("I think, open Mail", paused: true)[0]) || Clauses.split("I think, open Mail", paused: true).count == 1)
    // A correction never starts by itself.
    #expect(Clauses.split("open Mail. Actually, Notes, then play music").map { Clauses.early($0) } == [true, false, false])
    #expect(!Clauses.early(Clauses.split("stop, then open Notes")[0]))
}

@Test func trackerStartsInOrderAndHolds() {
    var t = Clauses.Tracker()
    #expect(t.feed("open Mail, check", paused: false).isEmpty)          // seen once: wait for the same words again
    let first = t.feed("open Mail, check the", paused: false)
    #expect(first.map(\.text) == ["open Mail"])
    first.forEach { t.start($0) }
    #expect(t.feed("open Mail, check the inbox, then", paused: false).isEmpty)
    #expect(t.feed("open Mail, check the inbox, then open", paused: false).isEmpty)
    let second = t.feed("open Mail, check the inbox, then open Notes", paused: false)
    #expect(second.map(\.text) == ["check the inbox"])
    second.forEach { t.start($0) }
    #expect(t.feed("open Mail, check the inbox, then open Notes", paused: false).isEmpty)
    _ = t.feed("open Mail, check the inbox, then open Notes. Actually", paused: false)
    #expect(t.held)
    #expect(t.feed("open Mail, check the inbox, then open Notes, then play music", paused: false).isEmpty)

    // The words changed under a started command, so nothing more starts.
    var u = Clauses.Tracker()
    _ = u.feed("open Male, then open", paused: false); u.feed("open Male, then open Notes", paused: false).forEach { u.start($0) }
    #expect(u.started == ["open male"])
    #expect(u.feed("open Mail, then open Notes, then", paused: false).isEmpty && u.held)
}

@Test func waitsForEndOfTalkOnRiskySteps() {
    #expect(Clauses.waits(.click(3), .confirm("Click “Send”?")))
    #expect(Clauses.waits(.click(3), .deny("no")))
    #expect(Clauses.waits(.key(["return"]), .allow))
    #expect(Clauses.waits(.key(["cmd", "delete"]), .allow))
    #expect(Clauses.waits(.type(2, "hi\nthere"), .allow))
    #expect(!Clauses.waits(.click(3), .allow))
    #expect(!Clauses.waits(.type(2, "hello"), .allow))
    #expect(!Clauses.waits(.open("Mail"), .allow))
    #expect(!Clauses.waits(.key(["cmd", "t"]), .allow))
    // Every step Safety asks about for a send, delete or pay button waits, also in the mode that never asks.
    let send = Target(role: "button", label: "Send", rect: .zero)
    for label in ["Send", "Delete", "Pay now", "Buy", "Reply All", "Move to Trash"] {
        let t = Target(role: "button", label: label, rect: .zero)
        #expect(Clauses.waits(.click(1), Safety.check(.click(1), target: t, focus: nil, bundle: "com.apple.mail")), "\(label)")
    }
    #expect(Clauses.waits(.click(1), Safety.check(.click(1), target: send, focus: nil, bundle: "com.apple.mail")))
    #expect(!Clauses.waits(.click(1), Safety.check(.click(1), target: Target(role: "button", label: "Reply", rect: .zero), focus: nil, bundle: "com.apple.mail")))
}

@Test func splitsOnlyIndependentTasks() {
    #expect(Clauses.tasks("send Anna a message and also start a timer for 10 minutes") == ["send Anna a message", "start a timer for 10 minutes"])
    #expect(Clauses.tasks("play some jazz and also set a timer for five minutes") == ["play some jazz", "set a timer for five minutes"])
    #expect(Clauses.tasks("play some jazz and at the same time set a timer") == ["play some jazz", "set a timer"])
    #expect(Clauses.tasks("search for flights to Paris and also check the weather in Paris") == ["search for flights to Paris", "check the weather in Paris"])
    #expect(Clauses.tasks("open Safari and search for cats and also start a timer") == ["open Safari and search for cats", "start a timer"])
    #expect(Clauses.tasks("text Anna saying I'll be late and also start a timer") == ["text Anna saying I'll be late", "start a timer"])
    // Steps that build on each other stay one request, in order.
    for said in ["open Mail and reply to Anna", "open Mail and also reply to Anna", "find the invoice and send it to Anna", "send Anna a message and then start a timer",
                 "search for cats and click the first result", "open Safari, go to YouTube and play lofi", "open Spotify, play Daft Punk",
                 "play some jazz", "reply to Anna and say I'll be late", "copy this and paste it in Notes", "open Mail. Actually, Notes",
                 "send Anna a message and call her", "open Notes, then create a note called groceries",
                 // QA probes: the second part needs the first, and only "also" says otherwise.
                 "search for flights to Paris and email Anna the best price", "check my calendar and text Anna what I have today",
                 "play some jazz and set a timer for five minutes"] {
        #expect(Clauses.tasks(said) == nil, "\(said): \(Clauses.tasks(said) ?? [])")
    }
}

@Test func restKeepsTheWordsAsSaid() {
    let said = "open Mail, reply to Anna and say I'll be late, then open Notes"
    let cs = Clauses.split(said, paused: true)
    #expect(Clauses.rest(said, from: cs[1]) == "reply to Anna and say I'll be late, then open Notes")
}

/// Offline timing: words arrive as speech does, partial transcripts come every 200 ms (120 ms peek plus about 80 ms of Parakeet),
/// and the tracker decides when each command could start. Today every click waits for the end of talk.
@Test func measuresHeadStart() {
    func timeline(_ said: String) -> [(text: String, at: Double)] {
        // About 2.6 words a second, a short breath at a comma and a longer one at a full stop.
        var t = 0.0, out: [(String, Double)] = [], sofar = ""
        for raw in said.split(separator: " ") {
            let w = String(raw)
            t += 0.16 + 0.04 * Double(w.count)
            sofar += (sofar.isEmpty ? "" : " ") + w
            out.append((sofar, t))
            if w.hasSuffix(",") { t += 0.2 } else if w.hasSuffix(".") { t += 0.35 }
        }
        return out
    }
    let phrases = [
        "Open Mail, reply to Anna and say I'll be late, then open Notes.",
        "Open Safari and go to YouTube, then search for lofi music.",
        "Open Spotify, play Daft Punk, then set a timer for ten minutes.",
        "Open Calendar, then create an event called standup tomorrow at nine.",
        "Open Messages, then text Ben that I'm running late.",
        "Open Notes and then write a shopping list with milk and eggs.",
        "Reply to Anna and say I'll be late.",
        "Play Tom and Jerry on YouTube.",
        "Search for rock and roll on Spotify.",
        "Open Safari, search for flights to Paris next Friday, then check the weather in Paris.",
        "Play some jazz on Spotify, then set a timer for twenty minutes and remind me to stretch.",
    ]
    var rows: [String] = [], gains: [Double] = []
    for said in phrases {
        let words = timeline(said), end = words.last!.at
        var tracker = Clauses.Tracker(), starts: [Double] = [], work: Double?
        var tick = 0.2
        while tick <= end {
            // The partial reflects the words finished 80 ms before this tick.
            if let partial = words.last(where: { $0.at <= tick - 0.08 })?.text {
                for c in tracker.feed(partial, paused: false) {
                    tracker.start(c); starts.append(tick)
                    // Opening an app already starts early today. The gain is the first part that needs the AI.
                    if work == nil, Live.opens(c.text).count != 1 || c.key.split(separator: " ").count > 3 { work = tick }
                }
            }
            tick += 0.2
        }
        let lead = work.map { end - $0 }
        if let lead { gains.append(lead) }
        rows.append(String(format: "%5.2f s talk | parts started early: %d | first AI part starts %@ before the end of talk | %@", end, starts.count,
                           lead.map { String(format: "%.2f s", $0) } ?? "-", said))
        // A single command never starts before the end of talk.
        if Clauses.split(said, paused: true).count == 1 { #expect(starts.isEmpty, "\(said)") }
    }
    print("Instant mode head start (offline):\n" + rows.joined(separator: "\n"))
    // Today that part starts after the end of talk is found: 840 ms p50 hands-free, 135 ms p50 after letting go of the key.
    let mid = gains.sorted()[gains.count / 2]
    print(String(format: "First AI part, median over %d phrases: %.2f s before the end of talk, so %.2f s sooner hands-free and %.2f s sooner holding the key", gains.count, mid, mid + 0.84, mid + 0.135))
    #expect(gains.count >= 3 && gains.allSatisfy { $0 > 0 })
}

/// One request said word by word, with the punctuation speech recognition adds. Nothing in it may start before the end of talk.
@Test func neverStartsPartOfOneCommand() {
    let single = [
        "Play Tom and Jerry on YouTube.", "Search for rock and roll on Spotify.", "Search Amazon for salt and pepper grinders.",
        "Find the email from Johnson and Johnson.", "Open the Black and Decker manual.", "Play Simon and Garfunkel.",
        "Look up Pride and Prejudice on Wikipedia.", "Play Now and Then by the Beatles.", "Message Athena about dinner.",
        "Email Thena and Bethany about the trip.", "Reply to Anna and say I'll be late, then I'll call her.",
        "Text Ben that I'm running late and will call him.", "Remind me to call Mom and buy milk tomorrow.",
        "Tell Anna to open the door and start the car.", "Write a note saying open the door and play music.",
        "Create a folder called photos and videos.", "Search for how to open and close a tent.",
        "Search YouTube for show and tell ideas.", "Set an alarm for seven and eight.", "Find black and white photos from 2019.",
        "Type hello, how are you, and see you then.", "Say thanks, then call me back later.",
        "Search for things to do then and now in Paris.", "Play The Good, the Bad and the Ugly soundtrack.",
        "Reply to Tom, Dick and Harry.", "Click the save and close button.", "Search for drag and drop uploads.",
        "Open Mail", "Turn on dark mode", "Scroll down a bit",
    ]
    for said in single {
        var t = Clauses.Tracker(), sofar = "", started: [String] = []
        for w in said.split(separator: " ") {
            sofar += (sofar.isEmpty ? "" : " ") + w
            // Twice, as two peeks can see the same words. Not paused: the owner is mid sentence.
            for _ in 0..<2 { for c in t.feed(sofar, paused: false) { t.start(c); started.append(c.text) } }
        }
        #expect(started.isEmpty, "\(said): \(started)")
    }
}


/// QA probes: a message never loses its second half, with instant mode on or off.
@Test func keepsWholeMessages() {
    for said in ["text Anna I'm running late and call me back", "text Anna I'm leaving now and set the table", "text Mom I'll be there, call you back",
                 "email Tom the report is done. Check it tonight.", "message Ben I'm outside, open the door", "reply to Anna sure, then call me",
                 "send Anna a message I'm late and search for parking", "write to Tom thanks and play it cool", "tell Anna I'll see her then"] {
        #expect(parts(said).count == 1, "\(said): \(parts(said))")
        #expect(Clauses.tasks(said) == nil, "\(said)")
        // Nothing of it starts while talking.
        var t = Clauses.Tracker(), sofar = "", started: [String] = []
        for w in said.split(separator: " ") {
            sofar += (sofar.isEmpty ? "" : " ") + w
            for _ in 0..<2 { for c in t.feed(sofar, paused: false) { t.start(c); started.append(c.text) } }
        }
        #expect(started.isEmpty, "\(said): \(started)")
    }
    #expect(parts("text Anna I'm running late and also set a timer") == ["text Anna I'm running late", "set a timer"])
}

/// QA probe: numbers said as words compare as digits.
@Test func keysNumbersAsDigits() {
    let same: [(String, String)] = [("set a timer for ten minutes", "Set a timer for 10 minutes."), ("set a timer for thirteen minutes", "set a timer for 13 minutes"),
                                    ("wait nineteen seconds", "wait 19 seconds"), ("set a timer for twenty one minutes", "set a timer for 21 minutes"),
                                    ("set a timer for twenty-five minutes", "set a timer for 25 minutes"), ("go to page ninety nine", "go to page 99"),
                                    ("set volume to seventy", "set volume to 70"), ("go to page a hundred", "go to page 100"), ("one hundred", "100")]
    for (a, b) in same { #expect(Clauses.key(a) == Clauses.key(b), "\(a): \(Clauses.key(a))") }
    #expect(Clauses.key("twenty one") != Clauses.key("20 1"))
    #expect(Clauses.key("set a timer for twenty minutes") != Clauses.key("set a timer for 21 minutes"))
    #expect(Clauses.near("open the Mail app", "open Mail") && !Clauses.near("open Male", "open Mail") && !Clauses.near("the", "the"))
}

/// QA probe: saying a split request again is a repeat of the whole, not a new request.
@Test func catchesRepeatsOfSplitRequests() {
    let said = "send Anna a message and also start a timer for 10 minutes"
    #expect(Clauses.same(said, "Send Anna a message, and also start a timer for ten minutes."))
    #expect(!Clauses.same(said, "send Anna a message"))
    #expect(!Clauses.same("", ""))
}

/// QA probes: what happens to started parts at the end of talk.
@Test func endsStartedParts() {
    // All said parts match: the rest runs after them.
    var e = Clauses.ending(started: [("open mail", true), ("check the inbox", false)], said: "open Mail, check the inbox, then open Notes")
    #expect(e == Clauses.Ending(halt: false, drop: [], redirect: nil, rest: "open Notes", kept: [0, 1], mismatch: []))
    // Numbers said two ways: a finished part is not run again.
    e = Clauses.ending(started: [("set a timer for 10 minutes", true)], said: "set a timer for ten minutes, then open Notes")
    #expect(e.rest == "open Notes" && e.kept == [0])
    // Near match: same command word and same object.
    e = Clauses.ending(started: [("set a timer for 10 minutes", true)], said: "set timer for ten minutes, then open Notes")
    #expect(e.rest == "open Notes" && e.kept == [0] && e.mismatch.isEmpty)
    // A finished part on other words is reported, and the final words run.
    e = Clauses.ending(started: [("open male", true)], said: "open Mail, then open Notes")
    #expect(e.rest == "open Mail, then open Notes" && e.redirect == nil && e.mismatch == [0] && e.kept.isEmpty)
    e = Clauses.ending(started: [("open mail", true)], said: "open Notes")
    #expect(e.rest == "open Notes" && e.mismatch == [0])
    // An extra command first does not shift the matches: "open Mail" is not run again.
    e = Clauses.ending(started: [("open mail", true), ("check the inbox", false)], said: "close Safari, open Mail, check the inbox, then open Notes")
    #expect(e.kept == [0, 1] && e.mismatch.isEmpty && e.drop.isEmpty && e.redirect == nil && e.rest == "close Safari, then open Notes")
    // A finished part that matches is not rerun even when a later one changed.
    e = Clauses.ending(started: [("open mail", true), ("open notez", false)], said: "open Mail, then open Notes")
    #expect(e.kept == [0] && e.redirect == 1 && e.rest == "open Notes")
    // A running part on words the final transcript does not have is redirected.
    e = Clauses.ending(started: [("search for rock", false)], said: "search for rock and roll")
    #expect(e.redirect == 0 && e.rest == "search for rock and roll" && e.drop.isEmpty)
    // Stop ends everything.
    #expect(Clauses.ending(started: [("open mail", false)], said: "stop").halt)
    #expect(Clauses.ending(started: [("open mail", false)], said: "open Mail, check the inbox, stop").halt)
    // Words that are not a request stop the running parts and start nothing.
    for said in ["um", "okay", "stop listening"] {
        e = Clauses.ending(started: [("open mail", true), ("check the inbox", false)], said: said)
        #expect(e.drop == [1] && e.rest == nil && !e.halt, "\(said)")
    }
    // Nothing more said: nothing more runs.
    e = Clauses.ending(started: [("open mail", false)], said: "open Mail")
    #expect(e.rest == nil && e.drop.isEmpty)
    // A correction right after a running part takes it over.
    e = Clauses.ending(started: [("open mail", false)], said: "open Mail. Actually, Notes")
    #expect(e.redirect == 0 && e.rest == "Actually, Notes")
}

/// QA probes: a stop stays a stop for the rest of the words, and risky steps never run without a clean end.
@Test func utteranceLifecycle() {
    var u = Utterance()
    let send = Verdict.confirm("Click “Send”?")
    let a = u.part()
    #expect(a != nil && u.talking(a) && u.acts(a) == true)
    #expect(u.waits(a, .click(1), send) && !u.waits(a, .click(1), .allow))
    // Requests that are not parts follow the old rules.
    #expect(u.acts(nil) == nil && !u.waits(nil, .click(1), send))
    // A correction holds the parts.
    u.hold()
    #expect(u.acts(a) == false)
    // Clean end: risky steps may now run (after their question).
    #expect(u.end() && !u.talking(a) && !u.waits(a, .click(1), send))

    // Stopped part way: the same words start nothing more.
    var v = Utterance()
    let b = v.part()
    v.stop()
    #expect(v.hushed && !v.talking(b) && v.part() == nil && v.part() == nil)
    // New words clear the stop.
    #expect(!v.begin() && !v.hushed && v.part() != nil)

    // No clean end (ignored, rejected or missed words): the next words report it, so the old parts stop.
    var w = Utterance()
    let c = w.part()
    #expect(w.talking(c))
    #expect(w.begin() && !w.talking(c))
    // Parts of an older request never count as being said.
    let d = w.part()
    #expect(d != c && !w.talking(c) && w.talking(d))
}
