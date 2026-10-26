//
//  BrowserPick.swift
//  Grim
//
//  Created by rs on 25/10/2026.
//


//
//  PlaygroundBrowserPicker.swift
//  Addon Playground — "Pick in the browser"
//
//  Syncs the Playground with the live browser tab (WebInspector):
//
//    1. BrowserPicker   injects a tap-to-select overlay into the live page (Larger / Smaller / Use) and returns a
//                       snapshot of the element: tag, stable classes, text, link / image, ancestors, how many
//                       siblings look like it, and the browser's own selector.
//    2. BrowserMatcher  finds that element in the RECORDED response (what a scraper actually receives; the
//                       rendered DOM is the fallback) by scoring id, classes, text, href / src and ancestors.
//    3. The caller turns the located element(s) into a rule with SelectorGenerator, so the selector is built
//       and verified on the HTML the Worker will fetch, not on the live DOM.
//
//  Why: the live page knows things one recorded element can't: how many siblings really belong to the list,
//  which element the person MEANS (Larger / Smaller), and a selector that already worked in a real browser.
//

import UIKit
import WebKit
import SwiftSoup

// MARK: - What the browser reports

struct BrowserPick: Decodable {
    struct Sig: Decodable {
        var tag: String
        var id: String
        var cls: [String]
    }
    struct Snap: Decodable {
        var text: String
        var href: String
        var img: String
    }

    var url: String
    var title: String
    var tag: String
    var id: String
    /// Stable classes of the picked element.
    var classes: [String]
    /// href / src / data-src / content … of the element itself.
    var attrs: [String: String]
    var me: Snap
    /// Ancestors, nearest first.
    var path: [Sig]
    /// Siblings (same parent, same tag, same stable classes) on the live page, the picked one included.
    var similarCount: Int
    var similar: [Snap]
    /// The browser's own selector for the element.
    var liveSelector: String
    var outer: String
}

// MARK: - Live picker

@MainActor
enum BrowserPicker {

    struct Failure: LocalizedError {
        var message: String
        var errorDescription: String? { message }
    }

    /// Shows the overlay on the live page and waits for "Use". nil = cancelled.
    /// The inspector sheet drops to half height so the page is tappable, and goes back afterwards.
    static func pick(prompt: String, inspector: WebInspector, from vc: UIViewController) async throws -> BrowserPick? {
        guard let webView = inspector.webView else {
            throw Failure(message: "The browser tab isn't attached. Open the page in the browser, then try again.")
        }
        inspector.setPicking(false)   // the Elements picker and this overlay must not fight over taps

        let sheet = vc.navigationController?.sheetPresentationController
        let previous = sheet?.selectedDetentIdentifier
        if let sheet { sheet.animateChanges { sheet.selectedDetentIdentifier = .medium } }
        defer {
            if let sheet, let previous { sheet.animateChanges { sheet.selectedDetentIdentifier = previous } }
        }

        let result: Any?
        do {
            result = try await webView.callAsyncJavaScript(script, arguments: ["hint": prompt], in: nil, contentWorld: .page)
        } catch {
            throw Failure(message: WebInspector.describe(error))
        }
        guard let json = result as? String, let data = json.data(using: .utf8) else { return nil }
        do {
            return try JSONDecoder().decode(BrowserPick.self, from: data)
        } catch {
            throw Failure(message: "The page returned something unexpected: \(error.localizedDescription)")
        }
    }

    /// Is the live page the one this response was recorded from? (host + path, ignoring query / fragment.)
    static func samePage(_ pick: BrowserPick, as url: URL) -> Bool {
        guard let live = URL(string: pick.url) else { return false }
        func key(_ u: URL) -> String {
            var path = u.path
            while path.count > 1, path.hasSuffix("/") { path.removeLast() }
            return (u.host ?? "").lowercased() + path
        }
        return key(live) == key(url)
    }

