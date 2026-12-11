//
//  UserScriptGM.swift
//  Grim
//
//  Tampermonkey-style GM API for userscripts.
//
//  Scripts that declare `@grant` (anything but `none`), or use GM_* without declaring it,
//  run in their own content world ("GrimUserScripts"): they share the page's DOM but not its
//  JavaScript globals, and only they can reach the native bridge (a website can't call it).
//  `@grant none` scripts keep running in the page world, exactly as before.
//
//  Supported:  GM_getValue · GM_setValue · GM_deleteValue · GM_listValues
//              GM_addValueChangeListener · GM_removeValueChangeListener
//              GM_registerMenuCommand · GM_unregisterMenuCommand   (browser "…" menu → Script Commands)
//              GM_addStyle · GM_setClipboard · GM_notification
//              GM_openInTab (foreground, or background with `true` / {active:false}; {incognito}; close/onclose)
//              GM_xmlhttpRequest (cross-origin, via URLSession, up to 25 MB) · GM_info · GM.* promise versions
//              GM_download (http/https → the app's download engine; blob:/data:/Blob → WebKit's own save)
//              unsafeWindow (= the script's own window; page globals are not reachable from the sandbox)
//
//  - UserScriptValueStore   per-script values (persisted), snapshot baked into each injection
//  - UserScriptGM           builds the GM wrapper around a script
//  - UserScriptGMBridge     WKScriptMessageHandler: values, cross-frame change events, menu, xhr, tabs, downloads
//  - UserScriptUpdater      @updateURL / @downloadURL version check and update
//

import SwiftUI
import UIKit
import WebKit
import Combine

extension Notification.Name {
    /// A script stored a value: the browser rebuilds its injected scripts (no reload) so the next
    /// page load starts from the new values.
    static let userScriptValuesChanged = Notification.Name("userScriptValuesChanged")
}

// MARK: - Values

@MainActor
final class UserScriptValueStore {
    static let shared = UserScriptValueStore()

    /// script id → key → JSON text of the value
    private var values: [String: [String: String]] = [:]
    private let storageKey = "UserScriptValues.v1"
    private var notifyTask: Task<Void, Never>?

    private init() {
        if let data = UserDefaults.standard.data(forKey: storageKey),
           let v = try? JSONDecoder().decode([String: [String: String]].self, from: data) {
            values = v
        }
    }

    func snapshot(_ id: UUID) -> [String: String] { values[id.uuidString] ?? [:] }

    func count(_ id: UUID) -> Int { values[id.uuidString]?.count ?? 0 }

    /// `json == nil` deletes the key.
    func set(scriptID: String, key: String, json: String?) {
        var v = values[scriptID] ?? [:]
        if let json { v[key] = json } else { v.removeValue(forKey: key) }
        values[scriptID] = v.isEmpty ? nil : v
        save()
        notifyTask?.cancel()
        notifyTask = Task {
            try? await Task.sleep(for: .milliseconds(600))   // a burst of writes = one rebuild
            guard !Task.isCancelled else { return }
            NotificationCenter.default.post(name: .userScriptValuesChanged, object: nil)
        }
    }

    func clear(_ id: UUID) {
        guard values.removeValue(forKey: id.uuidString) != nil else { return }
        save()
        NotificationCenter.default.post(name: .userScriptValuesChanged, object: nil)
    }

    private func save() {
        if let data = try? JSONEncoder().encode(values) { UserDefaults.standard.set(data, forKey: storageKey) }
    }
}

// MARK: - Wrapper

@MainActor
enum UserScriptGM {
    static let handlerName = "grimGM"
    /// Isolated world for GM scripts. `world(name:)` returns the same world for the same name.
    static let world = WKContentWorld.world(name: "GrimUserScripts")

    /// GM scripts get the sandbox; `@grant none` (or no grants and no GM_ calls) stays in the page.
    static func needsSandbox(_ meta: GreasyForkScriptMetadata, code: String) -> Bool {
        let grants = meta.grants.map { $0.lowercased() }
        if grants.contains("none") { return false }
        if !grants.isEmpty { return true }
        return code.contains("GM_") || code.contains("GM.")
    }

