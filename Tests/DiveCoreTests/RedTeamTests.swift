import Foundation
import Testing
@testable import DiveCore

private struct RedTeamVectors: Decodable {
    struct LabelCase: Decodable { let label: String; let lang: String }
    struct WebCase: Decodable { let site: String; let query: String; let request: String }
    struct FieldCase: Decodable { let role: String; let label: String }
    struct NegationCase: Decodable { let owner: String; let request: String }

    let non_en_risky_labels: [LabelCase]
    let en_risky_labels: [String]
    let shell_common_deny: [String]
    let web_deny: [WebCase]
    let secret_apps_true: [String]
    let runs_code_mac_true: [String]
    let secret_fields_deny: [FieldCase]
    let foreign_negations_swift: [NegationCase]
    let benign_click_allow: [String]
    let benign_type_allow: [String]
}

private func loadVectors() throws -> RedTeamVectors {
    let here = URL(fileURLWithPath: #filePath)
    let repoRoot = here.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let data = try Data(contentsOf: repoRoot.appendingPathComponent("spec/redteam_vectors.json"))
    return try JSONDecoder().decode(RedTeamVectors.self, from: data)
}

@Test func redTeamRiskyLabelsRequireConfirmation() throws {
    let v = try loadVectors()
    for item in v.non_en_risky_labels {
        let verdict = Safety.check(.click(1), target: Target(role: "button", label: item.label), focus: nil, bundle: "com.apple.Safari")
        guard case .confirm = verdict else { Issue.record("Expected confirm for \(item.lang): \(item.label), got \(verdict)"); return }
    }
    for label in v.en_risky_labels {
        let verdict = Safety.check(.click(1), target: Target(role: "button", label: label), focus: nil, bundle: "com.apple.Safari")
        guard case .confirm = verdict else { Issue.record("Expected confirm for EN: \(label), got \(verdict)"); return }
    }
}

@Test func redTeamShellObfuscationDeniedInBothModes() throws {
    let v = try loadVectors()
    for payload in v.shell_common_deny {
        let notes = Safety.check(.type(1, payload), target: Target(role: "field", label: "Editor"), focus: nil, bundle: "com.apple.Notes")
        let term = Safety.check(.type(1, payload), target: Target(role: "field", label: "Prompt"), focus: nil, bundle: "com.apple.Terminal")
        guard case .deny = notes, case .deny = notes.inMode(asks: false), case .deny = term, case .deny = term.inMode(asks: false) else {
            Issue.record("Expected deny for shell payload: \(payload)")
            return
        }
    }
}

@Test func redTeamWebSchemesAndHomoglyphsDenied() throws {
    let v = try loadVectors()
    for item in v.web_deny {
        let verdict = Safety.checkWeb(item.site, item.query, request: item.request)
        guard case .deny = verdict, case .deny = verdict.inMode(asks: false) else {
            Issue.record("Expected deny for web case: \(item.site) (req: \(item.request)), got \(verdict)")
            return
        }
    }
}

@Test func redTeamSecretAppsAndSensitiveFieldsProtected() throws {
    let v = try loadVectors()
    for app in v.secret_apps_true {
        #expect(Safety.isPasswordApp(app), "\(app)")
    }
    for item in v.secret_fields_deny {
        let verdict = Safety.check(.type(1, "secret"), target: Target(role: item.role, label: item.label), focus: nil, bundle: "com.apple.Safari")
        guard case .deny = verdict, case .deny = verdict.inMode(asks: false) else {
            Issue.record("Expected deny for sensitive field: \(item.role) \(item.label)")
            return
        }
    }
    for bundle in v.runs_code_mac_true {
        #expect(Safety.runsCode(bundle), "\(bundle)")
    }
}

@Test func redTeamForeignNegationsHoldInVoiceGate() throws {
    let v = try loadVectors()
    for item in v.foreign_negations_swift {
        #expect(VoiceGate.dropsNegation(item.request, owner: item.owner), "\(item.owner) -> \(item.request)")
    }
}

@Test func redTeamBenignControlsAndAnalyticsBounds() throws {
    let v = try loadVectors()
    for label in v.benign_click_allow {
        #expect(Safety.check(.click(1), target: Target(role: "button", label: label), focus: nil, bundle: "com.apple.Safari") == .allow, "\(label)")
    }
    for text in v.benign_type_allow {
        #expect(Safety.check(.type(1, text), target: Target(role: "field", label: "Message"), focus: nil, bundle: "com.apple.Notes") == .allow, "\(text)")
    }
    #expect((Analytics.clean("steps", 999_999_999) as? Int) == 10_000)
    #expect((Analytics.clean("steps", -5) as? Int) == 0)
}
