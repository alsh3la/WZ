//
//  LibraryFolderWatcher.swift
//  Live updates: reloads the Library list when files are added, removed or renamed in the
//  folder being shown (downloads finishing, the Files app, other parts of the app).
//

import SwiftUI

/// Watches one directory with a kernel file-system event source. Events are throttled so a burst
/// of changes (e.g. unzip) triggers one reload at most every ~0.4 s.
nonisolated final class LibraryFolderWatcher: @unchecked Sendable {
    var onChange: (() -> Void)?

    private var source: DispatchSourceFileSystemObject?
    private var pending: DispatchWorkItem?

    func start(_ url: URL) {
        stop()
        let fd = open(url.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .delete, .rename, .extend, .link],
            queue: .main)
        src.setEventHandler { [weak self] in self?.schedule() }
        src.setCancelHandler { close(fd) }
        source = src
        src.resume()
    }

    func stop() {
        pending?.cancel()
        pending = nil
        source?.cancel()
        source = nil
    }

    private func schedule() {
        guard pending == nil else { return }          // throttle: one reload per window
        let work = DispatchWorkItem { [weak self] in
            self?.pending = nil
            self?.onChange?()
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    deinit { stop() }
}

private struct LibraryLiveUpdates: ViewModifier {
    let url: URL
    let reload: () -> Void
    @State private var watcher = LibraryFolderWatcher()

    func body(content: Content) -> some View {
        content
            .onAppear {
                watcher.onChange = reload
                watcher.start(url)
            }
            .onDisappear { watcher.stop() }
            // the app may have been suspended while files changed
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                reload()
                watcher.start(url)
            }
    }
}

extension View {
    /// Reloads whenever the contents of `url` change on disk.
    func libraryLiveUpdates(url: URL, reload: @escaping () -> Void) -> some View {
        modifier(LibraryLiveUpdates(url: url, reload: reload))
    }
}
