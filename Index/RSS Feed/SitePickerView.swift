//
//  SiteSectionPickerView.swift
//  Grim
//
//  "Select on page" mode for Build from Website. Shows the real page; with Select on, tapping
//  a headline highlights the whole list of similar articles it belongs to. "Use Selection"
//  hands that list's location (a SiteHint) back to the builder, which scans with it.
//  Select off lets you browse normally (scroll, dismiss cookie banners, open menus).
//

import SwiftUI
import WebKit

struct SitePickerView: View {
    let url: URL
    /// Called with the chosen list and the page it is on (you may have browsed to another page).
    var onUse: (SiteHint, URL) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var selecting = true
    @State private var picked: SiteHint?
    @State private var pickedURL: URL?
    @State private var count = 0
    @State private var notice: String?
    @State private var isLoading = true
    @State private var clearToken = 0

    var body: some View {
        VStack(spacing: 0) {
            topBar

            ZStack(alignment: .top) {
                SitePickerWebView(
                    url: url,
                    selecting: selecting,
                    clearToken: clearToken,
                    isLoading: $isLoading,
                    onPick: { hint, n, pageURL in
                        picked = hint
                        pickedURL = pageURL
                        count = n
                        notice = nil
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    },
                    onNone: {
                        picked = nil
                        count = 0
                        notice = "That doesn't look like part of a list. Tap a headline in the list you want."
                    }
                )
                if isLoading {
                    ProgressView().progressViewStyle(.linear).tint(Theme.accent)
                }
            }

            bottomPanel
        }
        .background(Color(white: 0.08).ignoresSafeArea())
        .preferredColorScheme(.dark)
    }

    // MARK: Pieces

    private var topBar: some View {
        HStack {
            Button("Cancel") { dismiss() }
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(Theme.accent)
            Spacer()
            Text("Select a Section")
                .font(.system(size: 17, weight: .bold))
                .foregroundColor(.white)
            Spacer()
            // Balances the Cancel button so the title stays centred.
            Text("Cancel").font(.system(size: 16, weight: .semibold)).hidden()
        }
        .padding(.horizontal, 20)
        .padding(.top, 16)
        .padding(.bottom, 10)
    }

    private var bottomPanel: some View {
        VStack(spacing: 10) {
            modeToggle

            if let picked, count > 0 {
                Text("\(count) article\(count == 1 ? "" : "s") highlighted")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.orange)

                HStack(spacing: 10) {
                    Button {
                        self.picked = nil
                        count = 0
                        clearToken += 1
                    } label: {
                        Text("Clear")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(0.12)))
                    }
                    Button {
                        onUse(picked, pickedURL ?? url)
                        dismiss()
                    } label: {
                        Text("Use Selection")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(.black)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(RoundedRectangle(cornerRadius: 14).fill(Color.white))
                    }
                }
            } else {
                Text(notice ?? (selecting
                     ? "Tap a headline in the list you want to follow."
                     : "Browsing. Turn Select back on to pick a list."))
                    .font(.system(size: 12))
                    .foregroundColor(.gray)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: 34)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 12)
        .background(Color(white: 0.08).ignoresSafeArea(edges: .bottom))
    }

    private var modeToggle: some View {
        HStack(spacing: 2) {
            modeButton("Select", icon: "hand.tap", isOn: selecting) { selecting = true }
            modeButton("Browse", icon: "safari", isOn: !selecting) { selecting = false }
        }
        .padding(3)
        .background(
            Capsule().fill(Color.white.opacity(0.06))
                .overlay(Capsule().stroke(Color.white.opacity(0.08), lineWidth: 1))
        )
    }

    private func modeButton(_ title: String, icon: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) { action() }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 12, weight: .semibold))
                Text(title).font(.system(size: 13, weight: .semibold))
            }
            .foregroundColor(isOn ? .black : .white.opacity(0.85))
            .padding(.horizontal, 18)
            .padding(.vertical, 7)
            .background(Capsule().fill(isOn ? Color.white : Color.clear))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Web view

