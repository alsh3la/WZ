//
//  EdgeAdminView.swift
//  Grim
//
//  Edge Push → Admin Panel (sheet). Every key in the KV namespace, 100 per page with Load More,
//  search, total size, preview, copy / open, delete (with confirmation) and Export JSON
//  (kv-keys.json via the Files exporter). Lock forgets the token on this device.
//  Same card UI as the rest of Edge Push (EdgePushUI.swift).
//

import SwiftUI
import UniformTypeIdentifiers

struct EdgeAdminView: View {
    @ObservedObject var vm: EdgePushViewModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.menuTokens) private var tokens

    @State private var preview: EdgePreview?
    @State private var exportDoc: EdgeJSONDocument?
    @State private var exportResult: String?
    @State private var confirmLock = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    summary
                    keysCard
                }
                .padding(.horizontal, tokens.spacing.horizontalPadding)
                .padding(.top, 8)
                .padding(.bottom, 24)
                .animation(.snappy(duration: 0.3), value: vm.adminFiltered.map(\.name))
            }
            .scrollIndicators(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .refreshable { await vm.adminRefresh() }
            .searchable(text: $vm.adminSearchQuery, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: "Filter keys")
            .menuScreenBackground(image: nil)
            .navigationTitle("Admin")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button { Task { await vm.adminRefresh() } } label: {
                            Label("Refresh", systemImage: "arrow.clockwise")
                        }
                        Button { exportDoc = EdgeJSONDocument(text: vm.adminExportJSON()) } label: {
                            Label("Export JSON", systemImage: "square.and.arrow.down")
                        }
                        .disabled(vm.adminAllKeys.isEmpty)
                        Divider()
                        Button(role: .destructive) { confirmLock = true } label: {
                            Label("Lock Admin", systemImage: "lock")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("Admin options")
                }
            }
            .fileExporter(isPresented: Binding(get: { exportDoc != nil }, set: { if !$0 { exportDoc = nil } }),
                          document: exportDoc, contentType: .json, defaultFilename: "kv-keys") { result in
                switch result {
                case .success(let url): exportResult = "Saved \(url.lastPathComponent)."
                case .failure(let error): exportResult = error.localizedDescription
                }
            }
            .confirmationDialog("Lock Admin?", isPresented: $confirmLock, titleVisibility: .visible) {
                Button("Lock", role: .destructive) { vm.adminLock() }
            } message: {
                Text("The UPLOAD_TOKEN is removed from this device. A copy in keys.json stays on R2 and is used again when you unlock.")
            }
            .sheet(item: $preview) { p in EdgePreviewSheet(preview: p, url: vm.url(for: p.key)) }
            .task { await vm.adminRefresh() }
        }
        .tint(tokens.colors.accent)
        .preferredColorScheme(.dark)
    }

    // MARK: Summary

    private var summary: some View {
        HStack(spacing: 8) {
            stat("Keys", "\(vm.adminAllKeys.count)\(vm.adminHasMore ? "+" : "")")
            stat("Size", vm.fmt(vm.adminTotalBytes))
            stat("Shown", "\(vm.adminFiltered.count)")
        }
    }

    private func stat(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title.uppercased())
                .font(.system(size: 9, weight: .semibold)).tracking(0.6)
                .foregroundColor(tokens.colors.textEyebrow)
            Text(value)
                .font(.system(.title3, design: .monospaced).weight(.semibold))
                .foregroundColor(tokens.colors.textPrimary)
                .lineLimit(1).minimumScaleFactor(0.6)
                .contentTransition(.numericText())
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(tokens.colors.groupBackground))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(tokens.colors.divider, lineWidth: 0.5))
    }

    // MARK: Keys

    private var keysCard: some View {
        EdgeCard("All Keys", icon: "tray.2", tint: tokens.colors.accents.amber,
                 subtitle: vm.adminIsLoading ? "Loading…" : (vm.adminHasMore ? "More on the worker" : "Complete list"),
                 trailing: {
                     EdgeIconButton(icon: "arrow.clockwise", label: "Refresh", loading: vm.adminIsLoading) {
                         Task { await vm.adminRefresh() }
                     }
                 }) {
            if let err = vm.adminError {
                EdgeStatusRow(icon: "exclamationmark.triangle.fill", color: tokens.colors.destructive, text: err)
            }
            if let msg = exportResult {
                EdgeStatusRow(icon: "checkmark.circle.fill", color: tokens.colors.accents.teal.foreground, text: msg)
            }

            if vm.adminIsLoading && vm.adminAllKeys.isEmpty {
                VStack(spacing: 6) {
                    ForEach(0..<5, id: \.self) { _ in
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(tokens.colors.divider.opacity(0.5))
                            .frame(height: 50)
                    }
                }
            } else if vm.adminFiltered.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: vm.adminSearchQuery.isEmpty ? "tray" : "magnifyingglass")
                        .font(.system(size: 24, weight: .light))
                        .foregroundColor(tokens.colors.textSecondary)
                    Text(vm.adminSearchQuery.isEmpty ? "No keys stored yet" : "No keys match “\(vm.adminSearchQuery)”")
                        .font(tokens.typography.title).foregroundColor(tokens.colors.textPrimary)
                        .multilineTextAlignment(.center)
                    if !vm.adminSearchQuery.isEmpty && vm.adminHasMore {
                        EdgeCaption("Only loaded keys are searched. Load more to search further.")
                            .multilineTextAlignment(.center)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
            } else {
                LazyVStack(spacing: 6) {
                    ForEach(vm.adminFiltered) { key in
                        EdgeKeyRow(vm: vm, key: key, preview: $preview)
                            .transition(.opacity)
                    }
                }
            }

            if vm.adminHasMore {
                Button { Task { await vm.adminLoadMore() } } label: {
                    EdgeActionLabel(vm.adminIsLoadingMore ? "Loading…" : "Load More", icon: "arrow.down",
                                    kind: .secondary, busy: vm.adminIsLoadingMore)
                }
                .buttonStyle(GitHubPressStyle())
                .disabled(vm.adminIsLoadingMore)
            }

            if !vm.adminAllKeys.isEmpty {
                EdgeCaption("Tap a key to preview it. Long-press to copy its URL, open it or delete it.")
            }
        }
    }
}
