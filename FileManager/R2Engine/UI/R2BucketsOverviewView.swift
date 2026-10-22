//
//  R2BucketsOverviewView.swift
//  R2Engine
//
//  "R2 Object Storage" landing screen: every bucket as a card (name, location, created date,
//  object count, size). Tap a card to browse it; long-press for Copy Name / Delete.
//  Draws its own header like the rest of the SDK (no NavigationStack needed).
//

import Foundation
import SwiftUI
import UIKit

struct R2BucketsOverviewView: View {

    @ObservedObject var auth: R2AuthManager
    @ObservedObject var model: R2BrowserModel
    var onClose: (() -> Void)?
    @AppStorage("r2.quota.alertsEnabled") private var alertsEnabled = true

    var body: some View {
        VStack(spacing: 0) {
            header
            summary
            content
        }
    }

    // MARK: Header

    private var header: some View {
        R2HeaderBar(eyebrow: "CLOUDFLARE R2", onClose: onClose) {
            Text("Object Storage")
                .font(.system(size: 28, weight: .bold, design: .rounded))
                .foregroundColor(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        } trailing: {
            Button { Task { await model.refreshOverview() } } label: { R2IconLabel(systemName: "arrow.clockwise") }
                .accessibilityLabel("Refresh")
            Button { model.showNewBucket = true } label: { R2IconLabel(systemName: "plus") }
                .accessibilityLabel("New or existing bucket")
            Menu {
                Toggle("Free-plan alerts", isOn: $alertsEnabled)
                Button(role: .destructive) { auth.signOut() } label: {
                    Label("Sign Out", systemImage: "rectangle.portrait.and.arrow.right")
                }
            } label: { R2IconLabel(systemName: "ellipsis") }
        }
    }

    @ViewBuilder private var summary: some View {
        if model.bucketsLoaded && !model.buckets.isEmpty {
            Text(summaryText)
                .font(.footnote)
                .foregroundColor(R2Theme.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.bottom, 6)
        }
    }

    private var summaryText: String {
        let count = model.buckets.count
        var parts: [String] = [count == 1 ? "1 bucket" : "\(count) buckets"]
        let loaded: [R2BucketStats] = model.buckets.compactMap { model.stats[$0.name] }
        let anyPartial = loaded.contains { $0.isPartial }
        if loaded.count == count && !anyPartial {
            var total: Int64 = 0
            for s in loaded { total += s.totalBytes }
            parts.append(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))
        }
        return parts.joined(separator: " · ")
    }

    // MARK: Content

