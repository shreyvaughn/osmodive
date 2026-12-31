import Foundation
import Testing
@testable import DiveCore

private func click(_ label: String, bundle: String = "com.apple.mail") -> Verdict {
    Safety.check(.click(0), target: Target(role: "button", label: label), focus: nil, bundle: bundle)
}

@Test func riskyButtonsAskInEveryLanguage() {
    let risky = [
        "Odeslat", "Smazat zprávu", "SMAŽ", "Zaplatit 120 Kč", "Koupit nyní", "Dokončit objednávku", "Přejít k pokladně", "Odhlásit se",
        "Povolit", "Souhlasím s podmínkami", "Nainstalovat", "Přesunout do koše", "Sdílet", "Potvrďte platbu",
        "Odoslať", "Zmazať", "Kúpiť", "Odebrat", "Zaplacení", "Prześlij", "Ausloggen",
        "Jetzt kaufen", "Löschen", "Senden", "Zahlungspflichtig bestellen", "Zur Kasse", "Abmelden", "Bestätigen",
        "Wyślij", "Usuń", "Zapłać teraz", "Kup teraz", "Potwierdź",
        "Supprimer", "Envoyer", "Payer", "Passer la commande", "S’abonner", "Valider",
        "Eliminar", "Enviar", "Comprar ahora", "Pagar", "Hacer pedido",
        "Elimina", "Invia", "Acquista", "Paga", "Rimuovi", "Esci",
        "Excluir", "Finalizar compra", "Remover", "Deletar", "Sair", "Pagamento",
        "Verwijderen", "Verzenden", "Afrekenen", "Wissen", "Opzeggen",
    ]
    for label in risky {
        guard case .confirm = click(label) else { Issue.record("\(label) should ask"); continue }
    }
}

@Test func otherFormsOfRiskyWordsAskToo() {
    for label in ["Zulassen", "Zainstalować", "Wylogować", "Zaakceptuj", "Déconnecter", "Arrêter", "Quitar", "Installare", "Acquistare", "Cancellare", "Arresta il sistema", "Encerrar sessão", "Installeren", "Deïnstalleren", "Accepteren", "Abonneren"] {
        guard case .confirm = click(label) else { Issue.record("\(label) should ask"); continue }
    }
}

