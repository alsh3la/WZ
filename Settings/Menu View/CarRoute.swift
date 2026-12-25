//
//  CarRoute.swift
//  Directions on the car without a map there: this iPhone finds the way and follows it, and Bluetooth+ only
//  shows the next turn. CarLink.swift carries the turns to the car.
//

import Combine
import CoreLocation
import Foundation
import MapKit

// MARK: - The way

/// A route as one line, with the places along it where something has to be done.
nonisolated struct CarPath: Sendable {
    enum Kind: String, Sendable { case turn, roundabout, arrive }

    struct Turn: Sendable {
        /// Meters from the start of the route.
        var at: Double
        var text: String
        var kind: Kind
        /// Degrees: 0 is straight on, 90 is right and -90 is left.
        var angle: Double
    }

    /// One step as MapKit gives it.
    struct Step: Sendable {
        var text: String
        var points: [MKMapPoint]
    }

    private let points: [MKMapPoint]
    /// Meters from the start to each point.
    private let along: [Double]
    private let metersPerPoint: Double
    let turns: [Turn]
    var length: Double { along.last ?? 0 }

    init?(steps: [Step], destination: String) {
        var points: [MKMapPoint] = [], along: [Double] = [], ends: [(from: Int, to: Int)] = []
        guard let first = steps.lazy.compactMap(\.points.first).first else { return nil }
        let scale = MKMetersPerMapPointAtLatitude(first.coordinate.latitude)
        for step in steps {
            let from = max(points.count - 1, 0)
            for p in step.points {
                if let last = points.last {
                    let d = hypot(p.x - last.x, p.y - last.y) * scale
                    if d < 0.01 { continue }     // steps share their first and last points
                    along.append((along.last ?? 0) + d)
                } else {
                    along.append(0)
                }
                points.append(p)
            }
            ends.append((from, max(points.count - 1, 0)))
        }
        guard points.count > 1, let length = along.last else { return nil }
        self.points = points
        self.along = along
        metersPerPoint = scale

        func bend(_ at: Double, after: Double) -> Double {
            guard let a = Self.heading(points, along, from: max(at - 25, 0), to: at),
                  let b = Self.heading(points, along, from: at, to: min(at + after, length)) else { return 0 }
            var d = b - a
            if d > 180 { d -= 360 }
            if d < -180 { d += 360 }
            return d
        }

        // Apple doesn't say whether a step's words belong to its start or its end, so the shape of the road decides.
        var forStart = 0, forEnd = 0
        for (i, step) in steps.enumerated() {
            guard let side = Self.side(step.text) else { continue }
            if bend(along[ends[i].from], after: 25) * side > 20 { forStart += 1 }
            if bend(along[ends[i].to], after: 25) * side > 20 { forEnd += 1 }
        }
        let atEnd = forEnd > forStart

        var turns: [Turn] = []
        for (i, step) in steps.enumerated() where !step.text.isEmpty {
            let at = along[atEnd ? ends[i].to : ends[i].from]
            if at < 5 || at > length - 5 { continue }     // setting off and arriving
            let words = step.text.lowercased()
            let round = words.contains("roundabout") || words.contains("دوار")
            var angle = bend(at, after: round ? 70 : 25)
            if words.contains("u-turn") {
                angle = angle > 0 && Self.side(step.text) == 1 ? 180 : -180
            } else if !round, let side = Self.side(step.text) {
                // The words know better than a rough line.
                if angle * side < 30 { angle = 45 * side }
            } else if abs(angle) < 20 {
                angle = 0
            }
            turns.append(Turn(at: at, text: step.text, kind: round ? .roundabout : .turn, angle: angle))
        }
        turns.append(Turn(at: length, text: destination, kind: .arrive, angle: 0))
        self.turns = turns
    }

    /// 1 for right and -1 for left.
    private static func side(_ text: String) -> Double? {
        let words = text.lowercased()
        let right = words.range(of: #"\bright\b|يمين"#, options: .regularExpression)
        let left = words.range(of: #"\bleft\b|يسار"#, options: .regularExpression)
        switch (right, left) {
        case (.some, nil): return 1
        case (nil, .some): return -1
        case (.some(let r), .some(let l)): return r.lowerBound < l.lowerBound ? 1 : -1
        default: return nil
        }
    }

    private static func point(_ points: [MKMapPoint], _ along: [Double], at: Double) -> MKMapPoint {
        guard let i = along.firstIndex(where: { $0 >= at }) else { return points[points.count - 1] }
        guard i > 0 else { return points[0] }
        let t = (at - along[i - 1]) / (along[i] - along[i - 1])
        return MKMapPoint(x: points[i - 1].x + (points[i].x - points[i - 1].x) * t,
                          y: points[i - 1].y + (points[i].y - points[i - 1].y) * t)
    }

    /// Degrees from north, clockwise. Map points grow to the east and to the south.
    private static func heading(_ points: [MKMapPoint], _ along: [Double], from: Double, to: Double) -> Double? {
        guard to - from > 1 else { return nil }
        let a = point(points, along, at: from), b = point(points, along, at: to)
        return atan2(b.x - a.x, a.y - b.y) * 180 / .pi
    }

    /// The nearest spot on the route, in meters from its start, and how far away it is.
    func nearest(to coordinate: CLLocationCoordinate2D, within range: ClosedRange<Double>? = nil) -> (at: Double, off: Double) {
        let p = MKMapPoint(coordinate)
        var best = (at: 0.0, off: Double.infinity)
        for i in 1..<points.count {
            if let range, along[i] < range.lowerBound || along[i - 1] > range.upperBound { continue }
            let a = points[i - 1], b = points[i]
            let dx = b.x - a.x, dy = b.y - a.y
            let t = min(max(((p.x - a.x) * dx + (p.y - a.y) * dy) / (dx * dx + dy * dy), 0), 1)
            let off = hypot(p.x - a.x - dx * t, p.y - a.y - dy * t) * metersPerPoint
            if off < best.off { best = (along[i - 1] + (along[i] - along[i - 1]) * t, off) }
        }
        return best
    }
}

// MARK: - Following it

@MainActor
final class CarRoute: ObservableObject {
    static let shared = CarRoute()

    /// Where to, while there are directions.
    @Published private(set) var name: String?
    @Published private(set) var note: String?

    private var task: Task<Void, Never>?
    /// iOS gives the location only when Grim is open, so this waits for that.
    private var pending: (to: String, name: String)?

    private init() {}

    /// False when Grim has to be opened first.
    @discardableResult
    func start(to: String, name: String) -> Bool {
        stop()
        let title = name.isEmpty ? to : name
        self.name = title
        guard CarLink.shared.canLocate else {
            pending = (to, title)
            note = "Open Grim to start the directions."
            Task { _ = await CarLink.shared.show(turn: ["street": "Open Grim on your iPhone to start"]) }
            return false
        }
        note = "Finding the way…"
        CarLink.shared.locate(true)
        task = Task { [weak self] in
            await self?.guide(to: to, name: title)
            guard !Task.isCancelled else { return }
            CarLink.shared.locate(false)
            self?.task = nil
            self?.name = nil
        }
        return true
    }

    /// Called when Grim comes to the front.
    func resume() {
        if let p = pending { start(to: p.to, name: p.name) }
    }

    func stop() {
        pending = nil
        name = nil
        note = nil
        guard let task else { return }
        task.cancel()
        self.task = nil
        CarLink.shared.locate(false)
        Task { _ = await CarLink.shared.show(turn: ["end": "1"]) }
    }

    private func guide(to: String, name: String) async {
        guard let here = await location() else {
            if !Task.isCancelled { await fail("Your iPhone doesn't know where it is. Allow Location for Grim in Settings.") }
            return
        }
        guard let destination = await destination(to, near: here) else {
            if !Task.isCancelled { await fail("That place wasn't found.") }
            return
        }
        guard var way = await route(from: here, to: destination, name: name) else {
            if !Task.isCancelled { await fail("No way there was found.") }
            return
        }
        note = "The next turn shows on the car."
        var at = 0.0, lost = 0, lastRoute = Date(), lastSent = Date.distantPast, lastAnswer = Date()
        var shown: [String: String] = [:], seen: Date?
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            if let l = CarLink.shared.here, l.timestamp != seen, l.horizontalAccuracy >= 0, l.timestamp.timeIntervalSinceNow > -10 {
                seen = l.timestamp
                // Close to the last spot first: a road can pass the same place twice.
                var spot = way.path.nearest(to: l.coordinate, within: (at - 100)...(at + 1500))
                let allowed = max(50, 2 * l.horizontalAccuracy)
                if spot.off > allowed { spot = way.path.nearest(to: l.coordinate) }
                if spot.off > allowed {
                    lost += 1
                    if lost >= 4, lastRoute.timeIntervalSinceNow < -10 {
                        lastRoute = Date()
                        if let new = await route(from: l, to: destination, name: name) {
                            way = new
                            at = 0
                            lost = 0
                        }
                        continue
                    }
                } else {
                    lost = 0
                    at = spot.at
                }
            }
            let left = way.path.length - at
            if left < 25 {
                _ = await CarLink.shared.show(turn: ["in": "You're there", "street": name, "kind": "arrive"])
                try? await Task.sleep(for: .seconds(8))
                if !Task.isCancelled { _ = await CarLink.shared.show(turn: ["end": "1"]) }
                note = nil
                return
            }
            guard let next = way.path.turns.first(where: { $0.at > at + 8 }) else { continue }
            let seconds = way.time * left / way.path.length
            let turn = [
                "in": Self.distance(next.at - at), "street": next.text, "kind": next.kind.rawValue,
                "angle": String(Int(next.angle.rounded())),
                "arrive": Self.clock(Date().addingTimeInterval(seconds)) + " · \(max(1, Int((seconds / 60).rounded()))) min · " + Self.distance(left),
            ]
            // Repeated now and then, because the car drops directions that went silent.
            guard turn != shown || lastSent.timeIntervalSinceNow < -5 else { continue }
            switch await CarLink.shared.show(turn: turn) {
            case .shown:
                shown = turn
                lastSent = Date()
                lastAnswer = lastSent
            case .stopped:
                note = nil
                return
            case .outdated:
                note = "Update Bluetooth+ on the car first."
                return
            case .unanswered:
                // Out of the car, the GPS must not drain the battery.
                if lastAnswer.timeIntervalSinceNow < -180 {
                    note = "The car stopped answering."
                    return
                }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func fail(_ why: String) async {
        note = why
        _ = await CarLink.shared.show(turn: ["street": why])
    }

    private func location() async -> CLLocation? {
        for _ in 0..<60 {
            if Task.isCancelled || CarLink.shared.locationDenied { return nil }
            if let l = CarLink.shared.here, l.horizontalAccuracy >= 0, l.horizontalAccuracy < 200,
               l.timestamp.timeIntervalSinceNow > -15 { return l }
            try? await Task.sleep(for: .milliseconds(500))
        }
        return nil
    }

    private func destination(_ text: String, near here: CLLocation) async -> CLLocationCoordinate2D? {
        let parts = text.split(separator: ",").map { Double($0.trimmingCharacters(in: .whitespaces)) }
        if parts.count == 2, let lat = parts[0], let lon = parts[1] {
            let c = CLLocationCoordinate2D(latitude: lat, longitude: lon)
            return CLLocationCoordinate2DIsValid(c) ? c : nil
        }
        let r = MKLocalSearch.Request()
        r.naturalLanguageQuery = text
        r.region = MKCoordinateRegion(center: here.coordinate, latitudinalMeters: 50_000, longitudinalMeters: 50_000)
        return try? await MKLocalSearch(request: r).start().mapItems.first?.placemark.coordinate
    }

    private func route(from: CLLocation, to: CLLocationCoordinate2D, name: String) async -> (path: CarPath, time: TimeInterval)? {
        let r = MKDirections.Request()
        r.source = MKMapItem(placemark: MKPlacemark(coordinate: from.coordinate))
        r.destination = MKMapItem(placemark: MKPlacemark(coordinate: to))
        r.transportType = .automobile
        guard let found = try? await MKDirections(request: r).calculate().routes.first else { return nil }
        let steps = found.steps.map { s in
            CarPath.Step(text: s.instructions,
                         points: Array(UnsafeBufferPointer(start: s.polyline.points(), count: s.polyline.pointCount)))
        }
        guard let path = CarPath(steps: steps, destination: name) else { return nil }
        return (path, found.expectedTravelTime)
    }

    static func distance(_ meters: Double) -> String {
        if meters >= 995 { return String(format: meters < 9950 ? "%.1f km" : "%.0f km", meters / 1000) }
        return "\(max(10, Int((meters / 10).rounded()) * 10)) m"
    }

    private static func clock(_ date: Date) -> String { date.formatted(date: .omitted, time: .shortened) }
}
