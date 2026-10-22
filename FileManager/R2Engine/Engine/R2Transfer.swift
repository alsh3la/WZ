//
//  R2Transfer.swift
//  R2Engine
//
//  Delegate-based upload/download with progress and real cancellation.
//
//  Pitfalls this handles:
//   • download temp files are deleted as soon as `didFinishDownloadingTo` returns,
//     so the move to the destination happens synchronously inside it;
//   • error bodies of failed downloads live in that same temp file — read there;
//   • a cancelled Swift Task cancels the URLSessionTask (the old code ignored it);
//   • completion can arrive before the continuation is installed (cancel-before-
//     resume) — the result is parked instead of being lost / double-resumed;
//   • the per-transfer URLSession is always invalidated (no delegate leak).
//

import Foundation

enum R2Transfer {

    static func upload(request: URLRequest,
                       fromFile file: URL,
                       configuration: URLSessionConfiguration,
                       progress: R2ProgressHandler?) async throws -> (Data, HTTPURLResponse) {
        let job = Job(destination: nil, progress: progress)
        return try await run(job: job, configuration: configuration) {
            $0.uploadTask(with: request, fromFile: file)
        }
    }

    /// Streams the object to `destination`. On a non-2xx status nothing is written and
    /// the (small) error body is returned so the caller can build a typed error.
    static func download(request: URLRequest,
                         to destination: URL,
                         configuration: URLSessionConfiguration,
                         progress: R2ProgressHandler?) async throws -> (Data, HTTPURLResponse) {
        let job = Job(destination: destination, progress: progress)
        return try await run(job: job, configuration: configuration) {
            $0.downloadTask(with: request)
        }
    }

    private static func run(job: Job,
                            configuration: URLSessionConfiguration,
                            make: (URLSession) -> URLSessionTask) async throws -> (Data, HTTPURLResponse) {
        let session = URLSession(configuration: configuration, delegate: job, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = make(session)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<(Data, HTTPURLResponse), Error>) in
                job.install(c)
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    private final class Job: NSObject, URLSessionDataDelegate, URLSessionDownloadDelegate, @unchecked Sendable {
        private let destination: URL?
        private let progress: R2ProgressHandler?
        private let lock = NSLock()
        private var continuation: CheckedContinuation<(Data, HTTPURLResponse), Error>?
        private var parked: Result<(Data, HTTPURLResponse), Error>?
        private var body = Data()
        private var moveError: Error?

        init(destination: URL?, progress: R2ProgressHandler?) {
            self.destination = destination
            self.progress = progress
        }

        func install(_ c: CheckedContinuation<(Data, HTTPURLResponse), Error>) {
            lock.lock()
            if let result = parked {
                parked = nil
                lock.unlock()
                c.resume(with: result)
            } else {
                continuation = c
                lock.unlock()
            }
        }

        private func finish(_ result: Result<(Data, HTTPURLResponse), Error>) {
            lock.lock()
            if let c = continuation {
                continuation = nil
                lock.unlock()
                c.resume(with: result)
            } else {
                parked = result
                lock.unlock()
            }
        }

        // MARK: Upload

        func urlSession(_ session: URLSession, task: URLSessionTask,
                        didSendBodyData bytesSent: Int64, totalBytesSent: Int64,
                        totalBytesExpectedToSend: Int64) {
            progress?(R2UploadProgress(bytesSent: totalBytesSent, totalBytes: totalBytesExpectedToSend))
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            if body.count < 65_536 { body.append(data) }
        }

        // MARK: Download

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                        didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                        totalBytesExpectedToWrite: Int64) {
            progress?(R2UploadProgress(bytesSent: totalBytesWritten, totalBytes: totalBytesExpectedToWrite))
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                        didFinishDownloadingTo location: URL) {
            guard let http = downloadTask.response as? HTTPURLResponse else { return }
            if (200...299).contains(http.statusCode), let destination {
                do {
                    let fm = FileManager.default
                    try fm.createDirectory(at: destination.deletingLastPathComponent(),
                                           withIntermediateDirectories: true)
                    if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
                    try fm.moveItem(at: location, to: destination)
                } catch {
                    moveError = error
                }
            } else if let d = try? Data(contentsOf: location) {
                body = Data(d.prefix(65_536))
            }
        }

        // MARK: Completion

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if let error {
                finish(.failure(R2Error.from(error)))
            } else if let moveError {
                finish(.failure(R2Error.ioError("Couldn't save the file: \(moveError.localizedDescription)")))
            } else if let http = task.response as? HTTPURLResponse {
                finish(.success((body, http)))
            } else {
                finish(.failure(R2Error.invalidResponse))
            }
        }
    }
}