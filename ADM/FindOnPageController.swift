//
//  FindOnPage.swift
//  Grim
//
//  Find on Page: highlights every match on the page, emphasises the current
//  one, shows "N of M" and steps with next / previous.
//
//  Opened from the dock's "…" menu (BrowserBottomDock) or Settings › Current Page.
//  The bar replaces the address line in the dock while it is open.
//
//  The script runs in its own content world, so the page's JavaScript can't see
//  or break it. Matches are wrapped in <mark> elements and unwrapped on close.
//

import SwiftUI
import WebKit

// MARK: - Controller

final class FindOnPageController: ObservableObject {
    /// The find bar is showing in place of the address line.
    @Published private(set) var isActive = false
    /// What's being searched for. Typing re-runs the search after a short pause.
    @Published var query = "" {
        didSet { if query != oldValue { scheduleSearch() } }
    }
    /// 1-based index of the emphasised match (0 = none).
    @Published private(set) var current = 0
    /// Number of matches on the page.
    @Published private(set) var total = 0
    /// More matches exist than are highlighted (see `FindOnPageScript.limit`).
    @Published private(set) var isCapped = false
    /// Where each match sits down the page, 0 (top) ... 1 (bottom), for the match strip (first 300).
    @Published private(set) var positions: [Double] = []
    /// Bumped to ask the bar to focus its text field.
    @Published private(set) var focusRequest = 0

    private let webView: () -> WKWebView?
    private let world = WKContentWorld.world(name: "GrimFindOnPage")
    private var pendingSearch: DispatchWorkItem?
    /// Ignores late replies from an older search.
    private var generation = 0

    init(webView: @escaping () -> WKWebView?) {
        self.webView = webView
    }

    // MARK: Showing

    func show() {
        isActive = true
        focusRequest += 1
        // Reopened with the last query: highlight it again straight away.
        if !query.isEmpty { runSearch() }
    }

    /// Closes the bar and removes every highlight. Keeps the query for next time.
    func dismiss() {
        guard isActive else { return }
        pendingSearch?.cancel()
        generation += 1
        isActive = false
        resetCounts()
        run("clear")
    }

    // MARK: Stepping

    func next() { step("next") }
    func previous() { step("prev") }

    /// A new page finished loading while the bar is open: search it too.
    func pageDidLoad() {
        guard isActive else { return }
        resetCounts()
        if !query.isEmpty { runSearch() }
    }

    // MARK: Internals

    private func scheduleSearch() {
        guard isActive else { return }
        pendingSearch?.cancel()
        if query.isEmpty {
            generation += 1
            resetCounts()
            run("clear")
            return
        }
        let work = DispatchWorkItem { [weak self] in self?.runSearch() }
        pendingSearch = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: work)
    }

    private func runSearch() {
        pendingSearch?.cancel()
        run("search", query: query)
    }

    private func step(_ action: String) {
        guard isActive, !query.isEmpty else { return }
        // Nothing found yet (the page was still loading): search instead.
        if total == 0 { runSearch(); return }
        UISelectionFeedbackGenerator().selectionChanged()
        run(action, query: query)
    }

    private func resetCounts() {
        current = 0
        total = 0
        isCapped = false
        positions = []
    }

    private func run(_ action: String, query: String = "") {
        guard let webView = webView() else { resetCounts(); return }
        generation += 1
        let token = generation
        let body = FindOnPageScript.install + "\nreturn window.__grimFind.run(action, query);"
        webView.callAsyncJavaScript(
            body,
            arguments: ["action": action, "query": query],
            in: nil,
            in: world
        ) { [weak self] result in
            guard let self, token == self.generation else { return }
            guard case .success(let value) = result, let dict = value as? [String: Any] else {
                if action != "clear" { self.resetCounts() }
                return
            }
            self.total = (dict["total"] as? NSNumber)?.intValue ?? 0
            self.current = (dict["current"] as? NSNumber)?.intValue ?? 0
            self.isCapped = (dict["capped"] as? NSNumber)?.boolValue ?? false
            if let list = dict["positions"] as? [NSNumber] { self.positions = list.map(\.doubleValue) }
        }
    }
}

// MARK: - Script

enum FindOnPageScript {
    /// Highlights past this many are skipped so huge pages stay responsive.
    static let limit = 1000

