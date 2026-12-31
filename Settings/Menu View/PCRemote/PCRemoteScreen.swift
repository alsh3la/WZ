//
//  PCRemoteScreen.swift
//  The PC's screen, full screen.
//
//  TailRemote's own viewer page does the picture, the sound, the mouse and the keyboard. This adds what a browser can't:
//    • a panel of shortcut buttons (Start, all windows, Task Manager…), pressed as real keys in the viewer
//    • copy and paste between the PC and the iPhone, also over home Wi-Fi where the browser's clipboard is off
//    • files copied on the PC are saved to the Mac Drop folder in Library
//    • the choices from the Remote Control page: sound, touch, landscape, staying awake
//

import SwiftUI
import WebKit

// MARK: - The page

@MainActor
final class PCRemotePage: NSObject, ObservableObject {
    @Published private(set) var isLoading = true
    @Published var failure: String?
    @Published private(set) var toast: String?

    let web: WKWebView
    private let url: URL
    private var hideToast: Task<Void, Never>?
    private var saving: [ObjectIdentifier: URL] = [:]
    private static let store = UUID(uuidString: "6B0E3C52-8F0B-4D53-9C0E-1C2B7A9D7443")!

    init(url: URL) {
        self.url = url
        let config = WKWebViewConfiguration()
        config.websiteDataStore = WKWebsiteDataStore(forIdentifier: Self.store)     // apart from the Browser tab, so clearing that keeps this
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.applicationNameForUserAgent = "Version/18.5 Mobile/15E148 Safari/604.1"
        config.userContentController.addUserScript(WKUserScript(source: Self.script, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        web = WKWebView(frame: .zero, configuration: config)
        super.init()
        web.navigationDelegate = self
        web.uiDelegate = self
        web.isOpaque = false
        web.backgroundColor = .black
        web.scrollView.backgroundColor = .black
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.scrollView.isScrollEnabled = false
        web.scrollView.bounces = false
        web.allowsLinkPreview = false
        web.allowsBackForwardNavigationGestures = false
        load()
    }

    func load() {
        failure = nil
        isLoading = true
        web.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20))
    }

    /// Leaving the page tells the PC that this iPhone is gone.
    func close() {
        web.stopLoading()
        web.load(URLRequest(url: URL(string: "about:blank")!))
    }

    // MARK: Into the viewer

    /// The viewer keeps its choices per screen ("tailremote.display.<id>"). The first time it reads them, it gets the ones from Grim's page;
    /// what is changed in the viewer afterwards counts until it's closed.
    private static var script: String {
        let choices: [String: Any] = [
            "touch": UserDefaults.standard.string(forKey: PCRemoteOption.touch) == "direct" ? "direct" : "mouse",
            "audio": PCRemoteOption.isOn(PCRemoteOption.sound, default: true),
            "dataSaver": PCRemoteOption.isOn(PCRemoteOption.saver, default: false),
            "hud": PCRemoteOption.isOn(PCRemoteOption.hud, default: false),
        ]
        let json = (try? JSONSerialization.data(withJSONObject: choices)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        return """
        (() => {
          const choices = \(json), given = new Set(), get = Storage.prototype.getItem;
          Storage.prototype.getItem = function (key) {
            const value = get.call(this, key);
            if (typeof key !== 'string' || !key.startsWith('tailremote.display.') || given.has(key)) return value;
            given.add(key);
            let saved = {};
            try { saved = JSON.parse(value || '{}') || {}; } catch {}
            return JSON.stringify({ ...saved, ...choices });
          };
          const bits = { ShiftLeft: 'shiftKey', ControlLeft: 'ctrlKey', AltLeft: 'altKey', MetaLeft: 'metaKey' };
          const names = { ShiftLeft: 'Shift', ControlLeft: 'Control', AltLeft: 'Alt', MetaLeft: 'Meta' };
          const press = (codes) => {
            const stage = document.getElementById('stage');
            if (!stage) return false;
            const held = {};
            const send = (type, code) => stage.dispatchEvent(new KeyboardEvent(type, { code, key: names[code] || code, bubbles: true, cancelable: true, ...held }));
            for (const code of codes) { if (bits[code]) held[bits[code]] = true; send('keydown', code); }
            for (const code of [...codes].reverse()) { if (bits[code]) held[bits[code]] = false; send('keyup', code); }
            return true;
          };
          const connected = () => document.getElementById('connection')?.hidden === true;
          window.__grim = {
            press: (codes) => connected() && press(codes),
            // The PC's clipboard gets the text, then the PC pastes it.
            async paste(text) {
              if (!connected()) return false;
              const answer = await fetch('/api/clipboard', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ text }) });
              return answer.ok && press(['ShiftLeft', 'Insert']);
            },
            async copy() {
              if (!connected() || !press(['ControlLeft', 'Insert'])) return null;
              await new Promise((done) => setTimeout(done, 400));
              const answer = await fetch('/api/clipboard', { cache: 'no-store' });
              return answer.ok ? (await answer.json()).text || '' : null;
            },
          };
        })();
        """
    }

    func run(_ button: PCRemoteButton) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        switch button.action {
        case .keys(let codes):
            Task {
                if await call("return window.__grim.press(codes)", ["codes": codes]) as? Bool != true { say("Not connected yet") }
            }
        case .paste:
            guard let text = UIPasteboard.general.string, !text.isEmpty else { return say("The iPhone's clipboard has no text") }
            Task {
                say(await call("return await window.__grim.paste(text)", ["text": text]) as? Bool == true ? "Pasted on the PC" : "The PC didn't take the text")
            }
        case .copy:
            Task {
                guard let text = await call("return await window.__grim.copy()", [:]) as? String else { return say("The PC didn't answer") }
                guard !text.isEmpty else { return say("Nothing with text is copied on the PC") }
                UIPasteboard.general.string = text
                say("Copied to the iPhone")
            }
        }
    }

