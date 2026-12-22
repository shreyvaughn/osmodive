import Foundation
import Testing
@testable import SomkobDriveCore

/// The rule before this change, kept to compare against.
private func oldPause(_ text: String) -> Double {
    let unfinished: Set<String> = ["and", "then", "the", "a", "an", "to", "for", "of", "in", "on", "with", "my", "or", "um", "uh", "so", "also", "called", "from", "at", "into", "because", "but", "that"]
    guard let last = OpenTalk.key(text).split(separator: " ").last else { return 0.8 }
    return unfinished.contains(String(last)) ? 2.2 : 0.8
}

@Test func onlyABareOpenAppEndsQuickly() {
    for t in ["Open Notes.", "open notes", "Open Safari", "Launch Spotify", "Switch to Slack", "Go to Gmail.", "Open Chrome and go to Gmail"] { #expect(OpenTalk.pause(after: t) == 0.6, "\(t)") }
    // Punctuation alone, or an app name that is a common noun, never shortens the wait.
    for t in ["Play some jazz.", "What is the weather?", "Open Spotify and play jazz.", "Send it.", "Close this window!", "Write some notes", "Play some music", "Take some photos", "Check my calendar", "Open the maps", "Read my messages.", "Take a look", "Make a call", "Send a text", "What can", "Open Mail, "] {
        #expect(OpenTalk.pause(after: t) >= 0.8, "\(t)")
    }
    for t in ["Take a look", "Make a call", "Send a text", "Open Mail."] { #expect(OpenTalk.pause(after: t) < 1, "\(t)") }
}

@Test func unfinishedSentencesWait() {
    for t in ["Open Spotify and", "Open Spotify and.", "Then", "Write a note to", "Search for", "Send it to the", "Open Notes and then", "Make a folder called", "Reply because", "Open Safari, "] {
        #expect(OpenTalk.pause(after: t) >= 1.6, "\(t)")
    }
    for t in ["Open", "open.", "Please", "Search", "Type", "Click"] { #expect(OpenTalk.pause(after: t) >= 1.6, "\(t)") }
    for t in ["Open Notes,", "Open Notes...", "Open Notes\u{2026}"] { #expect(OpenTalk.pause(after: t) >= 1.6, "\(t)") }
    #expect(OpenTalk.pause(after: "Open Spotify and") == 2.2)
}

@Test func pauseKeepsTheEngineContract() {
    // Engine plans early only when the pause is under 1 s, so whole requests stay under it and unfinished ones stay over it.
    #expect(OpenTalk.pause(after: "Open Notes.") < 1 && OpenTalk.pause(after: "set a timer for 5") < 1 && OpenTalk.pause(after: "Play some jazz.") < 1 && OpenTalk.pause(after: "") == 0.8)
    #expect(OpenTalk.pause(after: "open") >= 1 && OpenTalk.pause(after: "and") >= 1)
    #expect(OpenTalk.pause(after: "Open Notes.") < oldPause("Open Notes.") && OpenTalk.pause(after: "Open Spotify and") == oldPause("Open Spotify and"))
}

private struct Rng { var s: UInt64
    mutating func next() -> Double { s = s &* 6364136223846793005 &+ 1442695040888963407; return Double(s >> 11) / Double(1 << 53) }
    mutating func normal() -> Double { sqrt(-2 * log(max(next(), 1e-12))) * cos(2 * .pi * next()) }
    mutating func lognormal(_ median: Double, _ sigma: Double) -> Double { median * exp(sigma * normal()) }
}

/// The gaps are modelled, not recorded from real speech. Offline model of people talking: "|" marks a clause break where people think, and a gap after a trailing "and" or "to" is a hesitation.
@Test func endOfTalkSimulation() {
    let phrasings = [
        "open Notes", "open Safari", "open Mail| and reply to Sam", "open Safari| and go to YouTube", "write some notes| about the meeting", "play some music| by Miles Davis", "play some jazz", "what is the weather", "close this window", "send it", "open Spotify and| play jazz", "open Chrome and| go to Gmail",
        "search YouTube for| jazz piano", "write a note called| groceries", "open Mail and| write to Sam| about the invoice", "set a timer for 5 minutes", "scroll down", "take a screenshot of this",
        "make a new folder| called projects", "turn the volume up", "click the blue button", "type hello world", "open Slack and| tell Sam| I will be late", "find the file| called budget",
        "go to| the second tab", "reply to this email| saying thanks", "summarize this page", "open Calendar", "what is on my screen", "open Notes and| write milk| and eggs",
    ]
    var rng = Rng(s: 42)
    var waitsOld: [Double] = [], waitsNew: [Double] = []
    var cutOld = 0, cutNew = 0, trials = 0
    let readCompute = 0.12, readStart = 0.35
    for _ in 0..<20000 {
        let phrase = phrasings[Int(rng.next() * Double(phrasings.count))]
        let words = phrase.replacingOccurrences(of: "|", with: "").split(separator: " ").map(String.init)
        var breaks = Set<Int>(), n = 0
        for part in phrase.split(separator: " ") { n += 1; if part.hasSuffix("|") { breaks.insert(n - 1) } }
        var oldCut = false, newCut = false
        for i in 0..<(words.count - 1) {
            var gap = -log(1 - rng.next()) * 0.07
            var text = words[0...i].joined(separator: " ")
            if breaks.contains(i) {
                gap = rng.lognormal(0.42, 0.45)
                let c = rng.next(); text += c < 0.35 ? "," : (c < 0.5 ? "." : "")
            } else if ["and", "to", "for", "called", "a", "the"].contains(words[i].lowercased()) { gap = rng.lognormal(0.6, 0.5) }
            else if rng.next() < 0.04 { gap = rng.lognormal(0.5, 0.5) }
            if gap > oldPause(text) { oldCut = true }
            if gap > OpenTalk.pause(after: text) { newCut = true }
        }
        var final = words.joined(separator: " ")
        if rng.next() < 0.8 { final += "." }
        trials += 1
        if oldCut { cutOld += 1 }; if newCut { cutNew += 1 }
        waitsOld.append(max(oldPause(final), readStart + readCompute)); waitsNew.append(max(OpenTalk.pause(after: final), readStart + readCompute))
    }
    func median(_ a: [Double]) -> Double { a.sorted()[a.count / 2] }
    let line = "end-of-talk sim, \(trials) requests: median wait old \(Int(median(waitsOld) * 1000)) ms, new \(Int(median(waitsNew) * 1000)) ms; mean old \(Int(waitsOld.reduce(0, +) / Double(trials) * 1000)) ms, new \(Int(waitsNew.reduce(0, +) / Double(trials) * 1000)) ms; cut-offs old \(Double(cutOld) / Double(trials) * 100)%, new \(Double(cutNew) / Double(trials) * 100)%"
    print(line)
    #expect(cutNew <= cutOld)
    #expect(waitsNew.reduce(0, +) < waitsOld.reduce(0, +))
}
