//
//  LibraryInfoView.swift
//  "Info" sheet for a file or folder: size, dates, full path, and details by type
//  (video/audio: duration, resolution, codec, bitrate, tags; image: dimensions; PDF: pages;
//  text: lines/words; folders: item count and total size), plus an on-demand SHA-256.
//

import SwiftUI
import AVFoundation
import PDFKit
import ImageIO
import CryptoKit

nonisolated struct LibraryInfoField: Identifiable, Sendable {
    let label: String
    let value: String
    var id: String { label }
}

// MARK: - Probing (off the main thread)

nonisolated enum LibraryInfoProbe {
    static func duration(_ s: Double) -> String {
        let t = Int(s.rounded())
        let h = t / 3600, m = (t % 3600) / 60, sec = t % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
    }

    static func bitrate(_ bps: Float) -> String {
        bps >= 1_000_000 ? String(format: "%.1f Mb/s", bps / 1_000_000) : String(format: "%.0f kb/s", bps / 1000)
    }

    private static func codecName(_ fourCC: UInt32) -> String {
        let bytes = [24, 16, 8, 0].map { UInt8((fourCC >> UInt32($0)) & 0xFF) }
        let raw = String(bytes: bytes, encoding: .macOSRoman)?.trimmingCharacters(in: .whitespaces) ?? "?"
        switch raw {
        case "avc1", "avc3": return "H.264"
        case "hvc1", "hev1": return "HEVC (H.265)"
        case "mp4v": return "MPEG-4"
        case "apch", "apcn", "apcs", "apco", "ap4h": return "Apple ProRes"
        case "mp4a": return "AAC"
        case "alac": return "Apple Lossless"
        case ".mp3": return "MP3"
        default: return raw
        }
    }

    /// Video and audio via AVFoundation. (mkv / avi aren't readable by it, so those show no media rows.)
    static func media(_ url: URL, isVideo: Bool) async -> [LibraryInfoField] {
        let asset = AVURLAsset(url: url)
        var out: [LibraryInfoField] = []
        if let d = try? await asset.load(.duration), d.seconds.isFinite, d.seconds > 0 {
            out.append(.init(label: "Duration", value: duration(d.seconds)))
        }
        if isVideo, let track = try? await asset.loadTracks(withMediaType: .video).first,
           let (size, transform, fps, rate) = try? await track.load(.naturalSize, .preferredTransform,
                                                                     .nominalFrameRate, .estimatedDataRate) {
            let s = size.applying(transform)
            out.append(.init(label: "Resolution", value: "\(Int(abs(s.width))) × \(Int(abs(s.height)))"))
            if fps > 0 {
                out.append(.init(label: "Frame rate",
                                 value: fps.rounded() == fps ? "\(Int(fps)) fps" : String(format: "%.2f fps", fps)))
            }
            if let descs = try? await track.load(.formatDescriptions), let d = descs.first {
                out.append(.init(label: "Video codec", value: codecName(CMFormatDescriptionGetMediaSubType(d))))
            }
            if rate > 0 { out.append(.init(label: "Video bitrate", value: bitrate(rate))) }
        }
        if let track = try? await asset.loadTracks(withMediaType: .audio).first {
            if let descs = try? await track.load(.formatDescriptions), let d = descs.first {
                out.append(.init(label: "Audio codec", value: codecName(CMFormatDescriptionGetMediaSubType(d))))
            }
            if !isVideo, let rate = try? await track.load(.estimatedDataRate), rate > 0 {
                out.append(.init(label: "Bitrate", value: bitrate(rate)))
            }
        }
        if !isVideo, let meta = try? await asset.load(.commonMetadata) {
            let tags: [(String, AVMetadataIdentifier)] = [
                ("Title", .commonIdentifierTitle), ("Artist", .commonIdentifierArtist), ("Album", .commonIdentifierAlbumName)
            ]
            for (label, id) in tags {
                if let item = AVMetadataItem.metadataItems(from: meta, filteredByIdentifier: id).first,
                   let v = try? await item.load(.stringValue), !v.isEmpty {
                    out.append(.init(label: label, value: v))
                }
            }
        }
        return out
    }

    static func image(_ url: URL) -> [LibraryInfoField] {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int else { return [] }
        var out = [LibraryInfoField(label: "Dimensions", value: "\(w) × \(h)"),
                   LibraryInfoField(label: "Megapixels", value: String(format: "%.1f MP", Double(w * h) / 1_000_000))]
        if let dpi = p[kCGImagePropertyDPIWidth] as? Double, dpi > 0 {
            out.append(.init(label: "Resolution", value: "\(Int(dpi)) dpi"))
        }
        return out
    }

    static func pdf(_ url: URL) -> [LibraryInfoField] {
        guard let doc = PDFDocument(url: url) else { return [] }
        var out = [LibraryInfoField(label: "Pages", value: "\(doc.pageCount)")]
        if let b = doc.page(at: 0)?.bounds(for: .mediaBox) {
            out.append(.init(label: "Page size", value: "\(Int(b.width)) × \(Int(b.height)) pt"))
        }
        return out
    }

    static func text(_ url: URL) -> [LibraryInfoField] {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              let s = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else { return [] }
        return [
            .init(label: "Lines", value: "\(s.split(separator: "\n", omittingEmptySubsequences: false).count)"),
            .init(label: "Words", value: "\(s.split(whereSeparator: \.isWhitespace).count)"),
            .init(label: "Characters", value: "\(s.count)")
        ]
    }

    static func folder(_ url: URL) -> (items: Int, bytes: Int64) {
        let n = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil,
                                                              options: [.skipsHiddenFiles]))?.count ?? 0
        return (n, LibraryStore.footprint(of: url))
    }

    static func sha256(_ url: URL) -> String? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        var hasher = SHA256()
        var cancelled = false
        while autoreleasepool(invoking: { () -> Bool in
            if Task.isCancelled { cancelled = true; return false }
            let d = h.readData(ofLength: 1 << 20)
            if d.isEmpty { return false }
            hasher.update(data: d)
            return true
        }) {}
        return cancelled ? nil : hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - View

