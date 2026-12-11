//
//  TopColorSniffer.swift
//  Grim
//
//  Created by rs on 18/11/2026.
//


//
//  BrowserTopColorSniffer.swift
//  Grim
//
//  Matches the black strip behind the status bar to the website, like Safari.
//
//  The sniffer reads, in order:
//    1. the background of whatever sits at the very top of the page right now
//       (sticky headers, app bars, hero sections), so it follows the page as you scroll
//    2. <meta name="theme-color"> (the variant whose `media` matches, e.g. dark mode)
//    3. the <body> / <html> background
//  Anything mostly transparent is skipped. No match = plain black.
//
//  Runs when a page finishes, when the URL changes (single-page sites) and shortly
//  after scrolling stops. Turned off with "Match Site Color" in the "…" menu.
//
//  Requires iOS 15+.
//

import UIKit
import WebKit

enum TopColorSniffer {
    static let storageKey = "browser.matchSiteColor"

    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: storageKey) as? Bool ?? true
    }

    /// Returns a computed `rgb(...)` / `rgba(...)` string, or null.
    static let script = #"""
    (function () {
      function alpha(c) {
        var m = c && String(c).match(/rgba?\(([^)]+)\)/);
        if (!m) return 0;
        var p = m[1].split(/[\s,\/]+/).filter(Boolean);
        if (p.length < 4) return 1;
        var a = p[3]; return a.indexOf('%') > 0 ? parseFloat(a) / 100 : parseFloat(a);
      }
      function norm(c) {                      // any CSS colour (hex, name, hsl) -> rgb()
        if (!c) return null;
        var d = document.createElement('div');
        d.style.color = c;
        if (!d.style.color) return null;
        d.style.display = 'none';
        (document.body || document.documentElement).appendChild(d);
        var r = getComputedStyle(d).color;
        d.remove();
        return r;
      }
      function bgOf(el) {
        while (el && el.nodeType === 1) {
          var c = getComputedStyle(el).backgroundColor;
          if (alpha(c) > 0.5) return c;
          el = el.parentElement;
        }
        return null;
      }
      try {
        var w = window.innerWidth, xs = [w / 2, 8, w - 8];
        for (var i = 0; i < xs.length; i++) {
          var c = bgOf(document.elementFromPoint(xs[i], 2));
          if (c) return c;
        }
        var metas = document.querySelectorAll('meta[name="theme-color"]');
        for (var j = 0; j < metas.length; j++) {
          var media = metas[j].getAttribute('media');
          if (!media || window.matchMedia(media).matches) {
            var t = norm(metas[j].getAttribute('content'));
            if (t && alpha(t) > 0.5) return t;
          }
        }
        return bgOf(document.body) || bgOf(document.documentElement) || null;
      } catch (e) { return null; }
    })();
    """#

    /// "rgb(32, 33, 36)" / "rgba(32 33 36 / 0.9)" -> UIColor (opaque).
    static func parse(_ string: String) -> UIColor? {
        guard let open = string.firstIndex(of: "("), let close = string.lastIndex(of: ")") else { return nil }
        let parts = string[string.index(after: open)..<close]
            .split(whereSeparator: { $0 == "," || $0 == " " || $0 == "/" })
            .compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard parts.count >= 3 else { return nil }
        if parts.count >= 4, parts[3] <= 0.5 { return nil }
        // Rounded to whole RGB steps so tiny repaint differences don't re-trigger the animation.
        return UIColor(red: CGFloat(parts[0].rounded()) / 255,
                       green: CGFloat(parts[1].rounded()) / 255,
                       blue: CGFloat(parts[2].rounded()) / 255,
                       alpha: 1)
    }
}

extension BrowserViewModel {
    /// Reads the page's top colour and publishes it as `pageTopColor` (nil = black).
    func sniffTopColor(_ webView: WKWebView?) {
        guard TopColorSniffer.isEnabled else {
            if pageTopColor != nil { pageTopColor = nil }
            return
        }
        guard let webView, webView.url?.scheme?.hasPrefix("http") == true else {
            if pageTopColor != nil { pageTopColor = nil }   // Home Screen / about:blank
            return
        }
        webView.evaluateJavaScript(TopColorSniffer.script) { [weak self] result, _ in
            let color = (result as? String).flatMap(TopColorSniffer.parse)
            DispatchQueue.main.async {
                guard let self, self.pageTopColor != color else { return }
                self.pageTopColor = color
            }
        }
    }
}