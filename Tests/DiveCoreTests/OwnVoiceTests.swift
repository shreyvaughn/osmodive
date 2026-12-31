import Foundation
import Testing
@testable import DiveCore

private func rest(_ heard: String, _ spoken: String, _ l: String = "en") -> String? { OwnVoice.rest(heard, spoken: spoken, words: .language(l)) }
private let line = "You have three new messages from Anna, and the last one is about the meeting tomorrow."
private let voos = "Vou procurar voos para Lisboa no Google."

@Test func itsOwnVoiceIsNotARequest() {
    for heard in [line, "you have three new", "new messages from Anna and the last", "Messages from Hannah, and the last won is about the meeting", "tomorrow", "the meeting"] {
        #expect(rest(heard, line) == nil, "\(heard)")
    }
    #expect(rest(voos, voos, "pt") == nil && rest("vou procurar votos para Lisboa no Gugol", voos, "pt") == nil)
    // What a microphone across the room really made of it, while the line was still going.
    for (heard, spoken) in [("Abreu no altar.", "Abri o Notas e estou escrevendo a lista."), ("Abriu nota de tão escrever.", "Abri o Notas e estou escrevendo a lista."),
                            ("Apertar Reto e tu pode enviar ou configurar.", "Apertar Return? Isso pode enviar ou confirmar."), ("Abriu no nota disso no escrever", "Abri o Notas e estou escrevendo a lista.")] {
        #expect(rest(heard, spoken, "pt") == nil, "\(heard)")
    }
    // Numbers are read as words.
    #expect(rest("the cheapest one is eighty nine euros", "The cheapest one is €89.") == nil)
    #expect(rest("", line) == nil)
}

@Test func theOwnerIsHeardOverItsVoice() {
    #expect(rest("You have three new messages please open Notes.", line) == "please open Notes.")
    // The owner's words may be in the line too.
    #expect(rest("You have three new please open the last one", line) == "please open the last one" || rest("You have three new messages can you open the last one", line) == "can you open the last one")
    // One word is enough to stop it.
    #expect(rest("you have three new messages from stop", line) == "stop" && rest("you have three stop new messages from Anna", line) == "stop" && rest("Stop.", line) == "Stop.")
    // The microphone did not pick up its voice at all.
    for t in ["Write a list in Notes.", "Search the web for flights", "Mail"] { #expect(rest(t, line) == t) }
    #expect(rest("Vou procurar voos para não, abre o Notas", voos, "pt") == "não, abre o Notas" && rest("Vou procurar voos espera", voos, "pt") == "espera")
    // "Para" is stop, and also an ordinary word in what it says.
    #expect(rest("vou procurar voos para", voos, "pt") == nil && rest("Abrindo o Notas para", "Abrindo o Notas agora.", "pt") == "para")
    // Nothing was said out loud, so everything counts.
    #expect(rest("Mail", "") == "Mail")
}

@Test func onlyWordsThatStayInterruptIt() {
    #expect(OwnVoice.steady("the people. Actually find flights to", "Actually find flights to Porto."))
    #expect(OwnVoice.steady("stop", "Stop.") && !OwnVoice.steady("Abreu no altar", "Abriu nota de tudo") && !OwnVoice.steady("", ""))
}

@Test func anAnswerIsHeardOverTheQuestion() {
    let ask = "Apertar Return? Isso pode enviar ou confirmar."
    #expect(rest("Apertar return sim", ask, "pt") == "sim" && rest("Sim.", ask, "pt") == "Sim." && rest("apertar return isso não", ask, "pt") == "não")
    // Its own words never answer its question, not even one that is an answer by itself.
    #expect(rest("Isso pode enviar ou confirmar", ask, "pt") == nil && rest("confirmar", ask, "pt") == nil)
}
