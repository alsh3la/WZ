//
//  LyricsTranscriber.swift
//  Grim
//
//  Auto-transcribes an audio file (MP3 etc.) into timed lyric lines using
//  the iOS 26 SpeechAnalyzer / SpeechTranscriber API (on-device).
//  Per-word audioTimeRange runs are grouped into lyric-sized lines.
//

import Foundation
import AVFoundation
import Speech
import Combine

struct TranscribedLine {
    let text: String
    let start: TimeInterval
    let end: TimeInterval
}

enum TranscribeStage {
    case preparing
    case downloadingModel
    case analyzing(Int)        // words recognised so far
    case uploading             // AssemblyAI: sending audio
    case cloudProcessing       // AssemblyAI: queued / processing
}

enum TranscribeEngine: String {
    case onDevice
    case assemblyAI
}

enum TranscribeError: LocalizedError {
    case unsupportedLocale, unavailable, empty, noAPIKey
    case cloud(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedLocale: return "Language not supported for on-device transcription"
        case .unavailable:       return "Transcription requires iOS 26 or later"
        case .empty:             return "No speech was recognised"
        case .noAPIKey:          return "Add your AssemblyAI API key first"
        case .cloud(let m):      return m
        }
    }
}

// MARK: - Engine

enum LyricsTranscriber {
    struct Word {
        let text: String
        let start: TimeInterval
        let end: TimeInterval
    }

    @available(iOS 26.0, *)
    static func transcribe(
        url: URL,
        localeID: String,
        onStage: @escaping @Sendable (TranscribeStage) -> Void
    ) async throws -> [TranscribedLine] {
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: localeID)) else {
            throw TranscribeError.unsupportedLocale
        }

        let transcriber = SpeechTranscriber(
            locale: locale,
            transcriptionOptions: [],
            reportingOptions: [],
            attributeOptions: [.audioTimeRange]
        )

        onStage(.preparing)

        // Download the on-device model if needed.
        let installed = await SpeechTranscriber.installedLocales
        let have = installed.contains { $0.identifier(.bcp47) == locale.identifier(.bcp47) }
        if !have, let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            onStage(.downloadingModel)
            try await request.downloadAndInstall()
        }

        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let audioFile = try AVAudioFile(forReading: url)

        // Start collecting BEFORE feeding audio.
        let collector = Task { () -> [Word] in
            var words: [Word] = []
            for try await result in transcriber.results where result.isFinal {
                for run in result.text.runs {
                    guard let range = run.audioTimeRange else { continue }
                    let t = String(result.text[run.range].characters)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !t.isEmpty else { continue }
                    words.append(Word(text: t, start: range.start.seconds, end: range.end.seconds))
                }
                onStage(.analyzing(words.count))
            }
            return words
        }

        do {
            onStage(.analyzing(0))
            if let last = try await analyzer.analyzeSequence(from: audioFile) {
                try await analyzer.finalizeAndFinish(through: last)
            } else {
                await analyzer.cancelAndFinishNow()
            }
        } catch {
            collector.cancel()
            throw error
        }

        let words = try await collector.value
        return group(words)
    }

    /// Words -> lyric lines. Breaks on pauses, sentence ends, length.
    static func group(_ words: [Word]) -> [TranscribedLine] {
        var out: [TranscribedLine] = []
        var cur: [Word] = []

        func flush() {
            guard let first = cur.first, let last = cur.last else { return }
            out.append(TranscribedLine(
                text: cur.map(\.text).joined(separator: " "),
                start: first.start,
                end: last.end
            ))
            cur.removeAll()
        }

        let enders: Set<Character> = [".", "!", "?", "؟", "…", "。"]
        for w in words {
            if let prev = cur.last, let first = cur.first {
                let gap = w.start - prev.end
                let chars = cur.reduce(0) { $0 + $1.text.count + 1 }
                let sentenceEnd = prev.text.last.map { enders.contains($0) } ?? false
                if gap > 0.8 || sentenceEnd || chars > 42 || (w.start - first.start) > 8 {
                    flush()
                }
            }
            cur.append(w)
        }
        flush()
        return out
    }
}

// MARK: - Observable model

@MainActor
final class TranscribeModel: ObservableObject {
    @Published var running = false
    @Published var stage: TranscribeStage?
    @Published var error: Error?

    private var task: Task<Void, Never>?

    func start(url: URL,
               localeID: String,
               engine: TranscribeEngine = .onDevice,
               deleteCloudCopy: Bool = true,
               onDone: @escaping ([TranscribedLine]) -> Void) {
        guard !running else { return }
        running = true
        error = nil
        stage = .preparing

        task = Task { [weak self] in
            do {
                let report: @Sendable (TranscribeStage) -> Void = { s in
                    Task { @MainActor in self?.stage = s }
                }
                let lines: [TranscribedLine]
                switch engine {
                case .onDevice:
                    guard #available(iOS 26.0, *) else { throw TranscribeError.unavailable }
                    lines = try await LyricsTranscriber.transcribe(url: url, localeID: localeID, onStage: report)
                case .assemblyAI:
                    lines = try await AssemblyAIEngine.shared.transcribe(
                        url: url, localeID: localeID, deleteAfter: deleteCloudCopy, onStage: report)
                }
                try Task.checkCancellation()
                self?.running = false
                self?.stage = nil
                if lines.isEmpty { self?.error = TranscribeError.empty } else { onDone(lines) }
            } catch is CancellationError {
                self?.running = false
                self?.stage = nil
            } catch {
                self?.running = false
                self?.stage = nil
                self?.error = error
            }
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        running = false
        stage = nil
    }
}
