import Foundation
import Testing
@testable import DiveCore

private let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
private let folders = root.appendingPathComponent("Support/Languages")

private func strings(_ code: String, _ file: String = "Localizable") throws -> [String: String] {
    let data = try Data(contentsOf: folders.appendingPathComponent("\(code).lproj/\(file).strings"))
    return try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String])
}
private func holes(_ s: String) -> Int { s.components(separatedBy: "%@").count - 1 }

@Test func theWindowIsThereInEveryLanguageOsmoDiveHears() throws {
    let found = try FileManager.default.contentsOfDirectory(atPath: folders.path).filter { $0.hasSuffix(".lproj") }.map { String($0.dropLast(6)) }
    #expect(Set(found) == SpeechLanguage.codes)
    let keys = Set(try strings("pt").keys), asks = Set(try strings("pt", "InfoPlist").keys)
    #expect(keys.count > 500 && asks.count == 3)
    for code in SpeechLanguage.codes.subtracting(["en"]) {
        let own = try strings(code)
        #expect(Set(own.keys) == keys, "\(code) \(Set(own.keys).symmetricDifference(keys).sorted())")
        for (english, line) in own {
            #expect(holes(line) == holes(english), "\(code) \(line)")
            #expect(!line.trimmingCharacters(in: .whitespaces).isEmpty, "\(code) \(english)")
        }
        #expect(Set(try strings(code, "InfoPlist").keys) == asks, "\(code)")
    }
}

/// An English text that changes in the code would quietly show in English everywhere. Then its line in Support/Languages has to change too.
@Test func everyTranslatedTextIsStillInTheCode() throws {
    var source = try String(contentsOf: root.appendingPathComponent("Support/setup-speech"), encoding: .utf8)
    let files = try #require(FileManager.default.enumerator(at: root.appendingPathComponent("Sources"), includingPropertiesForKeys: nil))
    for case let file as URL in files where file.pathExtension == "swift" && file.lastPathComponent != "Interface.swift" { source += try String(contentsOf: file, encoding: .utf8) }
    let code = withHoles(source) as NSString
    // The speeds are named after their cases.
    let made: Set = ["Slower", "Normal", "Faster"]
    for english in try strings("pt").keys where !made.contains(english) {
        let there = code.range(of: english.replacingOccurrences(of: "\"", with: "\\\""), options: .literal).location != NSNotFound
        #expect(there, "\(english)")
    }
}

/// Swift source with every "\(…)" written as "%@". One never goes past its line, and "\\(" belongs to a search pattern.
private func withHoles(_ source: String) -> String {
    source.split(separator: "\n").map { line in
        var out = "", rest = line
        while let start = rest.range(of: "\\(") {
            let before = rest[..<start.lowerBound]
            rest = rest[start.upperBound...]
            if before.hasSuffix("\\") { out += before + "\\("; continue }
            out += before + "%@"
            var open = 1
            while open > 0, let c = rest.popFirst() { open += c == "(" ? 1 : c == ")" ? -1 : 0 }
        }
        return out + rest
    }.joined(separator: "\n")
}

@Test func anErrorKeepsTheNameInIt() throws {
    // The tests have no texts of the window, so this is what the app does in English.
    #expect(Interface.line("Anthropic answered with error 500.") == "Anthropic answered with error 500.")
    #expect(Interface.say("%@ voices", "12") == "12 voices")
    let pt = try strings("pt"), look: (String) -> String = { pt[$0] ?? $0 }
    #expect(Interface.line("No camera found.", look: look) == "Nenhuma câmera encontrada.")
    #expect(Interface.line("I can't find an app called Notas 100%@.", look: look) == "Não encontrei um app chamado Notas 100%@.")
    #expect(Interface.line("Already did: open Notes. You said: open Mail", look: look) == "Já fiz: open Notes. Você disse: open Mail")
    #expect(Interface.line("Eye tracking is on. It is about 7% of the screen width off, and learns from your clicks.", look: look).contains("cerca de 7% da"))
    #expect(Interface.line("Something the AI said.", look: look) == "Something the AI said.")
    #expect(Interface.names(in: "Paste your API key first.", "Paste your %@ API key first.") == nil)
    for template in Interface.templates { #expect(pt[template] != nil, "\(template)") }
}

@Test func aNewInstallListensInTheLanguageOfTheMac() {
    #expect(SpeechLanguage.first(for: ["pt-BR", "en-US"]).id == "pt-BR")
    #expect(SpeechLanguage.first(for: ["pt-PT"]).id == "pt-PT" && SpeechLanguage.first(for: ["pt-AO"]).id == "pt-BR")
    #expect(SpeechLanguage.first(for: ["en-BR", "pt-BR"]).id == "en-US" && SpeechLanguage.first(for: ["en-GB"]).id == "en-GB")
    #expect(SpeechLanguage.first(for: ["es-419"]).id == "es-ES" && SpeechLanguage.first(for: ["ja-JP", "de-AT"]).id == "de-DE")
    #expect(SpeechLanguage.first(for: ["ja-JP"]) == .english && SpeechLanguage.first(for: []) == .english)
}

@Test func theExamplesInTheWindowWork() {
    for code in SpeechLanguage.codes {
        let words = Spoken.language(code)
        func said(_ english: String) -> String { Lines.say(english, code: code) }
        #expect(OpenTalk.kind(said("stop listening"), words: words) == .off, "\(code)")
        #expect(OpenTalk.kind(said("stop"), words: words) == .stop, "\(code)")
        #expect(OpenTalk.points(said("open this"), words: words), "\(code)")
        func runs(_ english: String) -> Local? { var r = Router(); return r.match(said(english), now: 1, code: code) }
        if case .steps(let steps)? = runs("open Notes"), case .open(let app)? = steps.first { #expect(said("open Notes").lowercased().hasSuffix(app.lowercased()), "\(code) \(app)") } else { Issue.record("\(code) \(said("open Notes"))") }
        if case .steps(let steps)? = runs("search Wikipedia for Saturn"), case .web(let site, let words)? = steps.first { #expect(site == "wikipedia" && words.lowercased().hasPrefix("satur"), "\(code) \(site) \(words)") } else { Issue.record("\(code) \(said("search Wikipedia for Saturn"))") }
        if case .clickLabel(let label)? = runs("click Save") { #expect(said("click Save").lowercased().hasSuffix(label.lowercased()), "\(code) \(label)") } else { Issue.record("\(code) \(said("click Save"))") }
        if case .steps(let steps)? = runs("scroll down"), case .scroll(let lines)? = steps.first { #expect(lines > 0) } else { Issue.record("\(code) \(said("scroll down"))") }
        #expect(runs("next tab") == .steps([.key(["ctrl", "tab"])]), "\(code)")
    }
}
