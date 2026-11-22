//
//  GitHubUploaderView+Clone.swift
//  Grim
//
//  GitHub tool: Clone card (Primary / Secondary picker, branch / commit / last pull, Clone or
//  Pull New Updates, long-press to copy name / SHA) and Auto Pull card (switch in the header,
//  repositories, frequency, Run Now, last result). The work itself is done by GitHubCloneService.
//

import SwiftUI

extension GitHubUploaderView {

    // MARK: - Clone

    var cloneSlotEffective: Int { settings.hasSecondary ? cloneSlot : 0 }
    var cloneOwner: String { settings.owner(for: cloneSlotEffective) }
    var cloneRepo: String { settings.repoName(for: cloneSlotEffective) }
    var cloneKey: String { "\(cloneOwner)/\(cloneRepo)" }
    var cloneRecord: GitHubCloneRecord? { cloneService.records[cloneKey] }
    var clonePhase: GitHubClonePhase { cloneService.phase(for: cloneKey) }
    var canClone: Bool { !token.isEmpty && (settings.isConfigured(slot: 0) || settings.hasSecondary) }

    /// Clone (first time) or pull the repository picked in the Clone card.
    func startCloneOrPull() {
        guard settings.isConfigured(slot: cloneSlotEffective), !clonePhase.isActive else { return }
        let owner = cloneOwner, repo = cloneRepo, savedToken = token
        Task { await cloneService.cloneOrPull(owner: owner, repo: repo, token: savedToken) }
    }

    private var cloneSubtitle: String {
        guard settings.isConfigured(slot: cloneSlotEffective) else { return "Not configured" }
        if clonePhase.isActive { return clonePhase.buttonText }
        if let r = cloneRecord { return "Pulled \(relativeLabel(r.lastPulledAt))" }
        return "Not cloned yet"
    }

