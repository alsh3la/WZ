//
//  RecipeSkeleton.swift
//  Addon Playground — Stage 2 (bridge from Stage 1)
//
//  Turns a pinned-steps draft into a recipe with requests only. Stage 3 (the builder)
//  then adds the extraction rules by tapping JSON nodes / DOM elements.
//

import Foundation

extension Recipe {

    static func skeleton(from draft: RecipeDraft) -> Recipe {
        // Headers the browser/recipe supplies itself, or that the transport computes.
        let skip: Set<String> = ["cookie", "user-agent", "accept-language", "content-length", "host", "origin"]

        var used: [String: Int] = [:]
        var steps: [RecipeStep] = []
        for pinned in draft.steps {
            let n = used[pinned.role.rawValue, default: 0]
            used[pinned.role.rawValue] = n + 1
            let id = n == 0 ? pinned.role.rawValue : "\(pinned.role.rawValue)\(n + 1)"

            let ex = pinned.exchange
            var headers = ex.requestHeaders.filter { !skip.contains($0.key.lowercased()) }
            if ex.kind != "document", let referer = ex.inferredHeaders["Referer"] { headers["Referer"] = referer }

            var request = RequestSpec(url: ex.url)
            request.method = ex.method.uppercased() == "GET" ? nil : ex.method
            request.headers = headers.isEmpty ? nil : headers
            request.body = ex.requestBody
            steps.append(RecipeStep(id: id, role: pinned.role, title: pinned.title, request: request))
        }

        var recipe = Recipe(name: draft.name)
        recipe.id = draft.id   // stable id: one draft <-> one saved recipe file, so auto-save overwrites instead of duplicating
        recipe.steps = steps
        recipe.allowedHosts = Array(Set(draft.steps.map { $0.exchange.host }.filter { !$0.isEmpty })).sorted()
        recipe.userAgent = draft.steps.compactMap { $0.exchange.inferredHeaders["User-Agent"] }.first
        recipe.acceptLanguage = draft.steps.compactMap { $0.exchange.inferredHeaders["Accept-Language"] }.first

        var seen = Set<String>()
        let cookies = draft.steps.flatMap { $0.exchange.cookies }.filter {
            seen.insert("\($0.name)|\($0.domain)|\($0.path)").inserted
        }
        recipe.seedCookies = cookies.isEmpty ? nil : cookies
        return recipe
    }
}
