//
//  PageExportKind.swift
//  Grim
//
//  Created by rs on 28/11/2026.
//


//
//  BrowserPageExport.swift
//  Grim
//
//  Current Page › Page Export (BrowserSettingsView):
//   • Capture Current Page — what's on screen right now (PNG)
//   • Capture Scrolling    — the whole page, top to bottom, as one tall image (PNG)
//   • Export Page as PDF   — one long page as on screen, or paged A4 / Letter
//
//  Every result is written to Documents/Downloads (BlobStore) so it shows up in
//  Library › Downloads, then handed to PageExportResultView for preview, share
//  and Save to Photos.
//
//  Works on the shared WKWebView of the active tab (BrowserViewModel.webView).
//

import SwiftUI
import WebKit
import Photos
import PDFKit
import QuickLook

// MARK: - Kinds

enum PageExportKind: String, Identifiable, CaseIterable {
    case visible, scrolling, pdfSingle, pdfPaged

    var id: String { rawValue }

    var fileExtension: String {
        switch self {
        case .visible, .scrolling: return "png"
        case .pdfSingle, .pdfPaged: return "pdf"
        }
    }

    var isImage: Bool { fileExtension == "png" }
}

/// A finished export, used to drive the result sheet.
struct PageExportOutput: Identifiable {
    let url: URL
    let kind: PageExportKind
    var id: URL { url }
}

enum PageExportError: LocalizedError {
    case noPage, renderFailed, writeFailed

    var errorDescription: String? {
        switch self {
        case .noPage: return "Open a web page first"
        case .renderFailed: return "Couldn't render the page"
        case .writeFailed: return "Couldn't save the file"
        }
    }
}

// MARK: - Browser View Model: page export

extension BrowserViewModel {
    /// A page that can be captured: a real http(s) document, not the Home Screen.
    var canExportPage: Bool {
        webView?.url?.scheme?.hasPrefix("http") == true
    }

    /// Captures / exports the active tab's page and returns the saved file.
    @MainActor
    func exportPage(_ kind: PageExportKind) async throws -> URL {
        guard let webView, canExportPage else { throw PageExportError.noPage }
        let title = webView.title.flatMap { $0.isEmpty ? nil : $0 } ?? webView.url?.host ?? "Page"

        let data: Data
        switch kind {
        case .visible:
            data = try await PageExporter.visibleImage(of: webView)
        case .scrolling:
            data = try await PageExporter.fullPageImage(of: webView)
        case .pdfSingle:
            data = try await PageExporter.singlePagePDF(of: webView)
        case .pdfPaged:
            data = try PageExporter.pagedPDF(of: webView, title: title)
        }
        return try PageExporter.save(data, title: title, kind: kind)
    }
}

// MARK: - Exporter

enum PageExporter {
    /// Keeps a very long page from building a several-hundred-MB bitmap.
    /// Past this the capture is rendered at a lower scale instead of being cut off.
    private static let maxPixels: CGFloat = 30_000_000

    // MARK: Visible

    @MainActor
    static func visibleImage(of webView: WKWebView) async throws -> Data {
        let config = WKSnapshotConfiguration()
        config.afterScreenUpdates = true
        let image: UIImage = try await withCheckedThrowingContinuation { cont in
            webView.takeSnapshot(with: config) { image, error in
                if let image { cont.resume(returning: image) }
                else { cont.resume(throwing: error ?? PageExportError.renderFailed) }
            }
        }
        guard let data = image.pngData() else { throw PageExportError.renderFailed }
        return data
    }

    // MARK: Scrolling (full page)

    /// WebKit lays the whole document out into a single tall PDF page; drawing that
    /// page into a bitmap gives a seamless full-page capture without scrolling the
    /// page or duplicating sticky headers.
    @MainActor
    static func fullPageImage(of webView: WKWebView) async throws -> Data {
        let pdf = try await singlePagePDF(of: webView)
        let screenScale = webView.window?.screen.scale ?? UIScreen.main.scale
        return try await Task.detached(priority: .userInitiated) {
            try render(pdf: pdf, scale: screenScale)
        }.value
    }

    /// Stacks every page of `pdf` (normally just one) into a single PNG.
    private static func render(pdf: Data, scale preferredScale: CGFloat) throws -> Data {
        guard let provider = CGDataProvider(data: pdf as CFData),
              let document = CGPDFDocument(provider),
              document.numberOfPages > 0 else { throw PageExportError.renderFailed }

        let pages: [CGPDFPage] = (1...document.numberOfPages).compactMap { document.page(at: $0) }
        let boxes = pages.map { $0.getBoxRect(.mediaBox) }
        let size = CGSize(width: boxes.map(\.width).max() ?? 0,
                          height: boxes.reduce(0) { $0 + $1.height })
        guard size.width > 0, size.height > 0 else { throw PageExportError.renderFailed }

        let fit = sqrt(maxPixels / (size.width * size.height))
        let format = UIGraphicsImageRendererFormat()
        format.scale = max(0.25, min(preferredScale, fit))
        format.opaque = true

        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        return renderer.pngData { ctx in
            let cg = ctx.cgContext
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            var y: CGFloat = 0
            for (page, box) in zip(pages, boxes) {
                cg.saveGState()
                // PDF space is bottom-left; flip into this page's slot.
                cg.translateBy(x: 0, y: y + box.height)
                cg.scaleBy(x: 1, y: -1)
                cg.translateBy(x: -box.minX, y: -box.minY)
                cg.drawPDFPage(page)
                cg.restoreGState()
                y += box.height
            }
        }
    }

