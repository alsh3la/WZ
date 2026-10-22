//
//  VideoGridView.swift
//  Grid view mode for VideoViewController — the compositional layout section
//  and the cell used to render each thumbnail in the grid.
//
//  Fully isolated from VideoViewController: `VideoGridLayout` is a standalone
//  enum and `VideoGridCell` a standalone cell type. VideoViewController only
//  calls `VideoGridLayout.makeSection(env:)` and dequeues `VideoGridCell` by
//  its `reuseID`.
//
//  Fixed 2-per-row layout: `columnCount` is a flat constant, so the grid is
//  always exactly 2 items wide regardless of size class or rotation.
//
//  Overlap-proofing: every cell's thumbnail sits inside a fixed `itemSpacing`
//  inset on ALL FOUR sides of its own slot, and row height / column width are
//  pure fractions of the section width that cancel out to a perfect square —
//  no measurement race, no stretched or overlapping thumbnails.
//
//  Colors come from `Palette` (VideoViewController.swift), which follows the
//  Accent Theme chosen in Settings.
//

import UIKit
import Photos

// MARK: - Grid Layout

enum VideoGridLayout {
    /// Always exactly 2 videos per row.
    static let columnCount = 2
    /// Visible gap reserved around every cell, on all four sides.
    static let itemSpacing: CGFloat = 12
    /// Margin between the grid and the screen edges.
    static let outerInset: CGFloat = 16

    static func makeSection(env: NSCollectionLayoutEnvironment) -> NSCollectionLayoutSection {
        let item = NSCollectionLayoutItem(layoutSize: .init(
            widthDimension: .fractionalWidth(1.0 / CGFloat(columnCount)),
            heightDimension: .fractionalHeight(1.0)
        ))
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
        // Edge items already carry a full `itemSpacing` inset, so pull the
        // section margin in by that much to keep the screen-edge gap equal.
        section.contentInsets = .init(
            top: outerInset - itemSpacing, leading: outerInset - itemSpacing,
            bottom: 8, trailing: outerInset - itemSpacing
        )
        return section
    }
}

// MARK: - VideoShimmerView

/// Skeleton placeholder with a sweeping highlight. Shared by the grid and list cells.
/// `setActive(false)` hides it. Animation restarts itself when the view re-enters a
/// window (cells scrolling back in, app returning from the background) and is
/// skipped entirely when Reduce Motion is on.
final class VideoShimmerView: UIView {
    private let gradient = CAGradientLayer()
    private var isActiveShimmer = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor.white.withAlphaComponent(0.06)
        clipsToBounds = true
        layer.cornerCurve = .continuous
        layer.cornerRadius = 6
        isUserInteractionEnabled = false
        isHidden = true
        translatesAutoresizingMaskIntoConstraints = false

        gradient.colors = [UIColor.clear.cgColor,
                           UIColor.white.withAlphaComponent(0.14).cgColor,
                           UIColor.clear.cgColor]
        gradient.locations = [0, 0.5, 1]
        gradient.startPoint = CGPoint(x: -1, y: 0.5)
        gradient.endPoint = CGPoint(x: 0, y: 0.5)
        layer.addSublayer(gradient)
    }
    required init?(coder: NSCoder) { fatalError() }

    func setActive(_ on: Bool) {
        isActiveShimmer = on
        isHidden = !on
        refreshAnimation()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        gradient.frame = bounds
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        refreshAnimation()
    }

    private func refreshAnimation() {
        gradient.removeAnimation(forKey: "shimmer")
        guard isActiveShimmer, window != nil, !UIAccessibility.isReduceMotionEnabled else { return }
        let start = CABasicAnimation(keyPath: "startPoint")
        start.fromValue = CGPoint(x: -1, y: 0.5)
        start.toValue = CGPoint(x: 1, y: 0.5)
        let end = CABasicAnimation(keyPath: "endPoint")
        end.fromValue = CGPoint(x: 0, y: 0.5)
        end.toValue = CGPoint(x: 2, y: 0.5)
        let group = CAAnimationGroup()
        group.animations = [start, end]
        group.duration = 1.4
        group.repeatCount = .infinity
        group.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        gradient.add(group, forKey: "shimmer")
    }
}

