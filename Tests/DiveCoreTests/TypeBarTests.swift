import DiveCore
import Testing

@Test func idleTypeBarHasNothingToStop() {
    let s = TypeBarState()
    #expect(s.placeholder == "Type a request" && s.notice == nil && !s.stops)
}

@Test func typeBarStopsRunningWork() {
    let s = TypeBarState(running: true)
    #expect(s.notice == "Paused while you type." && s.stops)
}

/// A question comes from a running request, and the bar answers the question first.
@Test func typeBarAnswersAQuestionFirst() {
    let s = TypeBarState(question: true, running: true)
    #expect(s.placeholder == "Type yes or no" && s.stops)
}

@Test func typeBarTakesTheAnswerToTheLastQuestion() {
    #expect(TypeBarState(asked: true).placeholder == "Type your answer")
    #expect(TypeBarState(asked: true).notice == "Answers the question below." && !TypeBarState(asked: true).stops)
    #expect(TypeBarState(running: true, asked: true).notice == "Paused while you type.")
    #expect(TypeBarState(question: true, asked: true).placeholder == "Type yes or no")
}

@Test func onlyAReplyThatEndsInAQuestionNeedsAnAnswer() {
    #expect(TypeBarState.asks("Which Sam: Sam Lee or Sam Ortiz?"))
    #expect(TypeBarState.asks("Did you mean \"Notes?\" "))
    #expect(TypeBarState.asks("どちらですか？"))
    #expect(TypeBarState.asks("Which one?!"))
    #expect(!TypeBarState.asks("Opened Notes."))
    #expect(!TypeBarState.asks("Asked Sam: lunch? Sent."))
    #expect(!TypeBarState.asks(""))
}
