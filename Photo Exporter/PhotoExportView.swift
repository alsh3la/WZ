//
//  PhotoExportView.swift
//  Grim
//
//  Photo Export: the main screen.
//
//  Layout, top to bottom:
//  - Hero: a fanned stack of the album's newest photos, the album name, and
//    big live numbers (size, items, free space).
//  - Two large mode tiles: Everything / New & Edited.
//  - While exporting, the hero becomes a live ring with the photo being
//    written in the middle, speed, time left, and a chip per part.
//  - Options as a grid of glowing tiles, then the split card.
//  - A pinned glass action bar: Start, Stop, or the rolling-part decision.
//  Haptics mark selection changes, start, each finished part, and the result.
//

import Photos
import SwiftUI

struct PhotoExportView: View {
    @StateObject private var viewModel = PhotoExportViewModel()
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL

    @State private var showingAlbumPicker = false
    @State private var showingHistory = false
    @State private var showingResetConfirm = false
    @State private var showingCancelConfirm = false
    @State private var showingDiscardConfirm = false
    @State private var shareItem: ShareItem?
    @State private var autoSharedPart: Int?

    private let optionColumns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]

    var body: some View {
        ZStack {
            GrimBackground(intensity: viewModel.isExporting ? 1.4 : 1)

            ScrollView {
                VStack(spacing: 22) {
                    if viewModel.access == .denied || viewModel.access == .limited {
                        accessBanner
                    }

                    if let result = viewModel.result {
                        resultCard(result)
                            .transition(.asymmetric(insertion: .scale(scale: 0.92).combined(with: .opacity), removal: .opacity))
                    }

                    if let progress = viewModel.state.progress {
                        liveExportCard(progress)
                            .transition(.scale(scale: 0.95).combined(with: .opacity))
                    } else {
                        heroCard
                            .transition(.scale(scale: 0.95).combined(with: .opacity))
                    }

                    modeSection
                    optionsSection
                }
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .padding(.bottom, 28)
                .animation(.spring(response: 0.5, dampingFraction: 0.85), value: viewModel.isExporting)
                .animation(.spring(response: 0.5, dampingFraction: 0.85), value: viewModel.result)
            }
            .scrollIndicators(.hidden)
        }
        .safeAreaInset(edge: .bottom) { actionBar }
        .navigationTitle("Export")
        .navigationBarTitleDisplayMode(.large)
        .toolbarBackground(.hidden, for: .navigationBar)
        .preferredColorScheme(.dark)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showingHistory = true
                } label: {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(Circle().fill(PhotoExportTheme.surfaceRaised))
                        .overlay(Circle().strokeBorder(.white.opacity(0.15), lineWidth: 1))
                }
                .accessibilityLabel("Export History")
            }
        }
        .onAppear { viewModel.onAppear() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { viewModel.sceneDidBecomeActive() }
        }
        .onChange(of: viewModel.result) { _, newResult in
            autoSharedPart = nil
            // Offer to share as soon as a split-mode run finishes. Rolling
            // runs already shared their parts one by one.
            if let newResult, newResult.outcome == .finished, !newResult.urls.isEmpty,
               newResult.partsShared == 0, newResult.partsDeleted == 0 {
                shareItem = ShareItem(urls: newResult.urls)
            }
        }
        .onChange(of: viewModel.state) { _, newState in
            // Rolling parts: open the share sheet once per finished part.
            if case .awaitingPartDecision(_, let part) = newState,
               !part.wasShared, autoSharedPart != part.index {
                autoSharedPart = part.index
                shareItem = ShareItem(urls: [part.url], partIndex: part.index)
            }
        }
        // Haptics
        .sensoryFeedback(.selection, trigger: viewModel.settings)
        .sensoryFeedback(.selection, trigger: viewModel.selectedAlbum.id)
        .sensoryFeedback(trigger: viewModel.isExporting) { old, new in
            new && !old ? .impact(weight: .heavy, intensity: 0.9) : nil
        }
        .sensoryFeedback(.impact(flexibility: .soft), trigger: viewModel.completedParts.count)
        .sensoryFeedback(trigger: viewModel.result) { _, new in
            guard let new else { return nil }
            switch new.outcome {
            case .finished: return new.partsFailedVerification > 0 ? .warning : .success
            case .cancelled: return .warning
            case .failed: return .error
            }
        }
        // Sheets and dialogs
        .sheet(isPresented: $showingHistory) {
            ExportHistoryView()
        }
        .sheet(isPresented: $showingAlbumPicker) {
            AlbumPickerView(albums: viewModel.availableAlbums, selected: viewModel.selectedAlbum) { album in
                viewModel.selectAlbum(album)
                showingAlbumPicker = false
            }
        }
        .sheet(item: $shareItem) { item in
            ActivityShareSheet(items: item.urls) { completed in
                if item.partIndex != nil { viewModel.partShareCompleted(completed) }
            }
            .presentationDetents([.medium, .large])
        }
        .confirmationDialog("Delete this part without sharing?", isPresented: $showingDiscardConfirm, titleVisibility: .visible) {
            Button("Delete & Continue", role: .destructive) { viewModel.resolvePart(.discardAndContinue) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Its photos won't count as backed up, so New & Edited will export them again later.")
        }
        .confirmationDialog("Reset backup history?", isPresented: $showingResetConfirm, titleVisibility: .visible) {
            Button("Reset", role: .destructive) { viewModel.resetBackupHistory() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Grim will forget what it has backed up from \(viewModel.selectedAlbum.title). The next New & Edited backup will export everything again. Your ZIP files aren't deleted.")
        }
        .confirmationDialog("Stop this export?", isPresented: $showingCancelConfirm, titleVisibility: .visible) {
            Button("Stop Export", role: .destructive) { viewModel.cancelExport() }
            Button("Keep Exporting", role: .cancel) {}
        } message: {
            Text("Items exported so far are kept. Run New & Edited later to continue.")
        }
    }

    // MARK: - Access banner

    private var accessBanner: some View {
        let denied = viewModel.access == .denied
        return HStack(alignment: .top, spacing: 14) {
            Image(systemName: denied ? "lock.fill" : "photo.badge.exclamationmark.fill")
                .font(.title2)
                .foregroundStyle(PhotoExportTheme.warning)
                .symbolEffect(.pulse, options: .repeating)
            VStack(alignment: .leading, spacing: 6) {
                Text(denied ? "Grim can't see your photos" : "Grim can only see some photos")
                    .font(.headline)
                    .foregroundStyle(.white)
                Text(denied
                     ? "Allow access in Settings to back up your library."
                     : "Only the photos you selected will be backed up, and deleted photos can't be detected.")
                    .font(.footnote)
                    .foregroundStyle(PhotoExportTheme.secondaryText)
                Button {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                } label: {
                    Label("Open Settings", systemImage: "arrow.up.forward.app")
                        .font(.footnote.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Capsule().fill(PhotoExportTheme.warning.opacity(0.2)))
                        .foregroundStyle(PhotoExportTheme.warning)
                }
                .padding(.top, 2)
            }
            Spacer(minLength: 0)
        }
        .padding(18)
        .glassCard(tint: PhotoExportTheme.warning)
    }

    // MARK: - Hero

    private var heroCard: some View {
        VStack(spacing: 18) {
            PhotoFan(assets: viewModel.previewAssets, side: 96)
                .padding(.top, 12)

            Button {
                showingAlbumPicker = true
            } label: {
                VStack(spacing: 4) {
                    HStack(spacing: 6) {
                        Text(viewModel.selectedAlbum.title)
                            .font(.system(.title2, design: .rounded).weight(.bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Image(systemName: "chevron.down.circle.fill")
                            .font(.title3)
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(PhotoExportTheme.azure)
                    }
                    if let count = viewModel.selectedAlbum.itemCount {
                        Text("\(count.formatted()) items in album · tap to change")
                            .font(.caption)
                            .foregroundStyle(PhotoExportTheme.secondaryText)
                    }
                }
            }
            .buttonStyle(.plain)
            .disabled(viewModel.isExporting)
            .accessibilityLabel("Album, \(viewModel.selectedAlbum.title). Change album")

            statsRow

            if let summary = viewModel.estimate?.incrementalSummary {
                Text(summary)
                    .font(.caption.weight(.medium))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(PhotoExportTheme.teal)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Capsule().fill(PhotoExportTheme.teal.opacity(0.12)))
            }

            if let estimate = viewModel.estimate, let free = viewModel.freeSpaceBytes, estimate.itemCount > 0 {
                storageMeter(needed: estimate.requiredFreeBytes(for: viewModel.settings), free: free)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity)
        .glassCard()
    }

    private var statsRow: some View {
        let estimate = viewModel.estimate
        let isCounting: Bool = {
            switch viewModel.state {
            case .estimating, .idle: return true
            default: return false
            }
        }()
        return HStack(spacing: 0) {
            statColumn(
                value: estimate.map { $0.isApproximate ? "≈\($0.formattedSize)" : $0.formattedSize } ?? "—",
                label: "to export",
                gradient: true
            )
            Divider().frame(height: 36).overlay(PhotoExportTheme.separator)
            statColumn(value: estimate.map { $0.itemCount.formatted() } ?? "—", label: "items")
            Divider().frame(height: 36).overlay(PhotoExportTheme.separator)
            statColumn(value: viewModel.freeSpaceBytes?.formattedFileSize ?? "—", label: "free on iPhone")
        }
        .overlay(alignment: .topTrailing) {
            if isCounting && viewModel.access != .denied {
                ProgressView().controlSize(.small).tint(PhotoExportTheme.azure).offset(x: 4, y: -10)
            }
        }
        .redacted(reason: estimate == nil && isCounting ? .placeholder : [])
    }

    private func statColumn(value: String, label: String, gradient: Bool = false) -> some View {
        VStack(spacing: 3) {
            Text(value)
                .font(.system(size: gradient ? 24 : 20, weight: .bold, design: .rounded))
                .foregroundStyle(gradient ? AnyShapeStyle(PhotoExportTheme.brandGradient) : AnyShapeStyle(PhotoExportTheme.primaryText))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .contentTransition(.numericText())
            Text(label)
                .font(.caption2.weight(.medium))
                .foregroundStyle(PhotoExportTheme.tertiaryText)
        }
        .frame(maxWidth: .infinity)
        .animation(.snappy, value: value)
    }

    private func storageMeter(needed: Int64, free: Int64) -> some View {
        let fits = free >= needed
        let fraction = free > 0 ? min(Double(needed) / Double(free), 1) : 1
        return VStack(alignment: .leading, spacing: 6) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.08))
                    Capsule()
                        .fill(fits ? AnyShapeStyle(PhotoExportTheme.brandGradient) : AnyShapeStyle(PhotoExportTheme.danger))
                        .frame(width: max(geo.size.width * fraction, 6))
                        .glow(fits ? PhotoExportTheme.violet : PhotoExportTheme.danger, radius: 6)
                }
            }
            .frame(height: 8)
            .animation(.spring(response: 0.6, dampingFraction: 0.8), value: fraction)

            HStack {
                Image(systemName: fits ? "internaldrive" : "exclamationmark.triangle.fill")
                Text(fits
                     ? "Uses about \(needed.formattedFileSize) of \(free.formattedFileSize) free\(viewModel.settings.rollingParts ? " (one part at a time)" : "")"
                     : "Not enough space. Try \"Share each part as it finishes\" below.")
            }
            .font(.caption)
            .foregroundStyle(fits ? PhotoExportTheme.secondaryText : PhotoExportTheme.danger)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: - Mode

    private var modeSection: some View {
        VStack(spacing: 10) {
            ExportSectionHeader(title: "Backup type")
            HStack(spacing: 12) {
                modeTile(.full, icon: "square.stack.3d.up.fill", detail: "Every item, as a fresh backup set")
                modeTile(.incremental, icon: "sparkles", detail: "Only what's new or edited since last time")
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(modeCaption)
                    .font(.caption)
                    .foregroundStyle(PhotoExportTheme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if viewModel.activeManifest != nil {
                    Menu {
                        Button("Reset Backup History…", role: .destructive) { showingResetConfirm = true }
                    } label: {
                        Image(systemName: "ellipsis.circle.fill")
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(PhotoExportTheme.secondaryText)
                    }
                    .accessibilityLabel("Backup history options")
                }
            }
            .padding(.horizontal, 6)
        }
        .disabled(viewModel.isExporting)
        .opacity(viewModel.isExporting ? 0.45 : 1)
    }

    private func modeTile(_ mode: PhotoExportMode, icon: String, detail: String) -> some View {
        let isSelected = viewModel.settings.mode == mode
        return Button {
            withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { viewModel.settings.mode = mode }
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Image(systemName: icon)
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(isSelected ? AnyShapeStyle(.white) : AnyShapeStyle(PhotoExportTheme.secondaryText))
                        .symbolEffect(.bounce, value: isSelected)
                    Spacer()
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(isSelected ? AnyShapeStyle(PhotoExportTheme.brandGradient) : AnyShapeStyle(PhotoExportTheme.tertiaryText))
                        .contentTransition(.symbolEffect(.replace))
                }
                Text(mode.title)
                    .font(.headline)
                    .foregroundStyle(.white)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(PhotoExportTheme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
            .frame(maxWidth: .infinity, minHeight: 130, alignment: .topLeading)
            .glassCard(cornerRadius: 22, tint: isSelected ? PhotoExportTheme.violet : nil)
            .overlay {
                if isSelected {
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .strokeBorder(PhotoExportTheme.brandGradient, lineWidth: 2)
                        .glow(.white, radius: 8, opacity: 0.2)
                }
            }
            .scaleEffect(isSelected ? 1 : 0.97)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var modeCaption: String {
        let manifest = viewModel.activeManifest
        switch viewModel.settings.mode {
        case .full:
            if let manifest, let last = manifest.lastBackupDate {
                return "Starts a new backup set. Last backup \(last.formatted(.relative(presentation: .named)))."
            }
            return "Exports every item in the album."
        case .incremental:
            if let manifest, let last = manifest.lastBackupDate {
                return "Since \(last.formatted(date: .abbreviated, time: .shortened)) · \(manifest.backedUpCount.formatted()) already backed up."
            }
            return "No earlier backup of this album yet, so the first run exports everything."
        }
    }

    // MARK: - Options

    private var optionsSection: some View {
        VStack(spacing: 12) {
            ExportSectionHeader(title: "Options")

            PillSelector(
                options: PhotoExportMediaType.allCases,
                selection: $viewModel.settings.mediaType,
                title: { $0.title },
                icon: { $0.systemImage }
            )

            LazyVGrid(columns: optionColumns, spacing: 12) {
                OptionTile(
                    icon: "icloud.slash.fill",
                    title: "Skip iCloud-only",
                    detail: "Faster, no downloads. Leaves out items not on this iPhone.",
                    isOn: $viewModel.settings.skipICloudOnlyMedia,
                    tint: PhotoExportTheme.teal
                )
                OptionTile(
                    icon: "wand.and.stars",
                    title: "Add originals of edits",
                    detail: "Edited items export as edited. This adds the original too.",
                    isOn: $viewModel.settings.includeOriginalsOfEdits,
                    tint: PhotoExportTheme.violet
                )
                OptionTile(
                    icon: "checkmark.seal.fill",
                    title: "Verify after export",
                    detail: "Re-reads every ZIP and checks each file.",
                    isOn: $viewModel.settings.verifyAfterExport,
                    tint: PhotoExportTheme.success
                )
                OptionTile(
                    icon: "sun.max.fill",
                    title: "Keep screen awake",
                    detail: "Exports pause if Grim leaves the screen for long.",
                    isOn: $viewModel.settings.keepScreenAwake,
                    tint: PhotoExportTheme.amber
                )
            }

            splitCard
        }
        .disabled(viewModel.isExporting)
        .opacity(viewModel.isExporting ? 0.45 : 1)
    }

    private var splitCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: viewModel.settings.rollingParts ? "shippingbox.and.arrow.backward.fill" : "square.split.2x1.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(PhotoExportTheme.onAccent)
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(PhotoExportTheme.brandGradient))
                    .contentTransition(.symbolEffect(.replace))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Share each part as it finishes")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                    Text("Pause after every part to AirDrop or save it, then free the space. Exports can be bigger than your free space.")
                        .font(.caption2)
                        .foregroundStyle(PhotoExportTheme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Toggle("", isOn: $viewModel.settings.rollingParts.animation(.spring(response: 0.4, dampingFraction: 0.85)))
                    .labelsHidden()
                    .tint(PhotoExportTheme.azure)
            }

            if viewModel.settings.rollingParts {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Part size")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(PhotoExportTheme.tertiaryText)
                    PillSelector(options: RollingPartSize.allCases, selection: $viewModel.settings.rollingPartSize, title: { $0.title })
                    Text("All sizes fit on FAT32 USB drives.")
                        .font(.caption2)
                        .foregroundStyle(PhotoExportTheme.tertiaryText)
                }
                .transition(.move(edge: .top).combined(with: .opacity))
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Split into")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(PhotoExportTheme.tertiaryText)
                    PillSelector(options: PhotoExportParts.allCases, selection: $viewModel.settings.parts, title: { $0.title })
                    Text(viewModel.settings.parts.footerDescription)
                        .font(.caption2)
                        .foregroundStyle(PhotoExportTheme.tertiaryText)
                }
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .padding(16)
        .glassCard(cornerRadius: 22)
    }

    // MARK: - Live export

    private func liveExportCard(_ progress: PhotoExportProgress) -> some View {
        let verifyingPart: Int? = {
            if case .verifying(let part) = progress.phase { return part }
            return nil
        }()

        return VStack(spacing: 18) {
            ZStack {
                // Soft halo
                Circle()
                    .fill(Color.white.opacity(0.06))
                    .frame(width: 250, height: 250)
                    .blur(radius: 40)

                GradientRing(progress: progress.fractionComplete, lineWidth: 16)
                    .frame(width: 236, height: 236)

                if verifyingPart != nil {
                    Circle()
                        .stroke(style: StrokeStyle(lineWidth: 3, dash: [3, 9]))
                        .foregroundStyle(PhotoExportTheme.success.opacity(0.8))
                        .frame(width: 204, height: 204)
                        .rotationEffect(.degrees(progress.fractionComplete * 720))
                }

                ZStack(alignment: .bottom) {
                    AssetIDThumbnail(assetID: progress.currentAssetID, side: 180, cornerRadius: 90)
                        .animation(.easeInOut(duration: 0.3), value: progress.currentAssetID)
                    LinearGradient(colors: [.clear, .black.opacity(0.75)], startPoint: .center, endPoint: .bottom)
                        .clipShape(Circle())
                    VStack(spacing: 0) {
                        Text(progress.fractionComplete, format: .percent.precision(.fractionLength(0)))
                            .font(.system(size: 40, weight: .heavy, design: .rounded))
                            .foregroundStyle(.white)
                            .contentTransition(.numericText())
                            .shadow(color: .black.opacity(0.6), radius: 6)
                        Text(verifyingPart.map { "Checking Part \($0)" } ?? "Exporting")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(verifyingPart == nil ? .white.opacity(0.8) : PhotoExportTheme.success)
                    }
                    .padding(.bottom, 26)
                }
                .frame(width: 180, height: 180)
            }
            .frame(height: 250)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(verifyingPart.map { "Checking part \($0)" } ?? "Exporting")
            .accessibilityValue(Text(progress.fractionComplete, format: .percent.precision(.fractionLength(0))))

            if let name = progress.currentItemName, verifyingPart == nil {
                Text(name)
                    .font(.caption.monospaced())
                    .foregroundStyle(PhotoExportTheme.tertiaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .contentTransition(.opacity)
            }

            LazyVGrid(columns: optionColumns, spacing: 10) {
                liveStat(icon: "photo.stack", value: "\(progress.completedItems.formatted()) / \(progress.totalItems.formatted())", label: "items")
                liveStat(icon: "externaldrive.fill", value: progress.bytesWritten.formattedFileSize, label: "written")
                liveStat(icon: "speedometer", value: progress.throughput().map { "\(Int64($0).formattedFileSize)/s" } ?? "—", label: "speed")
                liveStat(icon: "timer", value: progress.estimatedTimeRemaining().flatMap { Self.durationFormatter.string(from: $0) } ?? "—", label: "left")
            }

            if progress.skippedItems > 0 {
                GlowBadge(text: "\(progress.skippedItems.formatted()) couldn't be read · retried next time", systemImage: "exclamationmark.triangle.fill", color: PhotoExportTheme.warning)
            }

            partChips(progress)
        }
        .padding(18)
        .frame(maxWidth: .infinity)
        .glassCard(tint: PhotoExportTheme.violet)
    }

    private func liveStat(icon: String, value: String, label: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(PhotoExportTheme.azure)
                .frame(width: 30, height: 30)
                .background(Circle().fill(PhotoExportTheme.azure.opacity(0.15)))
            VStack(alignment: .leading, spacing: 1) {
                Text(value)
                    .font(.system(.subheadline, design: .rounded).weight(.bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .contentTransition(.numericText())
                Text(label)
                    .font(.caption2)
                    .foregroundStyle(PhotoExportTheme.tertiaryText)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.05)))
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func partChips(_ progress: PhotoExportProgress) -> some View {
        let parts = viewModel.completedParts
        let showCurrent = progress.completedItems < progress.totalItems
        if !parts.isEmpty || progress.totalParts != 1 {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(parts) { part in
                        partChip(index: part.index, status: part.verification, isCurrent: false)
                    }
                    if showCurrent {
                        partChip(index: max(progress.currentPartIndex, (parts.last?.index ?? 0) + 1), status: nil, isCurrent: true)
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    private func partChip(index: Int, status: ExportVerificationStatus?, isCurrent: Bool) -> some View {
        let color: Color = switch status {
        case .verified: PhotoExportTheme.success
        case .failed: PhotoExportTheme.danger
        case nil: isCurrent ? PhotoExportTheme.azure : .white.opacity(0.6)
        }
        let icon: String = switch status {
        case .verified: "checkmark.seal.fill"
        case .failed: "xmark.octagon.fill"
        case nil: isCurrent ? "circle.dotted" : "checkmark"
        }
        return HStack(spacing: 5) {
            Image(systemName: icon)
                .symbolEffect(.pulse, options: .repeating, isActive: isCurrent)
            Text("Part \(index)")
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(color)
        .padding(.horizontal, 11)
        .padding(.vertical, 7)
        .background(Capsule().fill(color.opacity(0.14)))
        .overlay(Capsule().strokeBorder(color.opacity(isCurrent ? 0.6 : 0.3), lineWidth: 1))
    }

    private static let durationFormatter: DateComponentsFormatter = {
        let f = DateComponentsFormatter()
        f.allowedUnits = [.hour, .minute, .second]
        f.unitsStyle = .abbreviated
        f.maximumUnitCount = 2
        return f
    }()

    // MARK: - Result

    private func resultCard(_ result: PhotoExportResult) -> some View {
        let color = resultColor(result)
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: resultIcon(result))
                    .font(.system(size: 34, weight: .semibold))
                    .foregroundStyle(color)
                    .glow(color, radius: 14)
                    .symbolEffect(.bounce, value: result.id)
                VStack(alignment: .leading, spacing: 5) {
                    Text(resultTitle(result))
                        .font(.system(.headline, design: .rounded))
                        .foregroundStyle(.white)
                    Text(resultDetail(result))
                        .font(.footnote)
                        .foregroundStyle(PhotoExportTheme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                    if let check = verificationLine(result) {
                        GlowBadge(
                            text: check.text,
                            systemImage: check.ok ? "checkmark.seal.fill" : "xmark.octagon.fill",
                            color: check.ok ? PhotoExportTheme.success : PhotoExportTheme.danger
                        )
                        .padding(.top, 2)
                    }
                }
                Spacer(minLength: 0)
                Button {
                    viewModel.dismissResult()
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(PhotoExportTheme.secondaryText)
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(Color.white.opacity(0.08)))
                }
                .accessibilityLabel("Dismiss")
            }

            HStack(spacing: 10) {
                if !result.urls.isEmpty {
                    Button {
                        shareItem = ShareItem(urls: result.urls)
                    } label: {
                        Label("Share", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(ExportActionButtonStyle(kind: .secondary))
                }
                if result.outcome != .finished || result.itemsToRetry > 0 {
                    Button {
                        viewModel.continueWithIncremental()
                    } label: {
                        Label(result.outcome == .finished ? "Retry Items" : "Continue", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(ExportActionButtonStyle(kind: .secondary))
                } else {
                    Button {
                        showingHistory = true
                    } label: {
                        Label("History", systemImage: "clock.arrow.circlepath")
                    }
                    .buttonStyle(ExportActionButtonStyle(kind: .secondary))
                }
            }
        }
        .padding(18)
        .glassCard(tint: color)
    }

    private func resultIcon(_ result: PhotoExportResult) -> String {
        switch result.outcome {
        case .finished: return result.partsFailedVerification > 0 ? "exclamationmark.circle.fill" : "checkmark.seal.fill"
        case .cancelled: return "pause.circle.fill"
        case .failed: return "exclamationmark.triangle.fill"
        }
    }

    private func resultColor(_ result: PhotoExportResult) -> Color {
        switch result.outcome {
        case .finished: return result.partsFailedVerification > 0 ? PhotoExportTheme.warning : PhotoExportTheme.success
        case .cancelled: return PhotoExportTheme.warning
        case .failed: return PhotoExportTheme.danger
        }
    }

    private func resultTitle(_ result: PhotoExportResult) -> String {
        switch result.outcome {
        case .finished:
            if result.exported == 0 && result.urls.isEmpty && result.partsDeleted == 0 { return "Already up to date" }
            return "Backed up \(result.exported.formatted()) item\(result.exported == 1 ? "" : "s")"
        case .cancelled:
            return "Export stopped"
        case .failed:
            return "Export didn't finish"
        }
    }

    private func resultDetail(_ result: PhotoExportResult) -> String {
        var lines: [String] = []
        switch result.outcome {
        case .finished:
            if result.exported == 0 && result.urls.isEmpty && result.partsDeleted == 0 {
                return "Nothing new or edited since the last backup."
            }
        case .cancelled:
            lines.append(result.exported == 0 ? "Nothing was exported." : "\(result.exported.formatted()) items were saved. Continue exports only what's left.")
        case .failed(let message):
            lines.append(message)
        }
        if result.partsShared > 0 {
            lines.append("\(result.partsShared) part\(result.partsShared == 1 ? "" : "s") shared\(result.partsDeleted > 0 ? " and removed from this iPhone" : "").")
        }
        if !result.urls.isEmpty {
            lines.append(result.urls.count == 1 ? "1 ZIP is in the Exports folder." : "\(result.urls.count) ZIPs are in the Exports folder.")
        }
        if result.skipped > 0 {
            lines.append("\(result.skipped.formatted()) couldn't be read and will be retried next time.")
        }
        if result.itemsToRetry > 0 {
            lines.append("\(result.itemsToRetry.formatted()) items weren't counted as backed up and will be exported again by New & Edited.")
        }
        return lines.joined(separator: " ")
    }

    private func verificationLine(_ result: PhotoExportResult) -> (text: String, ok: Bool)? {
        if result.partsFailedVerification > 0 {
            return ("\(result.partsFailedVerification) part\(result.partsFailedVerification == 1 ? "" : "s") failed the check", false)
        }
        if result.partsVerified > 0 {
            return (result.partsVerified == 1 ? "Verified · every file checked" : "Verified · all \(result.partsVerified) parts checked", true)
        }
        return nil
    }

    // MARK: - Action bar

    private var actionBar: some View {
        VStack(spacing: 10) {
            switch viewModel.state {
            case .exporting:
                Button {
                    showingCancelConfirm = true
                } label: {
                    Label("Stop Export", systemImage: "stop.fill")
                }
                .buttonStyle(ExportActionButtonStyle(kind: .destructive))
            case .awaitingPartDecision(let progress, let part):
                partDecisionContent(part, progress: progress)
            default:
                Button {
                    viewModel.startExport()
                } label: {
                    VStack(spacing: 2) {
                        Label(startTitle, systemImage: "arrow.down.circle.fill")
                        if let subtitle = startSubtitle {
                            Text(subtitle)
                                .font(.caption.weight(.medium))
                                .opacity(0.8)
                        }
                    }
                }
                .buttonStyle(GlowButtonStyle())
                .disabled(!viewModel.canStart || viewModel.isLowOnSpace)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 8)
        .background {
            LinearGradient(colors: [PhotoExportTheme.background.opacity(0), PhotoExportTheme.background.opacity(0.92), PhotoExportTheme.background], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
        }
        .animation(.spring(response: 0.45, dampingFraction: 0.85), value: viewModel.state)
    }

    private var startTitle: String {
        switch viewModel.state {
        case .needsAccess: return "Photo Access Needed"
        case .estimating, .idle: return "Counting…"
        case .ready(let estimate):
            if estimate.itemCount == 0 {
                return viewModel.settings.incremental && viewModel.activeManifest != nil ? "All Backed Up" : "Nothing to Export"
            }
            if viewModel.isLowOnSpace { return "Not Enough Space" }
            return "Back Up \(estimate.itemCount.formatted()) Item\(estimate.itemCount == 1 ? "" : "s")"
        case .exporting, .awaitingPartDecision: return "Exporting…"
        }
    }

    private var startSubtitle: String? {
        guard case .ready(let estimate) = viewModel.state, estimate.itemCount > 0, !viewModel.isLowOnSpace else { return nil }
        var parts = [estimate.isApproximate ? "about \(estimate.formattedSize)" : estimate.formattedSize]
        if viewModel.settings.rollingParts {
            parts.append("\(viewModel.settings.rollingPartSize.title) parts")
        } else if viewModel.settings.parts != .single {
            parts.append("\(viewModel.settings.parts.rawValue) ZIPs")
        }
        if viewModel.settings.verifyAfterExport { parts.append("verified") }
        return parts.joined(separator: " · ")
    }

    /// Rolling parts: the run is paused on a finished part.
    private func partDecisionContent(_ part: ExportPart, progress: PhotoExportProgress) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                ZStack(alignment: .bottomTrailing) {
                    ThumbnailStrip(assetIDs: Array(part.assetIDs), side: 40, limit: 3)
                    Image(systemName: part.wasShared ? "checkmark.circle.fill" : "shippingbox.fill")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(part.wasShared ? PhotoExportTheme.success : PhotoExportTheme.accent)
                        .background(Circle().fill(PhotoExportTheme.background).padding(2))
                        .offset(x: 6, y: 6)
                        .contentTransition(.symbolEffect(.replace))
                }
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(part.wasShared ? "Part \(part.index) shared" : "Part \(part.index) is ready")
                            .font(.headline)
                            .foregroundStyle(.white)
                        if part.verification == .verified {
                            Image(systemName: "checkmark.seal.fill")
                                .foregroundStyle(PhotoExportTheme.success)
                                .accessibilityLabel("Verified")
                        }
                    }
                    Text("\(part.bytes.formattedFileSize) · \(part.itemCount.formatted()) items · \(progress.completedItems.formatted()) of \(progress.totalItems.formatted()) done")
                        .font(.caption)
                        .foregroundStyle(PhotoExportTheme.secondaryText)
                }
                Spacer(minLength: 0)
            }

            if part.wasShared {
                Button {
                    viewModel.resolvePart(.deleteAndContinue)
                } label: {
                    Label("Free Up \(part.bytes.formattedFileSize) & Continue", systemImage: "arrow.right.circle.fill")
                }
                .buttonStyle(GlowButtonStyle())
            } else {
                Button {
                    shareItem = ShareItem(urls: [part.url], partIndex: part.index)
                } label: {
                    Label("Share Part \(part.index)", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(GlowButtonStyle())
            }

            HStack(spacing: 10) {
                Button("Keep & Continue") { viewModel.resolvePart(.keepAndContinue) }
                    .buttonStyle(ExportActionButtonStyle(kind: .secondary))
                Menu {
                    if !part.wasShared {
                        Button("Delete Without Sharing", role: .destructive) { showingDiscardConfirm = true }
                    }
                    Button("Stop Export", role: .destructive) { showingCancelConfirm = true }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.body.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(width: 54, height: 48)
                        .background(PhotoExportTheme.surfaceRaised, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.white.opacity(0.12), lineWidth: 1))
                }
                .accessibilityLabel("More options")
            }
        }
        .padding(16)
        .glassCard(cornerRadius: 24, tint: part.wasShared ? PhotoExportTheme.success : PhotoExportTheme.azure)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

/// Identifiable wrapper so the share sheet can use `.sheet(item:)`.
struct ShareItem: Identifiable {
    let id = UUID()
    let urls: [URL]
    /// Set when sharing a rolling part, so completion can be reported.
    var partIndex: Int?
}
