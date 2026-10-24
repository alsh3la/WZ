//
//  PhotoExportView.swift
//  Photo Export: screen matching the "Export Photos" mock — Backup Source
//  (album + estimated size), Advanced Options, Export.
//

import SwiftUI
import Photos

struct PhotoExportView: View {
    @StateObject private var viewModel = PhotoExportViewModel()
    @State private var showingAlbumPicker = false
    @State private var showingShareSheet = false
    @State private var showingHistory = false
    @State private var showingResetConfirm = false
    
    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                header

                sectionHeader("Backup Source")
                backupSourceCard

                sectionHeader("Advanced Options")
                advancedOptionsCard

                sectionHeader("Export")
                exportSection
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 40)
        }
        .background(Color.black.ignoresSafeArea())
        .navigationTitle("Export Photos")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showingHistory = true
                } label: {
                    Image(systemName: "clock.arrow.circlepath")
                }
            }
        }
        .onAppear { viewModel.onAppear() }
        .sheet(isPresented: $showingHistory) {
            ExportHistoryView()
        }
        .sheet(isPresented: $showingAlbumPicker) {
            AlbumPickerView(albums: viewModel.availableAlbums, selected: viewModel.selectedAlbum) { album in
                viewModel.selectAlbum(album)
                showingAlbumPicker = false
            }
        }
        .sheet(isPresented: $showingShareSheet) {
            if case .finished(let urls) = viewModel.state {
                ActivityShareSheet(items: urls)
            }
        }
        .onChange(of: viewModel.state) { newState in
            if case .finished = newState {
                showingShareSheet = true
            }
        }
    }

    // MARK: Header

    private var header: some View {
        ZStack {
            Circle()
                .fill(Color.blue.opacity(0.15))
                .frame(width: 96, height: 96)
            Image(systemName: "photo.on.rectangle.angled")
                .font(.system(size: 34, weight: .medium))
                .foregroundColor(.blue)
        }
        .padding(.top, 12)
    }

    // MARK: Backup Source

    private var backupSourceCard: some View {
        VStack(spacing: 0) {
            Button {
                showingAlbumPicker = true
            } label: {
                HStack {
                    Text("Album")
                        .foregroundColor(.white)
                    Spacer()
                    Text(viewModel.selectedAlbum.title)
                        .foregroundColor(.gray)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.gray.opacity(0.6))
                }
                .padding(16)
            }
            .buttonStyle(.plain)

            Divider().background(Color.white.opacity(0.08))

            estimateBox
                .padding(12)
        }
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color(red: 0.11, green: 0.11, blue: 0.12)))
    }

    private var estimateBox: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "ruler")
                    .foregroundColor(.gray)
                Text("Estimated Export Size")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.gray)
                Spacer()
                if case .estimating = viewModel.state {
                    ProgressView().tint(.blue)
                }
            }

            if let estimate = viewModel.estimate {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(estimate.formattedSize)
                        .font(.system(size: 24, weight: .bold))
                        .foregroundColor(.white)
                    if estimate.isApproximate {
                        Text("approx")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundColor(.blue)
                    }
                }
                Text("total · \(estimate.itemCount.formatted()) items")
                    .font(.system(size: 13))
                    .foregroundColor(.gray)
                
                if let summary = estimate.incrementalSummary {
                                        Text(summary)
                                            .font(.system(size: 12))
                                            .foregroundColor(.blue)
                                    }
                Capsule()
                    .fill(LinearGradient(colors: [.blue, .purple], startPoint: .leading, endPoint: .trailing))
                    .frame(height: 4)
                    .opacity(0.9)
            } else {
                Text("Calculating…")
                    .font(.system(size: 13))
                    .foregroundColor(.gray)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.blue.opacity(0.3), lineWidth: 1))
    }

    // MARK: - Advanced Options

        private var advancedOptionsCard: some View {
            VStack(alignment: .leading, spacing: 20) {
                optionRow(title: "Media type", icon: "slider.horizontal.3") {
                    HStack(spacing: 8) {
                        ForEach(PhotoExportMediaType.allCases) { type in
                            segmentPill(
                                title: type.title,
                                icon: type.systemImage,
                                isSelected: viewModel.settings.mediaType == type
                            ) {
                                viewModel.settings.mediaType = type
                                viewModel.settingsDidChange()
                            }
                        }
                    }
                }
                
                Divider().background(Color.white.opacity(0.08))
                
                toggleRow(
                    icon: "icloud.slash",
                    title: "Skip iCloud-only media",
                    subtitle: "Export only items already on this device",
                    isOn: Binding(
                        get: { viewModel.settings.skipICloudOnlyMedia },
                        set: {
                            viewModel.settings.skipICloudOnlyMedia = $0
                            viewModel.settingsDidChange()
                        }
                    )
                )
                
                Divider().background(Color.white.opacity(0.08))
                
                toggleRow(
                    icon: "arrow.triangle.2.circlepath",
                    title: "Incremental backup",
                    subtitle: {
                        if let last = viewModel.activeManifest?.lastBackupDate {
                            return "Export only new or edited items since \(last.formatted(date: .abbreviated, time: .shortened))"
                        }
                        return "No earlier backup of this album yet; this run will be a full export"
                    }(),
                    isOn: Binding(
                        get: { viewModel.settings.incremental },
                        set: {
                            viewModel.settings.incremental = $0
                            viewModel.settingsDidChange()
                        }
                    )
                )
                
                if viewModel.activeManifest != nil {
                    Button(role: .destructive) {
                        showingResetConfirm = true
                    } label: {
                        Text("Reset backup history…")
                            .font(.system(size: 13, weight: .medium))
                    }
                    .buttonStyle(.plain)
                    .foregroundColor(.red)
                }
                
                Divider().background(Color.white.opacity(0.08))
                
                toggleRow(
                    icon: "sun.max",
                    title: "Keep screen awake",
                    subtitle: "Prevents sleep during long exports",
                    isOn: $viewModel.settings.keepScreenAwake
                )
                
                Divider().background(Color.white.opacity(0.08))
                
                optionRow(title: "Export as parts", icon: "square.split.2x1") {
                    HStack(spacing: 8) {
                        ForEach(PhotoExportParts.allCases) { part in
                            segmentPill(
                                title: part.title,
                                icon: nil,
                                isSelected: viewModel.settings.parts == part
                            ) {
                                viewModel.settings.parts = part
                            }
                        }
                    }
                }
            
        

                Text(viewModel.settings.parts.footerDescription)
                    .font(.system(size: 12))
                    .foregroundColor(.gray)
            }
            .padding(16)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color(red: 0.11, green: 0.11, blue: 0.12)))
        }

    private func optionRow<Content: View>(title: String, icon: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: icon).foregroundColor(.gray)
                Text(title).font(.system(size: 15, weight: .semibold)).foregroundColor(.white)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                content()
            }
        }
    }

    private func toggleRow(icon: String, title: String, subtitle: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).foregroundColor(.gray).frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 15, weight: .medium)).foregroundColor(.white)
                Text(subtitle).font(.system(size: 12)).foregroundColor(.gray)
            }
            Spacer()
            Toggle("", isOn: isOn)
                .labelsHidden()
                .tint(.blue)
        }
    }

    private func segmentPill(title: String, icon: String?, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let icon { Image(systemName: icon) }
                Text(title)
            }
            .font(.system(size: 14, weight: .semibold))
            .foregroundColor(isSelected ? .white : .gray)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Capsule().fill(isSelected ? Color.blue : Color.white.opacity(0.06)))
        }
        .buttonStyle(.plain)
    }

    // MARK: Export Section

    @ViewBuilder
    private var exportSection: some View {
        switch viewModel.state {
        case .exporting(let progress):
            VStack(spacing: 10) {
                ProgressView(value: progress.fractionComplete)
                    .tint(.blue)
                Text("\(progress.completedItems) of \(progress.totalItems) items exported")
                    .font(.system(size: 13))
                    .foregroundColor(.gray)
                if progress.skippedItems > 0 {
                    Text("\(progress.skippedItems) skipped (iCloud-only or unreadable)")
                        .font(.system(size: 12))
                        .foregroundColor(.orange)
                }
                Button(role: .destructive) {
                    viewModel.cancelExport()
                } label: {
                    Text("Cancel Export")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                }
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.red.opacity(0.15)))
                .foregroundColor(.red)
            }

        case .failed(let message):
            VStack(spacing: 10) {
                Text(message)
                    .font(.system(size: 13))
                    .foregroundColor(.red)
                startButton
            }

        case .cancelled:
            VStack(spacing: 10) {
                Text("Export cancelled.")
                    .font(.system(size: 13))
                    .foregroundColor(.gray)
                startButton
            }

        case .finished(let urls):
            VStack(spacing: 10) {
                Text("Exported \(urls.count) file\(urls.count == 1 ? "" : "s").")
                    .font(.system(size: 13))
                    .foregroundColor(.green)
                if let skipped = viewModel.lastProgress?.skippedItems, skipped > 0 {
                    Text("\(skipped) item\(skipped == 1 ? "" : "s") skipped (iCloud-only or unreadable)")
                        .font(.system(size: 12))
                        .foregroundColor(.orange)
                }
                Button {
                    showingShareSheet = true
                } label: {
                    Text("Share Export")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                }
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.blue))
                .foregroundColor(.white)
            }

        default:
            startButton
        }
    }

    private var startButton: some View {
        Button {
            viewModel.startExport()
        } label: {
            HStack {
                Image(systemName: "square.and.arrow.down")
                Text("Start Backup")
            }
            .font(.system(size: 16, weight: .semibold))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
        }
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.blue))
        .foregroundColor(.white)
        .disabled(!canStart)
    }

    private var canStart: Bool {
        if case .ready(let estimate) = viewModel.state {
            return estimate.itemCount > 0
        }
        return false
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title.uppercased())
            .font(.system(size: 12, weight: .semibold))
            .foregroundColor(.gray.opacity(0.7))
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
