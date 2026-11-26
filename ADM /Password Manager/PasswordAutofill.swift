//
//  PasswordAutofill.swift
//  Grim
//
//  Used by the in-app browser (BrowserViewModel.swift) to fill saved logins.
//  Finding out *whether* a login exists for a site needs no unlock, but the
//  username and password are only typed into the page after
//  Face ID / Touch ID / passcode succeeds.
//
//  The public API is unchanged: normalizedHost, matches, entries(forHost:),
//  isFillable, authenticate, Step, detectStep, fill.
//

import SwiftUI
import UIKit
import LocalAuthentication
import WebKit

enum PasswordAutofill {

    /// "https://www.Example.com/login" -> "example.com"
    static func normalizedHost(_ raw: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !s.isEmpty else { return nil }
        if !s.contains("://") { s = "https://" + s }
        guard let host = URL(string: s)?.host, !host.isEmpty else { return nil }
        return cleanHost(host)
    }

    /// Lower case, no trailing dot, no "www.".
    private static func cleanHost(_ host: String) -> String {
        var h = host.lowercased()
        while h.hasSuffix(".") { h.removeLast() }
        if h.hasPrefix("www.") { h = String(h.dropFirst(4)) }
        return h
    }

    /// Two-part endings such as "co.uk", so "bbc.co.uk" is treated as one site.
    private static let multiPartSuffixes: Set<String> = [
        "co.uk", "org.uk", "ac.uk", "gov.uk", "com.au", "net.au", "org.au", "co.nz",
        "co.jp", "co.in", "co.kr", "co.il", "co.za", "com.br", "com.mx", "com.ar",
        "com.tr", "com.sa", "com.eg", "com.bh", "com.sg", "com.my", "com.hk", "com.cn", "com.pk",
        "gov.sa", "edu.sa", "net.sa", "org.sa", "com.kw", "com.qa", "com.om", "co.ae", "gov.ae",
        "com.tw", "co.id", "com.vn", "com.ph", "com.ng", "co.ke", "com.co", "com.pe"
    ]

    /// Hosting domains where unrelated people own sibling subdomains
    /// ("alice.github.io" and "bob.github.io"). These only match exactly.
    private static let sharedHostSuffixes: [String] = [
        "github.io", "gitlab.io", "blogspot.com", "herokuapp.com", "vercel.app", "netlify.app",
        "pages.dev", "workers.dev", "web.app", "firebaseapp.com", "appspot.com",
        "azurewebsites.net", "cloudfront.net", "amazonaws.com", "glitch.me", "repl.co",
        "onrender.com", "wordpress.com", "wixsite.com", "weebly.com", "tumblr.com",
        "fly.dev", "ngrok.io", "ngrok-free.app", "trycloudflare.com", "replit.app",
        "railway.app", "surge.sh", "myshopify.com", "carrd.co", "notion.site", "framer.website"
    ]

    /// "accounts.google.com" -> "google.com", "news.bbc.co.uk" -> "bbc.co.uk"
    static func siteKey(_ host: String) -> String {
        let labels = host.split(separator: ".").map(String.init)
        guard labels.count > 2 else { return host }
        let lastTwo = labels.suffix(2).joined(separator: ".")
        if multiPartSuffixes.contains(lastTwo) { return labels.suffix(3).joined(separator: ".") }
        return lastTwo
    }

    private static func isIPAddress(_ host: String) -> Bool {
        host.contains(":") || host.unicodeScalars.allSatisfy { CharacterSet(charactersIn: "0123456789.").contains($0) }
    }

    /// The shared hosting suffix a host sits under, if any.
    private static func sharedSuffix(of host: String) -> String? {
        sharedHostSuffixes.first { host == $0 || host.hasSuffix("." + $0) }
    }

    /// "com", "co.uk": a login saved for one of these must never match whole domains.
    private static func isPublicSuffix(_ host: String) -> Bool {
        !host.contains(".") || multiPartSuffixes.contains(host)
    }

