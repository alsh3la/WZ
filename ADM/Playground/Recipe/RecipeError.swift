//
//  RecipeError.swift
//  Grim
//
//  Created by rs on 24/10/2026.
//


//
//  RecipeError.swift
//  Addon Playground — Stage 2
//
//  Every error the recipe engine throws. Cases/labels match the call sites in
//  RecipeHTML, RecipeTemplate, RecipeInterpreter, RecipeExtraction, RecipeTransport.
//

import Foundation

enum RecipeError: LocalizedError {
    case badSelector(String)
    case badRegex(String)
    case badURL(String)
    case templateSyntax(String)
    case unknownFilter(String)
    case missingVariable(String)
    case unknownStep(String)
    case noStep(StepRole)
    case unsupported(String)
    case hostNotAllowed(String)
    case http(step: String, status: Int, url: String)
    case extractionFailed(step: String, name: String)
    case fixtureMiss(method: String, url: String)
    case badFixture(String)

    var errorDescription: String? {
        switch self {
        case .badSelector(let s):       return "Bad CSS selector: \(s)"
        case .badRegex(let p):          return "Bad regex: \(p)"
        case .badURL(let u):            return "Bad URL: \(u)"
        case .templateSyntax(let t):    return "Template syntax error: \(t)"
        case .unknownFilter(let f):     return "Unknown filter “\(f)”"
        case .missingVariable(let v):   return "Missing variable “\(v)”"
        case .unknownStep(let id):      return "Unknown step “\(id)”"
        case .noStep(let role):         return "Recipe has no step for role “\(role.rawValue)”"
        case .unsupported(let what):    return "Unsupported: \(what)"
        case .hostNotAllowed(let h):    return "Host not allowed: \(h)"
        case .http(let step, let status, let url):
            return "Step “\(step)” got HTTP \(status) from \(url)"
        case .extractionFailed(let step, let name):
            return "Step “\(step)”: required value “\(name)” not found"
        case .fixtureMiss(let method, let url):
            return "No recorded response for \(method) \(url)"
        case .badFixture(let why):      return "Bad fixture: \(why)"
        }
    }
}