//
//  TransportFactory.swift
//  Grim
//
//  Created by rs on 24/10/2026.
//


//
//  TransportFactory.swift
//  Addon Playground — Stage 5 (reconstructed)
//
//  Picks the live transport for a recipe. The WebView fallback (`viaWebView`) was not
//  part of what could be reconstructed: until a WebView transport is plugged in here,
//  every recipe goes through URLSession with its seed cookies.
//

import Foundation

enum TransportFactory {
    static func make(for recipe: Recipe) -> RecipeTransport {
        LiveTransport(seedCookies: recipe.seedCookies ?? [])
    }
}