    /// Installs `window.__grimFind` once per page (in the find content world).
    static let install = #"""
    if (!window.__grimFind) {
      const MARK = 'grim-find-mark', CUR = 'grim-find-current', LIMIT = \#(limit);
      const SKIP = new Set(['SCRIPT', 'STYLE', 'NOSCRIPT', 'TEXTAREA', 'INPUT', 'SELECT',
                            'OPTION', 'TEMPLATE', 'IFRAME', 'SVG', 'CANVAS', 'HEAD', 'TITLE']);
      let marks = [], index = -1, lastQuery = '', capped = false;

      const ensureStyle = () => {
        if (document.getElementById('grim-find-style')) return;
        const s = document.createElement('style');
        s.id = 'grim-find-style';
        s.textContent =
          'mark.' + MARK + '{background:#ffe066!important;color:#111!important;border-radius:2px;' +
          'padding:0!important;margin:0!important;box-shadow:none!important;text-shadow:none!important;}' +
          'mark.' + MARK + '.' + CUR + '{background:#ff9632!important;' +
          'box-shadow:0 0 0 2px #ff9632,0 1px 6px rgba(0,0,0,.45)!important;}';
        (document.head || document.documentElement).appendChild(s);
      };

      const visibleCache = new Map();
      const isVisible = (el) => {
        if (visibleCache.has(el)) return visibleCache.get(el);
        let v;
        if (typeof el.checkVisibility === 'function') {
          v = el.checkVisibility({ visibilityProperty: true, opacityProperty: false });
        } else {
          v = el.getClientRects().length > 0 && getComputedStyle(el).visibility !== 'hidden';
        }
        visibleCache.set(el, v);
        return v;
      };

      const clear = () => {
        const parents = new Set();
        for (const m of marks) {
          const p = m.parentNode;
          if (!p) continue;
          while (m.firstChild) p.insertBefore(m.firstChild, m);
          p.removeChild(m);
          parents.add(p);
        }
        parents.forEach((p) => { try { p.normalize(); } catch (e) {} });
        marks = []; index = -1; capped = false;
      };

      const positions = () => {
        const h = Math.max(document.documentElement.scrollHeight, document.body ? document.body.scrollHeight : 0, 1);
        return marks.slice(0, 300).map((m) => (m.getBoundingClientRect().top + window.scrollY) / h);
      };
      const state = () => ({ total: marks.length, current: index + 1, capped: capped, positions: positions() });

      const select = (i, scroll) => {
        if (!marks.length) { index = -1; return; }
        if (index >= 0 && marks[index]) marks[index].classList.remove(CUR);
        index = ((i % marks.length) + marks.length) % marks.length;
        const m = marks[index];
        m.classList.add(CUR);
        if (scroll) m.scrollIntoView({ block: 'center', inline: 'nearest', behavior: 'auto' });
      };

      const search = (query) => {
        clear();
        visibleCache.clear();
        lastQuery = query;
        if (!query) return state();
        const root = document.body || document.documentElement;
        if (!root) return state();
        ensureStyle();
        const needle = query.toLowerCase();

        const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT, {
          acceptNode(node) {
            const p = node.parentElement;
            if (!p || SKIP.has(p.tagName.toUpperCase())) return NodeFilter.FILTER_REJECT;
            const text = node.nodeValue;
            if (!text || text.length < needle.length) return NodeFilter.FILTER_REJECT;
            if (!text.toLowerCase().includes(needle)) return NodeFilter.FILTER_REJECT;
            if (p.closest('[contenteditable=""],[contenteditable="true"],svg')) return NodeFilter.FILTER_REJECT;
            if (!isVisible(p)) return NodeFilter.FILTER_REJECT;
            return NodeFilter.FILTER_ACCEPT;
          }
        });
        const nodes = [];
        while (walker.nextNode()) nodes.push(walker.currentNode);

        outer:
        for (const node of nodes) {
          const text = node.nodeValue, lower = text.toLowerCase();
          // Lower-casing changed the length (rare letters): offsets wouldn't line up.
          if (lower.length !== text.length) continue;
          let rest = node, consumed = 0, at = lower.indexOf(needle);
          while (at !== -1) {
            if (marks.length >= LIMIT) { capped = true; break outer; }
            const hit = rest.splitText(at - consumed);
            rest = hit.splitText(needle.length);
            const mark = document.createElement('mark');
            mark.className = MARK;
            hit.parentNode.insertBefore(mark, hit);
            mark.appendChild(hit);
            marks.push(mark);
            consumed = at + needle.length;
            at = lower.indexOf(needle, consumed);
          }
        }

        // Start at the first match on screen or below it, like Safari.
        let first = marks.findIndex((m) => m.getBoundingClientRect().bottom >= 0);
        if (first < 0) first = 0;
        select(first, true);
        return state();
      };

