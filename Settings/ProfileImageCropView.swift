//
//  ProfileImageCropView.swift
//  Circular "Move and Scale" crop screen for the Settings profile photo.
//
//  Pan + pinch (double-tap toggles zoom) a photo under a circular window; the
//  result is a square (<= 1024px) — the avatar view clips it to a circle.
//  Present with .fullScreenCover and handle `onDone` / `onCancel`.
//

import SwiftUI
import UIKit

// MARK: - Image prep

private extension UIImage {
    /// One redraw that (a) bakes in orientation so pixel math matches what's
    /// displayed and (b) caps the longest side, so a 12–48MP photo doesn't make
    /// pan/zoom heavy. No-op when neither is needed.
    func preparedForCrop(maxPixel: CGFloat = 3000) -> UIImage {
        let longest = max(size.width, size.height) * scale
        let ratio = longest > maxPixel ? maxPixel / longest : 1
        guard imageOrientation != .up || ratio < 1 else { return self }

        let target = CGSize(width: size.width * ratio, height: size.height * ratio)
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = false
        return UIGraphicsImageRenderer(size: target, format: format).image { _ in
            draw(in: CGRect(origin: .zero, size: target))
        }
    }
}

// MARK: - View

struct ProfileImageCropView: View {
    let image: UIImage
    let onCancel: () -> Void
    let onDone: (UIImage) -> Void

    @State private var zoom: CGFloat = 1
    @State private var pinch: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var drag: CGSize = .zero

    private let maxZoom: CGFloat = 6
    private let doubleTapZoom: CGFloat = 2.5
    private let outputSide: CGFloat = 1024

    init(image: UIImage, onCancel: @escaping () -> Void, onDone: @escaping (UIImage) -> Void) {
        self.image = image.preparedForCrop()
        self.onCancel = onCancel
        self.onDone = onDone
    }

    // MARK: Geometry

    private var pixelSize: CGSize {
        if let cg = image.cgImage { return CGSize(width: cg.width, height: cg.height) }
        return CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
    }

    /// Size the photo is drawn at: its shorter side equals the crop window at zoom 1.
    private func displaySize(side: CGFloat, zoom: CGFloat) -> CGSize {
        let px = pixelSize
        let base = side / max(min(px.width, px.height), 1)
        return CGSize(width: px.width * base * zoom, height: px.height * base * zoom)
    }

    /// Keeps the crop window fully covered by the photo (no empty edges).
    private func clamped(_ o: CGSize, side: CGFloat, zoom: CGFloat) -> CGSize {
        let d = displaySize(side: side, zoom: zoom)
        let mx = max((d.width - side) / 2, 0)
        let my = max((d.height - side) / 2, 0)
        return CGSize(width: min(max(o.width, -mx), mx), height: min(max(o.height, -my), my))
    }

    private func clampedZoom(_ z: CGFloat) -> CGFloat { min(max(z, 1), maxZoom) }

    /// The real device safe-area insets (status bar / Dynamic Island, home indicator).
    /// This screen is presented in a context where SwiftUI's own safe area can come
    /// back as 0, which put Cancel / Choose *under* the clock and battery where
    /// they can't be tapped — so the padding is derived from the window instead.
    private var windowInsets: UIEdgeInsets {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first(where: \.isKeyWindow)?.safeAreaInsets ?? .zero
    }

    private func liveState(side: CGFloat) -> (zoom: CGFloat, offset: CGSize) {
        let z = clampedZoom(zoom * pinch)
        let raw = CGSize(width: offset.width + drag.width, height: offset.height + drag.height)
        return (z, clamped(raw, side: side, zoom: z))
    }

    // MARK: Body

