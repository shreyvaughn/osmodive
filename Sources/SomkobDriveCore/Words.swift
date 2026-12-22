import Foundation

/// The words SomkobDrive's own rules look for, in the languages it listens in, so that a Czech or German
/// button, or a spoken "stůj", counts the same as its English twin. Apps show their buttons in the
/// language of the Mac, not the language the owner speaks, so the button lists count in every language at once.
/// What the owner says counts in English and the language they picked (see `Spoken`), so a Spanish "para"
/// never stops an English speaker's work and English sentences behave exactly as before.
///
/// Matching ignores case and accents: "Smazat", "smazat" and "SMAŽ" meet the same entry.
/// An entry ending in `*` matches the start of a word, for languages that change word endings
/// ("odesl*" is odeslat, odeslání, odešlete). Every other entry is a whole word or phrase.
///
/// A wrong word in `risky` or `runs` only costs one extra question. A missing one lets a click through
/// without a question, so when in doubt a word goes in. `approvals` is the other way round: keep it short.
public enum Words {
    /// Folds case and accents the way every list here is matched. Letters that are not accented forms,
    /// such as ł or ß, stay as they are.
    public static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).lowercased()
    }

    /// A regular expression for whole words and `*` stems, for folded text.
    static func pattern(_ entries: [String]) -> String {
        let parts = entries.map { entry -> String in
            let stem = entry.hasSuffix("*")
            let word = fold(stem ? String(entry.dropLast()) : entry)
            let escaped = NSRegularExpression.escapedPattern(for: word).replacingOccurrences(of: " ", with: #"\s+"#)
            return stem ? escaped + #"\w*"# : escaped
        }
        return #"(?<!\w)(?:"# + parts.joined(separator: "|") + #")(?!\w)"#
    }

    static func set(_ entries: [String]) -> Set<String> { Set(entries.map { OpenTalk.key(fold($0)) }) }

    // MARK: buttons that send, pay, delete or give something away

    /// Button labels that ask first. English lives in Safety.risky, unchanged.
    static let risky: [String] = [
        // Czech
        "odesl*", "poslat", "pošli", "pošlete", "přeposl*", "přepošl*", "odpovědět všem", "smaz*", "smaž*", "vymaz*", "vymaž*",
        "odstran*", "odstraň*", "koš", "koše", "koši", "zahod*", "neukládat", "neukládej*", "zaplat*", "platb*", "koupit", "kup", "kupte",
        "nakoup*", "objedn*", "pokladn*", "předplat*", "zrušit odběr", "převést", "převeď*", "převod*", "darov*", "publik*",
        "zveřejn*", "sdílet", "sdílej*", "pozvat", "pozvi*", "potvrd*", "potvrď*", "schval*", "schvál*", "přijmout", "přijímám",
        "souhlas*", "autoriz*", "povol*", "udělit", "nainstal*", "instalovat", "odinstal*", "resetovat", "obnovit nastavení",
        "formátovat", "naformát*", "odhlás*", "odebrat", "odeber*", "zaplac*", "vypnout", "restartovat", "sloučit", "přepsat", "nahradit", "nahraď*",
        // Slovak
        "odosl*", "odošl*", "zmaz*", "zmaž*", "kôš", "koša", "zaplať*", "kúpiť", "kúp", "kúpte", "predplat*", "previesť", "prevod*",
        "zdieľ*", "pozvať", "súhlas*", "prijať", "odinštal*", "nainštal*", "odhlás*", "vypnúť", "reštartovať", "zlúčiť", "prepísať",
        // German
        "senden", "sende", "absenden", "abschicken", "schicken", "versend*", "allen antworten", "weiterleiten", "lösch*", "entfern*",
        "papierkorb", "verwerf*", "nicht speichern", "bezahl*", "zahlen", "zahlungspflichtig*", "kauf", "kaufen", "kaufe", "bestell*", "zur kasse",
        "kasse", "abonnier*", "kündig*", "überweis*", "abheben", "spenden", "einreichen", "veröffentlich*", "posten", "teilen",
        "einladen", "bestätig*", "genehmig*", "akzeptier*", "zustimm*", "autorisier*", "erlaub*", "gewähr*", "installier*",
        "deinstallier*", "zurücksetz*", "formatier*", "abmeld*", "herunterfahr*", "neu starten", "neustart*", "zusammenführ*",
        "überschreib*", "ersetz*", "ausloggen",
        // Polish
        "wyślij", "wysłać", "wyślę", "przekaż dalej", "odpowiedz wszystkim", "usuń", "usun*", "kosz", "odrzuć", "nie zapisuj",
        "zapłać", "zapłac*", "płatnoś*", "kup", "kupić", "kupuj*", "zamów", "zamówi*", "zamówienie", "subskryb*", "przelew*",
        "przelej", "wypłać", "wypłac*", "przekaż darowiznę", "opublikuj*", "udostępnij*", "zaproś", "zapros*", "potwierdź*",
        "potwierdz*", "zatwierdź*", "zatwierdz*", "akceptuj*", "zgadzam się", "autoryzuj*", "zezwól", "zezwol*", "zainstaluj*",
        "odinstaluj*", "resetuj*", "sformatuj*", "wyloguj*", "wyłącz*", "uruchom ponownie", "scal", "scalić", "nadpisz*", "zastąp*", "prześlij", "przesłać",
        // French
        "envoyer", "envoie", "envoyez", "répondre à tous", "transférer", "supprim*", "effac*", "corbeille", "ne pas enregistrer",
        "payer", "paie*", "paiement", "achet*", "commander", "passer la commande", "s'abonner", "se désabonner", "virement",
        "retirer", "faire un don", "soumettre", "publier", "partager", "inviter", "confirm*", "approuv*", "accepter", "j'accepte",
        "autoris*", "installer", "désinstaller", "réinitialis*", "formater", "se déconnecter", "déconnexion", "éteindre",
        "redémarrer", "fusionner", "écraser", "remplacer", "valider", "régler", "acheter",
        // Spanish
        "enviar", "envía", "responder a todos", "reenviar", "elimin*", "borrar", "borra", "papelera", "descartar", "no guardar",
        "pagar", "paga", "comprar", "compre", "realizar pedido", "tramitar pedido", "suscrib*", "transferir", "retirar", "donar", "publicar",
        "compartir", "invitar", "confirmar", "aprobar", "aceptar", "autorizar", "permitir", "instalar", "desinstalar",
        "restablecer", "formatear", "cerrar sesión", "apagar", "reiniciar", "fusionar", "sobrescribir", "reemplazar", "hacer pedido", "compra",
        // Italian
        "invia", "inviare", "rispondi a tutti", "inoltra", "elimina", "cancella", "cestino", "scarta", "non salvare", "pagare",
        "acquista", "compra", "ordina", "procedi all'ordine", "cassa", "abbonati", "trasferisci", "preleva", "dona", "pubblica",
        "condividi", "invita", "conferma", "approva", "accetta", "autorizza", "consenti", "installa", "disinstalla", "ripristina",
        "formatta", "disconnetti", "spegni", "riavvia", "unisci", "sovrascrivi", "sostituisci", "paga", "rimuovi", "esci",
        // Portuguese
        "encaminhar", "excluir", "apagar", "lixeira", "não salvar", "não guardar", "finalizar compra", "assinar", "sacar", "doar",
        "compartilhar", "partilhar", "convidar", "aceitar", "redefinir", "formatar", "terminar sessão", "desligar", "mesclar",
        "substituir", "sobrescrever", "enviar", "remover", "deletar", "pagamento", "pagar", "comprar", "sair", "assin*",
        // Dutch
        "verzenden", "verstuur", "versturen", "allen beantwoorden", "doorsturen", "verwijder*", "prullenbak", "niet bewaren",
        "betaal", "betalen", "kopen", "koop", "bestel*", "afrekenen", "abonneer*", "overmaken", "doneer*", "publiceer*", "delen",
        "uitnodigen", "bevestig*", "goedkeur*", "accepteer*", "akkoord", "toestaan", "installeer*", "herstellen", "formatteer*",
        "afmelden", "uitloggen", "uitschakelen", "herstarten", "samenvoegen", "overschrijven", "vervangen", "wissen", "opzeggen",
    ]

    /// In apps that run code, these buttons start or paste something. English lives in Safety.runs.
    static let runs: [String] = [
        "spustit", "spusť*", "spust*", "vložit", "vlož*", "pokračovat", "pokračuj*", "přehrát", "ladit",   // Czech
        "spustiť", "vložiť", "pokračovať",                                                               // Slovak
        "ausführen", "starten", "einfügen", "fortfahren", "weiter", "abspielen",                         // German
        "uruchom*", "wykonaj", "wklej", "kontynuuj",                                                     // Polish
        "exécuter", "lancer", "coller", "continuer", "démarrer",                                         // French
        "ejecutar", "iniciar", "pegar", "continuar",                                                     // Spanish
        "esegui", "avvia", "incolla", "continua",                                                        // Italian
        "executar", "colar",                                                                             // Portuguese
        "uitvoeren", "plakken", "doorgaan",                                                              // Dutch
    ]

    /// A label that starts with one of these sends a message. English lives in Safety.sends.
    static let sendButtons: [String] = [
        "odeslat", "poslat", "odoslať", "senden", "absenden", "wyślij", "prześlij", "envoyer", "enviar", "invia", "verzenden", "versturen",
    ]

    // MARK: what the owner says

    /// Spoken verbs that ask to send, reply or forward, for Safety.askedToSend. Words that are also a noun
    /// once accents are gone ("odpowiedź", "antwoord") stay out: a missing verb only keeps the question.
    static let sendVerbs: [String] = [
        "send", "reply", "respond", "forward",
        "pošli", "pošlete", "odešli", "odešlete", "poslat", "odeslat", "odpověz", "odpovězte", "odpovědět", "přepošli", "přeposlat",
        "odošli", "odoslať", "odpovedz",
        "sende", "senden", "schick", "schicke", "schicken", "antworte",
        "wyślij", "wysłać",
        "envoie", "envoyez", "envoyer", "réponds", "répondez", "transfère",
        "envía", "envíe", "enviar", "responde", "reenvía",
        "invia", "manda", "rispondi", "inoltra",
        "envie", "responda", "encaminha",
        "stuur", "verstuur",
    ]
    /// A no up to four words before the verb, for Safety.askedToSend. Czech and Slovak also say no on the verb
    /// itself ("neposílej"), which is simply not a send verb, but a no on a helper verb counts here: "nechci to poslat".
    static let sendNo: [String] = [
        "don", "dont", "not", "never", "won", "cannot", "can",
        "nechci", "nechce", "nechceme", "nesmíš", "nesmí", "nemáš", "nemusíš", "nemám", "nikdy", "nemôžeš", "nechcem", "nesmieš",
        "nicht", "niemals", "nie", "nigdy", "ne", "jamais", "nunca", "non", "mai", "não", "niet", "nooit",
    ]
    /// German, French and Dutch can put the no after the verb: "schick es nicht", "n'envoie pas", "stuur het niet".
    static let sendNoAfter: [String] = ["nicht", "pas", "niet", "nie", "mai"]
    /// Words after the verb that put the send off, for Safety.askedToSend.
    static let sendLater: [String] = [
        "yet", "later", "tomorrow", "when", "after", "tonight",
        "později", "zítra", "až", "neskôr", "zajtra", "später", "morgen", "wenn", "później", "jutro", "plus", "tard", "demain",
        "luego", "mañana", "cuando", "dopo", "domani", "quando", "depois", "amanhã", "straks",
    ]
    /// "Send me", "pošli mi": the owner asks for something to come to them.
    static let sendToMe: [String] = ["me", "us", "mi", "mně", "mne", "nám", "mir", "uns", "moi", "nous", "nam"]

    /// Spoken lists by language. English is the exact list SomkobDrive always had; another language adds to it.
    typealias ByLanguage = [String: [String]]

    /// A whole answer that says yes to a question. Only holding right Option answers, never the open microphone.
    static let approvals: ByLanguage = [
        "th": ["ใช่", "ยืนยัน"],
        "en": ["yes", "yes please", "yeah", "yep", "do it", "go ahead", "confirm"],
        "cs": ["ano", "ano prosím", "udělej to", "potvrdit", "potvrzuji", "potvrzuju"],
        "sk": ["áno", "áno prosím", "urob to", "potvrdiť", "potvrdzujem"],
        "de": ["ja", "ja bitte", "mach es", "mach das", "bestätigen"],
        "pl": ["tak", "tak proszę", "zrób to", "potwierdź", "potwierdzam"],
        "fr": ["oui", "oui s'il te plaît", "vas-y", "confirmer", "je confirme"],
        "es": ["sí", "sí por favor", "hazlo", "adelante", "confirmar", "confirmo"],
        "it": ["sì", "fallo", "conferma", "confermo"],
        "pt": ["sim", "faz isso", "confirmar", "confirmo"],
        "nl": ["ja", "doe het", "bevestig"],
    ]
    /// A whole answer that says no. The open microphone may say no, never yes.
    static let refusals: ByLanguage = [
        "th": ["ไม่", "ไม่เอา", "ยกเลิก"],
        "en": ["no", "nope", "no thanks", "don t", "cancel"],
        "cs": ["ne", "ne díky", "ne děkuji", "nedělej to", "zruš", "zrušit"],
        "sk": ["nie", "nie ďakujem", "nerob to", "zruš", "zrušiť"],
        "de": ["nein", "nein danke", "lass es", "abbrechen"],
        "pl": ["nie", "nie dziękuję", "nie rób tego", "anuluj"],
        "fr": ["non", "non merci", "annuler"],
        "es": ["no gracias", "cancelar"],
        "it": ["no grazie", "annulla"],
        "pt": ["não", "não obrigado", "cancelar"],
        "nl": ["nee", "nee dank je", "annuleer"],
    ]
    /// A whole utterance that stops the work. Short words that mean something else in English stay out.
    static let stops: ByLanguage = [
        "th": ["หยุด", "หยุดก่อน", "ยกเลิก"],
        "en": ["stop", "stop it", "stop now", "stop that", "cancel", "cancel that", "wait", "wait stop", "never mind", "nevermind", "please stop"],
        // Parakeet v3 can hear a lone Czech word as Polish or Russian: "zastaw" is "zastav", "стой" is "stůj".
        "cs": ["stůj", "стой", "zastav", "zastaw", "zastav to", "přestaň", "přestań", "dost", "počkej", "zruš to", "nech toho", "konec"],
        "sk": ["stoj", "стой", "zastav", "prestaň", "počkaj", "dosť", "zruš to"],
        "de": ["stopp", "halt", "anhalten", "hör auf", "warte", "abbrechen"],
        "pl": ["stój", "zatrzymaj", "przestań", "czekaj", "anuluj"],
        "fr": ["arrête", "arrêtez", "attends", "annule"],
        "es": ["para", "alto", "detente", "espera", "cancela"],
        "it": ["ferma", "fermati", "aspetta", "annulla", "basta"],
        "pt": ["pare", "para", "espera", "cancela"],
        "nl": ["wacht", "annuleer", "hou op"],
    ]
    /// A whole utterance that ends hands-free.
    static let offs: ByLanguage = [
        "th": ["หยุดฟัง", "เลิกฟัง"],
        "en": ["stop listening", "go to sleep", "hands free off", "turn off hands free", "turn hands free off", "dive stop listening",
               "osmo dive stop listening", "stop hands free"],
        "cs": ["přestaň poslouchat", "neposlouchej", "vypni handsfree", "vypni hands free"],
        "sk": ["prestaň počúvať", "nepočúvaj"],
        "de": ["hör auf zuzuhören", "nicht mehr zuhören"],
        "pl": ["przestań słuchać"],
        "fr": ["arrête d'écouter"],
        "es": ["deja de escuchar"],
        "it": ["smetti di ascoltare"],
        "pt": ["para de ouvir", "pare de ouvir"],
        "nl": ["stop met luisteren"],
    ]
    /// A whole utterance that is not a request: someone agreeing, thanking or thinking aloud.
    static let fillers: ByLanguage = [
        "th": ["ครับ", "ค่ะ", "ขอบคุณ", "โอเค"],
        "en": ["yeah", "yes", "yep", "no", "nope", "ok", "okay", "um", "uh", "hmm", "mm", "mhm", "mm hmm", "uh huh", "oh", "ah",
               "so", "and", "well", "right", "alright", "all right", "cool", "nice", "wow", "hello", "hi", "hey", "bye", "thanks", "thank you", "i", "you", "the"],
        "cs": ["jo", "jo jo", "no jo", "hm", "aha", "ehm", "ano", "ne", "dobře", "jasně", "díky", "děkuju", "děkuji", "ahoj", "čau", "takže"],
        "sk": ["hej", "áno", "nie", "dobre", "jasné", "ďakujem", "ahoj", "čau"],
        "de": ["ja", "nein", "äh", "ähm", "also", "gut", "danke", "hallo", "tschüss"],
        "pl": ["tak", "nie", "dobra", "dzięki", "cześć"],
        "fr": ["oui", "non", "euh", "bon", "merci", "salut", "bonjour", "d'accord"],
        "es": ["sí", "eh", "bueno", "vale", "gracias", "hola"],
        "it": ["sì", "ecco", "bene", "grazie", "ciao"],
        "pt": ["sim", "não", "tá", "obrigado", "obrigada", "olá"],
        "nl": ["ja", "nee", "eh", "goed", "dank je", "hallo"],
    ]
    /// The owner changes the running work: "ne, ten druhý", "nein, Safari stattdessen". English lives in OpenTalk.
    static let corrections: ByLanguage = [
        "th": ["เดี๋ยว", "เอาใหม่", "เปลี่ยนเป็น"],
        "cs": ["ne", "počkej", "vlastně", "radši", "místo toho", "spíš", "jinak"],
        "sk": ["nie", "počkaj", "vlastne", "radšej", "namiesto toho"],
        "de": ["nein", "warte", "eigentlich", "stattdessen", "lieber"],
        "pl": ["nie", "czekaj", "właściwie", "zamiast"],
        "fr": ["non", "attends", "plutôt", "en fait"],
        "es": ["espera", "mejor", "en vez", "en lugar"],
        "it": ["aspetta", "anzi", "invece"],
        "pt": ["não", "espera", "melhor", "em vez"],
        "nl": ["nee", "wacht", "eigenlijk", "liever"],
    ]
    /// The words only follow the running work: "a pak to pošli", "und dann". English lives in OpenTalk.
    static let follows: ByLanguage = [
        "th": ["แล้ว", "จากนั้น"],
        "cs": ["a pak", "pak", "potom", "a potom"],
        "sk": ["a potom", "potom"],
        "de": ["und dann", "dann", "danach"],
        "pl": ["potem", "a potem"],
        "fr": ["puis", "ensuite", "et puis"],
        "es": ["luego", "después", "y luego"],
        "it": ["poi", "e poi"],
        "pt": ["depois", "e depois"],
        "nl": ["dan", "en dan", "daarna"],
    ]
    /// Ending on one of these, the owner is only drawing breath. "do" stays out: "what to do" is often said in English.
    static let unfinished: ByLanguage = [
        "th": ["แล้วก็", "จากนั้น", "และ"],
        "en": ["and", "then", "the", "a", "an", "to", "for", "of", "in", "on", "with", "my", "or", "um", "uh", "so", "also", "called", "from", "at",
               "into", "because", "but", "that"],
        "cs": ["a", "i", "pak", "potom", "na", "v", "ve", "s", "se", "z", "ze", "k", "ke", "o", "u", "pro", "při", "nebo", "ale", "že",
               "který", "která", "jako", "můj", "moje"],
        "sk": ["a", "aj", "potom", "na", "v", "vo", "s", "so", "z", "zo", "k", "ku", "pre", "alebo", "ale", "že", "ktorý", "môj"],
        "de": ["und", "dann", "der", "die", "das", "ein", "eine", "zu", "für", "mit", "auf", "oder", "aber", "mein", "meine", "in", "an"],
        "pl": ["i", "a", "w", "z", "na", "dla", "oraz", "lub", "ale", "że", "mój"],
        "fr": ["et", "puis", "le", "la", "les", "un", "une", "de", "du", "des", "à", "pour", "avec", "dans", "sur", "ou", "mais", "mon", "ma"],
        "es": ["y", "luego", "el", "la", "los", "las", "un", "una", "de", "del", "para", "con", "en", "pero", "mi", "o"],
        "it": ["e", "poi", "il", "la", "lo", "un", "una", "di", "per", "con", "in", "su", "o", "ma", "mio"],
        "pt": ["e", "depois", "o", "a", "os", "as", "um", "uma", "de", "para", "com", "em", "ou", "mas", "meu"],
        "nl": ["en", "dan", "de", "het", "een", "naar", "voor", "met", "op", "of", "maar", "mijn"],
    ]
    /// Words that open an app at the start of a sentence, for Live.
    static let openVerbs: ByLanguage = [
        "th": ["เปิด"],
        "en": ["open", "launch"],
        "cs": ["otevři", "otevřete", "otevřít", "spusť", "spusťte"],
        "sk": ["otvor", "otvorte", "spusti"],
        "de": ["öffne", "öffnen", "starte"],
        "pl": ["otwórz", "uruchom"],
        "fr": ["ouvre", "ouvrez", "lance"],
        "es": ["abre", "abrir"],
        "it": ["apri", "avvia"],
        "pt": ["abre", "abra", "abrir"],
        "nl": ["open", "start"],
    ]
    /// Words that join two requests, for Live.
    static let joins: ByLanguage = [
        "th": ["แล้ว", "และ"],
        "en": ["and", "then"], "cs": ["a", "pak", "potom"], "sk": ["a", "potom"], "de": ["und", "dann"], "pl": ["i", "potem"],
        "fr": ["et", "puis"], "es": ["y", "luego"], "it": ["e", "poi"], "pt": ["e", "depois"], "nl": ["en", "dan"],
    ]
    /// Little words between the verb and the app name, for Live.
    static let articles: ByLanguage = [
        "th": ["แอป", "แอพ"] ,
        "en": ["the", "my"], "cs": ["můj", "moji"], "sk": ["môj"], "de": ["den", "die", "das", "mein", "meine"], "pl": ["mój"],
        "fr": ["le", "la", "les", "mon", "ma"], "es": ["el", "la", "mi"], "it": ["il", "la", "lo"], "pt": ["o", "a", "meu"], "nl": ["de", "het", "mijn"],
    ]
}

/// What the owner may say, in English and one more language: the language picked under Listening.
public struct Spoken: Sendable {
    let approvals, refusals, stops, offs, fillers, corrections, follows, unfinished, opens, joins, articles: Set<String>

    init(_ code: String) {
        func words(_ list: Words.ByLanguage) -> Set<String> {
            Words.set((list["en"] ?? []) + (code == "en" ? [] : list[code] ?? []))
        }
        approvals = words(Words.approvals); refusals = words(Words.refusals); stops = words(Words.stops); offs = words(Words.offs)
        fillers = words(Words.fillers); corrections = words(Words.corrections); follows = words(Words.follows)
        unfinished = words(Words.unfinished); opens = words(Words.openVerbs); joins = words(Words.joins); articles = words(Words.articles)
    }

    private static let all: [String: Spoken] = Dictionary(uniqueKeysWithValues: SpeechLanguage.codes.map { ($0, Spoken($0)) })
    /// The words for a two-letter language code. A code SomkobDrive has no words for gets English only.
    public static func language(_ code: String) -> Spoken { all[code] ?? all["en"]! }
    /// The words for the language picked under Listening.
    public static var current: Spoken { language(SpeechLanguage.current.code) }
}
