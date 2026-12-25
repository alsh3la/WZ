//
//  PendingLink.swift
//  Grim
//
//  Created by rs on 31/10/2026.
//


//
//  LinkChoiceSheet.swift
//  Main app target only.
//
//  Shown when an ordinary (non-social) link is shared into Grim:
//  open it in the browser, stash it in Menu → Bookmarks, or send it to the car (CarLink.swift).
//  Social links keep their own Browser / Downloader sheet (SharedLinkChooserSheet).
//

import SwiftUI
import UIKit

/// A shared link waiting for the "Open or Save?" decision.
struct PendingLink: Identifiable, Equatable {
    let id = UUID()
    let url: URL
}

struct LinkChoiceSheet: View {
    let link: PendingLink
    let onOpenBrowser: () -> Void
    let onSave: () -> Void

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var car = CarLink.shared
    @State private var sendingToCar = false
    @State private var carAnswer: (sent: Bool, message: String)?

    private var isPlace: Bool { SharedInbox.isMapLink(link.url) }

    private var host: String {
        var host = link.url.host ?? link.url.absoluteString
        if host.hasPrefix("www.") { host.removeFirst(4) }
        return host
    }

    var body: some View {
        ZStack {
            CobaltBackdrop()

            VStack(alignment: .leading, spacing: 0) {
                header
                linkCard

                VStack(spacing: 10) {
                    if car.isPaired { carButton }
                    if let note = carNote {
                        Text(note)
                            .font(.footnote)
                            .foregroundColor(carAnswer?.sent == false ? .orange : Design.textSecondary)
                            .frame(maxWidth: .infinity)
                            .multilineTextAlignment(.center)
                    }
                    browserButton
                    saveButton
                }
                .padding(.top, 18)

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 20)
            .padding(.top, 22)
            .padding(.bottom, 16)
        }
        .preferredColorScheme(.dark)
        .presentationDetents([.height(car.isPaired ? 470 : isPlace ? 400 : 360)])
        .presentationDragIndicator(.visible)
    }

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 4) {
                Text("SHARED LINK")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundStyle(Design.signatureGradient)
                    .tracking(1.5)
                Text("What next?")
                    .font(Design.display(28, weight: .heavy))
                    .foregroundColor(Design.textPrimary)
            }
            Spacer()
            Button { dismiss() } label: {
                ZStack {
                    Circle().fill(Design.cardFill)
                    Circle().stroke(Design.cardStroke, lineWidth: 1)
                    Image(systemName: "xmark")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(Design.textSecondary)
                }
                .frame(width: 38, height: 38)
            }
            .buttonStyle(.plain)
        }
    }

    private var linkCard: some View {
        HStack(spacing: 13) {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(Design.signatureGradient.opacity(0.9))
                Image(systemName: "link")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(.white)
            }
            .frame(width: 40, height: 40)

            VStack(alignment: .leading, spacing: 3) {
                Text(host.uppercased())
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundColor(Design.cyan)
                    .tracking(0.8)
                    .lineLimit(1)
                Text(link.url.absoluteString)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(Design.textSecondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 0)
        }
        .padding(13)
        .background(Design.cardFill)
        .clipShape(RoundedRectangle(cornerRadius: Design.radiusM, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Design.radiusM, style: .continuous)
                .stroke(Design.cardStroke, lineWidth: 1)
        )
        .padding(.top, 16)
    }

    private var carNote: String? {
        if let carAnswer { return carAnswer.message }
        return isPlace && !car.isPaired ? "To send places to your car, connect it in Menu › Car." : nil
    }

    private var carButton: some View {
        Button {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            Task { await sendToCar() }
        } label: {
            HStack(spacing: 8) {
                if sendingToCar {
                    ProgressView()
                } else {
                    Image(systemName: carAnswer?.sent == true ? "checkmark" : "car.fill")
                        .font(.system(size: 16, weight: .bold))
                }
                Text(isPlace ? "Navigate in the Car" : "Open on the Car")
                    .font(Design.display(15, weight: .bold))
            }
            .foregroundColor(Design.textPrimary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 15)
            .background(Design.cardFill)
            .clipShape(Capsule())
            .overlay(Capsule().stroke(Design.cyan, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .disabled(sendingToCar || carAnswer?.sent == true)
    }

    private func sendToCar() async {
        sendingToCar = true
        carAnswer = nil
        let answer = await car.deliver(link.url)
        sendingToCar = false
        carAnswer = answer
        UINotificationFeedbackGenerator().notificationOccurred(answer.sent ? .success : .error)
        guard answer.sent else { return }
        try? await Task.sleep(for: .seconds(1.2))
        dismiss()
    }

    private var browserButton: some View {
        Button {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            onOpenBrowser()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "safari")
                    .font(.system(size: 16, weight: .bold))
                Text("Open in Browser")
                    .font(Design.display(15, weight: .bold))
            }
            .foregroundColor(.black)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 15)
            .background(Design.signatureGradient)
            .clipShape(Capsule())
            .shadow(color: Design.cyan.opacity(0.4), radius: 10, y: 4)
        }
        .buttonStyle(.plain)
    }

    private var saveButton: some View {
        Button {
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            onSave()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "bookmark")
                    .font(.system(size: 16, weight: .bold))
                Text("Save to Bookmarks")
                    .font(Design.display(15, weight: .bold))
            }
            .foregroundColor(Design.textPrimary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 15)
            .background(Design.cardFill)
            .clipShape(Capsule())
            .overlay(Capsule().stroke(Design.cardStroke, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }
}