// MARK: - ChipLabel

/// Monospaced status chip (duration / size) — same look as the list row's duration chip.
private final class ChipLabel: UILabel {
    private let insets = UIEdgeInsets(top: 2, left: 5, bottom: 2, right: 5)

    override init(frame: CGRect) {
        super.init(frame: frame)
        font = .monospacedSystemFont(ofSize: 10, weight: .bold)
        textColor = .white
        backgroundColor = UIColor.black.withAlphaComponent(0.65)
        layer.cornerRadius = 5
        layer.cornerCurve = .continuous
        clipsToBounds = true
        translatesAutoresizingMaskIntoConstraints = false
    }
    required init?(coder: NSCoder) { fatalError() }

    override func drawText(in rect: CGRect) { super.drawText(in: rect.inset(by: insets)) }

    override var intrinsicContentSize: CGSize {
        let s = super.intrinsicContentSize
        return CGSize(width: s.width + insets.left + insets.right,
                      height: s.height + insets.top + insets.bottom)
    }
}

// MARK: - FlexibleImageView

/// Image view that never reports its image's size to Auto Layout, so a large
/// thumbnail can't push the cell (or its neighbors) out of the grid slot.
private final class FlexibleImageView: UIImageView {
    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: UIView.noIntrinsicMetric)
    }
    override init(frame: CGRect) {
        super.init(frame: frame)
        setContentHuggingPriority(.defaultLow, for: .horizontal)
        setContentHuggingPriority(.defaultLow, for: .vertical)
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        setContentCompressionResistancePriority(.defaultLow, for: .vertical)
    }
    required init?(coder: NSCoder) { fatalError() }
}

// MARK: - VideoGridCell

final class VideoGridCell: UICollectionViewCell, SelectableVideoCell {
    static let reuseID = "VideoGridCell"

    var currentAssetID: String?
    var thumbnailRequestID: PHImageRequestID?
    private let thumbnailView = FlexibleImageView(frame: .zero)
    private let selectionWash = UIView()
    private let durationChip = ChipLabel()
    private let sizeChip = ChipLabel()
    private let sizeShimmer = VideoShimmerView()
    private let thumbShimmer = VideoShimmerView()
    private let checkmarkBadge = UIImageView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        // contentView must keep its autoresizing mask so it always tracks the cell's
        // layout-assigned frame; otherwise the image's pixel size sizes the cell.
        contentView.clipsToBounds = true
        backgroundColor = .clear

        // Glass thumbnail: rounded corners + hairline stroke, like the list card.
        // aspectFit shows the whole delivered frame (see requestThumbnail in the
        // controller); the faint fill covers any letterboxed edges.
        thumbnailView.contentMode = .scaleAspectFit
        thumbnailView.clipsToBounds = true
        thumbnailView.layer.cornerRadius = 14
        thumbnailView.layer.cornerCurve = .continuous
        thumbnailView.layer.borderWidth = 1
        thumbnailView.layer.borderColor = Palette.cardStroke.cgColor
        thumbnailView.backgroundColor = Palette.card
        thumbnailView.translatesAutoresizingMaskIntoConstraints = false

        // Accent wash shown while selected.
        selectionWash.backgroundColor = Palette.accent.withAlphaComponent(0.18)
        selectionWash.alpha = 0
        selectionWash.isUserInteractionEnabled = false
        selectionWash.translatesAutoresizingMaskIntoConstraints = false

        checkmarkBadge.contentMode = .scaleAspectFit
        checkmarkBadge.layer.cornerRadius = 12
        checkmarkBadge.clipsToBounds = true
        checkmarkBadge.alpha = 0
        checkmarkBadge.translatesAutoresizingMaskIntoConstraints = false