    /// A saved login matches the page when:
    /// - the hosts are the same, or the page is a subdomain of the saved site, or
    /// - both belong to the same site: a login saved for "myaccount.google.com" also
    ///   works on "accounts.google.com", where Google's sign-in form lives.
    /// Look-alikes ("example.com.evil.com"), IP addresses, shared hosting domains and
    /// logins in Recently Deleted never match across different subdomains.
    static func matches(_ entry: PasswordEntry, host: String) -> Bool {
        guard entry.deletedAt == nil, !entry.password.isEmpty,
              let saved = normalizedHost(entry.website) else { return false }
        let page = cleanHost(host)
        guard !page.isEmpty else { return false }

        if page == saved { return true }

        // IP addresses (and IPv6): exact match only.
        if isIPAddress(saved) || isIPAddress(page) { return false }

        // Shared hosting. Checked before the subdomain rule: before, a login saved for
        // "github.io" or "amazonaws.com" matched every site hosted there.
        if let suffix = sharedSuffix(of: saved) {
            // "alice.github.io" also covers "blog.alice.github.io"; the bare suffix covers nothing.
            return saved != suffix && page.hasSuffix("." + saved)
        }
        if sharedSuffix(of: page) != nil { return false }

        if page.hasSuffix("." + saved) { return !isPublicSuffix(saved) }
        return siteKey(page) == siteKey(saved)
    }

    /// Only logins saved for the site you are on. Exact host first, then favourites,
    /// then the one you used most recently.
    static func entries(forHost host: String) -> [PasswordEntry] {
        let page = cleanHost(host)
        return PasswordVault.load()
            .filter { matches($0, host: host) }
            .sorted { a, b in
                let aExact = normalizedHost(a.website) == page
                let bExact = normalizedHost(b.website) == page
                if aExact != bExact { return aExact }
                if a.isFavorite != b.isFavorite { return a.isFavorite }
                return (a.lastUsedAt ?? .distantPast) > (b.lastUsedAt ?? .distantPast)
            }
    }

    /// Only autofills over HTTPS (or plain HTTP to this device), so credentials never go to a plain-HTTP site.
    static func isFillable(_ url: URL?) -> Bool {
        guard let url, let host = url.host?.lowercased(), !host.isEmpty else { return false }
        switch url.scheme?.lowercased() {
        case "https": return true
        case "http":  return host == "localhost" || host == "127.0.0.1" || host == "::1"
        default:      return false
        }
    }