struct LibraryInfoView: View {
    let entry: LibraryEntry

    @Environment(\.dismiss) private var dismiss
    @State private var details: [LibraryInfoField] = []
    @State private var detailsTitle = ""
    @State private var folderInfo: (items: Int, bytes: Int64)?
    @State private var hash: String?
    @State private var hashing = false
    @State private var copied = false

    private var values: URLResourceValues? {
        try? entry.url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
    }

    private var kindLabel: String {
        let ext = entry.url.pathExtension.uppercased()
        switch entry.kind {
        case .folder:   return "Folder"
        case .video:    return ext.isEmpty ? "Video" : "\(ext) video"
        case .audio:    return ext.isEmpty ? "Audio" : "\(ext) audio"
        case .image:    return ext.isEmpty ? "Image" : "\(ext) image"
        case .subtitle: return "Subtitles (\(ext))"
        case .text:     return ext.isEmpty ? "Text file" : "\(ext) text file"
        case .archive:  return "Zip archive"
        case .model:    return "Model file"
        case .other:    return ext.isEmpty ? "File" : "\(ext) file"
        }
    }

    private var sizeText: String {
        let bytes = entry.isDirectory ? (folderInfo?.bytes ?? 0) : entry.size
        if entry.isDirectory && folderInfo == nil { return "Calculating…" }
        let pretty = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        return bytes >= 1024 ? "\(pretty) (\(bytes.formatted()) bytes)" : pretty
    }

    private var relativePath: String {
        let base = LibraryStore.documents.resolvingSymlinksInPath().path
        let full = entry.url.resolvingSymlinksInPath().path
        return full.hasPrefix(base) ? "Documents" + full.dropFirst(base.count) : full
    }

    private var generalFields: [LibraryInfoField] {
        var f: [LibraryInfoField] = [
            LibraryInfoField(label: "Kind", value: kindLabel),
            LibraryInfoField(label: "Size", value: sizeText)
        ]
        if entry.isDirectory {
            let n = folderInfo?.items
            f.append(LibraryInfoField(label: "Contains",
                                      value: n.map { "\($0) item\($0 == 1 ? "" : "s")" } ?? "…"))
        }
        return f
    }

    private var dateFields: [LibraryInfoField] {
        let fmt = { (d: Date?) -> String in d?.formatted(date: .abbreviated, time: .shortened) ?? "Unknown" }
        return [
            LibraryInfoField(label: "Created", value: fmt(values?.creationDate)),
            LibraryInfoField(label: "Modified", value: fmt(values?.contentModificationDate))
        ]
    }

