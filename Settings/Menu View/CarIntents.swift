//
//  CarIntents.swift
//  Siri for the car. Siri listens on this iPhone, and CarLink.swift tells Bluetooth+ what to do.
//  The phrases are in ThunderShortcuts, because an app may have only one AppShortcutsProvider.
//

import AppIntents
import UIKit

nonisolated struct CarIntentError: Error, CustomLocalizedStringResourceConvertible {
    let text: String
    var localizedStringResource: LocalizedStringResource { "\(text)" }
}

nonisolated enum CarDestination: String, AppEnum {
    case home, work

    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Place" }
    static var caseDisplayRepresentations: [CarDestination: DisplayRepresentation] {
        [.home: "home", .work: "to work"]
    }
}

nonisolated struct CarGoIntent: AppIntent {
    static var title: LocalizedStringResource { "Navigate in the Car" }
    static var description: IntentDescription {
        IntentDescription("Starts the way home or to work on the car's screen.")
    }

    @Parameter(title: "Place") var place: CarDestination

    static var parameterSummary: some ParameterSummary { Summary("Take me \(\.$place) in the car") }

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let answer = await CarLink.shared.go(to: place == .home ? .home : .work)
        guard answer.done else { throw CarIntentError(text: answer.message) }
        return .result(dialog: "\(answer.message)")
    }
}

/// A playlist on the car's USB stick.
nonisolated struct CarListEntity: AppEntity, Identifiable, Sendable {
    let id: String

    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Car Playlist" }
    static var defaultQuery: CarListQuery { CarListQuery() }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(id)", image: .init(systemName: "music.note.list"))
    }
}

nonisolated struct CarListQuery: EntityQuery, Sendable {
    init() {}

    func entities(for identifiers: [String]) async throws -> [CarListEntity] {
        CarLink.knownLists.filter { identifiers.contains($0) }.map { CarListEntity(id: $0) }
    }

    func suggestedEntities() async throws -> [CarListEntity] {
        CarLink.knownLists.map { CarListEntity(id: $0) }
    }
}

nonisolated struct CarPlayListIntent: AppIntent {
    static var title: LocalizedStringResource { "Play a List in the Car" }
    static var description: IntentDescription {
        IntentDescription("Plays a playlist from the car's USB stick.")
    }

    @Parameter(title: "Playlist") var list: CarListEntity

    static var parameterSummary: some ParameterSummary { Summary("Play \(\.$list) in the car") }

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let answer = await CarLink.shared.play(list: list.id)
        guard answer.done else { throw CarIntentError(text: answer.message) }
        return .result(dialog: "\(answer.message)")
    }
}

nonisolated struct CarParkedIntent: AppIntent {
    static var title: LocalizedStringResource { "Find My Parked Car" }
    static var description: IntentDescription {
        IntentDescription("Shows the way on foot to where the car last answered.")
    }
    static var openAppWhenRun: Bool { true }

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let parked = CarLink.shared.parked else {
            throw CarIntentError(text: "Grim doesn't know where the car is yet.")
        }
        await UIApplication.shared.open(parked.walk)
        return .result(dialog: "Here is the way to your car.")
    }
}