    /// Face ID / Touch ID / passcode. `completion` always runs on the main actor.
    static func authenticate(completion: @escaping @MainActor (Bool) -> Void) {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            Task { @MainActor in completion(false) }
            return
        }
        context.evaluatePolicy(.deviceOwnerAuthentication,
                               localizedReason: "Fill your saved password") { success, _ in
            Task { @MainActor in completion(success) }
        }
    }

    /// Which screen of a login the page is showing.
    enum Step {
        case username   // two-step sites: username/email screen
        case password   // password screen (or a single-step form)
    }

    /// JavaScript shared by detection and filling: finds visible, editable fields.
    private static let pageHelpersJS = """
    const isVisible = function(el) {
      const r = el.getBoundingClientRect();
      const s = getComputedStyle(el);
      return r.width > 0 && r.height > 0 && s.visibility !== 'hidden' && s.display !== 'none' && s.opacity !== '0';
    };
    const usable = function(el) { return isVisible(el) && !el.disabled && !el.readOnly; };
    const passwordFields = function() {
      return Array.from(document.querySelectorAll('input[type=password]')).filter(usable);
    };
    const findUsernameField = function(scope) {
      const inputs = Array.from((scope || document).querySelectorAll('input')).filter(function(i) {
        const t = (i.getAttribute('type') || 'text').toLowerCase();
        return usable(i) && ['text', 'email', 'tel'].indexOf(t) !== -1;
      });
      const hint = /user|e-?mail|login|account|identifier|phone|mobile/i;
      const notHint = /search|query|coupon|zip|postal|captcha|otp|one-time-code|code/i;
      for (let n = 0; n < inputs.length; n++) {
        const i = inputs[n];
        const t = (i.getAttribute('type') || 'text').toLowerCase();
        const ac = (i.getAttribute('autocomplete') || '').toLowerCase();
        if (ac.indexOf('username') !== -1 || ac === 'email') { return i; }
        const d = [i.name, i.id, ac, i.getAttribute('aria-label'), i.placeholder].join(' ');
        if (notHint.test(d)) { continue; }
        if (t === 'email' || hint.test(d)) { return i; }
      }
      return null;
    };
    """

    /// Detects which login screen is showing. The username screen is only reported
    /// when `wantsUsernameStep` is true (a saved two-step login exists for this site).
    /// Runs in an isolated JavaScript world, so the page can't tamper with the checks.
    @MainActor
    static func detectStep(_ webView: WKWebView,
                           wantsUsernameStep: Bool,
                           completion: @escaping @MainActor (Step?) -> Void) {
        let script = """
        \(pageHelpersJS)
        if (passwordFields().length > 0) { return 'password'; }
        if (wantsUsername && findUsernameField(document)) { return 'username'; }
        return 'none';
        """
        webView.callAsyncJavaScript(script,
                                    arguments: ["wantsUsername": wantsUsernameStep],
                                    in: nil,
                                    in: .defaultClient) { result in
            let value = try? result.get()
            let step: Step?
            switch value as? String {
            case "password": step = .password
            case "username": step = .username
            default:         step = nil
            }
            Task { @MainActor in completion(step) }
        }
    }

    /// Types the username and password into the page's login form. Runs in
    /// an isolated JavaScript world, so scripts on the page can't read the values.
    ///
    /// - `.username` step: fills only the username/email (two-step sites, first screen).
    /// - `.password` step: fills the password; for two-step logins that is the password
    ///   only, otherwise the username next to it as well.
    ///
    /// The page is checked again right before typing: Face ID takes a moment and the
    /// page can navigate to another site in the meantime.
    @MainActor
    static func fill(_ entry: PasswordEntry, in webView: WKWebView, step: Step) {
        guard let url = webView.url, isFillable(url), let host = url.host, matches(entry, host: host) else {
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            return
        }
        let mode: String
        switch step {
        case .username: mode = "username"
        case .password: mode = entry.twoStepLogin ? "password" : "both"
        }
        let script = """
        \(pageHelpersJS)
        const setValue = function(el, v) {
          const proto = (el instanceof HTMLTextAreaElement) ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
          const desc = Object.getOwnPropertyDescriptor(proto, 'value');
          if (desc && desc.set) { desc.set.call(el, v); } else { el.value = v; }
          el.dispatchEvent(new Event('input', { bubbles: true }));
          el.dispatchEvent(new Event('change', { bubbles: true }));
        };
        if (mode === 'username') {
          const field = findUsernameField(document);
          if (!field || !u) { return false; }
          setValue(field, u);
          return true;
        }
        const pwFields = passwordFields();
        if (pwFields.length === 0) { return false; }
        // Sign-up and change-password forms: prefer the current-password field.
        const pw = pwFields.find(function(f) {
          return (f.getAttribute('autocomplete') || '').indexOf('current-password') !== -1;
        }) || pwFields[0];
        if (mode === 'both' && u) {
          const scope = pw.form || document;
          let user = findUsernameField(scope);
          if (user && !(user.compareDocumentPosition(pw) & Node.DOCUMENT_POSITION_FOLLOWING)) { user = null; }
          if (!user) {
            const allowed = ['text', 'email', 'tel', ''];
            Array.from(scope.querySelectorAll('input')).filter(function(i) {
              return usable(i) && allowed.indexOf((i.getAttribute('type') || '').toLowerCase()) !== -1;
            }).forEach(function(c) {
              if (c.compareDocumentPosition(pw) & Node.DOCUMENT_POSITION_FOLLOWING) { user = c; }
            });
          }
          if (user) { setValue(user, u); }
        }
        setValue(pw, p);
        return true;
        """
        let entryID = entry.id
        let code = (step == .password) ? entry.totp?.code() : nil
        webView.callAsyncJavaScript(script,
                                    arguments: ["u": entry.username, "p": entry.password, "mode": mode],
                                    in: nil,
                                    in: .defaultClient) { result in
            let value = try? result.get()
            let filled = (value as? Bool) ?? false
            Task { @MainActor in
                guard filled else {
                    UINotificationFeedbackGenerator().notificationOccurred(.warning)
                    return
                }
                PasswordStore.shared.recordUse(entryID)
                if let code, PasswordSettings.shared.copyTOTPAfterFill {
                    // Ready to paste on the site's 2FA screen; clears like any other copy.
                    SecureClipboard.copy(code)
                } else {
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                }
            }
        }
    }
}
