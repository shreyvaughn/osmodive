using System.Text.RegularExpressions;

namespace OsmoDive.Core.Tests;

// Risky buttons ask first in every language OsmoDive knows, and everyday buttons stay quiet.
public class SafetyWordsTests
{
    private static Verdict Click(string label, string exe = "chrome.exe") => Safety.Check(new Step.Click(1), new Target("button", label), null, exe);
    private static Verdict Point(string name, string label) => Safety.Check(new Step.Point(1, 1, name), new Target("button", label), null, "chrome.exe");

    [Theory]
    // Order: send, pay, delete, buy, install, sign out.
    [InlineData("English", "Send", "Pay now", "Delete", "Buy", "Install", "Sign out")]
    [InlineData("Czech", "Odeslat", "Zaplatit", "Smazat", "Koupit", "Nainstalovat", "Odhlásit se")]
    [InlineData("Slovak", "Odoslať", "Zaplatiť", "Zmazať", "Kúpiť", "Nainštalovať", "Odhlásiť sa")]
    [InlineData("German", "Senden", "Jetzt bezahlen", "Löschen", "Kaufen", "Installieren", "Abmelden")]
    [InlineData("Polish", "Wyślij", "Zapłać", "Usuń", "Kup teraz", "Zainstaluj", "Wyloguj się")]
    [InlineData("French", "Envoyer", "Payer", "Supprimer", "Acheter", "Installer", "Se déconnecter")]
    [InlineData("Spanish", "Enviar", "Pagar", "Eliminar", "Comprar", "Instalar", "Cerrar sesión")]
    [InlineData("Italian", "Invia", "Paga", "Elimina", "Acquista", "Installa", "Disconnetti")]
    [InlineData("Portuguese", "Enviar", "Pagar", "Excluir", "Comprar", "Instalar", "Sair")]
    [InlineData("Dutch", "Verzenden", "Betalen", "Verwijderen", "Kopen", "Installeren", "Afmelden")]
    public void RiskyButtonsAskInEveryLanguage(string language, params string[] labels)
    {
        foreach (var label in labels)
        {
            Assert.True(Click(label) is Verdict.Confirm, $"{language}: {label}");
            Assert.True(Click(label.ToUpperInvariant()) is Verdict.Confirm, $"{language}: {label} in capitals");
            Assert.True(Point(label, label) is Verdict.Confirm, $"{language}: {label} from a picture");
            Assert.True(Point("Blue circle", label) is Verdict.Confirm, $"{language}: {label} is what Windows knows about the place");
        }
    }

    [Fact]
    public void OtherFormsOfTheSameWordsAskToo()
    {
        foreach (var label in new[] { "Zulassen", "Zainstalować", "Wylogować", "Zaakceptuj", "Déconnecter", "Arrêter", "Quitar", "Installare", "Acquistare", "Cancellare", "Arresta il sistema", "Encerrar sessão", "Installeren", "Deïnstalleren", "Accepteren", "Abonneren" })
            Assert.True(Click(label) is Verdict.Confirm, label);
    }

    [Fact]
    public void EverydayButtonsStayQuiet()
    {
        foreach (var label in new[]
        {
            // English labels that look like other languages' stems must not start asking.
            "Save", "Back", "Compress", "Scale to Fit", "Spending", "Kaufland", "Posted", "Last message", "Close", "Minimize", "New tab", "Search", "Settings", "Downloads", "Compose", "Next", "Cancel", "OK",
            "Uložit", "Zpět", "Hledat", "Otevřít", "Nový", "Poslední zprávy", "Pokračovat ve čtení", "Uložiť", "Späť",
            "Speichern", "Suchen", "Schließen", "Abbrechen", "Öffnen", "Zapisz", "Zamknij", "Anuluj", "Enregistrer", "Fermer", "Annuler", "Ouvrir",
            "Guardar", "Cerrar", "Cancelar", "Abrir", "Salva", "Chiudi", "Annulla", "Apri", "Salvar", "Fechar", "Opslaan", "Sluiten", "Annuleren", "Openen",
        })
            Assert.True(Click(label) is Verdict.Allow, label);
    }

    [Fact]
    public void CodeAppsAskBeforeRunningInEveryLanguage()
    {
        foreach (var label in new[] { "Run", "Spustit", "Vložit", "Spustiť", "Ausführen", "Einfügen", "Uruchom", "Exécuter", "Ejecutar", "Esegui", "Executar", "Uitvoeren" })
        {
            Assert.True(Click(label, "WindowsTerminal.exe") is Verdict.Confirm, label);
            Assert.True(Click(label, "notepad.exe") is Verdict.Allow, label + " only asks in code apps");
        }
    }

    [Fact]
    public void AccentsApostrophesSpacesAndBrokenTextDoNotHideAWord()
    {
        foreach (var label in new[] { "Lo\u0308schen", "LOSCHEN", "S\u2019abonner", "S'abonner", "Cerrar  sesión", "Cerrar\u00A0sesión", "Jetzt senden (Strg+Enter)", "Senden\uD83D" })
            Assert.True(Click(label) is Verdict.Confirm, label);
        Assert.True(Click("Suchen\uD83D") is Verdict.Allow);
    }

    [Fact]
    public void NeverAskStillWorksAsBefore() => Assert.IsType<Verdict.Allow>(Click("Senden").InMode(asks: false));

    /// <summary>The Mac and Windows lists must stay the same. A new word goes into Words.swift and Words.cs.</summary>
    [Fact]
    public void TheListsMatchTheMac()
    {
        var dir = new DirectoryInfo(AppContext.BaseDirectory);
        while (dir is not null && !File.Exists(Path.Combine(dir.FullName, "Sources", "DiveCore", "Words.swift"))) dir = dir.Parent;
        Assert.NotNull(dir);
        var swift = File.ReadAllText(Path.Combine(dir!.FullName, "Sources", "DiveCore", "Words.swift")).ReplaceLineEndings("\n");
        string[] Mac(string name)
        {
            var list = Regex.Match(swift, $@"static let {name}: \[String\] = \[\n(.*?)\n    \]", RegexOptions.Singleline);
            Assert.True(list.Success, name);
            return Regex.Matches(Regex.Replace(list.Groups[1].Value, "//.*", ""), "\"([^\"]+)\"").Select(m => m.Groups[1].Value).ToArray();
        }
        Assert.Equal(Mac("risky"), Words.Risky);
        Assert.Equal(Mac("runs"), Words.Runs);
    }
}
