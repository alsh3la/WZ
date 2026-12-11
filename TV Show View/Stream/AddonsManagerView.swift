//
//  AddonsManagerView.swift
//  Grim
//
//  Created by rs on 22/10/2026.
//


//
//  AddonsManagerView.swift
//  Grim
//
//  Add-ons / Plugins screen: tabbed, card per item, per-item Refresh / Configure / Copy Link / Remove.
//  Configuration pages open in-app (AddonConfigureSheet) and the configured link is installed directly.
//

import SwiftUI
import UIKit

struct AddonsManagerView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(StreamingHub.self) private var hub
    @Environment(\.openURL) private var openURL
    @State private var model = AddonsModel()
    @State private var tab: Tab = .addons
    @State private var urlText = ""
    @State private var pluginText = ""
    @State private var removeTarget: AddonInfo?
    @State private var expandedPlugin: URL?
    @State private var copied: URL?
    @AppStorage(AddonMixing.key) private var mixStreams = true

    private enum Tab { case addons, plugins }

    var body: some View {
        BSScreen(
            eyebrow: "STREAMING · ADD-ONS",
            title: "Add-ons",
            backLabel: "Done",
            backSymbol: "chevron.down",
            onBack: { dismiss() }
        ) {
            tabChips
            switch tab {
            case .addons: addonsTab
            case .plugins: pluginsTab
            }
        }
        .task { await model.load() }
        .refreshable { await model.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: .streamAddonsImported)) { _ in
            Task { await model.load() }
        }
        .onDisappear {
            if model.didChange || model.needsCatalogReload { hub.catalogVersion += 1 }
            if model.didChange { NotificationCenter.default.post(name: .streamSyncDirty, object: nil) }
        }
        .sheet(item: $model.configureTarget) { target in
            AddonConfigureSheet(pageURL: target.page, title: target.title) { link in
                Task {
                    let ok = await model.installConfigured(link, replacing: target.replacing)
                    if ok, target.replacing == nil { urlText = "" }
                }
            }
        }
        .confirmationDialog(
            "Remove \"\(removeTarget?.name ?? "add-on")\"?",
            isPresented: Binding(get: { removeTarget != nil }, set: { if !$0 { removeTarget = nil } }),
            titleVisibility: .visible
        ) {
            Button("Remove", role: .destructive) {
                if let target = removeTarget {
                    let plugin = tab == .plugins
                    Task { if plugin { await model.removePlugin(target) } else { await model.remove(target) } }
                }
            }
            Button("Cancel", role: .cancel) {}
        }
        .preferredColorScheme(.dark)
    }

    // MARK: Tabs

    private var tabChips: some View {
        HStack(spacing: 8) {
            ChipButton(title: model.addons.isEmpty ? "Add-ons" : "Add-ons · \(model.addons.count)", isSelected: tab == .addons) {
                withAnimation(.easeInOut(duration: 0.2)) { tab = .addons }
            }
            ChipButton(title: model.plugins.isEmpty ? "Plugins" : "Plugins · \(model.plugins.count)", isSelected: tab == .plugins) {
                withAnimation(.easeInOut(duration: 0.2)) { tab = .plugins }
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: Add-ons tab

    @ViewBuilder private var addonsTab: some View {
        installBar(
            text: $urlText,
            placeholder: "Paste add-on link (manifest.json)",
            busy: model.isInstalling,
            error: model.errorMessage
        ) { Task { if await model.install(urlText) { urlText = "" } } }

        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Mix add-ons with the same IMDb id")
                    .font(.system(size: 14, weight: .semibold)).foregroundColor(.white)
                Spacer()
                Toggle("", isOn: $mixStreams).labelsHidden().tint(BS.toggleTint)
            }
            Text(mixStreams ? "On: every add-on is asked for streams of a title."
                            : "Off: a title only uses streams from the add-on you opened it from (plus its Linked Source).")
                .font(.system(size: 12)).foregroundColor(BS.tertiary)
        }
        .padding(12)
        .background(BS.cardFill)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(BS.cardStroke, lineWidth: 1))

        if let url = model.configureURL {
            HStack(spacing: 16) {
                Button { model.presentPendingConfigure() } label: {
                    Label("Configure in Grim", systemImage: "slider.horizontal.3")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(BS.link)
                }
                .buttonStyle(.plain)
                Button { openURL(url) } label: {
                    Label("Open in Safari", systemImage: "safari")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(BS.tertiary)
                }
                .buttonStyle(.plain)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 4)
        }

        if model.isLoading {
            ProgressView().tint(.white).frame(maxWidth: .infinity).padding(.top, 20)
        } else if model.addons.isEmpty {
            BSEmpty(symbol: "puzzlepiece.extension.fill", text: "No add-ons installed")
        } else {
            sectionHeader("Installed", trailing: {
                Button { Task { await model.refresh() } } label: {
                    HStack(spacing: 6) {
                        if model.isRefreshing { ProgressView().tint(BS.link).scaleEffect(0.7) }
                        else { Image(systemName: "arrow.clockwise") }
                        Text(model.isRefreshing ? "Refreshing…" : "Refresh All")
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(BS.link)
                }
                .buttonStyle(.plain)
                .disabled(model.isRefreshing)
            })
            if let status = model.statusMessage {
                Text(status).font(.system(size: 12)).foregroundColor(BS.tertiary).padding(.horizontal, 4)
            }
            VStack(spacing: 12) {
                ForEach(model.addons, id: \.manifestURL) { card($0, isPlugin: false) }
            }
        }
    }

    // MARK: Plugins tab

    @ViewBuilder private var pluginsTab: some View {
        installBar(
            text: $pluginText,
            placeholder: "Paste plugin repo link",
            busy: model.isInstallingPlugin,
            error: model.pluginError
        ) { Task { if await model.installPlugin(pluginText) { pluginText = "" } } }

        Text("Provider repos stay out of Discover and auto-play. Load them in the player: Options › Sources › Plugins. Needs your TMDB key.")
            .font(.system(size: 12))
            .foregroundColor(BS.tertiary)
            .padding(.horizontal, 4)

        if model.plugins.isEmpty {
            BSEmpty(symbol: "shippingbox.fill", text: "No plugins installed")
        } else {
            sectionHeader("Repositories", trailing: { EmptyView() })
            VStack(spacing: 12) {
                ForEach(model.plugins, id: \.manifestURL) { card($0, isPlugin: true) }
            }
        }
    }

    // MARK: Install bar

    private func installBar(text: Binding<String>, placeholder: String, busy: Bool, error: String?,
                            install: @escaping () -> Void) -> some View {
        let empty = text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: "link").foregroundColor(BS.tertiary)
                TextField("", text: text, prompt: Text(placeholder).foregroundColor(BS.tertiary))
                    .font(.system(size: 14, design: .monospaced))
                    .foregroundColor(.white)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    .submitLabel(.done)
                    .onSubmit { if !empty && !busy { install() } }
                if empty {
                    Button {
                        if let clip = UIPasteboard.general.string { text.wrappedValue = clip }
                    } label: {
                        Image(systemName: "doc.on.clipboard").foregroundColor(BS.link)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Paste from clipboard")
                } else {
                    Button { text.wrappedValue = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundColor(BS.tertiary)
                    }
                    .buttonStyle(.plain)
                }
                Button(action: install) {
                    Group {
                        if busy { ProgressView().tint(.black) } else { Text("Install") }
                    }
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(.black)
                    .frame(minWidth: 52)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Capsule().fill(empty || busy ? Color.white.opacity(0.35) : Color.white))
                }
                .buttonStyle(.plain)
                .disabled(empty || busy)
            }
            .padding(.leading, 14)
            .padding(.trailing, 8)
            .padding(.vertical, 8)
            .background(BS.cardFill)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(BS.cardStroke, lineWidth: 1))

            if let error {
                Text(error).font(.system(size: 13)).foregroundColor(BS.red).padding(.horizontal, 4)
            }
        }
    }

    private func sectionHeader<T: View>(_ title: String, @ViewBuilder trailing: () -> T) -> some View {
        HStack {
            Text(title.uppercased())
                .font(.system(size: 11, weight: .semibold))
                .tracking(1.2)
                .foregroundColor(BS.tertiary)
            Spacer()
            trailing()
        }
        .padding(.horizontal, 4)
    }

    // MARK: Card

    private func card(_ item: AddonInfo, isPlugin: Bool) -> some View {
        let busy = model.refreshing.contains(item.manifestURL)
        let expanded = isPlugin && expandedPlugin == item.manifestURL
        let note = model.notes[item.manifestURL]

        return VStack(alignment: .leading, spacing: 12) {
            // Header
            HStack(spacing: 12) {
                logo(item, isPlugin: isPlugin)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Circle().fill(statusColor(item)).frame(width: 7, height: 7)
                        Text(item.name)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(.white)
                            .lineLimit(1)
                        if let v = item.version { pill("v\(v)", highlighted: false) }
                    }
                    Text(headline(item, isPlugin: isPlugin))
                        .font(.system(size: 12))
                        .foregroundColor(item.isLoaded ? BS.secondary : .orange)
                        .lineLimit(2)
                }
                Spacer(minLength: 8)
                if isPlugin {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(BS.tertiary)
                        .rotationEffect(.degrees(expanded ? 180 : 0))
                }
                Toggle("", isOn: Binding(
                    get: { item.enabled },
                    set: { on in
                        Task { if isPlugin { await model.setPluginEnabled(item, on) } else { await model.setEnabled(item, on) } }
                    }
                ))
                .labelsHidden()
                .tint(BS.toggleTint)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                guard isPlugin else { return }
                withAnimation(.easeInOut(duration: 0.2)) { expandedPlugin = expanded ? nil : item.manifestURL }
            }
            .opacity(item.enabled ? 1 : 0.55)

            // Tags
            if !isPlugin, item.isLoaded {
                let tags = Array(NSOrderedSet(array: item.types + item.resources)) as? [String] ?? []
                if !tags.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) { ForEach(tags, id: \.self) { pill($0.capitalized, highlighted: false) } }
                    }
                }
            }

            // Plugin providers
            if expanded {
                VStack(spacing: 0) {
                    ForEach(model.pluginScrapers[item.manifestURL] ?? []) { info in
                        BSDivider()
                        providerRow(info)
                    }
                }
            }

            // Actions: full labels when they fit; otherwise icons only (Configure + Copy + arrows don't fit on narrow phones).
            ViewThatFits(in: .horizontal) {
                actionsRow(item, isPlugin: isPlugin, busy: busy, note: note, compact: false)
                actionsRow(item, isPlugin: isPlugin, busy: busy, note: note, compact: true)
            }
            .animation(.easeInOut(duration: 0.2), value: note)
        }
        .padding(14)
        .background(BS.cardFill)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(BS.cardStroke, lineWidth: 1))
        .contextMenu {
            Button { copyLink(item, stremio: false) } label: { Label("Copy Link", systemImage: "doc.on.doc") }
            Button { Task { await model.refreshOne(item, isPlugin: isPlugin) } } label: { Label("Refresh", systemImage: "arrow.clockwise") }
            if !isPlugin, item.configurable {
                Button { model.configure(item) } label: { Label("Configure", systemImage: "slider.horizontal.3") }
            }
            Button(role: .destructive) { removeTarget = item } label: { Label("Remove", systemImage: "trash") }
        }
    }

    @ViewBuilder
    private func actionsRow(_ item: AddonInfo, isPlugin: Bool, busy: Bool, note: String?, compact: Bool) -> some View {
        HStack(spacing: 8) {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                Task { await model.refreshOne(item, isPlugin: isPlugin) }
            } label: {
                actionLabel(compact ? "" : (busy ? "Refreshing…" : "Refresh"), symbol: "arrow.clockwise", busy: busy)
            }
            .buttonStyle(.plain)
            .disabled(busy)
            .accessibilityLabel("Refresh")

            if !isPlugin, item.configurable {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    model.configure(item)
                } label: {
                    actionLabel(compact ? "" : "Configure", symbol: "slider.horizontal.3")
                }
                .buttonStyle(.plain)
                .disabled(busy)
                .accessibilityLabel("Configure")
            }

            Menu {
                Button { copyLink(item, stremio: false) } label: { Label("Copy https:// Link", systemImage: "link") }
                if !isPlugin {
                    Button { copyLink(item, stremio: true) } label: { Label("Copy stremio:// Link", systemImage: "arrow.up.forward.app") }
                }
            } label: {
                actionLabel(compact ? "" : (copied == item.manifestURL ? "Copied" : "Copy Link"),
                            symbol: copied == item.manifestURL ? "checkmark" : "doc.on.doc",
                            tint: copied == item.manifestURL ? .green : BS.secondary)
            } primaryAction: {
                copyLink(item, stremio: false)
            }
            .accessibilityLabel("Copy Link")

            if !isPlugin, let idx = model.addons.firstIndex(where: { $0.manifestURL == item.manifestURL }) {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    Task { await model.move(item, by: -1) }
                } label: { actionLabel("", symbol: "arrow.up") }
                    .buttonStyle(.plain).disabled(idx == 0).opacity(idx == 0 ? 0.35 : 1)
                    .accessibilityLabel("Move up")
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    Task { await model.move(item, by: 1) }
                } label: { actionLabel("", symbol: "arrow.down") }
                    .buttonStyle(.plain).disabled(idx == model.addons.count - 1).opacity(idx == model.addons.count - 1 ? 0.35 : 1)
                    .accessibilityLabel("Move down")
            }

            Spacer(minLength: 0)

            if let note {
                Text(note)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(note.hasPrefix("Couldn't") ? .orange : BS.link)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(-1)   // the note gives way first, never the buttons
                    .transition(.opacity)
            }

            Button { removeTarget = item } label: {
                Image(systemName: "trash")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(BS.red)
                    .frame(width: 34, height: 30)
                    .background(Capsule().fill(Color.white.opacity(0.06)))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove")
        }
    }

    // MARK: Pieces

    private func copyLink(_ item: AddonInfo, stremio: Bool) {
        var s = item.manifestURL.absoluteString
        if stremio, s.lowercased().hasPrefix("https://") { s = "stremio://" + String(s.dropFirst(8)) }
        UIPasteboard.general.string = s
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        let url = item.manifestURL
        withAnimation { copied = url }
        Task {
            try? await Task.sleep(for: .seconds(1.6))
            if copied == url { withAnimation { copied = nil } }
        }
    }

    private func statusColor(_ item: AddonInfo) -> Color {
        guard item.isLoaded else { return .red }
        switch item.status {
        case .unreachable: return .red
        case .slow: return .yellow
        case .ok, .unknown: return .green
        }
    }

    private func headline(_ item: AddonInfo, isPlugin: Bool) -> String {
        guard item.isLoaded else { return "Couldn't load. Check the link or your connection." }
        if let u = model.updates[item.manifestURL], !isPlugin { return "Updated \(u.text)" }
        if let d = item.description, !d.isEmpty { return d }
        return item.manifestURL.host ?? ""
    }

    private func actionLabel(_ title: String, symbol: String, busy: Bool = false, tint: Color = BS.secondary) -> some View {
        HStack(spacing: 6) {
            if busy { ProgressView().tint(tint).scaleEffect(0.65) }
            else { Image(systemName: symbol).font(.system(size: 12, weight: .semibold)) }
            if !title.isEmpty {
                Text(title)
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .lineLimit(1)
                    .fixedSize()   // never wrap a label onto several lines
            }
        }
        .foregroundColor(tint)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Capsule().fill(Color.white.opacity(0.06)))
    }

    private func pill(_ text: String, highlighted: Bool) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .bold, design: .rounded))
            .foregroundColor(highlighted ? .black : BS.secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Capsule().fill(highlighted ? AnyShapeStyle(BS.link) : AnyShapeStyle(Color.white.opacity(0.08))))
            .lineLimit(1)
    }

    private func providerRow(_ info: PluginScraperInfo) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(info.scraper.name)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(info.supported ? .white : BS.tertiary)
                    .lineLimit(1)
                Text(info.supported ? (info.scraper.description ?? "") : "Not available on iOS")
                    .font(.system(size: 11))
                    .foregroundColor(BS.tertiary)
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            Toggle("", isOn: Binding(
                get: { info.enabled && info.supported },
                set: { on in Task { await model.setProvider(info, on) } }
            ))
            .labelsHidden()
            .tint(BS.toggleTint)
            .disabled(!info.supported)
        }
        .padding(.vertical, 8)
    }

    private func logo(_ item: AddonInfo, isPlugin: Bool) -> some View {
        Group {
            if isPlugin && item.logo == nil {
                Image(systemName: "shippingbox.fill")
                    .font(.system(size: 18))
                    .foregroundColor(BS.secondary)
                    .frame(width: 46, height: 46)
                    .background(Color.white.opacity(0.06))
            } else {
                PosterImage(url: item.logo, title: item.name).frame(width: 46, height: 46)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}