    var cloneSection: AnyView {
        card(.clone, title: "Clone", icon: "arrow.down.doc", tint: tokens.colors.accents.blue,
             subtitle: cloneSubtitle,
             trailing: AnyView(
                Group {
                    if cloneRecord != nil { badge("Cloned", tokens.colors.accents.teal) }
                }
             )) {
            if settings.hasSecondary {
                Picker("Repository", selection: $cloneSlot.animation(.snappy)) {
                    Text("Primary").tag(0)
                    Text("Secondary").tag(1)
                }
                .pickerStyle(.segmented)
            }

            if !settings.isConfigured(slot: cloneSlotEffective) {
                caption("Set up the \(cloneSlotEffective == 0 ? "primary" : "secondary") repository first.")
                Button(action: openSettingsSheet) {
                    actionLabel("Set Up Repository", icon: "gearshape", kind: .secondary)
                }
                .buttonStyle(GitHubPressStyle())
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    cloneInfoRow("shippingbox", cloneKey, mono: true)
                    if let record = cloneRecord {
                        cloneInfoRow("point.3.connected.trianglepath.dotted", "Branch \(record.branch)", mono: false)
                        cloneInfoRow("number", String(record.lastSHA.prefix(7)), mono: true)
                        cloneInfoRow("clock", "Pulled \(relativeLabel(record.lastPulledAt))", mono: false)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(well)
                .contextMenu {
                    Button { UIPasteboard.general.string = cloneKey } label: {
                        Label("Copy Name", systemImage: "doc.on.doc")
                    }
                    if let sha = cloneRecord?.lastSHA {
                        Button { UIPasteboard.general.string = sha } label: {
                            Label("Copy Commit SHA", systemImage: "number")
                        }
                    }
                    if let url = URL(string: "https://github.com/\(cloneKey)") {
                        Link(destination: url) { Label("View on GitHub", systemImage: "safari") }
                    }
                }

                Button(action: startCloneOrPull) {
                    actionLabel(
                        clonePhase.isActive ? clonePhase.buttonText
                            : (cloneRecord == nil ? "Clone Repository" : "Pull New Updates"),
                        icon: cloneRecord == nil ? "square.and.arrow.down" : "arrow.triangle.2.circlepath",
                        kind: .primary, busy: clonePhase.isActive)
                }
                .buttonStyle(GitHubPressStyle())
                .disabled(clonePhase.isActive)

                switch clonePhase {
                case .upToDate:
                    statusRow(icon: "checkmark.circle.fill", color: tokens.colors.accents.teal.foreground,
                              text: "Already up to date. No new commits on \(cloneRecord?.branch ?? "the default branch").")
                case .success(let msg):
                    statusRow(icon: "checkmark.circle.fill", color: tokens.colors.accents.teal.foreground, text: msg)
                case .failure(let msg):
                    statusRow(icon: "xmark.circle.fill", color: tokens.colors.destructive, text: msg)
                default:
                    EmptyView()
                }

                caption("Saves the current files of \(cloneKey) to My Files → \"GitHub Clones\". This is a snapshot, not a git clone: no history.")
            }
        }
    }

    // MARK: - Auto Pull

    var cloneAutomationSection: AnyView {
        let auto = cloneService.automation
        return card(.automation, title: "Auto Pull", icon: "arrow.triangle.2.circlepath",
                    tint: tokens.colors.accents.teal,
                    subtitle: auto.enabled ? "On · \(auto.interval.title)" : "Off",
                    trailing: AnyView(
                        Toggle("Auto Pull", isOn: $cloneService.automation.enabled.animation(.snappy))
                            .labelsHidden()
                            .tint(tokens.colors.accents.teal.foreground)
                    )) {
            if !auto.enabled {
                caption("Turn on to clone or pull the chosen repositories automatically when Grim opens, and every 15 minutes while it's open.")
            } else {
                VStack(spacing: 10) {
                    toggleRow(icon: "1.circle", colors: tokens.colors.accents.purple,
                              title: "Primary",
                              subtitle: settings.isConfigured(slot: 0) ? "\(settings.owner)/\(settings.repo)" : "Not configured",
                              isOn: $cloneService.automation.includePrimary)
                        .disabled(!settings.isConfigured(slot: 0))
                        .opacity(settings.isConfigured(slot: 0) ? 1 : 0.5)

                    toggleRow(icon: "2.circle", colors: tokens.colors.accents.amber,
                              title: "Secondary",
                              subtitle: settings.hasSecondary ? "\(settings.secondaryOwner)/\(settings.secondaryRepo)" : "Not configured",
                              isOn: $cloneService.automation.includeSecondary)
                        .disabled(!settings.hasSecondary)
                        .opacity(settings.hasSecondary ? 1 : 0.5)

                    HStack(spacing: 12) {
                        iconBadge("clock", tokens.colors.accents.blue)
                        Text("Frequency")
                            .font(tokens.typography.title).foregroundColor(tokens.colors.textPrimary)
                        Spacer()
                        Picker("Frequency", selection: $cloneService.automation.interval) {
                            ForEach(GitHubCloneInterval.allCases) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.menu)
                        .labelsHidden()
                        .tint(tokens.colors.textPrimary)
                    }
                }
                .padding(12)
                .background(well)

                Button(action: { Task { await cloneService.runAutomationIfDue(.manual) } }) {
                    actionLabel(cloneService.autoRunning ? "Pulling…" : "Run Now",
                                icon: "play.fill", kind: .secondary, busy: cloneService.autoRunning,
                                disabled: !auto.hasTargets(settings))
                }
                .buttonStyle(GitHubPressStyle())
                .disabled(cloneService.autoRunning || !auto.hasTargets(settings))

                if let summary = cloneService.lastAutoSummary {
                    statusRow(icon: cloneService.lastAutoFailed ? "exclamationmark.triangle.fill" : "checkmark.circle.fill",
                              color: cloneService.lastAutoFailed ? tokens.colors.destructive : tokens.colors.accents.teal.foreground,
                              text: summary)
                }

                if let last = auto.lastRun {
                    caption("Last run \(relativeLabel(last)) · next \(auto.nextRunLabel)")
                } else {
                    caption("Hasn't run yet · next \(auto.nextRunLabel)")
                }
                caption("Repositories that haven't been cloned are cloned on the first run. Nothing is downloaded when there are no new commits.")
            }
        }
    }

    func toggleRow(icon: String, colors: MenuAccentColors, title: String, subtitle: String,
                           isOn: Binding<Bool>) -> some View {
        HStack(spacing: 12) {
            iconBadge(icon, colors)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(tokens.typography.title).foregroundColor(tokens.colors.textPrimary)
                Text(subtitle)
                    .font(tokens.typography.subtitle).foregroundColor(tokens.colors.textSecondary)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 0)
            Toggle(title, isOn: isOn.animation(.snappy)).labelsHidden().tint(tokens.colors.accents.teal.foreground)
        }
        .accessibilityElement(children: .combine)
    }

    func cloneInfoRow(_ icon: String, _ text: String, mono: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 11)).foregroundColor(tokens.colors.textSecondary).frame(width: 14)
            Text(text)
                .font(mono ? .system(.caption, design: .monospaced) : tokens.typography.subtitle)
                .foregroundColor(tokens.colors.textSecondary)
        }
    }

    func relativeLabel(_ date: Date) -> String {
        let rel = RelativeDateTimeFormatter()
        rel.unitsStyle = .abbreviated
        return rel.localizedString(for: date, relativeTo: Date())
    }
}
