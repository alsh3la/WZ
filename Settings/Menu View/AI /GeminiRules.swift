//
//  GeminiRules.swift
//  Grim
//
//  Created by rs on 26/10/2026.
//


//
//  GeminiRules.swift
//  Gemini engine — a user-editable rules file that is added to every request.
//
//  Documents/Gemini Rules.md is created on first use. Edit it in the built-in text editor
//  (Gemini Settings → Rules); changes apply from the next message.
//

import Foundation

enum GeminiRules {
    static let enabledKey = "gemini.rulesEnabled"
    static let maxChars = 8_000

    static var enabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }

    static var url: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Gemini Rules.md")
    }

    static let defaultText = """
    # Gemini Rules

    ## Links
    - When I ask you to find, open or search for a website, app, tool or page, always include the full URL (https://...), one per line, official site first.
    - Only give URLs you are confident are real. If you are not sure, give a search link instead: https://www.google.com/search?q=terms+with+plus+signs
    - Never invent paths or deep links. Link the site's home page unless you know the exact page.

    ## Style
    - Answer first, then details. Keep replies short unless I ask for more.
    - Use a numbered list for steps and fenced blocks for code.

    ## Files
    - Never guess what a file contains: read it with the tools first.
    - When I ask you to write or fix a file, call the tool once with the final content.

    ## Honesty
    - If you don't know or can't verify something, say so briefly instead of guessing.
    """

    static func ensureFile() {
        guard !FileManager.default.fileExists(atPath: url.path) else { return }
        reset()
    }

    static func reset() {
        try? defaultText.write(to: url, atomically: true, encoding: .utf8)
    }

    /// The rules text for the system prompt (empty when the file is blank).
    static func load() -> String {
        ensureFile()
        let text = (try? String(contentsOf: url, encoding: .utf8)) ?? defaultText
        return String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxChars))
    }
}