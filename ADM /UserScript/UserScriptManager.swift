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
    /// Media-source playback started/stopped: browser rebuilds its scripts WITHOUT reloading the page.
    static let userScriptsSuspensionChanged = Notification.Name("userScriptsSuspensionChanged")
}

@MainActor
@Observable
final class UserScriptManager {
    static let shared = UserScriptManager()

    private(set) var scripts: [UserScript] = []
    /// True while a media source is playing: no userscript is injected (not persisted, saved toggles untouched).
    private(set) var mediaSuspended = false

    func setMediaSuspended(_ on: Bool) {
        guard mediaSuspended != on else { return }
        mediaSuspended = on
        NotificationCenter.default.post(name: .userScriptsSuspensionChanged, object: nil)
    }
    @ObservationIgnored private let storageKey = "SavedUserScripts"

    private init() { load() }

    func script(id: UUID) -> UserScript? { scripts.first { $0.id == id } }

    func add(name: String, code: String, atStart: Bool = false,
             sourceURL: URL? = nil, requireCode: String? = nil) {
        scripts.append(UserScript(name: name, code: code,
                                  injectionTime: atStart ? .atDocumentStart : .atDocumentEnd,
                                  sourceURL: sourceURL?.absoluteString, requireCode: requireCode,
                                  installedAt: Date()))
        commit()
    }

    /// Installs a fetched script. A script with the same @name + @namespace is updated in place
    /// (keeps its on/off switch and stored values) instead of being added twice.
    func install(_ pending: PendingUserScript) {
        if let existing = scripts.first(where: { Self.sameScript($0, pending.metadata) }) {
            replace(existing.id, with: pending)
        } else {
            add(name: pending.metadata.name, code: pending.code, atStart: pending.atStart,
                sourceURL: pending.sourceURL, requireCode: pending.requireCode)
        }
    }

    /// New code from an update / reinstall. Keeps id (= stored values), enabled state and the
    /// person's Run At choice unless the new header sets @run-at itself.
    func replace(_ id: UUID, with pending: PendingUserScript) {
        guard let i = scripts.firstIndex(where: { $0.id == id }) else { return }
        scripts[i].code = pending.code
        scripts[i].name = pending.metadata.name
        scripts[i].requireCode = pending.requireCode
        scripts[i].sourceURL = pending.sourceURL.absoluteString
        if pending.metadata.runAt != nil {
            scripts[i].injectionTime = pending.atStart ? .atDocumentStart : .atDocumentEnd
        }
        scripts[i].updatedAt = Date()
        commit()
    }

    func existing(for meta: GreasyForkScriptMetadata) -> UserScript? {
        scripts.first { Self.sameScript($0, meta) }
    }

    private static func sameScript(_ s: UserScript, _ meta: GreasyForkScriptMetadata) -> Bool {
        let m = GreasyForkScriptMetadata.parse(from: s.code, fallbackName: s.name)
        return m.name.caseInsensitiveCompare(meta.name) == .orderedSame
            && (m.namespace ?? "") == (meta.namespace ?? "")
    }

    func update(_ script: UserScript) {
        guard let index = scripts.firstIndex(where: { $0.id == script.id }) else { return }
        scripts[index] = script
        commit()
    }

    func delete(id: UUID) {
        scripts.removeAll { $0.id == id }
        UserScriptValueStore.shared.clear(id)   // its GM_setValue data goes with it
        commit()
    }

    func setEnabled(id: UUID, _ isEnabled: Bool) {
        guard let index = scripts.firstIndex(where: { $0.id == id }) else { return }
        scripts[index].enabled = isEnabled
        commit()
    }

    func injectScripts(into controller: WKUserContentController) {
        guard !mediaSuspended else { return }
        for script in scripts where script.enabled {
            let time: WKUserScriptInjectionTime = script.injectionTime == .atDocumentStart ? .atDocumentStart : .atDocumentEnd
            let meta = GreasyForkScriptMetadata.parse(from: script.code, fallbackName: script.name)
            // @require libraries first, in the same scope as the script (they define its globals).
            var body = script.code
            if let libs = script.requireCode, !libs.isEmpty { body = libs + "\n;\n" + body }

            // GM scripts: own content world + GM API (UserScriptGM.swift). `@grant none`: page world, as before.
            let sandboxed = UserScriptGM.needsSandbox(meta, code: script.code)
            if sandboxed { body = UserScriptGM.wrap(body, script: script, meta: meta) }

            controller.addUserScript(WKUserScript(source: Self.guarded(body, meta: meta),
                                                  injectionTime: time,
                                                  forMainFrameOnly: meta.noFrames,
                                                  in: sandboxed ? UserScriptGM.world : .page))
        }
    }

    /// Runs the script only where its header says so (previously every script ran on every page and
    /// every iframe, which can break media players, embeds and ad frames). No @match/@include = everywhere.
    private static func guarded(_ code: String, meta: GreasyForkScriptMetadata) -> String {
        let allow = meta.matches + meta.includes
        guard !allow.isEmpty || !meta.excludes.isEmpty else { return code }
        func json(_ a: [String]) -> String {
            (try? JSONSerialization.data(withJSONObject: a)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        }
        // Raw string (#"""): backslashes below are literal JavaScript, no Swift escaping.
        let template = #"""
        (function(){
          var A = __ALLOW__, X = __EXCLUDE__;
          function rx(p){
            if (p.length > 2 && p[0] === '/' && p[p.length-1] === '/') { try { return [new RegExp(p.slice(1,-1))]; } catch(e) { return []; } }
            if (p === '<all_urls>') return [/^https?:\/\//];
            var alts = [p];
            if (p.indexOf('://*.') > -1) alts.push(p.replace('://*.', '://'));
            return alts.map(function(a){
              var s = a.replace(/[.+?^${}()|[\]\\]/g, '\\$&').replace(/\*/g, '.*');
              s = s.replace(/^\.\*:/, 'https?:');
              return new RegExp('^' + s + '$');
            });
          }
          function hit(list){ var u = location.href; return list.some(function(p){ return rx(p).some(function(r){ return r.test(u); }); }); }
          if (A.length && !hit(A)) return;
          if (X.length && hit(X)) return;
          (function(){
        __CODE__
          })();
        })();
        """#
        return template
            .replacingOccurrences(of: "__ALLOW__", with: json(allow))
            .replacingOccurrences(of: "__EXCLUDE__", with: json(meta.excludes))
            .replacingOccurrences(of: "__CODE__", with: code)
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
