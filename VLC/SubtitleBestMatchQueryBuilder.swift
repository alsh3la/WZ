//
//  SubtitleBestMatchQueryBuilder.swift
//  RS Infinity
//
//  Builds a best-guess subtitle search query ("Title Year SxxExx") from the
//  filename of whatever is currently playing, and provides the matching
//  "Best Match Subtitle" row for SubtitlePickerViewController's action section.
//
//  ┌──────────────────────────────────────────────────────────────────┐
//  │  HOW IT WORKS                                                    │
//  │                                                                  │
//  │  1. SubtitleBestMatchQueryBuilder.parse(_:) reads the currently   │
//  │     playing file's name and extracts a clean title, an optional  │
//  │     release year, and an optional season/episode pair.           │
//  │                                                                  │
//  │  2. .searchQuery composes those into a single query string, e.g. │
//  │       "Breaking Bad 2008 S01E01"                                 │
//  │       "The Dark Knight 2008"                                     │
//  │                                                                  │
//  │  3. SubtitlePickerViewController feeds that string straight into │
//  │     SubtitleDownloadBridge.present(movieName:) as the pre-filled │
//  │     search — so the top hit IS the "best suggestion" for the     │
//  │     exact file currently playing.                                │
//  └──────────────────────────────────────────────────────────────────┘

import UIKit

// MARK: - SubtitleBestMatchQueryBuilder

enum SubtitleBestMatchQueryBuilder {

    /// Parsed pieces of a media filename relevant to subtitle search.
    struct ParsedMedia {
        let title:   String
        let year:    Int?
        let season:  Int?
        let episode: Int?

        /// Composed search string, e.g. "Breaking Bad 2008 S01E01" or "The Dark Knight 2008".
        var searchQuery: String {
            var parts = [title]
            if let year { parts.append(String(year)) }
            if let season, let episode {
                parts.append(String(format: "S%02dE%02d", season, episode))
            }
            return parts.joined(separator: " ")
        }
    }

    /// Release-quality / source tokens to strip once the title has been isolated.
    /// Covers the overwhelming majority of scene-release naming conventions.
    private static let noiseTokens: Set<String> = [
        "1080p", "720p", "2160p", "480p", "4k", "uhd", "hdr", "hdr10", "dolby", "vision",
        "bluray", "blu-ray", "bdrip", "brrip", "webrip", "web-dl", "webdl", "web", "dvdrip",
        "hdtv", "hdrip", "x264", "x265", "h264", "h265", "hevc", "avc",
        "aac", "ac3", "dts", "dd5", "atmos", "10bit", "8bit",
        "remux", "proper", "repack", "extended", "unrated", "directors", "cut",
        "multi", "dual", "audio", "subs", "subbed", "yify", "yts", "rarbg"
    ]

    private static let seasonEpisodeRegex = try! NSRegularExpression(
        pattern: #"S(\d{1,2})[\s\._-]?E[Pp]?[\s\._-]?(\d{1,3})|\b(\d{1,2})x(\d{2,3})\b|Season[\s\._-]?(\d{1,2})[^0-9]{0,12}?Episode[\s\._-]?(\d{1,3})"#,
        options: [.caseInsensitive]
    )

    /// Matches a season number from a *folder* name, e.g. "Season 01", "Season.1", or bare "S01".
    private static let folderSeasonRegex = try! NSRegularExpression(
        pattern: #"Season[\s\._-]?(\d{1,2})|\bS(\d{1,2})\b"#,
        options: [.caseInsensitive]
    )

    /// Matches an explicit episode marker on its own, e.g. "E02", "EP02", "Episode 02" —
    /// used when the season came from the parent folder instead of the filename.
    private static let standaloneEpisodeRegex = try! NSRegularExpression(
        pattern: #"Episode[\s\._-]?(\d{1,3})|\bE[Pp]?[\s\._-]?(\d{1,3})\b"#,
        options: [.caseInsensitive]
    )

    /// Bare 1–3 digit token fallback for filenames with no "E"/"Episode" marker at all,
    /// e.g. "Show Name - 02.mkv" sitting inside a "Season 01" folder.
    private static let bareEpisodeNumberRegex = try! NSRegularExpression(
        pattern: #"(?:^|[\s\._-])(\d{1,3})(?:[\s\._-]|$)"#
    )

    /// Common video resolutions — never mistake these for a bare episode number.
    private static let commonResolutionNumbers: Set<Int> = [480, 720, 1080, 2160, 4320]

    private static let yearRegex = try! NSRegularExpression(
        pattern: #"(?<!\d)(19\d{2}|20\d{2})(?!\d)"#
    )

