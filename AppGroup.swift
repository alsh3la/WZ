//
//  AppGroup.swift
//  Grim
//
//  Created by rs on 31/10/2026.
// RS


//
//  AppGroup.swift
//  Grim + Share Extension (add to BOTH targets)
//
//  Single entry point for the App Group. The literal must match the value in
//  Wz.entitlements and ShareExtension.entitlements. When sideloaded
//  (SideStore/AltStore), the signed group gets a team suffix, so the ID is
//  resolved from the embedded provisioning profile and falls back to the literal.
// RS

import Foundation

enum AppGroup {
    static let literal = "group.RS.Grim"

    static let id: String = AppGroupResolver.resolvedAppGroupID(preferring: literal) ?? literal

    static var defaults: UserDefaults? { UserDefaults(suiteName: id) }

    static var containerURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: id)
    }
}