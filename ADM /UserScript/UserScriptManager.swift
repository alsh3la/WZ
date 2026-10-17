//
//  UserScriptManager.swift
//  Grim
//
//  Stores userscripts and injects the enabled ones into a web view.
//  Posts `.userScriptsDidChange` after every change so the browser can
//  rebuild its injected scripts and reload the page.
//

import Foundation
import Observation
import WebKit

extension Notification.Name {
    static let userScriptsDidChange = Notification.Name("userScriptsDidChange")
}

@MainActor
@Observable
final class UserScriptManager {
    static let shared = UserScriptManager()

    private(set) var scripts: [UserScript] = []
    @ObservationIgnored private let storageKey = "SavedUserScripts"

    private init() { load() }

    func script(id: UUID) -> UserScript? { scripts.first { $0.id == id } }

    func add(name: String, code: String, atStart: Bool = false) {
        scripts.append(UserScript(name: name, code: code,
                                  injectionTime: atStart ? .atDocumentStart : .atDocumentEnd))
        commit()
    }

    func update(_ script: UserScript) {
        guard let index = scripts.firstIndex(where: { $0.id == script.id }) else { return }
        scripts[index] = script
        commit()
    }

    func delete(id: UUID) {
        scripts.removeAll { $0.id == id }
        commit()
    }

    func setEnabled(id: UUID, _ isEnabled: Bool) {
        guard let index = scripts.firstIndex(where: { $0.id == id }) else { return }
        scripts[index].enabled = isEnabled
        commit()
    }

    func injectScripts(into controller: WKUserContentController) {
        for script in scripts where script.enabled {
            let time: WKUserScriptInjectionTime = script.injectionTime == .atDocumentStart ? .atDocumentStart : .atDocumentEnd
            controller.addUserScript(WKUserScript(source: script.code, injectionTime: time, forMainFrameOnly: false))
        }
    }

    private func commit() {
        if let data = try? JSONEncoder().encode(scripts) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
        NotificationCenter.default.post(name: .userScriptsDidChange, object: nil)
    }

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let loaded = try? JSONDecoder().decode([UserScript].self, from: data) else { return }
        scripts = loaded
    }
}
