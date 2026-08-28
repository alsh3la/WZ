//
//  VideoGridView.swift
//  Grid view mode for VideoViewController — the compositional layout section
//  and the cell used to render each thumbnail in the grid.
//
//  Fully isolated from VideoViewController: `VideoGridLayout` is a
//  standalone enum and `VideoGridCell` a standalone cell type. Neither
//  reads or captures `self`, `viewMode`, or any other state owned by
//  VideoViewController, and neither references any type declared there
//  (the cell used to take a `VideoViewMode` parameter it never even
//  read — that's gone now). VideoViewController only calls
//  `VideoGridLayout.makeSection(env:)` and dequeues `VideoGridCell` by
//  its `reuseID` string, so nothing about this file's geometry or cell
//  behavior can be affected by anything in that controller, and nothing
//  in this file needs to change if that controller's internals change.
//
//  Fixed 2-per-row layout: `columnCount` is a flat constant, not derived
//  from the environment, so the grid is always exactly 2 items wide
//  regardless of size class or rotation — never more.
//
//  Overlap-proofing: every cell's visible thumbnail sits inside a fixed
//  `itemSpacing` inset on ALL FOUR sides of its own layout slot (not a
//  shared inter-item/inter-group spacing value split across neighbors).
//  Two adjacent cells can only ever touch if their combined insets shrink
//  to zero, which they never do — so there is a hard, guaranteed gap
//  between every cell and its neighbors in both directions, independent
//  of anything UIKit's spacing APIs are doing. Row height and column
//  width are pure fractions of the section's own width (no `.absolute()`
//  sizing, no `env.container.contentSize` reads) — the width/height
//  fractions are set to cancel out to a perfect square regardless of how
//  wide the section ends up being, so every cell is guaranteed square
//  with no measurement race and no chance of a stretched or overlapping
//  thumbnail.
//

import UIKit
import Photos

// MARK: - Grid Layout

/// Builds the grid section on its own — no dependency on VideoViewController.
enum VideoGridLayout {
    /// Always exactly 2 videos per row.
    static let columnCount = 2
    /// Visible gap reserved around every cell, on all four sides.
    static let itemSpacing: CGFloat = 12
    /// Margin between the grid and the screen edges.
    static let outerInset: CGFloat = 16

    static func makeSection(env: NSCollectionLayoutEnvironment) -> NSCollectionLayoutSection {
        // Square cells: item width is a fraction of the row's width; item
        // height is `.fractionalHeight(1.0)` of that same row, and the
        // row's own height is set to the *same* fraction of the section's
        // width — so width and height cancel out to a perfect square
        // regardless of how wide the section actually ends up being.
        let item = NSCollectionLayoutItem(layoutSize: .init(
            widthDimension: .fractionalWidth(1.0 / CGFloat(columnCount)),
            heightDimension: .fractionalHeight(1.0)
        ))
        // The full spacing value on every edge of every item — see the
        // overlap-proofing note above. This is what actually guarantees
        // the gap between cells; it's never relaxed or overridden below.
        item.contentInsets = .init(
            top: itemSpacing, leading: itemSpacing,
            bottom: itemSpacing, trailing: itemSpacing
        )

        let row = NSCollectionLayoutGroup.horizontal(
            layoutSize: .init(
                widthDimension: .fractionalWidth(1.0),
                heightDimension: .fractionalWidth(1.0 / CGFloat(columnCount))
            ),
            subitem: item,
            count: columnCount
        )

        let section = NSCollectionLayoutSection(group: row)
        // Each edge item already carries a full `itemSpacing` inset on its
        // outer edge, so pull the section's own margin in by that much —
        // otherwise the screen edge would show double the gap the grid
        // uses everywhere else.
        section.contentInsets = .init(
            top: outerInset - itemSpacing, leading: outerInset - itemSpacing,
            bottom: 8, trailing: outerInset - itemSpacing
        )
        return section
    }
}

// MARK: - VideoGridCell

final class VideoGridCell: UICollectionViewCell, SelectableVideoCell {
    static let reuseID = "VideoGridCell"

    private var isSelectingMode = false
    var currentAssetID: String?
    var thumbnailRequestID: PHImageRequestID?
    private let thumbnailView = UIImageView()
    private let durationLabel = UILabel()
    private let sizeLabel = UILabel()
    private let checkmarkBadge = UIImageView()
    private let scrimLayer = CAGradientLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.translatesAutoresizingMaskIntoConstraints = false
        backgroundColor = .clear

        // Glass thumbnail: rounded corners + hairline stroke, matching the
        // list cell's card treatment.
        // .scaleAspectFit shows the whole delivered frame (see the aspectFit
        // request in VideoViewController.requestThumbnail) rather than
        // cropping into it a second time — a square backgroundColor fills
        // any letterboxed edges so it never looks like empty space.
        thumbnailView.contentMode = .scaleAspectFit
        thumbnailView.clipsToBounds = true
        thumbnailView.layer.cornerRadius = 12
        thumbnailView.layer.cornerCurve = .continuous
        thumbnailView.layer.borderWidth = 1
        thumbnailView.layer.borderColor = Palette.cardStroke.cgColor
        thumbnailView.backgroundColor = UIColor.white.withAlphaComponent(0.06)
        thumbnailView.translatesAutoresizingMaskIntoConstraints = false