        contentView.addSubview(thumbnailView)
        thumbnailView.addSubview(thumbShimmer)
        thumbnailView.addSubview(selectionWash)
        thumbnailView.addSubview(durationChip)
        thumbnailView.addSubview(sizeChip)
        thumbnailView.addSubview(sizeShimmer)
        sizeShimmer.layer.cornerRadius = 5
        contentView.addSubview(checkmarkBadge)

        NSLayoutConstraint.activate([
            thumbnailView.topAnchor.constraint(equalTo: contentView.topAnchor),
            thumbnailView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            thumbnailView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            thumbnailView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),

            selectionWash.topAnchor.constraint(equalTo: thumbnailView.topAnchor),
            selectionWash.leadingAnchor.constraint(equalTo: thumbnailView.leadingAnchor),
            selectionWash.trailingAnchor.constraint(equalTo: thumbnailView.trailingAnchor),
            selectionWash.bottomAnchor.constraint(equalTo: thumbnailView.bottomAnchor),

            thumbShimmer.topAnchor.constraint(equalTo: thumbnailView.topAnchor),
            thumbShimmer.leadingAnchor.constraint(equalTo: thumbnailView.leadingAnchor),
            thumbShimmer.trailingAnchor.constraint(equalTo: thumbnailView.trailingAnchor),
            thumbShimmer.bottomAnchor.constraint(equalTo: thumbnailView.bottomAnchor),

            sizeShimmer.leadingAnchor.constraint(equalTo: thumbnailView.leadingAnchor, constant: 6),
            sizeShimmer.bottomAnchor.constraint(equalTo: thumbnailView.bottomAnchor, constant: -6),
            sizeShimmer.widthAnchor.constraint(equalToConstant: 54),
            sizeShimmer.heightAnchor.constraint(equalToConstant: 18),

            durationChip.trailingAnchor.constraint(equalTo: thumbnailView.trailingAnchor, constant: -6),
            durationChip.bottomAnchor.constraint(equalTo: thumbnailView.bottomAnchor, constant: -6),

            sizeChip.leadingAnchor.constraint(equalTo: thumbnailView.leadingAnchor, constant: 6),
            sizeChip.bottomAnchor.constraint(equalTo: thumbnailView.bottomAnchor, constant: -6),
            sizeChip.trailingAnchor.constraint(lessThanOrEqualTo: durationChip.leadingAnchor, constant: -4),

            checkmarkBadge.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 8),
            checkmarkBadge.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 8),
            checkmarkBadge.widthAnchor.constraint(equalToConstant: 24),
            checkmarkBadge.heightAnchor.constraint(equalToConstant: 24)
        ])

        sizeChip.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        setCardSelected(false)
    }

    required init?(coder: NSCoder) { fatalError() }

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
        durationChip.text = VideoGridCell.formattedDuration(asset.duration)
        if fileSize > 0 {
            sizeChip.text = VideoGridCell.byteFormatter.string(fromByteCount: fileSize)
        } else if fileSize < 0 {
            sizeChip.text = "Unknown"
        } else {
            sizeChip.text = ""
        }
        // fileSize == 0 means "still resolving": show a skeleton chip instead of text.
        sizeShimmer.setActive(fileSize == 0)
        sizeChip.isHidden = (sizeChip.text ?? "").isEmpty
        thumbShimmer.setActive(thumbnailView.image == nil)
    }

    func setThumbnail(_ image: UIImage?) {
        thumbnailView.image = image
        thumbShimmer.setActive(image == nil)
    }
    var currentThumbnail: UIImage? { thumbnailView.image }

    func setSelectingMode(_ selecting: Bool) {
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
        // Filled look = accent glyph on a white disc. (A gradient sublayer would
        // paint over the symbol, since sublayers draw above a layer's contents.)
        checkmarkBadge.image = UIImage(systemName: selected ? "checkmark.circle.fill" : "circle")
        checkmarkBadge.tintColor = selected ? Palette.accent : UIColor.white.withAlphaComponent(0.6)
        checkmarkBadge.backgroundColor = selected ? .white : UIColor.black.withAlphaComponent(0.45)
        selectionWash.alpha = selected ? 1 : 0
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