    /// Parses a media file (by URL) into title / year / season / episode.
    ///
    /// Tries the filename first. If it has no full season+episode marker,
    /// falls back to reading the season out of the *parent folder* name
    /// (e.g. "Season 01") combined with a standalone episode number in the
    /// filename — a very common layout for organised TV libraries where
    /// individual episode files are just named "02 - Title.mkv".
    static func parse(_ url: URL) -> ParsedMedia {
        let fileName = url.deletingPathExtension().lastPathComponent
        var media = parse(fileName: fileName)

        guard media.season == nil else { return media }

        let folderName = url.deletingLastPathComponent().lastPathComponent
        guard let folderSeason = seasonNumber(fromFolder: folderName) else { return media }
        guard let ep = standaloneEpisodeNumber(in: fileName) else { return media }

        media = ParsedMedia(title: media.title, year: media.year, season: folderSeason, episode: ep)
        return media
    }

    /// Parses a raw filename (no extension needed) into title / year / season / episode.
    static func parse(fileName rawName: String) -> ParsedMedia {
        let name = rawName as NSString
        let fullRange = NSRange(location: 0, length: name.length)

        // ── Season / Episode ────────────────────────────────────────────
        var season: Int?, episode: Int?
        var cutoffIndex = name.length   // title ends at the earliest marker we find

        if let m = seasonEpisodeRegex.firstMatch(in: rawName, range: fullRange) {
            cutoffIndex = min(cutoffIndex, m.range.location)
            // Group pairs: (1,2) = "S01E02"/"S01.EP02" form, (3,4) = "1x02" form,
            // (5,6) = spelled-out "Season 1 Episode 2" form.
            for pair in [(1, 2), (3, 4), (5, 6)] {
                if let sRange = Range(m.range(at: pair.0), in: rawName), let s = Int(rawName[sRange]),
                   let eRange = Range(m.range(at: pair.1), in: rawName), let e = Int(rawName[eRange]) {
                    season = s; episode = e
                    break
                }
            }
        }

        // ── Year ─────────────────────────────────────────────────────────
        var year: Int?
        if let m = yearRegex.firstMatch(in: rawName, range: fullRange),
           let yRange = Range(m.range, in: rawName), let y = Int(rawName[yRange]) {
            year = y
            cutoffIndex = min(cutoffIndex, m.range.location)
        }

        // ── Title ────────────────────────────────────────────────────────
        let titleRaw = (cutoffIndex < name.length)
            ? name.substring(to: cutoffIndex)
            : rawName

        let title = cleanTitle(titleRaw)

        return ParsedMedia(
            title: title.isEmpty ? rawName : title,
            year: year,
            season: season,
            episode: episode
        )
    }

    /// Extracts a season number from a folder name like "Season 01" or bare "S01".
    private static func seasonNumber(fromFolder folderName: String) -> Int? {
        let range = NSRange(location: 0, length: (folderName as NSString).length)
        guard let m = folderSeasonRegex.firstMatch(in: folderName, range: range) else { return nil }
        for g in [1, 2] {
            if let r = Range(m.range(at: g), in: folderName), let v = Int(folderName[r]) { return v }
        }
        return nil
    }

    /// Extracts a standalone episode number from a filename that has no season marker,
    /// e.g. "02 - Pilot" or "Show Name - E02". Prefers an explicit E/Episode marker;
    /// falls back to a bare digit token, rejecting anything that looks like a
    /// resolution (1080, 720…) or a year.
    private static func standaloneEpisodeNumber(in fileName: String) -> Int? {
        let range = NSRange(location: 0, length: (fileName as NSString).length)

        if let m = standaloneEpisodeRegex.firstMatch(in: fileName, range: range) {
            for g in [1, 2] {
                if let r = Range(m.range(at: g), in: fileName), let v = Int(fileName[r]) { return v }
            }
        }

        var found: Int?
        bareEpisodeNumberRegex.enumerateMatches(in: fileName, range: range) { match, _, stop in
            guard let match,
                  let r = Range(match.range(at: 1), in: fileName),
                  let v = Int(fileName[r]) else { return }
            guard v > 0, !commonResolutionNumbers.contains(v), !(1900...2099).contains(v) else { return }
            found = v
            stop.pointee = true
        }
        return found
    }