    // MARK: PDF

    /// The whole page as one continuous PDF page, exactly as it looks on screen.
    @MainActor
    static func singlePagePDF(of webView: WKWebView) async throws -> Data {
        try await withCheckedThrowingContinuation { cont in
            webView.createPDF(configuration: WKPDFConfiguration()) { result in
                cont.resume(with: result)
            }
        }
    }

    /// Printable PDF split into A4 (or US Letter) pages with margins, using the
    /// page's print layout (honours the site's print CSS).
    @MainActor
    static func pagedPDF(of webView: WKWebView, title: String) throws -> Data {
        let usesLetter = Locale.current.measurementSystem == .us
        let paper = usesLetter
            ? CGRect(x: 0, y: 0, width: 612, height: 792)       // 8.5 × 11 in
            : CGRect(x: 0, y: 0, width: 595.2, height: 841.8)   // A4
        let renderer = PageExportPrintRenderer(paper: paper, margin: 36)
        renderer.addPrintFormatter(webView.viewPrintFormatter(), startingAtPageAt: 0)

        let pageCount = renderer.numberOfPages
        guard pageCount > 0 else { throw PageExportError.renderFailed }

        let data = NSMutableData()
        let info: [AnyHashable: Any] = [
            kCGPDFContextTitle as String: title,
            kCGPDFContextCreator as String: "Grim Browser",
        ]
        UIGraphicsBeginPDFContextToData(data, paper, info)
        renderer.prepare(forDrawingPages: NSRange(location: 0, length: pageCount))
        let bounds = UIGraphicsGetPDFContextBounds()
        for index in 0..<pageCount {
            UIGraphicsBeginPDFPage()
            renderer.drawPage(at: index, in: bounds)
        }
        UIGraphicsEndPDFContext()
        return data as Data
    }

    // MARK: Saving

    static func save(_ data: Data, title: String, kind: PageExportKind) throws -> URL {
        let stamp = Self.stampFormatter.string(from: Date())
        let base = String(title.prefix(60)).trimmingCharacters(in: .whitespacesAndNewlines)
        let suffix: String = {
            switch kind {
            case .visible: return "Screenshot"
            case .scrolling: return "Full Page"
            case .pdfSingle, .pdfPaged: return ""
            }
        }()
        let name = [base, suffix, stamp].filter { !$0.isEmpty }.joined(separator: " ")
        let url = BlobStore.shared.reservePath(for: "\(name).\(kind.fileExtension)")
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            BlobStore.shared.delete(url)   // drop the empty placeholder
            throw PageExportError.writeFailed
        }
        NotificationCenter.default.post(name: .blobStoreDidAddFile, object: url)
        return url
    }

    private static let stampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return f
    }()
}

/// UIPrintPageRenderer with a fixed paper size (its rects are read-only otherwise).
private final class PageExportPrintRenderer: UIPrintPageRenderer {
    private let paper: CGRect
    private let margin: CGFloat

    init(paper: CGRect, margin: CGFloat) {
        self.paper = paper
        self.margin = margin
        super.init()
    }

    override var paperRect: CGRect { paper }
    override var printableRect: CGRect { paper.insetBy(dx: margin, dy: margin) }
}

// MARK: - Result Sheet

/// Shown after a capture/export: preview, Share, Save to Photos, Quick Look.
struct PageExportResultView: View {
    let fileURL: URL
    let kind: PageExportKind
    @Environment(\.dismiss) private var dismiss

    @State private var quickLook: URL?
    @State private var photoStatus: PhotoStatus = .idle

    private enum PhotoStatus { case idle, saving, saved, denied, failed }

    private var title: String {
        switch kind {
        case .visible: return "Screenshot"
        case .scrolling: return "Full Page"
        case .pdfSingle, .pdfPaged: return "PDF"
        }
    }

