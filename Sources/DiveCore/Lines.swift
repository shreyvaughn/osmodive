import Foundation

/// The fixed lines the owner reads in the overlay, in the language they speak. The English line is the key, so the code still
/// reads as before, and a line that is missing here shows in English. What the AI says is already in the owner's language.
///
/// Only the display changes: logs, error codes and the rules that look at a line keep the English one.
public enum Lines {
    /// `parts` fill the "%@" places in order. They are put in as they are, so a button's name can never change the rest of the line.
    public static func say(_ english: String, _ parts: String..., code: String = SpeechLanguage.current.code) -> String {
        // Errors and other rare lines are kept with the window's texts, in the language of the Mac.
        guard let own = all[english] else { return parts.isEmpty ? Interface.line(english) : fill(english, parts) }
        return fill(own[code] ?? english, parts)
    }

    static func fill(_ text: String, _ parts: [String]) -> String {
        let pieces = text.components(separatedBy: "%@")
        return pieces.enumerated().map { i, piece in i == 0 ? piece : (parts.indices.contains(i - 1) ? parts[i - 1] : "") + piece }.joined()
    }

    static let all: [String: [String: String]] = [
        // MARK: words to say, shown as examples in the window
        "open Notes": [
            "pt": "abre o Notas", "es": "abre Notas", "fr": "ouvre Notes", "it": "apri Note", "de": "öffne Notizen", "nl": "open Notities", "pl": "otwórz Notatki", "cs": "otevři Poznámky", "sk": "otvor Poznámky"],
        "search Wikipedia for Saturn": [
            "pt": "pesquisa Saturno na Wikipedia", "es": "busca Saturno en Wikipedia", "fr": "cherche Saturne sur Wikipedia", "it": "cerca Saturno su Wikipedia", "de": "suche Saturn auf Wikipedia", "nl": "zoek Saturnus op Wikipedia",
            "pl": "szukaj Saturn w Wikipedia", "cs": "hledej Saturn na Wikipedia", "sk": "hľadaj Saturn na Wikipedia"],
        "click Save": ["pt": "clica em Salvar", "es": "haz clic en Guardar", "fr": "clique sur Enregistrer", "it": "clicca su Salva", "de": "klick auf Sichern", "nl": "klik op Bewaar", "pl": "kliknij Zachowaj", "cs": "klikni na Uložit", "sk": "klikni na Uložiť"],
        "scroll down": ["pt": "rola para baixo", "es": "baja", "fr": "descends", "it": "scorri giù", "de": "scroll runter", "nl": "scroll omlaag", "pl": "przewiń w dół", "cs": "sjeď dolů", "sk": "posuň dole"],
        "next tab": ["pt": "próxima aba", "es": "siguiente pestaña", "fr": "onglet suivant", "it": "prossima scheda", "de": "nächster Tab", "nl": "volgende tabblad", "pl": "następna karta", "cs": "další panel", "sk": "ďalší panel"],
        "stop listening": [
            "pt": "para de ouvir", "es": "deja de escuchar", "fr": "arrête d'écouter", "it": "smetti di ascoltare", "de": "hör auf zuzuhören", "nl": "stop met luisteren", "pl": "przestań słuchać", "cs": "přestaň poslouchat", "sk": "prestaň počúvať"],
        "stop": ["pt": "para", "es": "para", "fr": "arrête", "it": "ferma", "de": "stopp", "nl": "stop", "pl": "stój", "cs": "stůj", "sk": "stoj"],
        "open this": ["pt": "abre isso", "es": "abre esto", "fr": "ouvre ça", "it": "apri questo", "de": "öffne das hier", "nl": "open dit", "pl": "otwórz ten plik", "cs": "otevři tohle", "sk": "otvor toto"],

        // MARK: questions
        "Yes": ["pt": "Sim", "es": "Sí", "fr": "Oui", "it": "Sì", "de": "Ja", "nl": "Ja", "pl": "Tak", "cs": "Ano", "sk": "Áno"],
        "No": ["pt": "Não", "es": "No", "fr": "Non", "it": "No", "de": "Nein", "nl": "Nee", "pl": "Nie", "cs": "Ne", "sk": "Nie"],
        "Open %@?": ["pt": "Abrir %@?", "es": "¿Abrir %@?", "fr": "Ouvrir %@ ?", "it": "Aprire %@?", "de": "%@ öffnen?", "nl": "%@ openen?", "pl": "Otworzyć %@?", "cs": "Otevřít %@?", "sk": "Otvoriť %@?"],
        "Open %@? You did not name it.": [
            "pt": "Abrir %@? Você não disse esse nome.", "es": "¿Abrir %@? No has dicho ese nombre.", "fr": "Ouvrir %@ ? Vous n'avez pas dit ce nom.", "it": "Aprire %@? Non hai detto questo nome.",
            "de": "%@ öffnen? Den Namen hast du nicht gesagt.", "nl": "%@ openen? Die naam heb je niet gezegd.", "pl": "Otworzyć %@? Ta nazwa nie padła.", "cs": "Otevřít %@? Tenhle název nezazněl.", "sk": "Otvoriť %@? Tento názov nezaznel."],
        "Search %@ for “%@”?": [
            "pt": "Pesquisar em %@ por “%@”?", "es": "¿Buscar en %@ “%@”?", "fr": "Chercher sur %@ “%@” ?", "it": "Cercare su %@ “%@”?", "de": "Auf %@ nach “%@” suchen?", "nl": "Op %@ zoeken naar “%@”?",
            "pl": "Szukać w %@: “%@”?", "cs": "Hledat na %@: “%@”?", "sk": "Hľadať na %@: “%@”?"],
        "Click a %@ with no name?": [
            "pt": "Clicar em um item sem nome (%@)?", "es": "¿Hacer clic en un elemento sin nombre (%@)?", "fr": "Cliquer sur un élément sans nom (%@) ?", "it": "Fare clic su un elemento senza nome (%@)?",
            "de": "Auf ein Element ohne Namen klicken (%@)?", "nl": "Op een onderdeel zonder naam klikken (%@)?", "pl": "Kliknąć element bez nazwy (%@)?", "cs": "Kliknout na prvek bez názvu (%@)?", "sk": "Kliknúť na prvok bez názvu (%@)?"],
        "Click “%@”?": [
            "pt": "Clicar em “%@”?", "es": "¿Hacer clic en “%@”?", "fr": "Cliquer sur “%@” ?", "it": "Fare clic su “%@”?", "de": "Auf “%@” klicken?", "nl": "Op “%@” klikken?", "pl": "Kliknąć “%@”?", "cs": "Kliknout na “%@”?", "sk": "Kliknúť na “%@”?"],
        "Click “%@”? Only the AI can name it, from the picture.": [
            "pt": "Clicar em “%@”? Só a IA deu esse nome, pela imagem.", "es": "¿Hacer clic en “%@”? Solo la IA le da ese nombre, por la imagen.", "fr": "Cliquer sur “%@” ? Seule l'IA le nomme ainsi, d'après l'image.",
            "it": "Fare clic su “%@”? Solo l'IA lo chiama così, dall'immagine.", "de": "Auf “%@” klicken? Nur die KI nennt es so, nach dem Bild.", "nl": "Op “%@” klikken? Alleen de AI noemt het zo, op basis van het beeld.",
            "pl": "Kliknąć “%@”? Tę nazwę podała tylko AI, na podstawie obrazu.", "cs": "Kliknout na “%@”? Takhle to pojmenovala jen AI podle obrázku.", "sk": "Kliknúť na “%@”? Takto to pomenovala len AI podľa obrázka."],
        "Type this here? %@": [
            "pt": "Digitar isto aqui? %@", "es": "¿Escribir esto aquí? %@", "fr": "Taper ceci ici ? %@", "it": "Scrivere questo qui? %@", "de": "Das hier eintippen? %@", "nl": "Dit hier typen? %@", "pl": "Wpisać to tutaj? %@", "cs": "Napsat sem tohle? %@", "sk": "Napísať sem toto? %@"],
        "Type several lines? Line breaks can send a message.": [
            "pt": "Digitar várias linhas? A quebra de linha pode enviar a mensagem.", "es": "¿Escribir varias líneas? Un salto de línea puede enviar el mensaje.", "fr": "Taper plusieurs lignes ? Un retour à la ligne peut envoyer le message.",
            "it": "Scrivere più righe? Un a capo può inviare il messaggio.", "de": "Mehrere Zeilen eintippen? Ein Zeilenumbruch kann die Nachricht senden.", "nl": "Meerdere regels typen? Een nieuwe regel kan het bericht versturen.",
            "pl": "Wpisać kilka linii? Nowa linia może wysłać wiadomość.", "cs": "Napsat více řádků? Nový řádek může zprávu odeslat.", "sk": "Napísať viac riadkov? Nový riadok môže správu odoslať."],
        "Paste here? It can run or send something.": [
            "pt": "Colar aqui? Isso pode executar ou enviar algo.", "es": "¿Pegar aquí? Puede ejecutar o enviar algo.", "fr": "Coller ici ? Cela peut exécuter ou envoyer quelque chose.", "it": "Incollare qui? Può eseguire o inviare qualcosa.",
            "de": "Hier einfügen? Das kann etwas ausführen oder senden.", "nl": "Hier plakken? Dat kan iets uitvoeren of versturen.", "pl": "Wkleić tutaj? To może coś uruchomić lub wysłać.", "cs": "Vložit sem? Může to něco spustit nebo odeslat.", "sk": "Vložiť sem? Môže to niečo spustiť alebo odoslať."],
        "Press Return? It can send or submit.": [
            "pt": "Apertar Return? Isso pode enviar ou confirmar.", "es": "¿Pulsar Retorno? Puede enviar o confirmar.", "fr": "Appuyer sur Retour ? Cela peut envoyer ou valider.", "it": "Premere Invio? Può inviare o confermare.",
            "de": "Return drücken? Das kann senden oder bestätigen.", "nl": "Op Return drukken? Dat kan versturen of bevestigen.", "pl": "Nacisnąć Return? To może wysłać lub zatwierdzić.", "cs": "Stisknout Return? Může to odeslat nebo potvrdit.", "sk": "Stlačiť Return? Môže to odoslať alebo potvrdiť."],
        "Press %@?": ["pt": "Apertar %@?", "es": "¿Pulsar %@?", "fr": "Appuyer sur %@ ?", "it": "Premere %@?", "de": "%@ drücken?", "nl": "Op %@ drukken?", "pl": "Nacisnąć %@?", "cs": "Stisknout %@?", "sk": "Stlačiť %@?"],
        "To %@": ["pt": "Para %@", "es": "Para %@", "fr": "À %@", "it": "A %@", "de": "An %@", "nl": "Aan %@", "pl": "Do: %@", "cs": "Komu: %@", "sk": "Komu: %@"],
        "Waiting for your yes": ["pt": "Esperando o seu sim", "es": "Esperando tu sí", "fr": "J'attends votre oui", "it": "Aspetto il tuo sì", "de": "Warte auf dein Ja", "nl": "Wacht op je ja", "pl": "Czekam na twoje tak", "cs": "Čekám na tvoje ano", "sk": "Čakám na tvoje áno"],
        "Not done. You did not confirm.": [
            "pt": "Não fiz. Faltou você confirmar.", "es": "No lo he hecho. Faltó tu confirmación.", "fr": "Pas fait. Il manquait votre accord.", "it": "Non fatto. Mancava la tua conferma.", "de": "Nicht gemacht. Deine Bestätigung fehlte.",
            "nl": "Niet gedaan. Je bevestiging ontbrak.", "pl": "Nie zrobione. Zabrakło potwierdzenia.", "cs": "Neprovedeno. Chybělo tvoje potvrzení.", "sk": "Nevykonané. Chýbalo tvoje potvrdenie."],

        // MARK: listening
        "Listening…": ["pt": "Ouvindo…", "es": "Escuchando…", "fr": "J'écoute…", "it": "Ascolto…", "de": "Ich höre zu…", "nl": "Ik luister…", "pl": "Słucham…", "cs": "Poslouchám…", "sk": "Počúvam…"],
        "Release %@ to send": [
            "pt": "Solte %@ para enviar", "es": "Suelta %@ para enviar", "fr": "Relâchez %@ pour envoyer", "it": "Rilascia %@ per inviare", "de": "%@ loslassen zum Senden", "nl": "Laat %@ los om te versturen", "pl": "Puść %@, aby wysłać", "cs": "Pusť %@ pro odeslání", "sk": "Pusti %@ na odoslanie"],
        "right ⌥": ["pt": "⌥ direita", "es": "⌥ derecho", "fr": "⌥ droite", "it": "⌥ destro", "de": "⌥ rechts", "nl": "rechter ⌥", "pl": "prawy ⌥", "cs": "pravý ⌥", "sk": "pravý ⌥"],
        "right ⌘": ["pt": "⌘ direita", "es": "⌘ derecho", "fr": "⌘ droite", "it": "⌘ destro", "de": "⌘ rechts", "nl": "rechter ⌘", "pl": "prawy ⌘", "cs": "pravý ⌘", "sk": "pravý ⌘"],
        "right ⌃": ["pt": "⌃ direita", "es": "⌃ derecho", "fr": "⌃ droite", "it": "⌃ destro", "de": "⌃ rechts", "nl": "rechter ⌃", "pl": "prawy ⌃", "cs": "pravý ⌃", "sk": "pravý ⌃"],
        "Hold %@ and speak": [
            "pt": "Segure %@ e fale", "es": "Mantén %@ y habla", "fr": "Maintenez %@ et parlez", "it": "Tieni premuto %@ e parla", "de": "%@ halten und sprechen", "nl": "Houd %@ ingedrukt en spreek", "pl": "Przytrzymaj %@ i mów", "cs": "Podrž %@ a mluv", "sk": "Podrž %@ a hovor"],
        "I missed that. Say it again.": [
            "pt": "Não entendi. Fale de novo.", "es": "No lo he oído bien. Repítelo.", "fr": "Je n'ai pas compris. Répétez.", "it": "Non ho capito. Ripeti.", "de": "Das habe ich nicht verstanden. Sag es noch einmal.", "nl": "Dat heb ik gemist. Zeg het nog eens.",
            "pl": "Nie dosłyszałem. Powtórz.", "cs": "To mi uniklo. Zopakuj to.", "sk": "To mi uniklo. Zopakuj to."],
        "Stopped: I did not hear the end": [
            "pt": "Parei: não ouvi o final", "es": "Parado: no he oído el final", "fr": "Arrêté : je n'ai pas entendu la fin", "it": "Fermato: non ho sentito la fine", "de": "Gestoppt: Das Ende habe ich nicht gehört", "nl": "Gestopt: ik hoorde het einde niet",
            "pl": "Zatrzymano: nie słyszę końca", "cs": "Zastaveno: konec nebyl slyšet", "sk": "Zastavené: koniec nebolo počuť"],
        "Waiting for you to finish": ["pt": "Esperando você terminar", "es": "Esperando a que termines", "fr": "J'attends la fin de votre phrase", "it": "Aspetto che tu finisca", "de": "Warte, bis du fertig bist", "nl": "Wacht tot je klaar bent", "pl": "Czekam, aż skończysz", "cs": "Čekám, až domluvíš", "sk": "Čakám, kým dohovoríš"],
        "Yes?": ["pt": "Oi?", "es": "¿Sí?", "fr": "Oui ?", "it": "Sì?", "de": "Ja?", "nl": "Ja?", "pl": "Tak?", "cs": "Ano?", "sk": "Áno?"],
        "Hands-free: listening": ["pt": "Mãos livres: ouvindo", "es": "Manos libres: escuchando", "fr": "Mains libres : j'écoute", "it": "Vivavoce: in ascolto", "de": "Freihändig: Ich höre zu", "nl": "Handsfree: ik luister", "pl": "Bez rąk: słucham", "cs": "Handsfree: poslouchám", "sk": "Handsfree: počúvam"],
        "Hands-free off": ["pt": "Mãos livres desligado", "es": "Manos libres desactivado", "fr": "Mains libres désactivé", "it": "Vivavoce disattivato", "de": "Freihändig aus", "nl": "Handsfree uit", "pl": "Tryb bez rąk wyłączony", "cs": "Handsfree vypnuto", "sk": "Handsfree vypnuté"],
        "Hands-free off after 30 quiet minutes": [
            "pt": "Mãos livres desligado após 30 minutos de silêncio", "es": "Manos libres desactivado tras 30 minutos de silencio", "fr": "Mains libres désactivé après 30 minutes de silence", "it": "Vivavoce disattivato dopo 30 minuti di silenzio",
            "de": "Freihändig aus nach 30 stillen Minuten", "nl": "Handsfree uit na 30 stille minuten", "pl": "Tryb bez rąk wyłączony po 30 minutach ciszy", "cs": "Handsfree vypnuto po 30 minutách ticha", "sk": "Handsfree vypnuté po 30 minútach ticha"],
        "Hands-free is on. Just talk.": [
            "pt": "Mãos livres ligado. É só falar.", "es": "Manos libres activado. Solo habla.", "fr": "Mains libres activé. Parlez simplement.", "it": "Vivavoce attivo. Parla pure.", "de": "Freihändig ist an. Sprich einfach.", "nl": "Handsfree staat aan. Praat maar.",
            "pl": "Tryb bez rąk włączony. Po prostu mów.", "cs": "Handsfree je zapnuté. Prostě mluv.", "sk": "Handsfree je zapnuté. Jednoducho hovor."],
        "Hands-free is on. Start with \"OsmoDive\".": [
            "pt": "Mãos livres ligado. Comece com “OsmoDive”.", "es": "Manos libres activado. Empieza con “OsmoDive”.", "fr": "Mains libres activé. Commencez par “OsmoDive”.", "it": "Vivavoce attivo. Inizia con “OsmoDive”.", "de": "Freihändig ist an. Beginne mit “OsmoDive”.",
            "nl": "Handsfree staat aan. Begin met “OsmoDive”.", "pl": "Tryb bez rąk włączony. Zacznij od “OsmoDive”.", "cs": "Handsfree je zapnuté. Začni slovem “OsmoDive”.", "sk": "Handsfree je zapnuté. Začni slovom “OsmoDive”."],
        "Starting hands-free": ["pt": "Ligando mãos livres", "es": "Activando manos libres", "fr": "Activation du mode mains libres", "it": "Attivo il vivavoce", "de": "Freihändig startet", "nl": "Handsfree start", "pl": "Włączam tryb bez rąk", "cs": "Zapínám handsfree", "sk": "Zapínam handsfree"],
        "Hands-free paused: %@ is using the microphone": [
            "pt": "Mãos livres em pausa: %@ está usando o microfone", "es": "Manos libres en pausa: %@ está usando el micrófono", "fr": "Mains libres en pause : %@ utilise le micro", "it": "Vivavoce in pausa: %@ sta usando il microfono",
            "de": "Freihändig pausiert: %@ benutzt das Mikrofon", "nl": "Handsfree gepauzeerd: %@ gebruikt de microfoon", "pl": "Tryb bez rąk wstrzymany: %@ używa mikrofonu", "cs": "Handsfree pozastaveno: %@ používá mikrofon", "sk": "Handsfree pozastavené: %@ používa mikrofón"],
        "another app": ["pt": "outro app", "es": "otra app", "fr": "une autre app", "it": "un'altra app", "de": "eine andere App", "nl": "een andere app", "pl": "inna aplikacja", "cs": "jiná aplikace", "sk": "iná aplikácia"],
        "Say “stop listening” to end": [
            "pt": "Diga “para de ouvir” para encerrar", "es": "Di “deja de escuchar” para terminar", "fr": "Dites “arrête d'écouter” pour finir", "it": "Di' “smetti di ascoltare” per finire", "de": "Sag “hör auf zuzuhören” zum Beenden", "nl": "Zeg “stop met luisteren” om te stoppen",
            "pl": "Powiedz “przestań słuchać”, aby zakończyć", "cs": "Řekni “přestaň poslouchat” pro ukončení", "sk": "Povedz “prestaň počúvať” na ukončenie"],

        // MARK: working
        "Stop": ["pt": "Parar", "es": "Parar", "fr": "Arrêter", "it": "Ferma", "de": "Stopp", "nl": "Stop", "pl": "Stop", "cs": "Stop", "sk": "Stop"],
        "Stopped": ["pt": "Parei", "es": "Parado", "fr": "Arrêté", "it": "Fermato", "de": "Gestoppt", "nl": "Gestopt", "pl": "Zatrzymano", "cs": "Zastaveno", "sk": "Zastavené"],
        "Already on it": ["pt": "Já estou fazendo isso", "es": "Ya estoy en ello", "fr": "Je m'en occupe déjà", "it": "Ci sto già lavorando", "de": "Bin schon dabei", "nl": "Ben er al mee bezig", "pl": "Już się tym zajmuję", "cs": "Už na tom pracuji", "sk": "Už na tom pracujem"],
        "Next: %@": ["pt": "A seguir: %@", "es": "Después: %@", "fr": "Ensuite : %@", "it": "Prossimo: %@", "de": "Als Nächstes: %@", "nl": "Hierna: %@", "pl": "Następnie: %@", "cs": "Další: %@", "sk": "Ďalej: %@"],
        "After that: %@": ["pt": "Depois disso: %@", "es": "Después de eso: %@", "fr": "Après cela : %@", "it": "Dopo: %@", "de": "Danach: %@", "nl": "Daarna: %@", "pl": "Potem: %@", "cs": "Potom: %@", "sk": "Potom: %@"],
        "Waiting for %@": ["pt": "Esperando %@", "es": "Esperando a %@", "fr": "J'attends %@", "it": "Aspetto %@", "de": "Warte auf %@", "nl": "Wacht op %@", "pl": "Czekam na: %@", "cs": "Čekám na: %@", "sk": "Čakám na: %@"],
        "Step %@: %@": ["pt": "Passo %@: %@", "es": "Paso %@: %@", "fr": "Étape %@ : %@", "it": "Passo %@: %@", "de": "Schritt %@: %@", "nl": "Stap %@: %@", "pl": "Krok %@: %@", "cs": "Krok %@: %@", "sk": "Krok %@: %@"],
        "Looking at the screen": ["pt": "Olhando a tela", "es": "Mirando la pantalla", "fr": "Je regarde l'écran", "it": "Guardo lo schermo", "de": "Schaue auf den Bildschirm", "nl": "Kijkt naar het scherm", "pl": "Patrzę na ekran", "cs": "Dívám se na obrazovku", "sk": "Pozerám na obrazovku"],
        "Thinking harder": ["pt": "Pensando melhor", "es": "Pensándolo mejor", "fr": "Je réfléchis davantage", "it": "Ci penso meglio", "de": "Denke genauer nach", "nl": "Denkt beter na", "pl": "Myślę intensywniej", "cs": "Přemýšlím důkladněji", "sk": "Premýšľam dôkladnejšie"],
        "Trying another way": ["pt": "Tentando de outro jeito", "es": "Probando de otra forma", "fr": "J'essaie autrement", "it": "Provo in un altro modo", "de": "Versuche es anders", "nl": "Probeert het anders", "pl": "Próbuję inaczej", "cs": "Zkouším to jinak", "sk": "Skúšam to inak"],
        "Scrolling. Say faster, slower or stop.": [
            "pt": "Rolando. Diga mais rápido, mais devagar ou para.", "es": "Desplazando. Di más rápido, más despacio o para.", "fr": "Défilement. Dites plus vite, moins vite ou arrête.", "it": "Scorro. Di' più veloce, più piano o ferma.",
            "de": "Scrolle. Sag schneller, langsamer oder stopp.", "nl": "Scrollt. Zeg sneller, langzamer of stop.", "pl": "Przewijam. Powiedz szybciej, wolniej albo stop.", "cs": "Scrolluji. Řekni rychleji, pomaleji nebo stop.", "sk": "Scrollujem. Povedz rýchlejšie, pomalšie alebo stop."],
        "That is the end.": ["pt": "Chegou ao fim.", "es": "Ese es el final.", "fr": "C'est la fin.", "it": "È la fine.", "de": "Das ist das Ende.", "nl": "Dat is het einde.", "pl": "To już koniec.", "cs": "To je konec.", "sk": "To je koniec."],
        "Heard, not done: “%@”": ["pt": "Ouvi, mas não fiz: “%@”", "es": "Oído, pero no hecho: “%@”", "fr": "Entendu, mais pas fait : “%@”", "it": "Sentito, ma non fatto: “%@”", "de": "Gehört, nicht gemacht: “%@”", "nl": "Gehoord, niet gedaan: “%@”", "pl": "Usłyszane, niezrobione: “%@”", "cs": "Slyšeno, neprovedeno: “%@”", "sk": "Počuté, nevykonané: “%@”"],
        "Say “OsmoDive” first to make sure.": [
            "pt": "Diga “OsmoDive” antes, para garantir.", "es": "Di “OsmoDive” antes para asegurarte.", "fr": "Dites d'abord “OsmoDive” pour être sûr.", "it": "Di' prima “OsmoDive” per sicurezza.", "de": "Sag zuerst “OsmoDive”, um sicherzugehen.",
            "nl": "Zeg eerst “OsmoDive” voor de zekerheid.", "pl": "Dla pewności zacznij od “OsmoDive”.", "cs": "Pro jistotu začni slovem “OsmoDive”.", "sk": "Pre istotu začni slovom “OsmoDive”."],
        "I was not getting any further, so I stopped.": [
            "pt": "Eu não estava avançando, então parei.", "es": "No avanzaba, así que he parado.", "fr": "Je n'avançais plus, alors j'ai arrêté.", "it": "Non andavo avanti, quindi mi sono fermato.", "de": "Ich kam nicht weiter und habe aufgehört.", "nl": "Ik kwam niet verder en ben gestopt.",
            "pl": "Nie było postępu, więc przerywam.", "cs": "Nešlo to dál, tak končím.", "sk": "Nešlo to ďalej, tak končím."],
        "I ran out of tries, so I stopped.": [
            "pt": "Acabaram as tentativas, então parei.", "es": "Se acabaron los intentos, así que he parado.", "fr": "Plus d'essais possibles, alors j'ai arrêté.", "it": "Tentativi finiti, quindi mi sono fermato.", "de": "Keine Versuche mehr, also habe ich aufgehört.", "nl": "Geen pogingen meer, dus ik ben gestopt.",
            "pl": "Skończyły się próby, więc przerywam.", "cs": "Došly pokusy, tak končím.", "sk": "Došli pokusy, tak končím."],
        "That one is too hard for now.": ["pt": "Essa ainda é difícil demais para mim.", "es": "Eso es demasiado difícil por ahora.", "fr": "C'est trop difficile pour l'instant.", "it": "Per ora è troppo difficile.", "de": "Das ist im Moment zu schwer.", "nl": "Dat is nu nog te moeilijk.", "pl": "Na razie to za trudne.", "cs": "Tohle je zatím moc těžké.", "sk": "Toto je zatiaľ príliš ťažké."],
        "I got a plan I could not read, so I stopped.": [
            "pt": "Recebi um plano que não consegui ler, então parei.", "es": "Recibí un plan que no pude leer, así que he parado.", "fr": "J'ai reçu un plan illisible, alors j'ai arrêté.", "it": "Ho ricevuto un piano illeggibile, quindi mi sono fermato.", "de": "Der Plan war nicht lesbar, also habe ich aufgehört.",
            "nl": "Het plan was onleesbaar, dus ik ben gestopt.", "pl": "Plan był nieczytelny, więc przerywam.", "cs": "Plán nešel přečíst, tak končím.", "sk": "Plán sa nedal prečítať, tak končím."],
        "No app in front.": ["pt": "Nenhum app na frente.", "es": "No hay ninguna app delante.", "fr": "Aucune app au premier plan.", "it": "Nessuna app in primo piano.", "de": "Keine App im Vordergrund.", "nl": "Geen app op de voorgrond.", "pl": "Brak aplikacji na wierzchu.", "cs": "Vpředu není žádná aplikace.", "sk": "Vpredu nie je žiadna aplikácia."],
        "I never type into password fields.": ["pt": "Nunca digito em campos de senha.", "es": "Nunca escribo en campos de contraseña.", "fr": "Je n'écris jamais dans un champ de mot de passe.", "it": "Non scrivo mai nei campi password.", "de": "In Passwortfelder tippe ich nie.", "nl": "Ik typ nooit in wachtwoordvelden.", "pl": "Nigdy nie piszę w polach hasła.", "cs": "Do polí s heslem nikdy nepíšu.", "sk": "Do polí s heslom nikdy nepíšem."],
    ]
}