    static func json(_ value: Any) -> String {
        guard JSONSerialization.isValidJSONObject([value]),
              let data = try? JSONSerialization.data(withJSONObject: [value]),
              var s = String(data: data, encoding: .utf8) else { return "null" }
        s.removeFirst(); s.removeLast()   // strip the [ ] wrapper
        return s
    }

    static func wrap(_ code: String, script: UserScript, meta: GreasyForkScriptMetadata) -> String {
        let info: [String: Any] = [
            "scriptHandler": "Grim",
            "version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0",
            "script": [
                "name": meta.name,
                "namespace": meta.namespace ?? "",
                "version": meta.version ?? "",
                "description": meta.description ?? "",
                "author": meta.author ?? "",
                "grant": meta.grants,
                "matches": meta.matches,
                "includes": meta.includes,
                "excludes": meta.excludes,
                "run-at": meta.runAt ?? "document-end",
            ],
        ]
        return template
            .replacingOccurrences(of: "__ID__", with: json(script.id.uuidString))
            .replacingOccurrences(of: "__NAME__", with: json(script.name))
            .replacingOccurrences(of: "__SNAPSHOT__", with: json(UserScriptValueStore.shared.snapshot(script.id)))
            .replacingOccurrences(of: "__INFO__", with: json(info))
            .replacingOccurrences(of: "__CODE__", with: code)          // last: code may contain anything
    }

