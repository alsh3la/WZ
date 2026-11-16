//
//  SiteFeedBuilderView.swift
//  Grim
//
//  "Build from Website" sheet, opened from the Add RSS Feeds sheet (RSSFeedsSheet).
//  Flow: paste a page URL -> Scan (loads it on-device and auto-detects the article list)
//  -> preview what was found, optionally rename -> Add Feed.
//  Adding saves the generated XML and subscribes RSSFeedEngine to it, so new articles
//  reach the Inbox on every refresh like any other feed.
//

import SwiftUI

struct SiteFeedBuilderView: View {
    /// Called with the feed's name after it was added (the feeds sheet shows it in its status line).
    var onAdded: ((String) -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var siteFeeds = SiteFeedStore.shared

    @State private var urlText = ""
    @State private var scrape: SiteScrape?
    @State private var scannedURL: URL?
    @State private var feedName = ""
    @State private var sectionIndex = 0
    @State private var showPicker = false
    /// Set when the list came from Select mode (so Rescan keeps using it).
    @State private var pickedHint: SiteHint?
    @State private var isScanning = false
    @State private var isSaving = false
    @State private var errorText: String?
    @FocusState private var urlFocused: Bool

    private let previewLimit = 8

    var body: some View {
        VStack(spacing: 0) {
            topBar

            ScrollView {
                VStack(spacing: 14) {
                    intro
                    urlRow
                    selectButton

                    if let errorText {
                        errorBanner(errorText)
                    }

                    if isScanning {
                        scanningCard
                    } else if let scrape {
                        sectionPicker(scrape)
                        resultSection(active ?? scrape)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)

            if scrape != nil, !isScanning {
                addBar
            }
        }
        .background(Color(white: 0.08).ignoresSafeArea())
        .preferredColorScheme(.dark)
        .presentationDragIndicator(.visible)
        .animation(.easeInOut(duration: 0.2), value: scrape)
        .animation(.easeInOut(duration: 0.2), value: isScanning)
        .animation(.easeInOut(duration: 0.2), value: sectionIndex)
        .animation(.easeInOut(duration: 0.2), value: errorText)
        .onChange(of: urlText) { _, _ in
            // Editing the URL invalidates an earlier scan.
            if scrape != nil { scrape = nil; scannedURL = nil }
            pickedHint = nil
            errorText = nil
        }
        .fullScreenCover(isPresented: $showPicker) {
            if let url = normalizedURL {
                SitePickerView(url: url) { hint, pageURL in runScan(hint: hint, url: pageURL) }
            }
        }
    }

    /// Opens the page so you can tap the list you want instead of relying on auto-detection.
    private var selectButton: some View {
        Button {
            urlFocused = false
            showPicker = true
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "hand.tap")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.orange)
                Text("Select on page")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.white.opacity(0.9))
                Text("Tap the list you want")
                    .font(.system(size: 11))
                    .foregroundColor(.gray)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.gray.opacity(0.5))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(card)
        }
        .buttonStyle(.plain)
        .disabled(!canScan)
        .opacity(canScan ? 1 : 0.5)
    }

    // MARK: Pieces

    private var topBar: some View {
        HStack {
            Text("Build from Website")
                .font(.system(size: 20, weight: .bold))
                .foregroundColor(.white)
            Spacer()
            Button("Cancel") { dismiss() }
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(Theme.accent)
        }
        .padding(.horizontal, 20)
        .padding(.top, 20)
        .padding(.bottom, 12)
    }

    private var intro: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "wand.and.stars")
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(.orange)
                .padding(.top, 1)
            Text("Paste a news, blog, or listing page. Grim finds the articles on this device and builds an RSS feed that refreshes with your other feeds.")
                .font(.system(size: 12))
                .foregroundColor(.gray)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 4)
    }

    private var urlRow: some View {
        HStack(spacing: 10) {
            TextField("", text: $urlText, prompt: Text("Page URL, e.g. example.com/blog").foregroundColor(.gray))
                .font(.system(size: 15))
                .foregroundColor(.white)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .focused($urlFocused)
                .onSubmit(scan)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(
                    RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.06))
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.08), lineWidth: 1))
                )

            Button(action: scan) {
                Group {
                    if isScanning {
                        ProgressView().tint(.black)
                    } else {
                        Image(systemName: "magnifyingglass").font(.system(size: 15, weight: .bold))
                    }
                }
                .foregroundColor(.black)
                .frame(width: 40, height: 40)
                .background(Circle().fill(Color.white))
            }
            .disabled(!canScan)
            .opacity(canScan ? 1 : 0.5)
            .accessibilityLabel("Scan page")
        }
    }

    private func errorBanner(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 12))
                .foregroundColor(.red.opacity(0.9))
                .padding(.top, 2)
            Text(text)
                .font(.system(size: 12))
                .foregroundColor(.red.opacity(0.9))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.red.opacity(0.08)))
    }

    private var scanningCard: some View {
        VStack(spacing: 10) {
            ProgressView().tint(Theme.accent)
            Text("Scanning page…")
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(.white.opacity(0.85))
            Text("Loading it and looking for the article list. This can take up to 20 seconds.")
                .font(.system(size: 12))
                .foregroundColor(.gray)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
        .padding(.horizontal, 20)
        .background(card)
    }

    /// The scan with the chosen section's articles and hint swapped in. This is what gets saved.
    private var active: SiteScrape? {
        guard let scrape else { return nil }
        if let sections = scrape.sections, sections.indices.contains(sectionIndex) {
            let s = sections[sectionIndex]
            return SiteScrape(pageTitle: scrape.pageTitle, items: s.items, hint: s.hint, sections: nil)
        }
        return scrape
    }

    /// Chips for each article list the scan found on the page (only when there's a choice).
    @ViewBuilder
    private func sectionPicker(_ scrape: SiteScrape) -> some View {
        if let sections = scrape.sections, sections.count > 1 {
            VStack(alignment: .leading, spacing: 6) {
                Text("PART OF THE PAGE")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(.gray)
                    .padding(.leading, 4)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(Array(sections.enumerated()), id: \.offset) { index, section in
                            let selected = index == sectionIndex
                            Button {
                                sectionIndex = index
                                UISelectionFeedbackGenerator().selectionChanged()
                            } label: {
                                HStack(spacing: 5) {
                                    Text(section.label ?? "Section \(index + 1)")
                                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                                        .lineLimit(1)
                                    Text("\(section.items.count)")
                                        .font(.system(size: 12, weight: .medium, design: .rounded))
                                        .opacity(0.6)
                                }
                                .foregroundColor(selected ? .black : .white.opacity(0.75))
                                .padding(.horizontal, 13)
                                .padding(.vertical, 7)
                                .background(Capsule().fill(selected ? Color.white : Color.white.opacity(0.07)))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(.top, 2)
        }
    }

    @ViewBuilder
    private func resultSection(_ scrape: SiteScrape) -> some View {
        // Name
        VStack(alignment: .leading, spacing: 6) {
            Text("FEED NAME")
                .font(.system(size: 11, weight: .bold))
                .foregroundColor(.gray)
                .padding(.leading, 4)
            TextField("", text: $feedName, prompt: Text("Feed name").foregroundColor(.gray))
                .font(.system(size: 15, weight: .medium))
                .foregroundColor(.white)
                .submitLabel(.done)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(
                    RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.06))
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.08), lineWidth: 1))
                )
        }
        .padding(.top, 4)

        // Found
        HStack {
            Text("FOUND \(scrape.items.count) ARTICLE\(scrape.items.count == 1 ? "" : "S")" + (pickedHint != nil ? " · SELECTED" : ""))
                .font(.system(size: 11, weight: .bold))
                .foregroundColor(.gray)
            Spacer()
            Button("Rescan") { runScan(hint: pickedHint, url: scannedURL) }
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(Theme.accent)
        }
        .padding(.horizontal, 4)
        .padding(.top, 6)

        VStack(spacing: 0) {
            let shown = Array(scrape.items.prefix(previewLimit))
            ForEach(Array(shown.enumerated()), id: \.offset) { index, article in
                previewRow(article)
                if index < shown.count - 1 {
                    Divider().overlay(Color.white.opacity(0.06)).padding(.leading, 66)
                }
            }
            if scrape.items.count > previewLimit {
                Text("+ \(scrape.items.count - previewLimit) more")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.gray)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
            }
        }
        .background(card)

        if scrape.items.count < 3 {
            Text("Only a few articles were found. If this isn't the right list, try a section or category page.")
                .font(.system(size: 12))
                .foregroundColor(.gray)
                .padding(.horizontal, 4)
        }
    }

    private func previewRow(_ article: ScrapedArticle) -> some View {
        HStack(alignment: .top, spacing: 12) {
            thumbnail(article.image)
            VStack(alignment: .leading, spacing: 3) {
                Text(article.title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.white)
                    .lineLimit(2)
                Text(URL(string: article.link)?.host ?? article.link)
                    .font(.system(size: 11))
                    .foregroundColor(.gray)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private func thumbnail(_ urlString: String?) -> some View {
        let box = RoundedRectangle(cornerRadius: 8, style: .continuous)
        Group {
            if let urlString, let url = URL(string: urlString) {
                AsyncImage(url: url) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFill()
                    } else {
                        Color.white.opacity(0.06)
                    }
                }
            } else {
                ZStack {
                    Color.white.opacity(0.06)
                    Image(systemName: "doc.text")
                        .font(.system(size: 14))
                        .foregroundColor(.gray.opacity(0.6))
                }
            }
        }
        .frame(width: 42, height: 42)
        .clipShape(box)
    }

    private var addBar: some View {
        Button(action: save) {
            HStack(spacing: 8) {
                if isSaving { ProgressView().tint(.black) }
                Text(isSaving ? "Adding…" : "Add Feed")
                    .font(.system(size: 15, weight: .semibold))
            }
            .foregroundColor(.black)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 13)
            .background(RoundedRectangle(cornerRadius: 14).fill(Color.white))
        }
        .disabled(isSaving)
        .opacity(isSaving ? 0.7 : 1)
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(Color(white: 0.08).ignoresSafeArea(edges: .bottom))
    }

    private var card: some View {
        RoundedRectangle(cornerRadius: 14)
            .fill(Color.white.opacity(0.05))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.white.opacity(0.08), lineWidth: 1))
    }

    // MARK: Actions

    /// "example.com/blog" -> https://example.com/blog. A typed http:// or https:// is kept.
    private var normalizedURL: URL? {
        var t = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        if !t.contains("://") { t = "https://" + t }
        guard let url = URL(string: t),
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              url.host != nil else { return nil }
        return url
    }

    private var canScan: Bool { normalizedURL != nil && !isScanning && !isSaving }

    /// Auto-detect (the search button / return key).
    private func scan() { runScan(hint: nil, url: nil) }

    /// `hint` comes from Select mode; nil means auto-detect. `target` is the page to scan when it
    /// isn't the typed URL (Select mode lets you browse into another page first).
    private func runScan(hint: SiteHint?, url target: URL?) {
        pickedHint = hint
        guard let url = target ?? normalizedURL, !isScanning, !isSaving else { return }
        urlFocused = false
        errorText = nil
        scrape = nil
        sectionIndex = 0
        isScanning = true

        if siteFeeds.feeds.contains(where: { $0.siteURL.caseInsensitiveCompare(url.absoluteString) == .orderedSame }) {
            errorText = SiteFeedError.duplicate.localizedDescription
            isScanning = false
            return
        }

        Task {
            do {
                let result = try await SiteFeedGenerator.shared.preview(url: url, hint: hint)
                scannedURL = url
                scrape = result
                feedName = SiteFeedGenerator.cleanTitle(result.pageTitle, fallback: url.host ?? url.absoluteString)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            } catch {
                errorText = error.localizedDescription
                UINotificationFeedbackGenerator().notificationOccurred(.error)
            }
            isScanning = false
        }
    }

    private func save() {
        guard let scrape = active, let url = scannedURL, !isSaving else { return }
        isSaving = true
        errorText = nil

        Task {
            do {
                let record = try SiteFeedGenerator.shared.create(siteURL: url, title: feedName, scrape: scrape)
                do {
                    // Subscribes the engine; it reads the XML we just wrote (served from disk).
                    try await RSSFeedEngine.shared.addFeed(SiteFeedGenerator.feedURL(for: record).absoluteString)
                } catch {
                    SiteFeedStore.shared.remove(id: record.id)   // don't leave an orphan record
                    throw error
                }
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                onAdded?(record.title)
                dismiss()
            } catch {
                errorText = error.localizedDescription
                isSaving = false
            }
        }
    }
}