    private func call(_ script: String, _ arguments: [String: Any]) async -> Any? {
        do { return try await web.callAsyncJavaScript(script, arguments: arguments, in: nil, contentWorld: .page) }
        catch { return nil }
    }

    func say(_ text: String) {
        toast = text
        hideToast?.cancel()
        hideToast = Task {
            do { try await Task.sleep(for: .seconds(2.5)) } catch { return }
            toast = nil
        }
    }

    private func fail(_ error: Error) {
        let e = error as NSError
        // Cancelled by a newer page, or turned into a download.
        if e.code == NSURLErrorCancelled || (e.domain == "WebKitErrorDomain" && e.code == 102) { return }
        isLoading = false
        failure = error.localizedDescription
    }
}

extension PCRemotePage: WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let target = action.request.url else { return .cancel }
        if target.scheme == "about" || target.scheme == "blob" { return .allow }
        // Only the PC itself opens here.
        guard target.host == url.host, target.port == url.port else {
            if action.navigationType == .linkActivated, ["http", "https"].contains(target.scheme ?? "") { await UIApplication.shared.open(target) }
            return .cancel
        }
        return action.shouldPerformDownload || target.path == "/api/files/download" ? .download : .allow
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) { download.delegate = self }
    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) { download.delegate = self }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { isLoading = false }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { fail(error) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { fail(error) }
    /// iOS can end the page's process while Grim is in the background.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { load() }

    // Files copied on the PC

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String) async -> URL? {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = (suggestedFilename as NSString).lastPathComponent
        let file = folder.appendingPathComponent(name.isEmpty ? "file" : name)
        saving[ObjectIdentifier(download)] = file
        say("Fetching \(file.lastPathComponent)…")
        return file
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let file = saving.removeValue(forKey: ObjectIdentifier(download)) else { return }
        do {
            let saved = try DropSession.store(file, named: file.lastPathComponent, in: DropSession.shared.receiveDirectory)
            NotificationCenter.default.post(name: Notification.Name("FileDownloaded"), object: nil)
            say("\(saved.lastPathComponent) is in Library, with your Mac Drop files")
        } catch { say("The file couldn't be saved: \(error.localizedDescription)") }
        try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        if let file = saving.removeValue(forKey: ObjectIdentifier(download)) { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        say("The file didn't arrive")
    }
}

private struct PCRemoteWeb: UIViewRepresentable {
    let web: WKWebView
    func makeUIView(context: Context) -> WKWebView { web }
    func updateUIView(_ view: WKWebView, context: Context) {}
}

// MARK: - Screen

struct PCRemoteScreen: View {
    let visit: PCRemoteVisit
    let onClose: () -> Void

    @StateObject private var page: PCRemotePage
    @AppStorage(PCRemoteOption.leftHand) private var leftHand = false
    @AppStorage(PCRemoteOption.buttons) private var buttonsRaw = PCRemoteButton.standard
    @State private var open = false
    @State private var sideways = PCRemoteOption.isOn(PCRemoteOption.landscape, default: false)