@Test func everydayButtonsStayQuiet() {
    // English labels that look like other languages' stems must not start asking.
    let quiet = ["Save", "Back", "Compress", "Scale to Fit", "Spending", "Kaufland", "Posted", "Last message", "Uložit", "Zpět", "Hledat",
                 "Otevřít", "Nový", "Speichern", "Suchen", "Zapisz", "Enregistrer", "Guardar", "Poslední zprávy", "Pokračovat ve čtení"]
    for label in quiet { #expect(click(label) == .allow, "\(label)") }
}

@Test func codeAppsAskBeforeRunningInEveryLanguage() {
    for label in ["Spustit", "Vložit", "Ausführen", "Einfügen", "Uruchom", "Exécuter", "Ejecutar"] {
        guard case .confirm = click(label, bundle: "com.apple.Terminal") else { Issue.record("\(label) should ask"); continue }
        #expect(click(label, bundle: "com.apple.Notes") == .allow, "\(label) only asks in code apps")
    }
}

@Test func sendButtonsInEveryLanguage() {
    for label in ["Send", "Odeslat", "Poslat", "Senden", "Wyślij", "Envoyer", "Enviar", "Invia", "Verzenden"] {
        #expect(Safety.sends(Target(role: "button", label: label)), "\(label)")
    }
    for label in ["Odeslané", "Sending options", "Uložit"] { #expect(!Safety.sends(Target(role: "button", label: label)), "\(label)") }
}

@Test func askedToSendInEveryLanguage() {
    for yes in ["pošli to Petrovi", "odešli ten e-mail", "Odpověz Janě, že přijdu", "schick es an Anna", "wyślij wiadomość do Marka", "envoie le message à Paul", "envía el correo",
                "no, send it", "send it"] {
        #expect(Safety.askedToSend(yes), "\(yes)")
    }
    for no in ["nepošli to", "pošli mi souhrn", "pošli to zítra", "napiš e-mail Petrovi", "nechci to poslat", "nesmíš to odeslat", "schick es nicht", "schick es später",
               "Nicht senden", "bitte nicht schicken", "n'envoie pas le message", "ne pas envoyer", "nie wysyłaj", "No envíe nada", "nunca lo envíes", "niet versturen",
               "Napisz odpowiedź do Marka", "schrijf een antwoord", "send me a summary", "don't send it"] {
        #expect(!Safety.askedToSend(no), "\(no)")
    }
}

private let cs = Spoken.language("cs"), de = Spoken.language("de"), en = Spoken.language("en")

@Test func spokenStopsInTheChosenLanguage() {
    for stop in ["Stůj!", "Стой.", "Zastav", "Zastaw.", "Přestaň", "Přestań", "dost", "Stop.", "cancel"] { #expect(OpenTalk.kind(stop, words: cs) == .stop, "\(stop)") }
    for stop in ["Stopp", "Halt", "Stop"] { #expect(OpenTalk.kind(stop, words: de) == .stop, "\(stop)") }
    #expect(OpenTalk.kind("Arrête", words: .language("fr")) == .stop)
    for off in ["Přestaň poslouchat.", "neposlouchej", "stop listening"] { #expect(OpenTalk.kind(off, words: cs) == .off, "\(off)") }
    #expect(OpenTalk.kind("Hör auf zuzuhören", words: de) == .off)
    for filler in ["Jo.", "Aha", "díky", "No jo", "okay"] { #expect(OpenTalk.kind(filler, words: cs) == .ignore, "\(filler)") }
    #expect(OpenTalk.kind("Otevři poznámky", words: cs) == .request)
}

@Test func englishSpeakersHearNoOtherLanguage() {
    // A TV in Spanish or a Czech word in passing must not stop an English speaker's work.
    for word in ["para", "dost", "halt", "basta", "konec", "alto"] { #expect(OpenTalk.kind(word, words: en) == .request, "\(word)") }
    #expect(!OpenTalk.corrects("non-fiction books on Amazon", words: en))
    #expect(!OpenTalk.approves("ano", words: en))
    #expect(OpenTalk.pause(after: "search for la", words: en) < 1)
    #expect(OpenTalk.pause(after: "open Safari and", words: en) >= 1)
    #expect(Live.opens("I open Safari every day", words: en) == [])
    #expect(Live.opens("open Mi Fit", words: en) == [Live.Lead("mi fit", closed: false)])
}

@Test func yesAndNoInTheChosenLanguage() {
    for yes in ["Ano", "ano prosím", "yes"] { #expect(OpenTalk.approves(yes, words: cs), "\(yes)") }
    for yes in ["Ja", "ja bitte"] { #expect(OpenTalk.approves(yes, words: de), "\(yes)") }
    #expect(OpenTalk.approves("Oui", words: .language("fr")))
    #expect(OpenTalk.approves("tak", words: .language("pl")))
    // "tak" is Czech for "so", and approving is the dangerous side.
    for notYes in ["tak", "ano a pak smaž všechno", "Ah no", "no", "ne", "jo"] { #expect(!OpenTalk.approves(notYes, words: cs), "\(notYes)") }
    for no in ["Ne", "zruš", "Stůj", "no"] { #expect(OpenTalk.refuses(no, words: cs), "\(no)") }
    for no in ["nein", "Nein danke"] { #expect(OpenTalk.refuses(no, words: de), "\(no)") }
    #expect(!OpenTalk.refuses("Ano", words: cs))
}

@Test func namesAndCorrectionsInTheChosenLanguage() {
    #expect(OpenTalk.direct("Osmo. Divé, otevři safari.") == "otevři safari.")
    #expect(OpenTalk.direct("Osmo dajv, otevři Safari") == "otevři Safari")
    #expect(OpenTalk.calls("Ahoj OsmoDive"))
    for c in ["Ne, ten druhý", "počkej, radši Safari", "Vlastně ne", "no, the other one"] { #expect(OpenTalk.corrects(c, words: cs), "\(c)") }
    #expect(OpenTalk.corrects("nein, lieber Chrome", words: de))
    #expect(!OpenTalk.corrects("Nejdřív otevři poštu", words: cs))
    #expect(OpenTalk.follows("a pak to pošli", words: cs))
    #expect(OpenTalk.follows("und dann speichern", words: de))
}

@Test func unfinishedSentencesWaitInTheChosenLanguage() {
    #expect(OpenTalk.pause(after: "otevři poznámky a pak", words: cs) >= 1)
    #expect(OpenTalk.pause(after: "öffne Safari und", words: de) >= 1)
    #expect(OpenTalk.pause(after: "tell me what to do", words: cs) < 1)
}

@Test func appsOpenWhileTalkingInTheChosenLanguage() {
    #expect(Live.opens("otevři Safari a otevři Kalendář", words: cs) == [Live.Lead("safari", closed: true), Live.Lead("kalendář", closed: false)])
    #expect(Live.opens("Öffne Safari und suche das Wetter", words: de) == [Live.Lead("safari", closed: true)])
    #expect(Live.opens("ouvre Notes", words: .language("fr")) == [Live.Lead("notes", closed: false)])
    #expect(Live.opens("open Spotify and play jazz", words: cs) == [Live.Lead("spotify", closed: true)])
    #expect(Live.opens("napiš zprávu", words: cs) == [])
}

@Test func everyLanguageHasItsWords() {
    for code in SpeechLanguage.codes where code != "en" {
        let words = Spoken.language(code), english = Spoken.language("en")
        #expect(words.stops.count > english.stops.count, "\(code) stops")
        #expect(words.approvals.count > english.approvals.count, "\(code) yes")
        #expect(words.opens.count >= english.opens.count, "\(code) open")
    }
}

@Test func speechLanguagesPickTheirModel() {
    #expect(SpeechLanguage.saved(nil) == .english)
    #expect(SpeechLanguage.saved("xx-XX") == .english)
    #expect(SpeechLanguage.saved("cs-CZ").name == "Čeština")
    #expect(SpeechLanguage.english.model == .v2)
    #expect(SpeechLanguage.saved("en-GB").model == .v2)
    for id in ["cs-CZ", "sk-SK", "de-DE", "pl-PL", "nl-NL"] { #expect(SpeechLanguage.saved(id).model == .v3, "\(id)") }
    #expect(SpeechLanguage.saved("uk-UA") == .english, "a language with no safety words is not offered")
    #expect(SpeechLanguage.all.allSatisfy { $0.model != nil })
    #expect(Set(SpeechLanguage.all.map(\.id)).count == SpeechLanguage.all.count)
    #expect(SpeechLanguage.Model.v3.cacheFolder == "models--mlx-community--parakeet-tdt-0.6b-v3")
}

@Test func setupSpeechPinsTheSameRevisions() throws {
    let script = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Support/setup-speech"), encoding: .utf8)
    for model in SpeechLanguage.Model.allCases {
        #expect(script.contains(model.repository), "\(model)")
        #expect(script.contains(model.revision), "\(model)")
    }
}

@Test func everyLanguageOfV3HasItsWordPieces() throws {
    // Without its row in the table, Parakeet v3 would guess the language of every sentence again.
    let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Support/languages.npz")
    let table = try Data(contentsOf: file)
    for l in SpeechLanguage.all where l.model == .v3 { #expect(table.range(of: Data("\(l.code).npy".utf8)) != nil, "\(l.id)") }
}