    var body: some View {
        NavigationStack {
            List {
                header
                section(nil, generalFields)
                section(nil, dateFields)
                if !details.isEmpty { section(detailsTitle, details) }
                pathCard
                if !entry.isDirectory { hashCard }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, 0)
            .libraryBackground()
            .navigationTitle("Info")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() }.fontWeight(.semibold) }
            }
        }
        .preferredColorScheme(.dark)
        .tint(LibraryTheme.accent)
        .task { await load() }
    }

    // MARK: Pieces

    private var header: some View {
        VStack(spacing: 10) {
            LibraryTile(entry: entry, side: 84, iconSize: 34, corner: 22)
            Text(entry.name)
                .font(.system(size: 20, weight: .bold, design: .rounded))
                .foregroundColor(.white)
                .multilineTextAlignment(.center)
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .listRowBackground(Color.clear).listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 8, trailing: 20))
    }

    @ViewBuilder
    private func section(_ title: String?, _ fields: [LibraryInfoField]) -> some View {
        if let title, !title.isEmpty {
            LibrarySectionLabel(title)
                .listRowBackground(Color.clear).listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 12, leading: 20, bottom: 2, trailing: 20))
        }
        ForEach(fields) { f in
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(f.label).font(.system(size: 15)).foregroundColor(LibraryTheme.secondary)
                Spacer(minLength: 8)
                Text(f.value).font(.system(size: 15, weight: .medium)).foregroundColor(.white)
                    .multilineTextAlignment(.trailing).textSelection(.enabled)
            }
            .listRowBackground(LibraryRowBackground()).listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 12, leading: 30, bottom: 12, trailing: 30))
        }
    }

    private var pathCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Where").font(.system(size: 15)).foregroundColor(LibraryTheme.secondary)
                Spacer()
                Button {
                    UIPasteboard.general.string = entry.url.path
                    copied = true
                    Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
                } label: {
                    Label(copied ? "Copied" : "Copy path", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(LibraryTheme.accentSoft)
                        .padding(.horizontal, 12).frame(height: 34)
                        .background(Capsule().fill(LibraryTheme.tile))
                }
                .buttonStyle(.plain)
            }
            Text(relativePath).font(.system(size: 14, weight: .medium)).foregroundColor(.white).textSelection(.enabled)
            Text(entry.url.path).font(.system(size: 12, design: .monospaced)).foregroundColor(LibraryTheme.secondary)
                .textSelection(.enabled)
        }
        .listRowBackground(LibraryRowBackground()).listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 12, leading: 30, bottom: 12, trailing: 30))
    }

    private var hashCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("SHA-256").font(.system(size: 15)).foregroundColor(LibraryTheme.secondary)
                Spacer()
                if hashing {
                    ProgressView()
                } else if let hash {
                    Button {
                        UIPasteboard.general.string = hash
                    } label: {
                        Label("Copy", systemImage: "doc.on.doc")
                            .font(.system(size: 13, weight: .semibold)).foregroundColor(LibraryTheme.accentSoft)
                            .padding(.horizontal, 12).frame(height: 34)
                            .background(Capsule().fill(LibraryTheme.tile))
                    }
                    .buttonStyle(.plain)
                } else {
                    Button("Calculate") { Task { await calculateHash() } }
                        .font(.system(size: 13, weight: .semibold)).foregroundColor(LibraryTheme.accentSoft)
                        .buttonStyle(.plain)
                }
            }
            if let hash {
                Text(hash).font(.system(size: 12, design: .monospaced)).foregroundColor(.white).textSelection(.enabled)
            }
        }
        .listRowBackground(LibraryRowBackground()).listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 12, leading: 30, bottom: 12, trailing: 30))
    }

    // MARK: Loading

    private func load() async {
        let url = entry.url
        let kind = entry.kind
        let ext = url.pathExtension.lowercased()
        let isText = entry.isEditableText && entry.size <= 2 * 1024 * 1024

        if entry.isDirectory {
            folderInfo = await Task.detached(priority: .userInitiated) { LibraryInfoProbe.folder(url) }.value
            return
        }
        switch kind {
        case .video:
            detailsTitle = "Video"
            details = await LibraryInfoProbe.media(url, isVideo: true)
        case .audio:
            detailsTitle = "Audio"
            details = await LibraryInfoProbe.media(url, isVideo: false)
        case .image:
            detailsTitle = "Image"
            details = await Task.detached { LibraryInfoProbe.image(url) }.value
        default:
            if ext == "pdf" {
                detailsTitle = "Document"
                details = await Task.detached { LibraryInfoProbe.pdf(url) }.value
            } else if isText {
                detailsTitle = "Text"
                details = await Task.detached { LibraryInfoProbe.text(url) }.value
            }
        }
    }

    private func calculateHash() async {
        hashing = true
        let url = entry.url
        hash = await Task.detached(priority: .userInitiated) { LibraryInfoProbe.sha256(url) }.value
        hashing = false
    }
}