    /// Run with callAsyncJavaScript: `hint` is passed in. Resolves with a JSON string, or null on cancel.
    /// The bar sits at the TOP of the page: the inspector sheet covers the bottom half.
    private static let script = #"""
    if (window.__pgPickerActive) { return null; }
    window.__pgPickerActive = true;
    return new Promise(function (resolve) {
      var target = null, trail = [], raf = 0;
      var box = document.createElement('div');
      box.style.cssText = 'position:fixed;display:none;pointer-events:none;box-sizing:border-box;z-index:2147483646;' +
        'border:2px solid #0a84ff;background:rgba(10,132,255,.18);border-radius:4px;';
      var bar = document.createElement('div');
      bar.style.cssText = 'position:fixed;left:10px;right:10px;top:calc(env(safe-area-inset-top,0px) + 8px);z-index:2147483647;' +
        'display:flex;gap:6px;align-items:center;padding:8px;border-radius:16px;background:rgba(20,20,24,.96);color:#fff;' +
        'font:600 13px -apple-system,system-ui,sans-serif;box-shadow:0 6px 24px rgba(0,0,0,.5);';
      var label = document.createElement('div');
      label.style.cssText = 'flex:1;min-width:0;white-space:nowrap;overflow:hidden;text-overflow:ellipsis;opacity:.9;';
      label.textContent = String(hint);
      function btn(text, bg) {
        var b = document.createElement('button');
        b.textContent = text;
        b.style.cssText = 'all:unset;box-sizing:border-box;padding:8px 11px;border-radius:11px;font:600 13px -apple-system,system-ui,sans-serif;' +
          'color:#fff;background:' + bg + ';';
        return b;
      }
      var up = btn('Larger', 'rgba(255,255,255,.16)'), down = btn('Smaller', 'rgba(255,255,255,.16)');
      var use = btn('Use', '#0a84ff'), cancel = btn('\u2715', 'rgba(255,255,255,.16)');
      [label, up, down, use, cancel].forEach(function (n) { bar.appendChild(n); });
      document.documentElement.appendChild(box);
      document.documentElement.appendChild(bar);

      function norm(s) { return String(s || '').replace(/\s+/g, ' ').trim(); }
      function esc(s) { return (window.CSS && CSS.escape) ? CSS.escape(s) : String(s).replace(/[^\w-]/g, '\\$&'); }
      function stableClass(c) { return /^[A-Za-z_-][\w-]{1,30}$/.test(c) && !/\d{3,}/.test(c) && !/^(active|hover|focus|open|show|hide|visible|selected|current|ng-|css-)/.test(c); }
      function stableId(id) { return !!id && /^[A-Za-z][\w-]{2,40}$/.test(id) && !/\d{4,}/.test(id); }
      function unique(sel) { try { return document.querySelectorAll(sel).length === 1; } catch (e) { return false; } }
      function simple(el) {
        var tag = el.tagName.toLowerCase();
        if (stableId(el.id)) { var byId = '#' + esc(el.id); if (unique(byId)) return byId; }
        var cls = [].slice.call(el.classList).filter(stableClass).slice(0, 3);
        return tag + cls.map(function (c) { return '.' + esc(c); }).join('');
      }
      function selectorFor(el) {
        var first = simple(el);
        if (unique(first)) return first;
        var path = [], n = el;
        for (var depth = 0; n && n.nodeType === 1 && n !== document.body && depth < 6; depth++) {
          var part = simple(n), parent = n.parentElement;
          if (parent && part.charAt(0) !== '#') {
            var same = [].filter.call(parent.children, function (c) { return c.tagName === n.tagName; });
            if (same.length > 1) part += ':nth-of-type(' + (same.indexOf(n) + 1) + ')';
          }
          path.unshift(part);
          var sel = path.join(' > ');
          if (unique(sel)) return sel;
          n = parent;
        }
        return path.join(' > ');
      }
      function sig(n) {
        return { tag: n.tagName.toLowerCase(), id: stableId(n.id) ? n.id : '', cls: [].slice.call(n.classList).filter(stableClass) };
      }
      function similar(el) {
        var p = el.parentElement;
        if (!p) return [el];
        var need = [].slice.call(el.classList).filter(stableClass);
        return [].filter.call(p.children, function (s) {
          if (s.tagName !== el.tagName) return false;
          var have = [].slice.call(s.classList);
          return need.every(function (k) { return have.indexOf(k) >= 0; });
        });
      }
      function snap(el) {
        var link = el.tagName === 'A' ? el : el.querySelector('a[href]');
        var img = el.tagName === 'IMG' ? el : el.querySelector('img');
        return {
          text: norm(el.textContent).slice(0, 160),
          href: (link && link.getAttribute('href')) || '',
          img: (img && (img.getAttribute('data-src') || img.getAttribute('src'))) || ''
        };
      }
      function attrs(el) {
        var o = {};
        ['href', 'src', 'data-src', 'data-lazy-src', 'data-original', 'content', 'value', 'title', 'alt', 'datetime'].forEach(function (a) {
          var v = el.getAttribute && el.getAttribute(a);
          if (v) o[a] = String(v).slice(0, 300);
        });
        return o;
      }
      function describe() {
        if (!target) { label.textContent = String(hint); return; }
        var txt = norm(target.textContent).slice(0, 22);
        label.textContent = '<' + simple(target).replace(/^#.*/, target.tagName.toLowerCase()) + '> \u00b7 ' + similar(target).length + ' like this' + (txt ? ' \u00b7 ' + txt : '');
      }
      function draw() {
        if (target && target.isConnected) {
          var r = target.getBoundingClientRect();
          box.style.display = 'block';
          box.style.left = r.left + 'px'; box.style.top = r.top + 'px';
          box.style.width = r.width + 'px'; box.style.height = r.height + 'px';
        } else { box.style.display = 'none'; }
        raf = requestAnimationFrame(draw);
      }
      function inBar(el) { return el === bar || (el && bar.contains(el)); }
      var EVENTS = ['click', 'mousedown', 'mouseup', 'pointerdown', 'pointerup', 'touchstart', 'touchend', 'auxclick'];
      function finish(value) {
        cancelAnimationFrame(raf);
        EVENTS.forEach(function (n) { window.removeEventListener(n, onEvent, true); });
        box.remove(); bar.remove();
        window.__pgPickerActive = false;
        resolve(value ? JSON.stringify(value) : null);
      }
      function onEvent(e) {
        if (inBar(e.target)) return;
        e.stopImmediatePropagation();                       // the page must not react to the tap
        if (e.type === 'click' || e.type === 'auxclick') {
          e.preventDefault();                               // no navigation; scrolling still works
          var el = document.elementFromPoint(e.clientX, e.clientY);
          if (!el || inBar(el) || el === document.documentElement || el === document.body) return;
          target = el; trail = []; describe();
        }
      }
      EVENTS.forEach(function (n) { window.addEventListener(n, onEvent, { capture: true, passive: false }); });

      up.addEventListener('click', function (e) {
        e.preventDefault(); e.stopPropagation();
        var p = target && target.parentElement;
        if (p && p !== document.body && p !== document.documentElement) { trail.push(target); target = p; describe(); }
      });
      down.addEventListener('click', function (e) {
        e.preventDefault(); e.stopPropagation();
        if (trail.length) { target = trail.pop(); describe(); }
      });
      use.addEventListener('click', function (e) {
        e.preventDefault(); e.stopPropagation();
        if (!target) { label.textContent = 'Tap an element first'; return; }
        var sim = similar(target), path = [], n = target.parentElement;
        for (var i = 0; n && n !== document.documentElement && i < 6; i++) { path.push(sig(n)); n = n.parentElement; }
        var s = sig(target);
        finish({
          url: location.href, title: document.title, tag: s.tag, id: s.id, classes: s.cls, attrs: attrs(target),
          me: snap(target), path: path, similarCount: sim.length, similar: sim.slice(0, 8).map(snap),
          liveSelector: selectorFor(target), outer: target.outerHTML.slice(0, 2500)
        });
      });
      cancel.addEventListener('click', function (e) { e.preventDefault(); e.stopPropagation(); finish(null); });
      draw();
    });
    """#
}

// MARK: - Find the live element in the recorded HTML

enum BrowserMatcher {

    struct Resolved {
        var element: Element
        /// The parse `element` belongs to: every selector check must use THIS document (identity).
        var document: Document
        /// 0…100.
        var confidence: Int
        /// Items that look like `element` (same parent, tag and shared stable classes).
        var similar: [Element]
        var fromRendered: Bool
        var notes: [String]
    }

    static let minimumScore = 25

    /// Tries the HTML a scraper receives first; the rendered DOM only when that finds nothing convincing.
    static func resolve(_ pick: BrowserPick, body: String, rendered: String?, url: URL) -> Resolved? {
        func attempt(_ html: String, rendered: Bool) -> Resolved? {
            guard let doc = try? SwiftSoup.parse(html, url.absoluteString) else { return nil }
            return resolve(pick, in: doc, fromRendered: rendered)
        }
        let plain = attempt(body, rendered: false)
        if let plain, plain.confidence >= 60 { return plain }
        if let rendered, rendered != body, let other = attempt(rendered, rendered: true),
           other.confidence > (plain?.confidence ?? 0) { return other }
        return plain
    }

    /// Locates the picked element inside `doc` (an already parsed document the caller keeps using).
    static func resolve(_ pick: BrowserPick, in doc: Document, fromRendered: Bool) -> Resolved? {
        guard let candidates = try? doc.select(pick.tag).array(), !candidates.isEmpty else { return nil }

        var best: (element: Element, score: Int)?
        for el in candidates.prefix(6_000) {
            let s = score(el, against: pick)
            if s > (best?.score ?? 0) { best = (el, s) }
        }
        guard let hit = best, hit.score >= minimumScore else { return nil }
        let el = hit.element

        var similar = [el]
        if let parent = el.parent(), !(parent is Document) {
            // Only classes the static HTML also has: a class the page's JavaScript added must not shrink the list.
            let required = Set(pick.classes).intersection(Set(SelectorGenerator.stableClasses(el)))
            let tag = el.tagName()
            let siblings = parent.children().array().filter {
                $0.tagName() == tag && required.isSubset(of: Set(SelectorGenerator.stableClasses($0)))
            }
            if siblings.contains(where: { $0 === el }) { similar = siblings }
        }

        var notes: [String] = []
        if pick.similarCount > 1, pick.similarCount != similar.count {
            notes.append("The browser shows \(pick.similarCount) like it; the recorded HTML has \(similar.count): the page changes after JavaScript runs.")
        }
        if fromRendered {
            notes.append("Only found in the rendered page: a plain request (and the Worker) won't see it. Turn on “Load through WebView”.")
        }
        if hit.score < 50 { notes.append("Low-confidence match (\(min(100, hit.score))/100): check the result.") }
        return Resolved(element: el, document: doc, confidence: min(100, hit.score), similar: similar,
                        fromRendered: fromRendered, notes: notes)
    }

    /// Prefers the browser's own selector when it is as short as ours, free of positions, and unique in the
    /// scraper's HTML. Otherwise the Swift builder's.
    static func valueSelector(for resolved: Resolved, live: String) -> String {
        let mine = SelectorGenerator.selector(for: resolved.element)
        guard !live.isEmpty, !live.contains(":nth-"), live.count <= mine.count,
              let found = try? resolved.document.select(live).array(),
              found.count == 1, found[0] === resolved.element else { return mine }
        return live
    }

    /// `ancestor` is `el` or one of its ancestors.
    static func contains(_ ancestor: Element, _ el: Element) -> Bool {
        var current: Element? = el
        while let c = current {
            if c === ancestor { return true }
            current = c.parent()
        }
        return false
    }

    // MARK: Scoring

    private static func score(_ el: Element, against pick: BrowserPick) -> Int {
        var s = 0
        if !pick.id.isEmpty, el.id() == pick.id { s += 50 }

        let mine = Set(SelectorGenerator.stableClasses(el))
        let want = Set(pick.classes)
        let union = mine.union(want).count
        if union > 0 { s += 20 * mine.intersection(want).count / union }

        let text = normalize((try? el.text()) ?? "")
        let live = normalize(pick.me.text)
        if !live.isEmpty {
            if text == live {
                s += 30
            } else if live.count >= 4, text.count >= 4,
                      (text.hasPrefix(String(live.prefix(60))) || live.hasPrefix(String(text.prefix(60)))) {
                s += 22
            } else if live.count >= 8, text.contains(String(live.prefix(30))) {
                s += 10
            }
        }

        for (key, value) in pick.attrs where !value.isEmpty {
            let own = (try? el.attr(key)) ?? ""
            guard !own.isEmpty else { continue }
            if ["href", "src", "data-src", "data-lazy-src", "data-original"].contains(key) {
                if urlKey(own) == urlKey(value) { s += 25 }
            } else if own == value {
                s += 8
            }
        }

        // Descendant evidence and ancestors are costlier: only for candidates that already look plausible.
        guard s >= 10 else { return s }

        if !pick.me.href.isEmpty {
            let link: Element? = el.tagName() == "a" ? el : (try? el.select("a[href]").array())?.first
            if let link, urlKey((try? link.attr("href")) ?? "") == urlKey(pick.me.href) { s += 20 }
        }
        if !pick.me.img.isEmpty {
            let img: Element? = el.tagName() == "img" ? el : (try? el.select("img").array())?.first
            if let img {
                let lazy = (try? img.attr("data-src")) ?? ""
                let source = lazy.isEmpty ? ((try? img.attr("src")) ?? "") : lazy
                if urlKey(source) == urlKey(pick.me.img) { s += 15 }
            }
        }

        var current = el.parent()
        for sig in pick.path.prefix(4) {
            guard let p = current, !(p is Document) else { break }
            if p.tagName() == sig.tag { s += 2 }
            if !sig.id.isEmpty, p.id() == sig.id { s += 4 }
            let have = Set(SelectorGenerator.stableClasses(p)), need = Set(sig.cls)
            if !need.isEmpty, have.intersection(need).count * 2 >= need.count { s += 2 }
            current = p.parent()
        }
        return s
    }

    private static func normalize(_ s: String) -> String {
        s.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    /// A URL reduced to its decoded path: scheme, host, query and fragment never decide a match.
    static func urlKey(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let r = s.range(of: "#") { s = String(s[..<r.lowerBound]) }
        if let r = s.range(of: "?") { s = String(s[..<r.lowerBound]) }
        if let r = s.range(of: "://") {
            let rest = s[r.upperBound...]
            s = rest.firstIndex(of: "/").map { String(rest[$0...]) } ?? "/"
        } else if s.hasPrefix("//") {
            let rest = s.dropFirst(2)
            s = rest.firstIndex(of: "/").map { String(rest[$0...]) } ?? "/"
        }
        s = s.removingPercentEncoding ?? s
        while s.count > 1, s.hasSuffix("/") { s.removeLast() }
        return s
    }
}