struct SitePickerWebView: UIViewRepresentable {
    let url: URL
    let selecting: Bool
    let clearToken: Int
    @Binding var isLoading: Bool
    let onPick: (SiteHint, Int, URL?) -> Void
    let onNone: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let controller = WKUserContentController()
        controller.add(context.coordinator, name: "gpPick")
        controller.addUserScript(WKUserScript(source: Self.script, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        config.userContentController = controller

        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        web.uiDelegate = context.coordinator            // links that open a "new tab" load here instead
        web.allowsBackForwardNavigationGestures = true  // swipe back after browsing into an article
        web.isOpaque = false
        web.backgroundColor = .clear
        web.load(URLRequest(url: url))
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        let c = context.coordinator
        c.parent = self
        if c.lastSelecting != selecting {
            c.lastSelecting = selecting
            web.evaluateJavaScript("window.__gpSetEnabled && window.__gpSetEnabled(\(selecting));", completionHandler: nil)
        }
        if c.lastClearToken != clearToken {
            c.lastClearToken = clearToken
            web.evaluateJavaScript("window.__gpClear && window.__gpClear();", completionHandler: nil)
        }
    }

    static func dismantleUIView(_ web: WKWebView, coordinator: Coordinator) {
        web.configuration.userContentController.removeScriptMessageHandler(forName: "gpPick")
        web.stopLoading()
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
        var parent: SitePickerWebView
        var lastSelecting: Bool
        var lastClearToken: Int

        init(_ parent: SitePickerWebView) {
            self.parent = parent
            lastSelecting = parent.selecting
            lastClearToken = parent.clearToken
        }

        private func setLoading(_ loading: Bool) {
            DispatchQueue.main.async { self.parent.isLoading = loading }
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) { setLoading(true) }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            setLoading(false)
            // The page script starts enabled; match the current mode after every load.
            webView.evaluateJavaScript("window.__gpSetEnabled && window.__gpSetEnabled(\(parent.selecting));", completionHandler: nil)
        }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { setLoading(false) }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { setLoading(false) }

        /// target="_blank" / window.open: open in this same view (there is only one "tab" here).
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if navigationAction.targetFrame == nil, let url = navigationAction.request.url {
                webView.load(URLRequest(url: url))
            }
            return nil
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            let pageURL = message.webView?.url
            guard message.name == "gpPick",
                  let body = message.body as? [String: Any],
                  let event = body["event"] as? String else { return }
            DispatchQueue.main.async {
                switch event {
                case "picked":
                    if let parentPath = body["parent"] as? String,
                       let sig = body["sig"] as? String,
                       let count = body["count"] as? Int {
                        let links = body["links"] as? [String]
                        self.parent.onPick(SiteHint(parent: parentPath, sig: sig, links: links), count, pageURL)
                    }
                case "none":
                    self.parent.onNone()
                default: break
                }
            }
        }
    }

    // MARK: Injected script

    /// While enabled, a tap is swallowed (no navigation) and the nearest group of 3+ similar
    /// siblings that each contain a link and sentence-length text is highlighted. The group is
    /// reported as { parent: CSS path, sig: tag + classes } (the same shape the scanner uses).
    private static let script = #"""
    (function () {
      if (window.__gpInstalled) return;
      window.__gpInstalled = true;
      var HL = '__gp_hl';
      var enabled = true;

      var style = document.createElement('style');
      style.textContent = '.' + HL + '{outline:3px solid #FF9F0A !important;outline-offset:-3px !important;' +
                          'background-color:rgba(255,159,10,0.14) !important;}';
      document.documentElement.appendChild(style);

      function txt(el) { return (el.textContent || '').replace(/\s+/g, ' ').trim(); }
      function sig(el) {
        var cls = (el.getAttribute('class') || '').split(/\s+/).filter(function (c) {
          return c && c !== HL && !/\d{3,}/.test(c) && !/^(active|selected|first|last|odd|even|hover|open|show|hidden|current)$/i.test(c);
        }).sort().join('.');
        return el.tagName + (cls ? '.' + cls : '');
      }
      function cssPath(el) {
        var parts = [], anchored = false;
        while (el && el.nodeType === 1 && el !== document.body) {
          var seg = el.tagName.toLowerCase();
          if (el.id && /^[A-Za-z][\w-]*$/.test(el.id)) { parts.unshift(seg + '#' + el.id); anchored = true; break; }
          var p = el.parentElement;
          if (p) seg += ':nth-child(' + (Array.prototype.indexOf.call(p.children, el) + 1) + ')';
          parts.unshift(seg);
          el = el.parentElement;
        }
        return (anchored ? '' : 'body > ') + parts.join(' > ');
      }
      function hasLink(el) { return el.tagName === 'A' ? !!el.getAttribute('href') : !!el.querySelector('a[href]'); }

      function clearAll() {
        Array.prototype.forEach.call(document.querySelectorAll('.' + HL), function (e) { e.classList.remove(HL); });
      }

      function usable(g) {
        if (g.length < 3) return false;
        var total = 0;
        g.forEach(function (c) { total += txt(c).length; });
        return total / g.length >= 15;                // skips chip / icon rows
      }

      // Walk up from the tap. At each level try siblings styled the same (tag + classes); if that isn't
      // a list, try siblings with the same tag that contain a link (cards styled differently per item).
      function groupFor(target) {
        var el = target;
        while (el && el !== document.body && el.parentElement) {
          var p = el.parentElement, s = sig(el), tag = el.tagName;
          var g = Array.prototype.filter.call(p.children, function (c) { return sig(c) === s && hasLink(c); });
          if (usable(g)) return { parent: p, sig: s, group: g };
          g = Array.prototype.filter.call(p.children, function (c) { return c.tagName === tag && hasLink(c); });
          if (usable(g)) return { parent: p, sig: '~' + tag, group: g };
          el = p;
        }
        return null;
      }

      // The link that stands for a card (same rule the scanner uses): the heading's link, else the
      // first link that is nearly as long as the longest one. Sent so the scanner can find the list again.
      function goodHref(a) {
        var raw = a.getAttribute('href') || '';
        return raw && raw.charAt(0) !== '#' && !/^javascript:/i.test(raw) && /^https?:/i.test(a.href);
      }
      function primaryLink(c) {
        if (c.tagName === 'A') return goodHref(c) ? c.href : null;
        var h = c.querySelector('h1,h2,h3,h4,h5,h6');
        if (h) {
          var ha = h.querySelector('a[href]') || h.closest('a[href]');
          if (ha && goodHref(ha)) return ha.href;
        }
        var as = c.querySelectorAll('a[href]'), cand = [], mx = 0;
        for (var i = 0; i < as.length; i++) {
          if (!goodHref(as[i])) continue;
          var t = txt(as[i]);
          cand.push({ a: as[i], n: t.length });
          if (t.length > mx) mx = t.length;
        }
        for (var j = 0; j < cand.length; j++) {
          if (cand[j].n >= Math.max(8, mx * 0.5)) return cand[j].a.href;
        }
        return null;
      }

      function post(m) { window.webkit.messageHandlers.gpPick.postMessage(m); }

      document.addEventListener('click', function (e) {
        if (!enabled) return;
        e.preventDefault();
        e.stopPropagation();
        clearAll();                       // before measuring, so highlight classes don't change signatures
        var r = groupFor(e.target);
        if (!r) { post({ event: 'none' }); return; }
        r.group.forEach(function (c) { c.classList.add(HL); });
        var links = [];
        r.group.forEach(function (c) { var l = primaryLink(c); if (l && links.indexOf(l) < 0) links.push(l); });
        post({ event: 'picked', parent: cssPath(r.parent), sig: r.sig, count: r.group.length, links: links.slice(0, 12) });
      }, true);

      window.__gpSetEnabled = function (on) { enabled = !!on; };
      window.__gpClear = clearAll;
    })();
    """#
}