    @ViewBuilder private var content: some View {
        if !model.bucketsLoaded {
            ProgressView("Loading…").tint(.white).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.buckets.isEmpty {
            emptyState
        } else {
            ScrollView {
                LazyVStack(spacing: 12) {
                    if let quota = model.quota {
                        R2QuotaCard(quota: quota)
                    }
                    if let note = model.bucketsNote {
                        Text(note)
                            .font(.footnote)
                            .foregroundColor(.orange)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    ForEach(model.buckets) { bucket in
                        card(bucket)
                    }
                    footnote
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 8)
            }
            .refreshable { await model.refreshOverview() }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "externaldrive")
                .font(.system(size: 48))
                .foregroundColor(R2Theme.secondary)
            Text(model.bucketsNote ?? "No buckets yet")
                .font(.subheadline)
                .foregroundColor(R2Theme.secondary)
                .multilineTextAlignment(.center)
            Button("New or Existing Bucket…") { model.showNewBucket = true }
                .buttonStyle(.bordered)
        }
        .padding(.horizontal, 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private var footnote: some View {
        let all: [R2BucketStats] = model.buckets.compactMap { model.stats[$0.name] }
        let anyPartial = all.contains { $0.isPartial }
        let anyAnalytics = all.contains { $0.source == .analytics }
        if anyPartial || anyAnalytics {
            VStack(alignment: .leading, spacing: 4) {
                if anyAnalytics {
                    Text("Sizes and counts come from Cloudflare analytics and can lag by a few minutes.")
                }
                if anyPartial {
                    Text("“+” means only the first \(R2BucketStatsLoader.maxListPages * 1000) objects were counted, so the real total is higher.")
                }
            }
            .font(.caption2)
            .foregroundColor(R2Theme.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 4)
        }
    }

    // MARK: Card

    private func card(_ bucket: R2Bucket) -> some View {
        Button { model.open(bucket: bucket.name) } label: {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    Image(systemName: "externaldrive.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.tint)
                        .frame(width: 36, height: 36)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.08)))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(bucket.name)
                            .font(.system(size: 17, weight: .semibold, design: .rounded))
                            .foregroundColor(.white)
                            .lineLimit(1)
                        Text(subtitle(bucket))
                            .font(.caption)
                            .foregroundColor(R2Theme.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundColor(R2Theme.secondary)
                }
                HStack(spacing: 0) {
                    statColumn(title: "OBJECTS", value: objectsText(bucket), loading: isLoading(bucket))
                    statColumn(title: "SIZE", value: sizeText(bucket), loading: isLoading(bucket))
                }
            }
            .padding(16)
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(R2Theme.card))
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button { UIPasteboard.general.string = bucket.name } label: {
                Label("Copy Name", systemImage: "doc.on.doc")
            }
            Button(role: .destructive) { model.pendingBucketDelete = bucket.name } label: {
                Label("Delete…", systemImage: "trash")
            }
        }
    }

    private func statColumn(title: String, value: String, loading: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 10, weight: .semibold))
                .tracking(1)
                .foregroundColor(R2Theme.secondary)
            if loading {
                ProgressView().controlSize(.small).tint(.white)
            } else {
                Text(value)
                    .font(.system(size: 17, weight: .semibold, design: .rounded))
                    .foregroundColor(.white)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Text helpers

    private func subtitle(_ bucket: R2Bucket) -> String {
        var parts: [String] = []
        if let location = bucket.location, !location.isEmpty { parts.append(location.uppercased()) }
        if let created = bucket.creationDate {
            parts.append("Created " + created.formatted(date: .abbreviated, time: .omitted))
        }
        return parts.isEmpty ? "Tap to browse" : parts.joined(separator: " · ")
    }

    private func isLoading(_ bucket: R2Bucket) -> Bool {
        model.stats[bucket.name] == nil && model.statsLoading.contains(bucket.name)
    }

    private func objectsText(_ bucket: R2Bucket) -> String {
        guard let s = model.stats[bucket.name] else { return "—" }
        let text = s.objectCount.formatted(.number)
        return s.isPartial ? text + "+" : text
    }

    private func sizeText(_ bucket: R2Bucket) -> String {
        guard let s = model.stats[bucket.name] else { return "—" }
        let text = ByteCountFormatter.string(fromByteCount: s.totalBytes, countStyle: .file)
        return s.isPartial ? text + "+" : text
    }
}


// MARK: - Free plan usage card

private struct R2QuotaCard: View {
    let quota: R2Quota

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "chart.pie.fill")
                    .font(.system(size: 12, weight: .semibold))
                Text("FREE PLAN USAGE")
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(1)
                Spacer()
                Text("this month")
                    .font(.caption2)
            }
            .foregroundColor(R2Theme.secondary)

            ForEach(R2Quota.Metric.allCases, id: \.self) { metric in
                if quota.used(metric) != nil {
                    row(metric)
                }
            }
            if quota.classA == nil {
                Text("Add “Account Analytics: Read” to your API token to also track operations.")
                    .font(.caption2)
                    .foregroundColor(R2Theme.secondary)
            }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(R2Theme.card))
    }

    private func row(_ metric: R2Quota.Metric) -> some View {
        let fraction = min(max(quota.fraction(metric) ?? 0, 0), 1)
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(metric.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.white)
                Spacer()
                Text("\(quota.usedText(metric)) / \(metric.limitText) · \(quota.percentText(metric))")
                    .font(.caption)
                    .foregroundColor(color(for: quota.level(metric)))
            }
            ProgressView(value: fraction)
                .progressViewStyle(.linear)
                .tint(color(for: quota.level(metric)))
        }
    }

    private func color(for level: R2Quota.Level) -> Color {
        switch level {
        case .ok:       return Color.accentColor
        case .warning:  return Color.orange
        case .exceeded: return Color.red
        }
    }
}