    init(visit: PCRemoteVisit, onClose: @escaping () -> Void) {
        self.visit = visit
        self.onClose = onClose
        _page = StateObject(wrappedValue: PCRemotePage(url: visit.url))
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            // The viewer makes room for the keyboard itself, as in Safari.
            PCRemoteWeb(web: page.web).ignoresSafeArea()
            if page.isLoading { ProgressView().controlSize(.large).tint(.white).allowsHitTesting(false) }
            if let failure = page.failure { failed(failure) } else { tools }
            if let toast = page.toast {
                Text(toast)
                    .font(.footnote.weight(.semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .background(.black.opacity(0.8), in: Capsule())
                    .overlay(Capsule().strokeBorder(.white.opacity(0.15), lineWidth: 0.5))
                    .frame(maxHeight: .infinity, alignment: .top)
                    .padding(.top, 56).padding(.horizontal, 20)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .ignoresSafeArea(.keyboard)
        .animation(.snappy(duration: 0.2), value: page.toast)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .defersSystemGestures(on: .all)
        .preferredColorScheme(.dark)
        .onAppear {
            if PCRemoteOption.isOn(PCRemoteOption.awake, default: true) { UIApplication.shared.isIdleTimerDisabled = true }
            if sideways { OrientationController.lockLandscape() }
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            OrientationController.restore()
        }
    }

    private func close() {
        page.close()
        onClose()
    }

    // MARK: Buttons

    private var tools: some View {
        HStack(alignment: .center, spacing: 8) {
            if leftHand { handle }
            if open { panel.transition(.scale(scale: 0.92, anchor: leftHand ? .leading : .trailing).combined(with: .opacity)) }
            if !leftHand { handle }
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: leftHand ? .leading : .trailing)
        .animation(.snappy(duration: 0.22), value: open)
    }

    private var handle: some View {
        Button { open.toggle() } label: {
            Image(systemName: open ? "xmark" : "square.grid.2x2.fill")
                .font(.system(size: 14, weight: .semibold)).foregroundStyle(.white.opacity(open ? 1 : 0.75))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 34, height: 48)
                .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.white.opacity(0.18), lineWidth: 0.5))
                .frame(width: 44, height: 56)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(open ? "Hide shortcuts" : "Show shortcuts")
    }

    private var panel: some View {
        VStack(spacing: 10) {
            ViewThatFits(in: .vertical) {
                grid
                ScrollView { grid }.scrollIndicators(.hidden)
            }
            Rectangle().fill(.white.opacity(0.12)).frame(height: 0.5)
            HStack(spacing: 8) {
                small("rotate.right", sideways ? "Upright" : "Sideways") {
                    sideways.toggle()
                    if sideways { OrientationController.lockLandscape() } else { OrientationController.restore() }
                }
                small("arrow.clockwise", "Reload") { page.load() }
                small("xmark.circle", "Leave", action: close)
            }
        }
        .padding(12)
        .frame(width: 264)
        .background(.black.opacity(0.82), in: RoundedRectangle(cornerRadius: 20))
        .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(.white.opacity(0.15), lineWidth: 0.5))
    }

    private var grid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
            ForEach(PCRemoteButton.chosen(buttonsRaw)) { button in
                Button { page.run(button) } label: {
                    VStack(spacing: 5) {
                        Image(systemName: button.icon).font(.system(size: 16, weight: .medium)).frame(height: 20)
                        Text(button.title).font(.system(size: 10.5, weight: .medium)).lineLimit(2).multilineTextAlignment(.center).minimumScaleFactor(0.8)
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: 58)
                    .background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
                    .contentShape(Rectangle())
                }
                .buttonStyle(GitHubPressStyle())
            }
        }
    }

    private func small(_ icon: String, _ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .labelStyle(.titleAndIcon)
                .font(.system(size: 11.5, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, minHeight: 40)
                .background(.white.opacity(0.1), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(GitHubPressStyle())
    }

    private func failed(_ why: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "desktopcomputer.trianglebadge.exclamationmark").font(.system(size: 34, weight: .light))
            Text("\(visit.pc.name) can't be shown").font(.headline)
            Text(why).font(.subheadline).foregroundStyle(.white.opacity(0.7)).multilineTextAlignment(.center)
            HStack(spacing: 10) {
                Button("Close", action: close).buttonStyle(.bordered)
                Button("Try again") { page.load() }.buttonStyle(.borderedProminent)
            }
        }
        .foregroundStyle(.white)
        .padding(28)
        .frame(maxWidth: 420, maxHeight: .infinity)
        .frame(maxWidth: .infinity)
        .background(Color.black.ignoresSafeArea())
    }
}
