//
//  CarVoice.swift
//  The car's spoken welcome: "Good evening, RS. 31 degrees, clear. Next, Dentist at 8 PM."
//  This iPhone makes the voice and the car only plays small sound files, because its own voices are poor or missing.
//

import AVFoundation
import CryptoKit
import Foundation

nonisolated enum CarVoice {
    /// What the car asks for: whether it speaks at all, whom it greets, in which language, and what it has already.
    struct Wishes: Decodable, Sendable {
        let on: Bool
        let name: String
        let arabic: Bool
        let have: [String: String]
    }

    /// One sound file. The version changes with the words or the voice.
    struct Part: Sendable {
        let key: String
        let words: String
        let voice: String
        var version: String {
            SHA256.hash(data: Data("\(voice)\n\(words)".utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        }
    }

    struct Appointment: Sendable {
        let title: String
        let start: Date
    }

    // MARK: Words

    static func greetings(_ wishes: Wishes) -> [Part] {
        guard let voice = voice(arabic: wishes.arabic) else { return [] }
        let words = wishes.arabic
            ? ["morning": "صباح الخير", "afternoon": "مساء الخير", "evening": "مساء الخير"]
            : ["morning": "Good morning", "afternoon": "Good afternoon", "evening": "Good evening"]
        let name = wishes.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return words.sorted { $0.key < $1.key }.map { key, greeting in
            Part(key: key, words: name.isEmpty ? "\(greeting)." : "\(greeting)\(wishes.arabic ? "،" : ",") \(name).", voice: voice)
        }
    }

    /// The weather and the next appointment, or nil when there is nothing to tell.
    static func news(_ wishes: Wishes, temperature: String?, sky: String?, next: Appointment?) -> Part? {
        guard let voice = voice(arabic: wishes.arabic) else { return nil }
        var sentences: [String] = []
        if let temperature, let degrees = Int(temperature.filter { $0.isNumber || $0 == "-" }) {
            if wishes.arabic {
                sentences.append("درجة الحرارة \(degrees).")
            } else {
                let size = "\(degrees < 0 ? "minus " : "")\(abs(degrees)) \(abs(degrees) == 1 ? "degree" : "degrees")"
                sentences.append([size, sky?.lowercased()].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ") + ".")
            }
        }
        if let next, !next.title.isEmpty {
            let title = String(next.title.prefix(80))
            sentences.append(wishes.arabic ? "موعدك القادم: \(title)، الساعة \(clock(next.start, arabic: true))."
                                           : "Next, \(title) at \(clock(next.start, arabic: false)).")
        }
        return sentences.isEmpty ? nil : Part(key: "news", words: sentences.joined(separator: " "), voice: voice)
    }

    private static func clock(_ date: Date, arabic: Bool) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: arabic ? "ar" : "en_US_POSIX")
        format.dateFormat = Calendar.current.component(.minute, from: date) == 0 ? "h a" : "h:mm a"
        return format.string(from: date)
    }

    /// The best voice on this iPhone for the language. A better one can be downloaded in Settings > Accessibility.
    private static func voice(arabic: Bool) -> String? {
        let language = arabic ? "ar" : "en"
        let own = AVSpeechSynthesisVoice.currentLanguageCode()
        let usual = AVSpeechSynthesisVoice(language: own.hasPrefix(language) ? own : arabic ? "ar-SA" : "en-US")
        let all = AVSpeechSynthesisVoice.speechVoices().filter {
            $0.language.hasPrefix(language) && $0.voiceTraits.isDisjoint(with: [.isNoveltyVoice, .isPersonalVoice])
        }
        let best = all.max { $0.quality.rawValue < $1.quality.rawValue }
        if let usual, usual.quality.rawValue >= (best?.quality.rawValue ?? 0) { return usual.identifier }
        return best?.identifier
    }

    // MARK: Sound

    /// The part as a small AAC file, or nil when iOS doesn't make one in time.
    static func sound(_ part: Part) async -> Data? {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("car-voice-\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: url) }
        guard await Recording(to: url).make(part) else { return nil }
        return try? Data(contentsOf: url)
    }
}

/// Writes one spoken text to a file. Everything after `make` happens on its own queue.
private nonisolated final class Recording: @unchecked Sendable {
    private let url: URL
    private let queue = DispatchQueue(label: "car.voice")
    private let synthesizer = AVSpeechSynthesizer()
    private var file: AVAudioFile?
    private var answer: CheckedContinuation<Bool, Never>?

    init(to url: URL) { self.url = url }

    func make(_ part: CarVoice.Part) async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async {
                self.answer = continuation
                let words = AVSpeechUtterance(string: part.words)
                words.voice = AVSpeechSynthesisVoice(identifier: part.voice)
                self.synthesizer.write(words) { buffer in
                    self.queue.async { self.add(buffer) }
                }
            }
            queue.asyncAfter(deadline: .now() + 20) { self.finish(false) }
        }
    }

    private func add(_ buffer: AVAudioBuffer) {
        guard answer != nil else { return }
        // An empty buffer marks the end.
        guard let sound = buffer as? AVAudioPCMBuffer, sound.frameLength > 0 else {
            finish(file != nil)
            return
        }
        do {
            if file == nil {
                file = try AVAudioFile(forWriting: url, settings: [
                    AVFormatIDKey: kAudioFormatMPEG4AAC,
                    AVSampleRateKey: sound.format.sampleRate,
                    AVNumberOfChannelsKey: sound.format.channelCount,
                ], commonFormat: sound.format.commonFormat, interleaved: sound.format.isInterleaved)
            }
            try file?.write(from: sound)
        } catch {
            finish(false)
        }
    }

    private func finish(_ done: Bool) {
        file = nil      // closes it
        answer?.resume(returning: done)
        answer = nil
    }
}