      // The page may re-render and drop highlights (React and friends): search again.
      const step = (delta, query) => {
        marks = marks.filter((m) => m.isConnected);
        if (index >= marks.length) index = marks.length - 1;
        if (!marks.length || query !== lastQuery) return search(query);
        select(index + delta, true);
        return state();
      };

      window.__grimFind = {
        run(action, query) {
          switch (action) {
            case 'search': return search(query);
            case 'next':   return step(1, query);
            case 'prev':   return step(-1, query);
            default:       clear(); return state();
          }
        }
      };
    }
    """#
}

// MARK: - Bar

/// Replaces the dock's address line while Find on Page is open.
struct FindOnPageBar: View {
    @ObservedObject var controller: FindOnPageController
    /// Accent of the dock icons (normal or private gradient).
    let tint: AnyShapeStyle
    @FocusState private var fieldFocused: Bool
    /// Dynamic Type, capped like the dock's.
    @ScaledMetric(relativeTo: .body) private var typeScale: CGFloat = 1
    private var ts: CGFloat { min(max(typeScale, 0.85), 1.35) }

    private let fill = Color(red: 0.11, green: 0.11, blue: 0.12)
    private let edge = LinearGradient(colors: [Color.white.opacity(0.16), Color.white.opacity(0.02)],
                                      startPoint: .top, endPoint: .bottom)
    private var hasMatches: Bool { controller.total > 0 }

    var body: some View {
        HStack(spacing: 4) {
            field

            stepButton("chevron.up", label: "Previous match") { controller.previous() }
            stepButton("chevron.down", label: "Next match") { controller.next() }

            Button("Done") { controller.dismiss() }
                .font(.system(size: 14 * ts, weight: .semibold, design: .rounded))
                .foregroundStyle(tint)
                .padding(.leading, 4)
        }
        .onAppear { fieldFocused = true }
        .onChange(of: controller.focusRequest) { _, _ in fieldFocused = true }
    }

    private var field: some View {
        HStack(spacing: 8) {
            Image(systemName: "text.magnifyingglass")
                .font(.system(size: 13 * ts, weight: .bold))
                .foregroundStyle(tint)

            TextField("Find on Page", text: $controller.query)
                .font(.system(size: 15 * ts, weight: .medium, design: .rounded))
                .foregroundColor(.white)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .focused($fieldFocused)
                .onSubmit {
                    controller.next()
                    fieldFocused = true
                }

            if !controller.query.isEmpty {
                Text(countText)
                    .font(.system(size: 12 * ts, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundColor(hasMatches ? Color.white.opacity(0.75) : Color.orange.opacity(0.9))
                    .lineLimit(1)
                    .fixedSize()
                    .contentTransition(.numericText())
                    .accessibilityLabel(accessibilityCount)

                Button { controller.query = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 15 * ts))
                        .foregroundColor(Color.white.opacity(0.35))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 40)
        .background(Capsule().fill(fill))
        .overlay(Capsule().stroke(edge, lineWidth: 1))
        .contentShape(Capsule())
        .onTapGesture { fieldFocused = true }
    }

    private var countText: String {
        guard hasMatches else { return "No matches" }
        return "\(controller.current) of \(controller.total)\(controller.isCapped ? "+" : "")"
    }

    private var accessibilityCount: String {
        guard hasMatches else { return "No matches" }
        return "Match \(controller.current) of \(controller.total)"
    }

    private func stepButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 16 * ts, weight: .bold))
                .foregroundStyle(hasMatches ? tint : AnyShapeStyle(Color.white.opacity(0.22)))
                .frame(width: 34, height: 40)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!hasMatches)
        .accessibilityLabel(label)
    }
}
