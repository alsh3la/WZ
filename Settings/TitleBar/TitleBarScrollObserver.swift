//
//  TitleBarScrollObserver.swift
//  Floating Tab Bar (beta). Watches whichever vertical scroll view the user
//  last touched — in any tab, without changes to the tab views — and reports
//  whether it's scrolled away from the top.
//
//  How: a touch "sniffer" recognizer on the key window. It never recognizes
//  (shouldReceive returns false), so it can't interfere with any gesture; it
//  only notes the scroll view under each new touch and KVO-observes its offset.
//

import UIKit
import Combine

@MainActor
final class TitleBarScrollObserver: NSObject, ObservableObject, UIGestureRecognizerDelegate {
    static let shared = TitleBarScrollObserver()

    /// True while the tracked scroll view is scrolled past `floatAfter`.
    @Published private(set) var isScrolled = false

    /// Hysteresis so the bar doesn't flicker around the threshold.
    private let floatAfter: CGFloat = 24
    private let dockBelow: CGFloat = 4
    /// Content must overflow by at least this much, or floating could make the
    /// scroll view tall enough that it stops scrolling and docks again.
    private let minOverflow: CGFloat = 80

    private var sniffer: UIGestureRecognizer?
    private weak var tracked: UIScrollView?
    private var offsetObservation: NSKeyValueObservation?
    private var running = false

    private override init() { super.init() }

    // MARK: Lifecycle

    func start() {
        running = true
        attachIfNeeded()
    }

    func stop() {
        running = false
        if let sniffer { sniffer.view?.removeGestureRecognizer(sniffer) }
        sniffer = nil
        reset()
    }

    /// Forget the tracked scroll view and dock (tab switch, page swap).
    func reset() {
        offsetObservation?.invalidate()
        offsetObservation = nil
        tracked = nil
        setScrolled(false)
    }

    private func attachIfNeeded() {
        guard running, sniffer == nil else { return }
        guard let window = Self.keyWindow else {
            // Called before the window exists (cold launch) — try again next run loop.
            DispatchQueue.main.async { [weak self] in self?.attachIfNeeded() }
            return
        }
        let r = UITapGestureRecognizer()
        r.cancelsTouchesInView = false
        r.delaysTouchesBegan = false
        r.delaysTouchesEnded = false
        r.delegate = self
        window.addGestureRecognizer(r)
        sniffer = r
    }

    private static var keyWindow: UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first { $0.isKeyWindow }
    }

    // MARK: UIGestureRecognizerDelegate

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if let sv = Self.verticalScrollView(containing: touch.view) { track(sv) }
        return false   // observe only — never take part in gesture handling
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    // MARK: Tracking

    private func track(_ sv: UIScrollView) {
        guard sv !== tracked else { return }
        offsetObservation?.invalidate()
        tracked = sv
        offsetObservation = sv.observe(\.contentOffset, options: [.initial, .new]) { [weak self] sv, _ in
            MainActor.assumeIsolated { self?.evaluate(sv) }
        }
    }

    private func evaluate(_ sv: UIScrollView) {
        guard sv === tracked, sv.window != nil else { return }
        let fromTop = sv.contentOffset.y + sv.adjustedContentInset.top
        let overflow = sv.contentSize.height + sv.adjustedContentInset.top + sv.adjustedContentInset.bottom
            - sv.bounds.height
        if isScrolled {
            if fromTop < dockBelow { setScrolled(false) }
        } else if fromTop > floatAfter && overflow > minOverflow {
            setScrolled(true)
        }
    }

    private func setScrolled(_ value: Bool) {
        if isScrolled != value { isScrolled = value }
    }

    /// Nearest ancestor that scrolls vertically. Skips horizontal carousels and text views.
    private static func verticalScrollView(containing view: UIView?) -> UIScrollView? {
        var v = view
        while let current = v {
            if let sv = current as? UIScrollView, !(sv is UITextView),
               sv.isScrollEnabled,
               sv.alwaysBounceVertical || sv.contentSize.height > sv.bounds.height + 1 {
                return sv
            }
            v = current.superview
        }
        return nil
    }
}