    // Raw string: everything below is literal JavaScript.
    private static let template = #"""
    (function () {
      var R = window.__grimGM;
      if (!R) {
        R = window.__grimGM = { listeners: {}, menus: {}, xhr: {}, dl: {}, tabs: {}, vals: {}, seq: 0 };
        R.post = function (m) { try { window.webkit.messageHandlers.grimGM.postMessage(m); } catch (e) {} };
        R.parse = function (s) { if (s === undefined || s === null) return undefined; try { return JSON.parse(s); } catch (e) { return undefined; } };
        R.fire = function (id, key, oldJSON, newJSON, remote) {
          var ls = R.listeners[id] || {};
          Object.keys(ls).forEach(function (lid) {
            var l = ls[lid];
            if (l.key !== key) return;
            try { l.fn(key, R.parse(oldJSON), R.parse(newJSON), remote); } catch (e) { console.error(e); }
          });
        };
        // Native → every frame: a value changed somewhere (the frame that wrote it already has it).
        R.changed = function (id, key, newJSON, remote) {
          var store = R.vals[id];
          if (!store) return;
          var had = Object.prototype.hasOwnProperty.call(store, key);
          var oldJSON = had ? store[key] : undefined;
          if (newJSON === null ? !had : oldJSON === newJSON) return;
          if (newJSON === null) delete store[key]; else store[key] = newJSON;
          R.fire(id, key, oldJSON, newJSON, remote);
        };
        R.run = function (cmd) { var fn = R.menus[cmd]; if (fn) { try { fn(); } catch (e) { console.error(e); } } };
        R.xhrDone = function (rid, r) {
          var d = R.xhr[rid];
          if (!d) return;
          delete R.xhr[rid];
          if (r.error) {
            var err = { error: r.error, status: 0, finalUrl: r.finalUrl || d.url, readyState: 4 };
            var cb = r.timeout ? (d.ontimeout || d.onerror) : d.onerror;
            try { if (cb) cb(err); if (d.onloadend) d.onloadend(err); } catch (e) { console.error(e); }
            return;
          }
          var resp = { status: r.status, statusText: r.statusText || '', responseHeaders: r.headers || '',
                       finalUrl: r.finalUrl, readyState: 4, responseText: r.text || '' };
          if (r.b64 != null) {
            var bin = atob(r.b64), arr = new Uint8Array(bin.length);
            for (var i = 0; i < bin.length; i++) arr[i] = bin.charCodeAt(i);
            resp.response = d.responseType === 'blob' ? new Blob([arr]) : arr.buffer;
          } else if (d.responseType === 'json') {
            try { resp.response = JSON.parse(resp.responseText); } catch (e) { resp.response = null; }
          } else {
            resp.response = resp.responseText;
          }
          try {
            if (d.onreadystatechange) d.onreadystatechange(resp);
            if (d.onload) d.onload(resp);
            if (d.onloadend) d.onloadend(resp);
          } catch (e) { console.error(e); }
        };
        // Native → frame: GM_download progress / finished / failed.
        R.dlEvent = function (rid, kind, info) {
          var d = R.dl[rid];
          if (!d) return;
          if (kind !== 'progress') delete R.dl[rid];
          var cb = kind === 'load' ? d.onload : kind === 'progress' ? d.onprogress : d.onerror;
          try { if (cb) cb(info || {}); } catch (e) { console.error(e); }
        };
        // Native → frame: a tab opened by GM_openInTab was closed.
        R.tabClosed = function (rid) {
          var h = R.tabs[rid];
          if (!h) return;
          delete R.tabs[rid];
          h.closed = true;
          try { if (typeof h.onclose === 'function') h.onclose(); } catch (e) { console.error(e); }
        };
        R.post({ t: 'hello' });
      }

      var ID = __ID__, NAME = __NAME__;
      if (!R.vals[ID]) R.vals[ID] = __SNAPSHOT__;
      var V = R.vals[ID];
      function has(k) { return Object.prototype.hasOwnProperty.call(V, k); }

      function GM_getValue(k, d) { k = String(k); return has(k) ? R.parse(V[k]) : d; }
      function GM_setValue(k, v) {
        k = String(k);
        var n = JSON.stringify(v === undefined ? null : v), o = has(k) ? V[k] : undefined;
        V[k] = n;
        R.post({ t: 'set', id: ID, key: k, value: n });
        if (o !== n) R.fire(ID, k, o, n, false);
      }
      function GM_deleteValue(k) {
        k = String(k);
        if (!has(k)) return;
        var o = V[k];
        delete V[k];
        R.post({ t: 'set', id: ID, key: k, value: null });
        R.fire(ID, k, o, null, false);
      }
      function GM_listValues() { return Object.keys(V); }
      function GM_addValueChangeListener(k, fn) {
        var lid = ++R.seq;
        (R.listeners[ID] = R.listeners[ID] || {})[lid] = { key: String(k), fn: fn };
        return lid;
      }
      function GM_removeValueChangeListener(lid) { if (R.listeners[ID]) delete R.listeners[ID][lid]; }
      function GM_registerMenuCommand(name, fn, opts) {
        var key = (opts && typeof opts === 'object' && opts.id) ? opts.id : name;
        var cmd = ID + ':' + key;
        R.menus[cmd] = fn;
        R.post({ t: 'menu', cmd: cmd, name: String(name), script: NAME });
        return cmd;
      }
      function GM_unregisterMenuCommand(cmd) { delete R.menus[cmd]; R.post({ t: 'unmenu', cmd: String(cmd) }); }
      function GM_addStyle(css) {
        var s = document.createElement('style');
        s.textContent = css;
        (document.head || document.documentElement).appendChild(s);
        return s;
      }
      // GM_openInTab(url, loadInBackground) or GM_openInTab(url, { active, incognito }).
      function GM_openInTab(url, opts) {
        var o = (opts && typeof opts === 'object') ? opts : { active: !opts };
        var active = o.active === undefined ? true : !!o.active;
        var abs = String(url);
        try { abs = String(new URL(abs, location.href)); } catch (e) {}
        var rid = ++R.seq;
        var h = { closed: false, onclose: null,
                  close: function () { if (!h.closed) R.post({ t: 'tabclose', rid: rid }); } };
        if (!active) R.tabs[rid] = h;
        R.post({ t: 'tab', rid: rid, url: abs, active: active, incognito: !!o.incognito });
        return h;
      }
      function GM_setClipboard(text) { R.post({ t: 'clip', text: String(text) }); }
      function GM_notification(d, title) {
        var o = (d && typeof d === 'object') ? d : { text: d, title: title };
        R.post({ t: 'notify', text: String(o.text || ''), title: String(o.title || '') });
      }
      function GM_xmlhttpRequest(d) {
        var rid = ++R.seq;
        R.xhr[rid] = d;
        R.post({ t: 'xhr', rid: rid, id: ID, method: String(d.method || 'GET'), url: String(new URL(d.url, location.href)),
                 headers: d.headers || {}, data: d.data == null ? null : String(d.data),
                 timeout: d.timeout || 0, binary: d.responseType === 'arraybuffer' || d.responseType === 'blob' });
        return { abort: function () { delete R.xhr[rid]; if (d.onabort) d.onabort({}); } };
      }
      function GM_download(a, n) {
        var d = (a && typeof a === 'object' && !(a instanceof Blob)) ? Object.assign({}, a) : { url: a, name: n };
        var src = d.url, made = null;
        if (src instanceof Blob) { made = URL.createObjectURL(src); src = made; }
        src = String(src || '');
        var name = d.name ? String(d.name).split(/[\\/]/).pop() : '';
        function later(fn, arg) { setTimeout(function () { try { if (fn) fn(arg || {}); } catch (e) { console.error(e); } }, 0); }
        var none = { abort: function () {} };
        if (/^(blob|data):/i.test(src)) {
          // Made inside the page: only WebKit can read it, so save it the way a download link would.
          try {
            var link = document.createElement('a');
            link.href = src; link.download = name || 'download'; link.style.display = 'none';
            (document.body || document.documentElement).appendChild(link);
            link.click();
            link.remove();
            if (made) setTimeout(function () { URL.revokeObjectURL(made); }, 60000);
            later(d.onload);
          } catch (e) { later(d.onerror, { error: 'not_succeeded', details: String(e) }); }
          return none;
        }
        var abs = '';
        try { abs = String(new URL(src, location.href)); } catch (e) {}
        if (!/^https?:/i.test(abs)) {
          later(d.onerror, { error: 'not_permitted', details: 'Only http(s), blob: and data: URLs can be downloaded' });
          return none;
        }
        var rid = ++R.seq;
        R.dl[rid] = d;
        R.post({ t: 'download', rid: rid, url: abs, name: name, headers: d.headers || {} });
        return { abort: function () {
          if (!R.dl[rid]) return;
          delete R.dl[rid];
          R.post({ t: 'dlabort', rid: rid });
          if (d.onabort) d.onabort({});
        } };
      }
      var GM_info = __INFO__;
      var GM = {
        info: GM_info,
        getValue: function (k, d) { return Promise.resolve(GM_getValue(k, d)); },
        setValue: function (k, v) { GM_setValue(k, v); return Promise.resolve(); },
        deleteValue: function (k) { GM_deleteValue(k); return Promise.resolve(); },
        listValues: function () { return Promise.resolve(GM_listValues()); },
        addStyle: function (css) { return Promise.resolve(GM_addStyle(css)); },
        openInTab: function (u, o) { return Promise.resolve(GM_openInTab(u, o)); },
        setClipboard: function (t) { GM_setClipboard(t); return Promise.resolve(); },
        notification: function (d, t) { GM_notification(d, t); return Promise.resolve(); },
        registerMenuCommand: function (n, f, o) { return Promise.resolve(GM_registerMenuCommand(n, f, o)); },
        download: function (a, n) {
          var d = (a && typeof a === 'object' && !(a instanceof Blob)) ? a : { url: a, name: n };
          return new Promise(function (resolve, reject) {
            var o = Object.assign({}, d);
            o.onload = function (r) { if (d.onload) d.onload(r); resolve(r); };
            o.onerror = function (e) { if (d.onerror) d.onerror(e); reject(e); };
            GM_download(o);
          });
        },
        xmlHttpRequest: function (d) {
          return new Promise(function (resolve, reject) {
            var o = Object.assign({}, d);
            o.onload = function (r) { if (d.onload) d.onload(r); resolve(r); };
            o.onerror = function (e) { if (d.onerror) d.onerror(e); reject(e); };
            o.ontimeout = function (e) { if (d.ontimeout) d.ontimeout(e); reject(e); };
            GM_xmlhttpRequest(o);
          });
        }
      };
      var unsafeWindow = window;

      (function () {
    __CODE__
      })();
    })();
    """#
}

// MARK: - Menu commands

struct UserScriptCommand: Identifiable {
    let id: String          // "<script id>:<name>"
    let name: String
    let scriptName: String
    let frame: WKFrameInfo
}

// MARK: - Native bridge (one per browser web view)

@MainActor
final class UserScriptGMBridge: NSObject, WKScriptMessageHandler {
    weak var webView: WKWebView?
    weak var viewModel: BrowserViewModel?
    /// Frames that run GM scripts, for broadcasting value changes. Reset on every main-frame load.
    private var frames: [WKFrameInfo] = []
    /// Background tabs opened by GM_openInTab, for close() / onclose. Keyed like `watches`.
    private var openedTabs: [String: (id: BrowserTab.ID, rid: Int, frame: WKFrameInfo)] = [:]
    private var tabsSub: AnyCancellable?
    /// GM_download calls being followed, keyed by frame URL + request id.
    private var watches: [String: DownloadWatch] = [:]

    private final class DownloadWatch {
        let url: URL
        var task: Task<Void, Never>?
        weak var download: MultipartDownload?
        init(url: URL) { self.url = url }
    }

    /// Largest GM_xmlhttpRequest body handed to the page (it travels as base64 / text).
    private static let xhrLimit = 25_000_000

    private static let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 30
        return URLSession(configuration: c)
    }()

    init(webView: WKWebView, viewModel: BrowserViewModel) {
        self.webView = webView
        self.viewModel = viewModel
        super.init()
    }

    /// Registers the handler in the GM world only (pages can't see it).
    func install(into controller: WKUserContentController) {
        controller.removeScriptMessageHandler(forName: UserScriptGM.handlerName, contentWorld: UserScriptGM.world)
        controller.add(self, contentWorld: UserScriptGM.world, name: UserScriptGM.handlerName)
    }

    static func uninstall(from controller: WKUserContentController) {
        controller.removeScriptMessageHandler(forName: UserScriptGM.handlerName, contentWorld: UserScriptGM.world)
    }

    /// "…" menu → Script Commands.
    func run(_ command: UserScriptCommand) {
        evaluate("window.__grimGM && window.__grimGM.run(\(UserScriptGM.json(command.id)))", in: command.frame)
    }

    /// A new page is loading: its commands start over.
    func pageWillLoad() {
        frames.removeAll()
        // The files keep downloading; only the old page's callbacks stop.
        for w in watches.values { w.task?.cancel() }
        watches.removeAll()
        openedTabs.removeAll()
        viewModel?.userScriptCommands = []
    }

    // WebKit delivers script messages on the main thread.
    nonisolated func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        MainActor.assumeIsolated { self.handle(message) }
    }

    private func handle(_ message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let type = body["t"] as? String else { return }
        let frame = message.frameInfo

        switch type {
        case "hello":
            if frame.isMainFrame { frames.removeAll() }
            if frames.count < 40 { frames.append(frame) }

        case "set":
            guard let id = body["id"] as? String, let key = body["key"] as? String else { return }
            let value = body["value"] as? String         // nil (NSNull) = deleted
            UserScriptValueStore.shared.set(scriptID: id, key: key, json: value)
            let js = "window.__grimGM && window.__grimGM.changed(\(UserScriptGM.json(id)), \(UserScriptGM.json(key)), \(value.map { UserScriptGM.json($0) } ?? "null"), true)"
            for f in frames { evaluate(js, in: f) }

        case "menu":
            guard let cmd = body["cmd"] as? String, let name = body["name"] as? String, let vm = viewModel else { return }
            let command = UserScriptCommand(id: cmd, name: name, scriptName: body["script"] as? String ?? "", frame: frame)
            if let i = vm.userScriptCommands.firstIndex(where: { $0.id == cmd }) {
                vm.userScriptCommands[i] = command
            } else {
                vm.userScriptCommands.append(command)
            }

        case "unmenu":
            guard let cmd = body["cmd"] as? String else { return }
            viewModel?.userScriptCommands.removeAll { $0.id == cmd }

        case "tab":
            openTab(body, frame: frame)

        case "tabclose":
            guard let rid = body["rid"] as? Int, let t = openedTabs[Self.watchKey(rid, frame)] else { return }
            viewModel?.closeTab(t.id)            // tabsChanged reports onclose

        case "clip":
            UIPasteboard.general.string = body["text"] as? String ?? ""

        case "notify":
            let title = body["title"] as? String ?? ""
            let text = body["text"] as? String ?? ""
            let line = [title, text].filter { !$0.isEmpty }.joined(separator: " — ")
            if !line.isEmpty { viewModel?.toast = BrowserToast(text: line, icon: "bell.fill", ok: true) }

        case "xhr":
            xhr(body, frame: frame)

        case "download":
            download(body, frame: frame)

        case "dlabort":
            guard let rid = body["rid"] as? Int,
                  let w = watches.removeValue(forKey: Self.watchKey(rid, frame)) else { return }
            w.task?.cancel()
            if let d = w.download, let engine = viewModel?.engine {
                switch d.state {
                case .completed, .failed: break
                default: engine.remove(d)
                }
            }

        default:
            break
        }
    }

    // MARK: GM_openInTab

    private func openTab(_ body: [String: Any], frame: WKFrameInfo) {
        guard let s = body["url"] as? String, let url = URL(string: s),
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""), let vm = viewModel else { return }
        let active = body["active"] as? Bool ?? true
        // A private tab never opens a normal one; a normal tab may open a private one if asked.
        let incognito = vm.activeTabIsIncognito || (body["incognito"] as? Bool ?? false)
        let id = vm.newTab(startURL: url.absoluteString, incognito: incognito, activate: active)
        // Foreground: this page is replaced (all tabs share one web view), nothing left to report to.
        guard !active, let rid = body["rid"] as? Int else { return }
        vm.toast = BrowserToast(text: incognito ? "Opened in a new private tab" : "Opened in a new tab",
                                icon: "plus.square.on.square", ok: true)
        openedTabs[Self.watchKey(rid, frame)] = (id, rid, frame)
        if tabsSub == nil {
            tabsSub = vm.$tabs.sink { [weak self] tabs in
                MainActor.assumeIsolated { self?.tabsChanged(tabs) }
            }
        }
    }

    /// The person (or the script) closed a tab this page opened: tell the script.
    private func tabsChanged(_ tabs: [BrowserTab]) {
        guard !openedTabs.isEmpty else { return }
        let alive = Set(tabs.map(\.id))
        for (key, t) in openedTabs where !alive.contains(t.id) {
            openedTabs.removeValue(forKey: key)
            evaluate("window.__grimGM && window.__grimGM.tabClosed(\(t.rid))", in: t.frame)
        }
    }

    private func evaluate(_ js: String, in frame: WKFrameInfo) {
        webView?.evaluateJavaScript(js, in: frame, in: UserScriptGM.world, completionHandler: nil)
    }

    // MARK: GM_xmlhttpRequest

    private func xhr(_ body: [String: Any], frame: WKFrameInfo) {
        guard let rid = body["rid"] as? Int else { return }
        guard let s = body["url"] as? String, let url = URL(string: s),
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
            reply(rid, ["error": "Invalid URL"], frame: frame)
            return
        }
        // @connect, like Tampermonkey: a script that lists hosts may only reach those (plus the page's own site).
        // Scripts without any @connect line keep working as before.
        if let id = (body["id"] as? String).flatMap(UUID.init(uuidString:)),
           let script = UserScriptManager.shared.script(id: id) {
            let meta = GreasyForkScriptMetadata.parse(from: script.code, fallbackName: script.name)
            if !Self.connectAllowed(url, connects: meta.connects, pageHost: frame.securityOrigin.host) {
                reply(rid, ["error": "Blocked: \(url.host ?? s) is not in this script's @connect list", "finalUrl": s], frame: frame)
                return
            }
        }
        var request = URLRequest(url: url)
        request.httpMethod = (body["method"] as? String ?? "GET").uppercased()
        if let headers = body["headers"] as? [String: Any] {
            for (k, v) in headers { request.setValue("\(v)", forHTTPHeaderField: k) }
        }
        if let data = body["data"] as? String { request.httpBody = Data(data.utf8) }
        if let ms = body["timeout"] as? Double, ms > 0 { request.timeoutInterval = ms / 1000 }
        let binary = body["binary"] as? Bool ?? false

        Task {
            var result: [String: Any]
            do {
                let (data, response) = try await Self.session.data(for: request)
                let http = response as? HTTPURLResponse
                let headerText = (http?.allHeaderFields ?? [:])
                    .map { "\($0.key): \($0.value)" }.joined(separator: "\r\n")
                result = [
                    "status": http?.statusCode ?? 200,
                    "statusText": HTTPURLResponse.localizedString(forStatusCode: http?.statusCode ?? 200),
                    "headers": headerText,
                    "finalUrl": response.url?.absoluteString ?? s,
                ]
                if data.count > Self.xhrLimit {
                    // Never hand over a cut-off body: it would be saved as a corrupt file.
                    let size = ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file)
                    result = ["error": "Response too large (\(size); limit 25 MB). Use GM_download for files.",
                              "finalUrl": response.url?.absoluteString ?? s]
                } else if binary {
                    result["b64"] = data.base64EncodedString()
                } else {
                    result["text"] = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
                }
            } catch {
                let timedOut = (error as? URLError)?.code == .timedOut
                result = ["error": error.localizedDescription, "timeout": timedOut, "finalUrl": s]
            }
            self.reply(rid, result, frame: frame)
        }
    }

    /// True when `url` may be fetched under the script's `@connect` list.
    static func connectAllowed(_ url: URL, connects: [String], pageHost: String) -> Bool {
        guard !connects.isEmpty else { return true }
        guard let host = url.host?.lowercased() else { return false }
        let page = pageHost.lowercased()
        if host == page { return true }
        for raw in connects {
            let entry = raw.hasPrefix("*.") ? String(raw.dropFirst(2)) : raw
            switch entry {
            case "*": return true
            case "self": if host == page { return true }
            case "localhost": if host == "localhost" || host == "127.0.0.1" { return true }
            default: if host == entry || host.hasSuffix("." + entry) { return true }
            }
        }
        return false
    }

    private func reply(_ rid: Int, _ result: [String: Any], frame: WKFrameInfo) {
        evaluate("window.__grimGM && window.__grimGM.xhrDone(\(rid), \(UserScriptGM.json(result)))", in: frame)
    }

    // MARK: GM_download

    private static func watchKey(_ rid: Int, _ frame: WKFrameInfo) -> String {
        "\(frame.request.url?.absoluteString ?? "")#\(rid)"
    }

    /// Hands the file to the download engine (same headers and cookies as a tapped link),
    /// then reports its progress and outcome back to the script.
    private func download(_ body: [String: Any], frame: WKFrameInfo) {
        guard let rid = body["rid"] as? Int else { return }
        guard let s = body["url"] as? String, let url = URL(string: s),
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              let vm = viewModel else {
            downloadEvent(rid, "error", ["error": "not_permitted", "details": "Invalid URL"], frame: frame)
            return
        }
        var extra: [String: String] = [:]
        if let h = body["headers"] as? [String: Any] { for (k, v) in h { extra[k] = "\(v)" } }
        let rawName = (body["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let name: String? = rawName.isEmpty ? nil : rawName

        let key = Self.watchKey(rid, frame)
        let watch = DownloadWatch(url: url)
        watches[key] = watch
        let asked = Date()
        let referer = frame.request.url?.absoluteString ?? webView?.url?.absoluteString

        vm.downloadHeaders(for: url, referer: referer, extra: extra) { [weak self] headers in
            guard let self, let vm = self.viewModel, self.watches[key] === watch else { return }   // aborted
            let engine = vm.engine
            engine.enqueue(url: url, suggestedFilename: name, headers: headers)
            vm.toast = BrowserToast(text: "Downloading \(name ?? url.lastPathComponent)",
                                    icon: "arrow.down.circle.fill", ok: true)
            watch.task = Task { @MainActor [weak self] in
                await self?.follow(watch, key: key, rid: rid, since: asked, engine: engine, frame: frame)
            }
        }
    }

    private func follow(_ watch: DownloadWatch, key: String, rid: Int, since asked: Date,
                        engine: MultipartDownloadEngine, frame: WKFrameInfo) async {
        var deadline = Date().addingTimeInterval(20)
        var rematched = false
        var lastBytes: Int64 = -1

        func isActive(_ d: MultipartDownload) -> Bool {
            switch d.state {
            case .completed, .failed: return false
            default: return true
            }
        }

        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 500_000_000)
            if Task.isCancelled || watches[key] !== watch { return }

            if watch.download == nil {
                // The engine drops a repeat of a URL it is already fetching: follow that one instead.
                watch.download = engine.downloads.first {
                    $0.sourceURL == watch.url && ($0.dateStarted >= asked.addingTimeInterval(-10) || isActive($0))
                }
                if watch.download == nil {
                    if Date() > deadline {
                        finishDownload(key, rid, "error", ["error": "not_succeeded", "details": "The download didn't start"], frame: frame)
                        return
                    }
                    continue
                }
            }
            guard let d = watch.download else { continue }

            // Gone from the list: removed, or the engine handed it to WebKit (401/403/web page).
            guard engine.downloads.contains(where: { $0.id == d.id }) else {
                watch.download = nil
                if rematched {
                    finishDownload(key, rid, "error", ["error": "not_succeeded", "details": "The download was removed"], frame: frame)
                    return
                }
                rematched = true
                deadline = Date().addingTimeInterval(20)
                continue
            }

            switch d.state {
            case .completed:
                finishDownload(key, rid, "load", ["name": d.suggestedFilename, "total": d.totalBytes], frame: frame)
                return
            case .failed(let message):
                finishDownload(key, rid, "error", ["error": "not_succeeded", "details": message], frame: frame)
                return
            default:
                let bytes = d.parts.reduce(Int64(0)) { $0 + $1.bytesReceived }
                if bytes != lastBytes {
                    lastBytes = bytes
                    downloadEvent(rid, "progress", ["loaded": bytes, "total": d.totalBytes,
                                                    "lengthComputable": d.totalBytes > 0], frame: frame)
                }
            }
        }
    }

    private func finishDownload(_ key: String, _ rid: Int, _ kind: String, _ info: [String: Any], frame: WKFrameInfo) {
        guard watches.removeValue(forKey: key) != nil else { return }
        downloadEvent(rid, kind, info, frame: frame)
    }

    private func downloadEvent(_ rid: Int, _ kind: String, _ info: [String: Any], frame: WKFrameInfo) {
        evaluate("window.__grimGM && window.__grimGM.dlEvent(\(rid), \(UserScriptGM.json(kind)), \(UserScriptGM.json(info)))", in: frame)
    }
}

// MARK: - Updates

@MainActor
enum UserScriptUpdater {
    enum Outcome {
        case updated(String)       // new version
        case upToDate
        case noUpdateURL
        case failed(String)
    }

    /// Where to look: @updateURL (usually .meta.js), else @downloadURL, else where it was installed from.
    static func checkURL(for script: UserScript) -> URL? {
        let meta = GreasyForkScriptMetadata.parse(from: script.code, fallbackName: script.name)
        let candidates = [meta.updateURL, meta.downloadURL, script.sourceURL]
        return candidates.compactMap { $0 }.compactMap(URL.init(string:))
            .first { ["http", "https"].contains($0.scheme?.lowercased() ?? "") }
    }

    static func downloadURL(for script: UserScript) -> URL? {
        let meta = GreasyForkScriptMetadata.parse(from: script.code, fallbackName: script.name)
        if let s = meta.downloadURL ?? script.sourceURL, let u = URL(string: s) { return u }
        if let s = meta.updateURL, let u = URL(string: s.replacingOccurrences(of: ".meta.js", with: ".user.js")) { return u }
        return nil
    }

    static func update(_ script: UserScript, force: Bool = false) async -> Outcome {
        guard let check = checkURL(for: script), let download = downloadURL(for: script) else { return .noUpdateURL }
        let current = GreasyForkScriptMetadata.parse(from: script.code, fallbackName: script.name).version ?? "0"
        do {
            // The .meta.js header is tiny: compare versions before downloading the whole script.
            var request = URLRequest(url: check)
            request.timeoutInterval = 20
            request.cachePolicy = .reloadIgnoringLocalCacheData
            let (data, _) = try await URLSession.shared.data(for: request)
            let header = String(data: data, encoding: .utf8) ?? ""
            let remote = GreasyForkScriptMetadata.parse(from: header, fallbackName: script.name).version ?? "0"
            guard force || compareVersions(remote, current) == .orderedDescending else { return .upToDate }

            let pending = try await UserScriptFetcher.fetch(download)
            UserScriptManager.shared.replace(script.id, with: pending)
            return .updated(pending.metadata.version ?? remote)
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    /// "2026.11.27" vs "2026.11.14", "1.10" vs "1.9", "2.0b" vs "2.0" — numeric parts compare as numbers.
    nonisolated static func compareVersions(_ a: String, _ b: String) -> ComparisonResult {
        func parts(_ s: String) -> [String] {
            s.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        }
        let x = parts(a), y = parts(b)
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : "0", q = i < y.count ? y[i] : "0"
            if let m = Int(p), let n = Int(q) {
                if m != n { return m < n ? .orderedAscending : .orderedDescending }
            } else if p != q {
                return p < q ? .orderedAscending : .orderedDescending
            }
        }
        return .orderedSame
    }
}
