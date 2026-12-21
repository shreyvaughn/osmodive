import Testing
@testable import DiveCore

@Suite struct SharedMicTests {
    @Test func callTalkNeedsTheName() {
        for t in ["okay send it", "close that", "open Notes", "delete the file", "let's dive into the report", "dive into the report"] {
            #expect(!OpenTalk.heeds(t, nameNeeded: true), "\(t)")
        }
        for t in ["OsmoDive, open Notes", "Osmo dive open Notes", "hey osmo drive, close that", "stop", "stop listening"] {
            #expect(OpenTalk.heeds(t, nameNeeded: true), "\(t)")
        }
    }
    @Test func outsideCallsNoNameIsNeeded() {
        #expect(OpenTalk.heeds("open Notes", nameNeeded: false))
    }
    @Test func callsGetTheirOwnRule() {
        func turn(_ mic: Bool, _ call: Bool) -> String { Prompt.turn(app: "A", targets: [], request: "x", history: [], openMic: mic, inCall: call) }
        #expect(turn(true, true).contains(Prompt.call) && !turn(true, true).contains(Prompt.mic))
        #expect(turn(true, false).contains(Prompt.mic) && !turn(true, false).contains(Prompt.call))
        #expect(!turn(false, true).contains(Prompt.call))
    }
}
