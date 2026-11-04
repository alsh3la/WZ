//
//  DriveToast.swift
//  Grim
//
//  Created by rs on 04/11/2026.
//


//
//  DriveToast.swift
//  Grim
//
//  Result toast for Google Drive actions: tinted icon badge, title + detail line,
//  draining timer bar, tap or swipe down to dismiss.
//

import SwiftUI
import UIKit

struct DriveToast: Identifiable, Equatable {
    enum Kind { case success, download, upload, replaced, cancelled }

    let id = UUID()
    var kind: Kind = .success
    var title: String
    var detail: String? = nil
    var seconds: Double = 2.8

    static func == (a: DriveToast, b: DriveToast) -> Bool { a.id == b.id }

    /// "12.3 MB", nil when unknown.
    static func size(_ n: Int64) -> String? {
        n > 0 ? ByteCountFormatter.string(fromByteCount: n, countStyle: .file) : nil
    }

    var symbol: String {
        switch kind {
        case .success:   return "checkmark"
        case .download:  return "arrow.down.to.line"
        case .upload:    return "checkmark.icloud.fill"
        case .replaced:  return "arrow.triangle.2.circlepath"
        case .cancelled: return "xmark"
        }
    }

    var tint: Color {
        switch kind {
        case .success, .download, .upload: return Color(hex: 0x46D6B4)
        case .replaced:                    return LibraryTheme.accent
        case .cancelled:                   return .orange
        }
    }
}

struct DriveToastCard: View {
    let toast: DriveToast
    var onDismiss: () -> Void

    @State private var drain = false
    @State private var drag: CGFloat = 0

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(toast.tint.opacity(0.18))
                Circle().stroke(toast.tint.opacity(0.45), lineWidth: 1)
                Image(systemName: toast.symbol)
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(toast.tint)
                    .symbolEffect(.bounce, value: toast.id)
            }
            .frame(width: 38, height: 38)

            VStack(alignment: .leading, spacing: 2) {
                Text(toast.title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.white)
                    .lineLimit(1)
                if let detail = toast.detail, !detail.isEmpty {
                    Text(detail)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(LibraryTheme.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.top, 12).padding(.bottom, 17)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(LibraryTheme.bar))
        .overlay(alignment: .bottom) {
            Capsule().fill(toast.tint.opacity(0.7))
                .frame(height: 2)
                .scaleEffect(x: drain ? 0.001 : 1, anchor: .leading)
                .padding(.horizontal, 18).padding(.bottom, 7)
        }
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous)
            .stroke(toast.tint.opacity(0.5), lineWidth: 1))
        .shadow(color: toast.tint.opacity(0.25), radius: 14)
        .offset(y: drag)
        .opacity(1 - Double(min(drag, 60)) / 120)
        .gesture(
            DragGesture(minimumDistance: 6)
                .onChanged { drag = max(0, $0.translation.height) }
                .onEnded { v in
                    if v.translation.height > 24 { onDismiss() }
                    else { withAnimation(.spring(duration: 0.3)) { drag = 0 } }
                }
        )
        .onTapGesture(perform: onDismiss)
        .onAppear { withAnimation(.linear(duration: toast.seconds)) { drain = true } }
        .transition(.move(edge: .bottom).combined(with: .opacity))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isStaticText)
    }
}