    var body: some View {
        GeometryReader { geo in
            // `geo` is the safe-area-respecting size, so the top bar sits below
            // the status bar; the black backdrop is applied outside as a background.
            let side = min(geo.size.width - 40, 380)
            let live = liveState(side: side)
            let display = displaySize(side: side, zoom: live.zoom)

            // Only pad for what the layout hasn't already excluded: if this view
            // already starts below the status bar, minY covers it and the pad is 0.
            let frame = geo.frame(in: .global)
            let screenHeight = UIScreen.main.bounds.height
            let topPad = max(windowInsets.top - frame.minY, 0)
            let bottomPad = max(windowInsets.bottom - (screenHeight - frame.maxY), 0)

            VStack(spacing: 0) {
                // Solid + on top (zIndex): even if the photo ever draws past its
                // viewport, it can't sit over — or take taps from — Cancel/Choose.
                topBar(side: side)
                    .padding(.top, topPad)
                    .background(Color.black.ignoresSafeArea(edges: .top))
                    .zIndex(1)

                Spacer(minLength: 0)

                cropArea(side: side, display: display, offset: live.offset)
                    .gesture(dragGesture(side: side))
                    .simultaneousGesture(magnifyGesture(side: side))
                    .simultaneousGesture(doubleTapGesture(side: side))

                Spacer(minLength: 0)

                Button("Reset") {
                    withAnimation(.easeOut(duration: 0.2)) {
                        zoom = 1; pinch = 1; offset = .zero; drag = .zero
                    }
                }
                .font(.system(size: 15, weight: .medium))
                .foregroundColor(.white.opacity(0.7))
                .padding(.horizontal, 24)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
                .padding(.bottom, 20 + bottomPad)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
    }

    private func topBar(side: CGFloat) -> some View {
        HStack {
            Button("Cancel", action: onCancel)
                .foregroundColor(.white)
                .padding(.vertical, 10)
                .padding(.trailing, 14)
                .contentShape(Rectangle())

            Spacer()

            Text("Move and Scale")
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(.white)

            Spacer()

            Button("Choose") { finish(side: side) }
                .fontWeight(.semibold)
                .foregroundColor(.blue)
                .padding(.vertical, 10)
                .padding(.leading, 14)
                .contentShape(Rectangle())
        }
        .font(.system(size: 16))
        .padding(.horizontal, 20)
        .padding(.top, 6)
    }

    /// The crop viewport. Its size is fixed up front by a clear spacer, and the
    /// photo/dim/ring are *overlays* on it — so an enormous (zoomed or portrait)
    /// photo can never grow the layout, then it is clipped to exactly this area.
    /// (Previously the photo sized the ZStack first and the clip happened at that
    /// huge size, so the photo spilled over the Cancel/Choose bar and took its taps.)
    private func cropArea(side: CGFloat, display: CGSize, offset: CGSize) -> some View {
        Color.clear
            .frame(maxWidth: .infinity)
            .frame(height: side + 90)
            .overlay {
                Image(uiImage: image)
                    .resizable()
                    .frame(width: display.width, height: display.height)
                    .offset(offset)
                    .allowsHitTesting(false)
            }
            .overlay {
                // Dim everything outside the circular window.
                Rectangle()
                    .fill(Color.black.opacity(0.62))
                    .mask {
                        Rectangle()
                            .overlay {
                                Circle()
                                    .frame(width: side, height: side)
                                    .blendMode(.destinationOut)
                            }
                            .compositingGroup()
                    }
                    .allowsHitTesting(false)
            }
            .overlay {
                Circle()
                    .stroke(Color.white.opacity(0.85), lineWidth: 1.5)
                    .frame(width: side, height: side)
                    .allowsHitTesting(false)
            }
            .clipShape(Rectangle())
            .contentShape(Rectangle())
            .zIndex(0)
    }

    // MARK: Gestures

    private func dragGesture(side: CGFloat) -> some Gesture {
        DragGesture()
            .onChanged { drag = $0.translation }
            .onEnded { value in
                offset = clamped(
                    CGSize(width: offset.width + value.translation.width,
                           height: offset.height + value.translation.height),
                    side: side, zoom: clampedZoom(zoom)
                )
                drag = .zero
            }
    }

    private func magnifyGesture(side: CGFloat) -> some Gesture {
        MagnifyGesture()
            .onChanged { pinch = $0.magnification }
            .onEnded { value in
                zoom = clampedZoom(zoom * value.magnification)
                pinch = 1
                offset = clamped(offset, side: side, zoom: zoom)
            }
    }

    private func doubleTapGesture(side: CGFloat) -> some Gesture {
        TapGesture(count: 2).onEnded {
            withAnimation(.easeInOut(duration: 0.25)) {
                zoom = zoom > 1.01 ? 1 : doubleTapZoom
                offset = clamped(offset, side: side, zoom: zoom)
            }
        }
    }

    // MARK: Output

    private func finish(side: CGFloat) {
        let live = liveState(side: side)
        onDone(croppedImage(side: side, zoom: live.zoom, offset: live.offset) ?? image)
    }

    /// Maps the on-screen crop window back to photo pixels and renders a square.
    private func croppedImage(side: CGFloat, zoom: CGFloat, offset: CGSize) -> UIImage? {
        guard let cg = image.cgImage else { return nil }
        let d = displaySize(side: side, zoom: zoom)
        let pxPerPoint = pixelSize.width / d.width

        let x = ((d.width - side) / 2 - offset.width) * pxPerPoint
        let y = ((d.height - side) / 2 - offset.height) * pxPerPoint
        let w = side * pxPerPoint
        let bounds = CGRect(origin: .zero, size: pixelSize)
        let rect = CGRect(x: x, y: y, width: w, height: w).integral.intersection(bounds)
        guard !rect.isEmpty, let piece = cg.cropping(to: rect) else { return nil }

        let out = min(outputSide, CGFloat(min(piece.width, piece.height)))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        return UIGraphicsImageRenderer(size: CGSize(width: out, height: out), format: format).image { _ in
            UIImage(cgImage: piece).draw(in: CGRect(x: 0, y: 0, width: out, height: out))
        }
    }
}
