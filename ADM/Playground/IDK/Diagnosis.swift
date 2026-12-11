//
//  Diagnosis.swift
//  Grim
//
//  Created by rs on 24/10/2026.
//


//
//  Diagnosis.swift
//  Addon Playground — Stage 5 (reconstructed)
//
//  Turns a preview error message into a short title + what-to-do hint.
//  Matches the wording of RecipeError.errorDescription and common URLSession errors.
//

import Foundation

struct Diagnosis: Sendable {
    var title: String
    var hint: String

    static func describe(error: Error) -> Diagnosis {
        describe(error: (error as? LocalizedError)?.errorDescription ?? "\(error)")
    }

    static func describe(error message: String) -> Diagnosis {
        let m = message.lowercased()

        if m.contains("missing variable") {
            let name = quoted(in: message).map { "{{\($0)}}" } ?? "A {{variable}}"
            return Diagnosis(title: "\(name) has no value",
                             hint: "Set a sample for it under VARIABLES, or give it a default in the recipe.")
        }
        if m.contains("no recorded response") {
            return Diagnosis(title: "No recorded response for this request",
                             hint: "Offline previews only replay recordings. Set the variable samples to the recorded values so the URL matches, or switch to live requests.")
        }
        if let status = httpStatus(in: message) {
            switch status {
            case 401, 403:
                return Diagnosis(title: "Blocked (HTTP \(status))",
                                 hint: "The site rejected the request. Check headers and cookies (try “Minimize headers”), or load the step through the WebView.")
            case 404, 410:
                return Diagnosis(title: "Not found (HTTP \(status))",
                                 hint: "Check the URL template and the sample values.")
            case 429:
                return Diagnosis(title: "Rate limited (HTTP 429)",
                                 hint: "Wait a bit, or lower the fan-out limit.")
            case 500...599:
                return Diagnosis(title: "Server error (HTTP \(status))",
                                 hint: "The site failed. Retry later; if it persists the request is probably malformed.")
            default:
                return Diagnosis(title: "Unexpected status (HTTP \(status))",
                                 hint: "Accept it with the step's expected statuses, or fix the request.")
            }
        }
        if m.contains("required value") {
            return Diagnosis(title: "A required value wasn't found",
                             hint: "The selector or path no longer matches the response. Pick it again, or make the value optional.")
        }
        if m.contains("nothing extracted") {
            return Diagnosis(title: "Nothing was extracted",
                             hint: "Add a value or a list to this step, or re-pick them from the response.")
        }
        if m.contains("bad css selector") {
            return Diagnosis(title: "Invalid CSS selector", hint: "Pick the element again, or fix the selector by hand.")
        }
        if m.contains("bad regex") {
            return Diagnosis(title: "Invalid regular expression", hint: "Fix the pattern; escape special characters with a backslash.")
        }
        if m.contains("template syntax") || m.contains("unknown filter") {
            return Diagnosis(title: "Template error",
                             hint: "Check the {{ }} expression. Filters are separated by “ | ” (with spaces).")
        }
        if m.contains("host not allowed") {
            return Diagnosis(title: "Host not allowed", hint: "Add the host to the recipe's allowed hosts, or fix the URL.")
        }
        if m.contains("bad url") {
            return Diagnosis(title: "Invalid URL", hint: "Check the URL template and the variable values.")
        }
        if m.contains("unsupported") {
            return Diagnosis(title: "Unsupported here", hint: message)
        }
        if m.contains("timed out") {
            return Diagnosis(title: "Request timed out", hint: "The site is slow or blocking you. Retry, or raise the step's timeout.")
        }
        if m.contains("offline") || m.contains("not connected") || m.contains("could not be found") || m.contains("hostname") {
            return Diagnosis(title: "Can't reach the site", hint: "Check the connection and the host name.")
        }
        if m.contains("ssl") || m.contains("certificate") || m.contains("secure connection") {
            return Diagnosis(title: "Secure connection failed", hint: "The site's certificate could not be verified.")
        }
        return Diagnosis(title: "Preview failed", hint: message)
    }

    // MARK: Helpers

    private static func httpStatus(in message: String) -> Int? {
        guard let r = message.range(of: #"HTTP \d{3}"#, options: .regularExpression) else { return nil }
        return Int(message[r].dropFirst(5))
    }

    /// First “curly-quoted” fragment.
    private static func quoted(in message: String) -> String? {
        guard let open = message.firstIndex(of: "“"),
              let close = message[message.index(after: open)...].firstIndex(of: "”") else { return nil }
        let text = String(message[message.index(after: open)..<close])
        return text.isEmpty ? nil : text
    }
}