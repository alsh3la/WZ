//
//  WorkerExport.swift
//  Addon Playground — Generate JS (UI hook)
//
//  Share worker.js + wrangler.toml + package.json, or copy worker.js.
//  Entry points: the step editor's 📦 button (model) and the Playground ⋯ menu (saved recipes).
//

import UIKit

@MainActor
enum WorkerExport {

    // MARK: Menus

    /// Step editor: the recipe being edited.
    static func menu(model: RecipeEditorModel, from vc: UIViewController, barButton: UIBarButtonItem?) -> UIMenu {
        actions(title: "", recipe: { model.recipe }, from: vc, barButton: barButton, sourceView: nil, model: model)
    }

    /// Playground ⋯ menu: one submenu per saved recipe, built when the menu opens.
    static func savedRecipesMenu(from vc: UIViewController, sourceView: UIView?) -> UIMenu {
        let deferred = UIDeferredMenuElement.uncached { completion in
            Task { @MainActor in
                let recipes = PlaygroundStore.shared.loadRecipes()
                guard !recipes.isEmpty else {
                    completion([UIAction(title: "No saved recipes — build and save one first", attributes: .disabled) { _ in }])
                    return
                }
                completion(recipes.map { r in
                    actions(title: r.name, recipe: { r }, from: vc, barButton: nil, sourceView: sourceView, deletable: true)
                })
            }
        }
        return UIMenu(title: "Generate Worker", image: UIImage(systemName: "shippingbox"), children: [deferred])
    }

    private static func actions(title: String, recipe: @escaping () -> Recipe, from vc: UIViewController,
                                barButton: UIBarButtonItem?, sourceView: UIView?, deletable: Bool = false,
                                model: RecipeEditorModel? = nil) -> UIMenu {
        var children: [UIMenuElement] = [
            UIAction(title: "Share Worker files…", image: UIImage(systemName: "square.and.arrow.up")) { [weak vc, weak barButton, weak sourceView, weak model] _ in
                guard let vc else { return }
                share(recipe(), from: vc, barButton: barButton, sourceView: sourceView, model: model)
            },
            UIAction(title: "Copy worker.js", image: UIImage(systemName: "doc.on.doc")) { [weak vc, weak model] _ in
                guard let vc else { return }
                copy(recipe(), from: vc, model: model)
            },
            UIAction(title: "Preview Addon", image: UIImage(systemName: "play.rectangle.on.rectangle")) { [weak vc, weak model] _ in
                guard let vc else { return }
                preview(recipe(), model: model, from: vc)
            }
        ]
        if deletable {
            children.append(UIMenu(title: "", options: .displayInline, children: [
                UIAction(title: "Delete Worker…", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak vc] _ in
                    guard let vc else { return }
                    delete(recipe(), from: vc)
                }
            ]))
        }
        return UIMenu(title: title, children: children)
    }

    // MARK: Actions

    /// Opens the Stremio-style preview: the editor's (offline) model when there is one, else the saved recipe live.
    static func preview(_ recipe: Recipe, model: RecipeEditorModel?, from vc: UIViewController) {
        let source = model.map { StremioPreview.editorSource(for: $0) } ?? StremioPreview.liveSource(for: recipe)
        StremioPreview.show(source, from: vc)
    }

    private static func offerPreview(_ title: String, recipe: Recipe, model: RecipeEditorModel?, from vc: UIViewController) {
        let ac = UIAlertController(title: title,
                                   message: "Browse the addon the way Stremio shows it: board, details, streams.",
                                   preferredStyle: .alert)
        ac.addAction(UIAlertAction(title: "Preview Addon", style: .default) { _ in
            preview(recipe, model: model, from: vc)
        })
        ac.addAction(UIAlertAction(title: "Done", style: .cancel))
        vc.present(ac, animated: true)
    }

    static func share(_ recipe: Recipe, from vc: UIViewController, barButton: UIBarButtonItem?, sourceView: UIView?,
                      model: RecipeEditorModel? = nil) {
        do {
            let bundle = try WorkerGenerator.generate(recipe)
            let dir = try bundle.write(to: FileManager.default.temporaryDirectory)
            let files = ["worker.js", "wrangler.toml", "package.json"].map { dir.appendingPathComponent($0) }
            let present = { [weak vc, weak sourceView] in
                guard let vc else { return }
                let sheet = UIActivityViewController(activityItems: files, applicationActivities: nil)
                sheet.completionWithItemsHandler = { [weak vc, weak model] _, completed, _, _ in
                    guard completed else { return }
                    Task { @MainActor in
                        guard let vc else { return }
                        offerPreview("Worker files shared", recipe: recipe, model: model, from: vc)
                    }
                }
                if let barButton {
                    sheet.popoverPresentationController?.barButtonItem = barButton
                } else {
                    let src = sourceView ?? vc.view
                    sheet.popoverPresentationController?.sourceView = src
                    sheet.popoverPresentationController?.sourceRect = src?.bounds ?? .zero
                }
                vc.present(sheet, animated: true)
            }
            if bundle.warnings.isEmpty { present() } else { warn(bundle.warnings, from: vc, then: present) }
        } catch {
            fail(error, from: vc)
        }
    }

    static func copy(_ recipe: Recipe, from vc: UIViewController, model: RecipeEditorModel? = nil) {
        do {
            let bundle = try WorkerGenerator.generate(recipe)
            UIPasteboard.general.string = bundle.workerJS
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            let finish = { offerPreview("Copied worker.js", recipe: recipe, model: model, from: vc) }
            if bundle.warnings.isEmpty { finish() } else { warn(bundle.warnings, from: vc, then: finish) }
        } catch {
            fail(error, from: vc)
        }
    }

    static func delete(_ recipe: Recipe, from vc: UIViewController) {
        let ac = UIAlertController(title: "Delete “\(recipe.name)”?",
                                   message: "Removes the saved recipe and its draft. Recordings are kept.",
                                   preferredStyle: .alert)
        ac.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        ac.addAction(UIAlertAction(title: "Delete", style: .destructive) { _ in
            // recipe.id == draft.id: drop the cached editor + draft first, or auto-save recreates the recipe.
            PlaygroundPanelViewController.forget(recipeID: recipe.id)
            PlaygroundRecorder.shared.deleteDraft(recipe.id)
            PlaygroundStore.shared.deleteRecipe(recipe.id)
            GoldenStore.delete(recipe.id)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        })
        vc.present(ac, animated: true)
    }

    private static func warn(_ warnings: [String], from vc: UIViewController, then next: @escaping () -> Void) {
        let ac = UIAlertController(title: "Heads up", message: warnings.joined(separator: "\n\n"), preferredStyle: .alert)
        ac.addAction(UIAlertAction(title: "Continue", style: .default) { _ in
            DispatchQueue.main.async { next() }
        })
        vc.present(ac, animated: true)
    }

    private static func fail(_ error: Error, from vc: UIViewController) {
        let text = (error as? LocalizedError)?.errorDescription ?? "\(error)"
        let ac = UIAlertController(title: "Can't generate Worker", message: text, preferredStyle: .alert)
        ac.addAction(UIAlertAction(title: "OK", style: .cancel))
        vc.present(ac, animated: true)
    }
}
