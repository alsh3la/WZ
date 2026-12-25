//
//  LibraryWeather.swift
//  Current weather for the Library header (next to the greeting).
//  Coarse location (city level) + Open-Meteo, no API key. Cached for 10 minutes.
//  Needs NSLocationWhenInUseUsageDescription in Info.plist.
//

import SwiftUI
import CoreLocation

@MainActor
final class LibraryWeather: NSObject, ObservableObject {
    struct Reading: Equatable {
        let text: String      // "31° Clear"
        let symbol: String    // SF Symbol
    }

    /// Set to true to show "feels like" (humidity/wind adjusted) instead of the air temperature.
    private static let useFeelsLike = false

    static let shared = LibraryWeather()

    @Published private(set) var current: Reading?

    private let manager = CLLocationManager()
    private var lastFetch = Date.distantPast
    private var fetching = false
    private let maxAge: TimeInterval = 600

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
    }

    /// Call when the Library root appears. Cheap if the last reading is recent.
    func refresh(force: Bool = false) {
        guard !fetching else { return }
        if !force, Date().timeIntervalSince(lastFetch) < maxAge { return }
        switch manager.authorizationStatus {
        case .notDetermined: manager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse, .authorizedAlways: manager.requestLocation()
        default: break
        }
    }

    private nonisolated struct Response: Decodable {
        struct Current: Decodable {
            let temperature_2m: Double
            let apparent_temperature: Double
            let weather_code: Int
            let is_day: Int
        }
        let current: Current
    }

    private func fetch(_ lat: Double, _ lon: Double) async {
        guard !fetching else { return }
        fetching = true
        defer { fetching = false }

        var c = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        c.queryItems = [
            URLQueryItem(name: "latitude", value: String(format: "%.3f", lat)),
            URLQueryItem(name: "longitude", value: String(format: "%.3f", lon)),
            URLQueryItem(name: "current", value: "temperature_2m,apparent_temperature,weather_code,is_day"),
            URLQueryItem(name: "temperature_unit", value: Locale.current.measurementSystem == .us ? "fahrenheit" : "celsius"),
            URLQueryItem(name: "timezone", value: "auto"),
            URLQueryItem(name: "models", value: "gfs_seamless")   // or "gfs_seamless", "icon_global"
        ]
        guard let url = c.url else { return }

        var req = URLRequest(url: url)
        req.cachePolicy = .reloadIgnoringLocalCacheData   // never reuse an old response
        req.timeoutInterval = 15

        do {
            let (data, _) = try await URLSession.shared.data(for: req)
            let r = try JSONDecoder().decode(Response.self, from: data)
            let (symbol, label) = Self.describe(code: r.current.weather_code, day: r.current.is_day == 1)
            let temp = Self.useFeelsLike ? r.current.apparent_temperature : r.current.temperature_2m
            current = Reading(text: "\(Int(temp.rounded()))° \(label)", symbol: symbol)
            lastFetch = Date()
        } catch {
            #if DEBUG
            print("LibraryWeather fetch failed:", error)
            #endif
        }
    }

    /// Where this iPhone last was, about a kilometer exact. iOS gives no place in the background, so it is kept for the car's weather.
    private nonisolated struct LastPlace: Codable {
        let latitude, longitude: Double
        let date: Date
    }

    private static let lastPlaceKey = "LibraryWeather.lastPlace"

    private func remember(_ latitude: Double, _ longitude: Double) {
        let place = LastPlace(latitude: (latitude * 100).rounded() / 100, longitude: (longitude * 100).rounded() / 100, date: Date())
        UserDefaults.standard.set(try? JSONEncoder().encode(place), forKey: Self.lastPlaceKey)
    }

    private var lastPlace: CLLocationCoordinate2D? {
        guard let data = UserDefaults.standard.data(forKey: Self.lastPlaceKey),
              let place = try? JSONDecoder().decode(LastPlace.self, from: data),
              Date().timeIntervalSince(place.date) < 24 * 3600 else { return nil }
        return CLLocationCoordinate2D(latitude: place.latitude, longitude: place.longitude)
    }

    /// For the welcome screen on the car (CarLink.swift). `phone` is this iPhone's place, if it is known now. The car's own place
    /// comes last, because a unit without a good GPS, or a simulator, can report a place that is far away.
    func forCar(phone: CLLocationCoordinate2D?, car: CLLocationCoordinate2D?) async -> (temperature: String, label: String, icon: String)? {
        if let phone { remember(phone.latitude, phone.longitude) }
        let place = phone ?? lastPlace ?? car
        if Date().timeIntervalSince(lastFetch) >= maxAge, let place { await fetch(place.latitude, place.longitude) }
        guard let current, Date().timeIntervalSince(lastFetch) < 3600 else { return nil }
        let parts = current.text.split(separator: " ", maxSplits: 1).map(String.init)
        let icon: String
        switch current.symbol {
        case "sun.max.fill", "sun.min.fill": icon = "sun"
        case "moon.stars.fill", "moon.fill": icon = "moon"
        case "cloud.sun.fill": icon = "partly"
        case "cloud.moon.fill": icon = "partlynight"
        case "cloud.fog.fill": icon = "fog"
        case "cloud.bolt.rain.fill": icon = "storm"
        case "cloud.snow.fill", "cloud.sleet.fill": icon = "snow"
        case "cloud.rain.fill", "cloud.drizzle.fill", "cloud.heavyrain.fill": icon = "rain"
        default: icon = "cloud"
        }
        return (parts.first ?? "", parts.count > 1 ? parts[1] : "", icon)
    }

    /// WMO weather code -> SF Symbol + short label.
    private static func describe(code: Int, day: Bool) -> (String, String) {
        switch code {
        case 0:        return (day ? "sun.max.fill" : "moon.stars.fill", "Clear")
        case 1:        return (day ? "sun.min.fill" : "moon.fill", "Mostly clear")
        case 2:        return (day ? "cloud.sun.fill" : "cloud.moon.fill", "Partly cloudy")
        case 3:        return ("cloud.fill", "Cloudy")
        case 45, 48:   return ("cloud.fog.fill", "Fog")
        case 51, 53, 55: return ("cloud.drizzle.fill", "Drizzle")
        case 56, 57:   return ("cloud.sleet.fill", "Freezing drizzle")
        case 61, 63:   return ("cloud.rain.fill", "Rain")
        case 65:       return ("cloud.heavyrain.fill", "Heavy rain")
        case 66, 67:   return ("cloud.sleet.fill", "Freezing rain")
        case 71, 73, 75, 77: return ("cloud.snow.fill", "Snow")
        case 80, 81:   return ("cloud.rain.fill", "Showers")
        case 82:       return ("cloud.heavyrain.fill", "Heavy showers")
        case 85, 86:   return ("cloud.snow.fill", "Snow showers")
        case 95:       return ("cloud.bolt.rain.fill", "Storm")
        case 96, 99:   return ("cloud.bolt.rain.fill", "Storm with hail")
        default:       return ("cloud.fill", "Cloudy")
        }
    }
}

extension LibraryWeather: CLLocationManagerDelegate {
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in self.refresh(force: true) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        // Ignore a cached system fix older than 10 minutes; ask again for a fresh one.
        guard let loc = locations.last(where: { abs($0.timestamp.timeIntervalSinceNow) < 600 }) else {
            manager.requestLocation()
            return
        }
        let lat = loc.coordinate.latitude, lon = loc.coordinate.longitude
        Task { @MainActor in
            self.remember(lat, lon)
            await self.fetch(lat, lon)
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
}