    /// Normalises separators, strips quality/source noise tokens, and collapses whitespace.
    private static func cleanTitle(_ raw: String) -> String {
        var s = raw
            .replacingOccurrences(of: ".", with: " ")
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")

        let words = s.split(separator: " ").map(String.init)
        let filtered = words.filter { !noiseTokens.contains($0.lowercased()) }
        s = filtered.joined(separator: " ")

        // Collapse repeated whitespace and trim.
        while s.contains("  ") { s = s.replacingOccurrences(of: "  ", with: " ") }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - ══════════════════════════════════════════════════
// MARK: SPBestMatchCell  — "Best Match Subtitle" action row
// MARK: ══════════════════════════════════════════════════

/// Third action row, shown right under "Download Subtitle". Same visual
/// language as SPDownloadCell, but tagged "AUTO" to signal it searches
/// automatically using the currently-playing file's name/year/episode
/// instead of requiring the user to type anything.
final class SPBestMatchCell: UITableViewCell {
    static let reuseID = "SPBestMatchCell"

    private let iconBg      = UIView()
    private let iconView    = UIImageView()
    private let nameLabel   = UILabel()
    private let detailLabel = UILabel()
    private let tagLabel    = UILabel()
    let spinner             = UIActivityIndicatorView(style: .medium)

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        setup()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func setup() {
        backgroundColor             = .clear
        contentView.backgroundColor = .clear
        selectionStyle              = .none

        let sel = UIView()
        sel.backgroundColor = DS.accentDim
        selectedBackgroundView = sel

        // Icon background — accent-tinted circle, matches SPDownloadCell's language
        iconBg.backgroundColor    = DS.accent.withAlphaComponent(0.15)
        iconBg.layer.cornerRadius = 14
        iconBg.layer.borderWidth  = 1
        iconBg.layer.borderColor  = DS.accent.withAlphaComponent(0.3).cgColor
        iconBg.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(iconBg)

        iconView.image = UIImage(
            systemName: "wand.and.stars",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .medium))
        iconView.tintColor   = DS.accent
        iconView.contentMode = .scaleAspectFit
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconBg.addSubview(iconView)

        nameLabel.text      = "Best Match Subtitle"
        nameLabel.font      = .systemFont(ofSize: 15, weight: .medium)
        nameLabel.textColor = DS.textPrimary
        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(nameLabel)

        // Secondary line — shows the guessed query once configure(fileURL:) runs
        detailLabel.font          = .systemFont(ofSize: 11)
        detailLabel.textColor     = DS.textSecond
        detailLabel.lineBreakMode = .byTruncatingTail
        detailLabel.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(detailLabel)

        tagLabel.text               = "AUTO"
        tagLabel.font               = .systemFont(ofSize: 10, weight: .bold)
        tagLabel.textColor          = DS.accent
        tagLabel.backgroundColor    = DS.accent.withAlphaComponent(0.12)
        tagLabel.layer.cornerRadius = 4
        tagLabel.layer.borderWidth  = 1
        tagLabel.layer.borderColor  = DS.accent.withAlphaComponent(0.3).cgColor
        tagLabel.clipsToBounds      = true
        tagLabel.textAlignment      = .center
        tagLabel.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(tagLabel)

        let chevron = UIImageView(image: UIImage(
            systemName: "chevron.right",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)))
        chevron.tintColor   = DS.textMuted
        chevron.contentMode = .scaleAspectFit
        chevron.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(chevron)

        spinner.hidesWhenStopped = true
        spinner.color = DS.accent
        spinner.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(spinner)

        NSLayoutConstraint.activate([
            iconBg.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            iconBg.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            iconBg.widthAnchor.constraint(equalToConstant: 40),
            iconBg.heightAnchor.constraint(equalToConstant: 40),

            iconView.centerXAnchor.constraint(equalTo: iconBg.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: iconBg.centerYAnchor),

            nameLabel.leadingAnchor.constraint(equalTo: iconBg.trailingAnchor, constant: 12),
            nameLabel.trailingAnchor.constraint(lessThanOrEqualTo: tagLabel.leadingAnchor, constant: -8),
            nameLabel.topAnchor.constraint(equalTo: contentView.centerYAnchor, constant: -16),
            nameLabel.heightAnchor.constraint(equalToConstant: 19),

            detailLabel.leadingAnchor.constraint(equalTo: nameLabel.leadingAnchor),
            detailLabel.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: 2),
            detailLabel.trailingAnchor.constraint(lessThanOrEqualTo: chevron.leadingAnchor, constant: -8),

            tagLabel.trailingAnchor.constraint(equalTo: spinner.leadingAnchor, constant: -8),
            tagLabel.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            tagLabel.widthAnchor.constraint(equalToConstant: 46),
            tagLabel.heightAnchor.constraint(equalToConstant: 18),

            spinner.trailingAnchor.constraint(equalTo: chevron.leadingAnchor, constant: -10),
            spinner.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),

            chevron.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            chevron.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            chevron.widthAnchor.constraint(equalToConstant: 12),
        ])
    }

    /// Shows the guessed search query as a subtitle line, e.g. "Breaking Bad 2008 S01E01",
    /// or a fallback message if there's no currently-playing file to guess from.
    func configure(fileURL: URL?) {
        guard let fileURL else {
            detailLabel.text = "No file currently playing"
            return
        }
        let parsed = SubtitleBestMatchQueryBuilder.parse(fileURL)
        detailLabel.text = parsed.searchQuery
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        spinner.stopAnimating()
    }
}