    private var fileSize: String {
        let bytes = (try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return Format.size(Double(bytes))
    }

    var body: some View {
        NavigationStack {
            BSScreen(
                eyebrow: "CURRENT PAGE · EXPORT",
                title: title,
                backLabel: "Done",
                backSymbol: "chevron.down",
                onBack: { dismiss() },
                trailing: {
                    ShareLink(item: fileURL) {
                        Image(systemName: "square.and.arrow.up")
                            .foregroundColor(BS.link)
                    }
                },
                content: {
                    preview

                    BSSection(title: "File", footer: "Also saved to Library › Downloads.") {
                        HStack(spacing: 12) {
                            BSIconTile(symbol: kind.isImage ? "photo.fill" : "doc.richtext.fill",
                                       color: kind.isImage ? BS.link : BS.red, side: 38)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(fileURL.lastPathComponent)
                                    .font(.system(size: 15, weight: .medium))
                                    .foregroundColor(.white)
                                    .lineLimit(2)
                                Text(fileSize)
                                    .font(.system(size: 12))
                                    .foregroundColor(BS.secondary)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                    }

                    BSSection(title: "Actions") {
                        ShareLink(item: fileURL) {
                            BSNavRow(symbol: "square.and.arrow.up", title: "Share",
                                     subtitle: "AirDrop, Messages, Files…", showsChevron: false)
                        }
                        .buttonStyle(BSRowButtonStyle())

                        if kind.isImage {
                            BSDivider()
                            Button(action: saveToPhotos) {
                                BSNavRow(symbol: photoSymbol, color: Color(red: 0.42, green: 0.85, blue: 0.55),
                                         title: "Save to Photos", subtitle: photoSubtitle, showsChevron: false)
                            }
                            .buttonStyle(BSRowButtonStyle())
                            .disabled(photoStatus == .saving || photoStatus == .saved)
                        }

                        BSDivider()

                        Button { quickLook = fileURL } label: {
                            BSNavRow(symbol: "eye.fill", color: BS.purple, title: "Open Preview",
                                     subtitle: "Zoom, mark up or print", showsChevron: false)
                        }
                        .buttonStyle(BSRowButtonStyle())
                    }
                }
            )
            .quickLookPreview($quickLook)
        }
        .preferredColorScheme(.dark)
        .presentationDragIndicator(.visible)
    }

    // MARK: Preview

    @ViewBuilder private var preview: some View {
        Group {
            if kind.isImage, let image = UIImage(contentsOfFile: fileURL.path) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: 420, alignment: .top)
            } else if !kind.isImage {
                PageExportPDFPreview(url: fileURL)
                    .frame(height: 420)
            }
        }
        .frame(maxWidth: .infinity)
        .background(Color.white.opacity(0.04))
        .clipShape(RoundedRectangle(cornerRadius: BS.radius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: BS.radius, style: .continuous)
                .stroke(BS.cardStroke, lineWidth: 1)
        )
        .onTapGesture { quickLook = fileURL }
    }

    // MARK: Photos

    private var photoSymbol: String {
        switch photoStatus {
        case .saved: return "checkmark.circle.fill"
        case .denied, .failed: return "exclamationmark.triangle.fill"
        default: return "photo.on.rectangle.angled"
        }
    }

    private var photoSubtitle: String {
        switch photoStatus {
        case .idle: return "Add to your photo library"
        case .saving: return "Saving…"
        case .saved: return "Saved to Photos"
        case .denied: return "Allow Photos access in Settings"
        case .failed: return "Couldn't save the image"
        }
    }

    private func saveToPhotos() {
        photoStatus = .saving
        let url = fileURL
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                DispatchQueue.main.async {
                    photoStatus = .denied
                    UINotificationFeedbackGenerator().notificationOccurred(.error)
                }
                return
            }
            PHPhotoLibrary.shared().performChanges({
                // From the file, so a tall capture isn't decoded and re-encoded.
                _ = PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: url)
            }, completionHandler: { success, _ in
                DispatchQueue.main.async {
                    photoStatus = success ? .saved : .failed
                    UINotificationFeedbackGenerator().notificationOccurred(success ? .success : .error)
                }
            })
        }
    }
}

/// Small read-only PDFKit view for the result sheet.
private struct PageExportPDFPreview: UIViewRepresentable {
    let url: URL

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.backgroundColor = .clear
        view.document = PDFDocument(url: url)
        return view
    }

    func updateUIView(_ view: PDFView, context: Context) {
        if view.document?.documentURL != url { view.document = PDFDocument(url: url) }
    }
}

// MARK: - Settings Row

/// Icon row for the Page Export section; shows a spinner while its export runs.
struct BSExportRow: View {
    let symbol: String
    var color: Color = BS.link
    let title: String
    let subtitle: String
    var isBusy = false
    var isDisabled = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                BSIconTile(symbol: symbol, color: color)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 19, weight: .medium))
                        .foregroundColor(.white)
                    Text(subtitle)
                        .font(.system(size: 14))
                        .foregroundColor(BS.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                if isBusy {
                    ProgressView().tint(.white)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(BSRowButtonStyle())
        .opacity(isDisabled && !isBusy ? 0.4 : 1)
        .disabled(isDisabled || isBusy)
    }
}
