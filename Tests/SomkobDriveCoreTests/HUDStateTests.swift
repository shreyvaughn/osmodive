import SomkobDriveCore
import Testing

@Test func overlayQuestionWinsOverEverything() {
    let s = HUDState(status: "Send it?", question: "Send it?", listening: true, handsFree: true, running: true)
    #expect(s.phase == .question)
    #expect(s.hint == nil)
}

@Test func overlayListeningShowsWordsOrAHint() {
    let empty = HUDState(status: "Listening", listening: true, running: true)
    #expect(empty.phase == .listening)
    #expect(empty.title == "Listening…")
    #expect(empty.hint == "Release right ⌥ to send")
    let words = HUDState(status: "open Notes", listening: true)
    #expect(words.title == "open Notes")
    #expect(words.hint == nil)
}

@Test func overlayWorkingStoppedAndMessages() {
    #expect(HUDState(status: "Opening Notes", running: true).phase == .working)
    #expect(HUDState(status: "Stopped").phase == .stopped)
    #expect(HUDState(status: "Done. The note is called groceries.").phase == .message)
    // Without hands-free, a hands-free line is only a message, such as "Hands-free off".
    #expect(HUDState(status: "Hands-free off").phase == .message)
}

@Test func overlayHandsFreeHints() {
    let on = HUDState(status: "Hands-free: listening", handsFree: true)
    #expect(on.phase == .handsFree)
    #expect(on.hint == "Say “stop listening” to end")
    #expect(HUDState(status: "Yes?", handsFree: true).phase == .handsFree)
    #expect(HUDState(status: "Hands-free paused: Zoom is using the microphone", handsFree: true).hint == nil)
    // A request's answer in hands-free stays a message.
    #expect(HUDState(status: "It is 4 pm", handsFree: true).phase == .message)
}
