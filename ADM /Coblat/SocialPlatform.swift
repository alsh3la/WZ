//
//  SocialPlatform.swift
//  Grim
//
//  Created by rs on 15/10/2026.
//


//
//  SocialLinkChooser.swift
//  Detects social / video links shared into the app (TikTok, X, Instagram, ...)
//  and lets the person choose: open in the in-app browser, or send it to the
//  Cobalt downloader. Styled with the ADM `Design` system.
//

import SwiftUI
import UIKit

// MARK: - Platforms

enum SocialPlatform: String, CaseIterable, Identifiable {
    case tiktok, x, instagram, youtube, facebook, reddit, snapchat, pinterest
    case twitch, vimeo, soundcloud, tumblr, bluesky, threads, bilibili, dailymotion
    case vk, streamable, loom, rutube, xiaohongshu

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .tiktok: return "TikTok"
        case .x: return "X (Twitter)"
        case .instagram: return "Instagram"
        case .youtube: return "YouTube"
        case .facebook: return "Facebook"
        case .reddit: return "Reddit"
        case .snapchat: return "Snapchat"
        case .pinterest: return "Pinterest"
        case .twitch: return "Twitch"
        case .vimeo: return "Vimeo"
        case .soundcloud: return "SoundCloud"
        case .tumblr: return "Tumblr"
        case .bluesky: return "Bluesky"
        case .threads: return "Threads"
        case .bilibili: return "Bilibili"
        case .dailymotion: return "Dailymotion"
        case .vk: return "VK"
        case .streamable: return "Streamable"
        case .loom: return "Loom"
        case .rutube: return "Rutube"
        case .xiaohongshu: return "Xiaohongshu"
        }
    }

    var icon: String {
        switch self {
        case .soundcloud: return "waveform"
        case .x, .threads, .bluesky, .tumblr, .reddit: return "text.bubble.fill"
        case .instagram, .snapchat, .pinterest: return "camera.fill"
        default: return "play.rectangle.fill"
        }
    }

    /// Host names (and their subdomains) that belong to this platform.
    fileprivate var domains: [String] {
        switch self {
        case .tiktok: return ["tiktok.com"]
        case .x: return ["x.com", "twitter.com", "fixupx.com", "fxtwitter.com", "vxtwitter.com"]
        case .instagram: return ["instagram.com", "instagr.am"]
        case .youtube: return ["youtube.com", "youtu.be", "youtube-nocookie.com"]
        case .facebook: return ["facebook.com", "fb.watch", "fb.com"]
        case .reddit: return ["reddit.com", "redd.it"]
        case .snapchat: return ["snapchat.com"]
        case .pinterest: return ["pinterest.com", "pin.it"]
        case .twitch: return ["twitch.tv"]
        case .vimeo: return ["vimeo.com"]
        case .soundcloud: return ["soundcloud.com", "on.soundcloud.com"]
        case .tumblr: return ["tumblr.com"]
        case .bluesky: return ["bsky.app"]
        case .threads: return ["threads.net", "threads.com"]
        case .bilibili: return ["bilibili.com", "b23.tv", "bilibili.tv"]
        case .dailymotion: return ["dailymotion.com", "dai.ly"]
        case .vk: return ["vk.com", "vk.ru", "vkvideo.ru"]
        case .streamable: return ["streamable.com"]
        case .loom: return ["loom.com"]
        case .rutube: return ["rutube.ru"]
        case .xiaohongshu: return ["xiaohongshu.com", "xhslink.com"]
        }
    }
}

enum SocialLinkDetector {
    /// The social platform a link belongs to, or nil for an ordinary web page.
    static func platform(for url: URL) -> SocialPlatform? {
        guard let host = url.host?.lowercased() else { return nil }
        for platform in SocialPlatform.allCases {
            for domain in platform.domains where host == domain || host.hasSuffix("." + domain) {
                return platform
            }
        }
        return nil
    }
}

// MARK: - Models

/// A shared link that needs the "Browser or Downloader?" decision.
struct SharedLink: Identifiable, Equatable {
    let id = UUID()
    let url: URL
    let platform: SocialPlatform
}

/// Drives the Cobalt sheet opened from the chooser.
struct CobaltRequest: Identifiable {
    let id = UUID()
    let url: URL
}

// MARK: - Chooser sheet

struct SharedLinkChooserSheet: View {
    let link: SharedLink
    let onOpenBrowser: () -> Void
    let onDownload: () -> Void

    @Environment(\.dismiss) private var dismiss
    /// Set after tapping Save to Bookmarks; the sheet closes itself shortly after.
    @State private var savedMessage: String?

    var body: some View {
        ZStack {
            CobaltBackdrop()

            VStack(alignment: .leading, spacing: 0) {
                header
                linkCard

                VStack(spacing: 10) {
                    downloadButton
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
        .presentationDetents([.height(446)])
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
                Image(systemName: link.platform.icon)
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(.white)
            }
            .frame(width: 40, height: 40)

            VStack(alignment: .leading, spacing: 3) {
                Text(link.platform.displayName.uppercased())
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundColor(Design.cyan)
                    .tracking(0.8)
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

    private var downloadButton: some View {
        Button {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            onDownload()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 16, weight: .bold))
                Text("Download")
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

    /// Saves the link to Menu → Bookmarks. Handled here (not via a callback) so the
    /// presenter doesn't need to change.
    private var saveButton: some View {
        Button {
            guard savedMessage == nil else { return }
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            let added = BookmarkStore.shared.add(link.url)
            withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                savedMessage = added ? "Saved" : "Already saved"
            }
            Task {
                try? await Task.sleep(for: .seconds(0.7))
                dismiss()
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: savedMessage == nil ? "bookmark" : "checkmark")
                    .font(.system(size: 16, weight: .bold))
                    .contentTransition(.symbolEffect(.replace))
                Text(savedMessage ?? "Save to Bookmarks")
                    .font(Design.display(15, weight: .bold))
            }
            .foregroundColor(savedMessage == nil ? Design.textPrimary : Design.cyan)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 15)
            .background(Design.cardFill)
            .clipShape(Capsule())
            .overlay(Capsule().stroke(savedMessage == nil ? Design.cardStroke : Design.cyan.opacity(0.6), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private var browserButton: some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            onOpenBrowser()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "safari")
                    .font(.system(size: 16, weight: .bold))
                Text("Open in Browser")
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
