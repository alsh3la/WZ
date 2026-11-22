//
//  APIKeyUIKit.swift
//  Grim · API Keys
//
//  UIKit auto-fill surface.
//    final class MyVC: UIViewController, APIKeyBindable {
//        var requiredProviders: [APIProviderID] { [.serpApi] }
//        func apiKeysDidChange() { banner.isHidden = missingProviders.isEmpty }
//        override func viewDidLoad() { …; apiKeyTask = observeAPIKeys() }
//    }
//

import UIKit
import SwiftUI

@MainActor
protocol APIKeyBindable: AnyObject {
    var requiredProviders: [APIProviderID] { get }
    func apiKeysDidChange()
}

@MainActor
extension APIKeyBindable {
    /// Required keys that are missing / invalid right now (empty until the engine has loaded).
    var missingProviders: [APIProviderID] { APIKeyStatusCenter.shared.missing(requiredProviders) }

    /// Calls `apiKeysDidChange()` after every status change. Keep the Task and cancel it in deinit.
    func observeAPIKeys() -> Task<Void, Never> {
        Task { [weak self] in
            for await _ in APIKeyStatusCenter.shared.updates() {
                guard let self else { return }
                self.apiKeysDidChange()
            }
        }
    }
}

@MainActor
enum APIKeyUIKitBinder {
    /// Presents API Manager (optionally opened on `provider`) from `presenter`.
    static func presentManager(for provider: APIProviderID?, from presenter: UIViewController) {
        let host = UIHostingController(rootView: APIManagerSheet(initial: provider))
        host.overrideUserInterfaceStyle = .dark
        var top = presenter
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        top.present(host, animated: true)
    }

    /// "Add your ImgBB and SerpApi keys".
    static func missingText(_ ids: [APIProviderID]) -> String {
        "Add your \(APIKeyUIText.list(ids.map(APIProviderRegistry.name))) key\(ids.count == 1 ? "" : "s")"
    }

    /// Status line + colour for a table row.
    static func statusText(_ id: APIProviderID) -> (String, UIColor) {
        let s = APIKeyStatusCenter.shared.status(id)
        return (s.label, s.needsAttention ? .systemRed : .secondaryLabel)
    }
}
