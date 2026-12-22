import SomkobDriveCore
import Testing

private func count(_ s: String) -> Int { s.split(separator: " ").filter { $0 != "…" }.count }

@Test func fitsLeavesShortTextAlone() {
    #expect(fits("Opened Liked Songs") == "Opened Liked Songs")
    let fifteen = Array(repeating: "word", count: 15).joined(separator: " ")
    #expect(fits(fifteen) == fifteen)
}

@Test func fitsCutsTheMiddleAndKeepsTheEnd() {
    let text = "Opened Spotify, searched for your Liked Songs playlist, started it on shuffle and turned the volume up to seventy percent as asked."
    let out = fits(text)
    #expect(out.hasPrefix("Opened Spotify,"))
    #expect(out.hasSuffix("as asked."))
    #expect(out.contains(" … "))
    #expect(count(out) <= 15)
}

@Test func fitsKeepsTheFinalQuestionWhole() {
    let text = "Your next meeting is the design review with Sam and Priya at 3 PM in the Lisbon room. Should I join it now?"
    let out = fits(text)
    #expect(out.hasSuffix("Should I join it now?"))
    #expect(out.hasPrefix("Your next"))
    #expect(count(out) <= 15)
}

@Test func fitsKeepsALongQuestionEvenOverTheLimit() {
    let text = "Done. Do you want me to send the draft to Sam, Priya, Alex and the whole design team right now?"
    #expect(fits(text).hasSuffix("the whole design team right now?"))
}

@Test func hudFitsRepliesButNeverQuestionsOrLiveWords() {
    let long = Array(repeating: "word", count: 30).joined(separator: " ")
    #expect(HUDState(status: long).shown.contains("…"))
    #expect(HUDState(status: long, question: long).shown == long)
    #expect(HUDState(status: long, listening: true).shown == long)
}