        // Bottom scrim so the duration/size labels stay legible over any thumbnail.
        scrimLayer.colors = [
            UIColor.clear.cgColor,
            UIColor.black.withAlphaComponent(0.7).cgColor
        ]
        scrimLayer.startPoint = .init(x: 0.5, y: 0.6)
        scrimLayer.endPoint = .init(x: 0.5, y: 1)
        thumbnailView.layer.addSublayer(scrimLayer)

        // Data point → monospaced, per the theme's "Data & Metrics" spec.
        durationLabel.font = .monospacedSystemFont(ofSize: 10, weight: .bold)
        durationLabel.textColor = .white
        durationLabel.translatesAutoresizingMaskIntoConstraints = false

        sizeLabel.font = .monospacedSystemFont(ofSize: 9, weight: .semibold)
        sizeLabel.textColor = .white.withAlphaComponent(0.85)
        sizeLabel.translatesAutoresizingMaskIntoConstraints = false

        checkmarkBadge.contentMode = .scaleAspectFit
        checkmarkBadge.tintColor = UIColor.white.withAlphaComponent(0.5)
        checkmarkBadge.backgroundColor = Palette.background
        checkmarkBadge.layer.cornerRadius = 12
        checkmarkBadge.clipsToBounds = true
        checkmarkBadge.alpha = 0
        checkmarkBadge.translatesAutoresizingMaskIntoConstraints = false

        // thumbnailView fills contentView; the real overlap guarantee comes
        // from the layout section's per-item insets above, not from margins
        // inside the cell itself.
        contentView.addSubview(thumbnailView)
        thumbnailView.addSubview(durationLabel)
        thumbnailView.addSubview(sizeLabel)
        contentView.addSubview(checkmarkBadge)

        NSLayoutConstraint.activate([
            thumbnailView.topAnchor.constraint(equalTo: contentView.topAnchor),
            thumbnailView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            thumbnailView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            thumbnailView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),

            durationLabel.trailingAnchor.constraint(equalTo: thumbnailView.trailingAnchor, constant: -6),
            durationLabel.bottomAnchor.constraint(equalTo: thumbnailView.bottomAnchor, constant: -6),

            sizeLabel.leadingAnchor.constraint(equalTo: thumbnailView.leadingAnchor, constant: 6),
            sizeLabel.bottomAnchor.constraint(equalTo: thumbnailView.bottomAnchor, constant: -6),

            checkmarkBadge.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 6),
            checkmarkBadge.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 6),
            checkmarkBadge.widthAnchor.constraint(equalToConstant: 24),
            checkmarkBadge.heightAnchor.constraint(equalToConstant: 24)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        scrimLayer.frame = thumbnailView.bounds
        if let gradient = checkmarkBadge.layer.sublayers?.first(where: { $0 is CAGradientLayer }) {
            gradient.frame = checkmarkBadge.bounds
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        thumbnailView.image = nil
        checkmarkBadge.alpha = 0
        setCardSelected(false)
        currentAssetID = nil
        thumbnailRequestID = nil
    }

    func configure(with asset: PHAsset, fileSize: Int64) {
        currentAssetID = asset.localIdentifier
        durationLabel.text = VideoGridCell.formattedDuration(asset.duration)
        if fileSize > 0 {
            sizeLabel.text = VideoGridCell.byteFormatter.string(fromByteCount: fileSize)
        } else if fileSize < 0 {
            sizeLabel.text = "Unknown"
        } else {
            sizeLabel.text = ""
        }
    }

    func setThumbnail(_ image: UIImage?) { thumbnailView.image = image }
    var currentThumbnail: UIImage? { thumbnailView.image }

    func setSelectingMode(_ selecting: Bool) {
        isSelectingMode = selecting
        UIView.animate(withDuration: 0.22) {
            self.checkmarkBadge.alpha = selecting ? 1 : 0
        }
        if !selecting { setCardSelected(false) }
    }

    func setSelected(_ selected: Bool, animated: Bool) {
        let apply = { self.setCardSelected(selected) }
        if animated { UIView.animate(withDuration: 0.15, animations: apply) }
        else { apply() }
    }

    private func setCardSelected(_ selected: Bool) {
        let symbol = selected ? "checkmark.circle.fill" : "circle"
        checkmarkBadge.image = UIImage(systemName: symbol)
        checkmarkBadge.tintColor = selected ? .white : UIColor.white.withAlphaComponent(0.5)
        if selected {
            Palette.applySignatureGradient(to: checkmarkBadge, cornerRadius: checkmarkBadge.bounds.width / 2)
        } else {
            checkmarkBadge.layer.sublayers?.first(where: { $0 is CAGradientLayer })?.removeFromSuperlayer()
        }
        thumbnailView.layer.borderColor = (selected ? Palette.accent : Palette.cardStroke).cgColor
        thumbnailView.layer.borderWidth = selected ? 2 : 1
    }

    private static let byteFormatter: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.allowedUnits = [.useMB, .useGB, .useKB]; f.countStyle = .file; return f
    }()
    private static func formattedDuration(_ seconds: TimeInterval) -> String {
        let t = Int(seconds.rounded())
        if t >= 3600 { return String(format: "%d:%02d:%02d", t/3600, (t%3600)/60, t%60) }
        return String(format: "%d:%02d", t/60, t%60)
    }
}
