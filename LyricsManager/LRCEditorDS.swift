//
//  LRCEditorViewController.swift
//  Native UIKit port of the "Pro Editor Workspace" section
//  (lyrics.lrc timestamp editor) from the uploaded HTML.
//
//  Requires iOS 15+ (UIButton.Configuration API).
//  Colors are sourced directly from Theme.swift (via UIColor(Color)) so
//  this editor matches the rest of the app's real design system instead
//  of the original page's teal/JetBrains-Mono look. A couple of surfaces
//  Theme doesn't define (input fields, secondary button backgrounds) fall
//  back to translucent white overlays that sit naturally on Theme.bg.
//

import UIKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Design Tokens

enum LRCEditorDS {
    static let bgColor        = UIColor(Theme.bg)
    static let cardBg         = UIColor(Theme.cardBg)
    static var accent: UIColor { UIColor(AccentThemeManager.shared.current.accent) }
    static var accentDim: UIColor { UIColor(AccentThemeManager.shared.current.accent).withAlphaComponent(0.65) }
    static let danger         = UIColor(DefaultMenuTokens().colors.destructive)   // app destructive red (was the Theme.danger pink)
    static let textDim        = UIColor(Theme.textDim)
    static let textSilver     = UIColor(Theme.textMid)
    static let textBright     = UIColor(Theme.textBright)
    static let border         = UIColor(Theme.border)
    static let editorBg       = UIColor(Theme.bg)
    static let lineNumberText = UIColor(Theme.textDim)

    // Surfaces Theme.swift doesn't define explicitly.
    static let inputBg        = UIColor.white.withAlphaComponent(0.04)
    static let secondaryBg    = UIColor.white.withAlphaComponent(0.06)
    static let secondaryHover = UIColor.white.withAlphaComponent(0.1)
    static var accentHover: UIColor { UIColor(AccentThemeManager.shared.current.accent).withAlphaComponent(0.85) }

    static var monoFont: UIFont {
        UIFont(name: "Menlo-Regular", size: 13) ?? UIFont.monospacedSystemFont(ofSize: 13, weight: .regular)
    }
    static var monoFontBold: UIFont {
        UIFont(name: "Menlo-Bold", size: 13) ?? UIFont.monospacedSystemFont(ofSize: 13, weight: .bold)
    }
}

// MARK: - Loaded lyrics model (fed from LyricsCorrectorHostView)

struct LRCLoadedLine {
    var time: Double?  // seconds; nil = untimed line
    var text: String
}

// MARK: - Regex helper (mirrors JS String.match / String.replace(pattern, callback))

private extension String {
    func matches(_ pattern: String, options: NSRegularExpression.Options = []) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return [] }
        let ns = self as NSString
        return regex.matches(in: self, range: NSRange(location: 0, length: ns.length))
            .map { ns.substring(with: $0.range) }
    }

    /// Replaces every match of `pattern`. `transform` receives the full match and its
    /// capture groups; return `nil` to leave that match unchanged (like returning the
    /// original match from a JS replace callback).
    func replacingMatches(
        of pattern: String,
        options: NSRegularExpression.Options = [],
        transform: (_ fullMatch: String, _ groups: [String]) -> String?
    ) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return self }
        let ns = self as NSString
        let all = regex.matches(in: self, range: NSRange(location: 0, length: ns.length))
        guard !all.isEmpty else { return self }

        var result = ""
        var lastEnd = 0
        for match in all {
            let full = match.range
            result += ns.substring(with: NSRange(location: lastEnd, length: full.location - lastEnd))
            let fullMatch = ns.substring(with: full)
            var groups: [String] = []
            if match.numberOfRanges > 1 {
                for i in 1..<match.numberOfRanges {
                    let r = match.range(at: i)
                    groups.append(r.location != NSNotFound ? ns.substring(with: r) : "")
                }
            }
            result += transform(fullMatch, groups) ?? fullMatch
            lastEnd = full.location + full.length
        }
        result += ns.substring(with: NSRange(location: lastEnd, length: ns.length - lastEnd))
        return result
    }
}

// MARK: - Toolbar button styling

private enum LRCButtonStyle {
    case secondary
    case primary
    case dangerGhost
    case icon
}

private func makeToolButton(title: String = "", systemImage: String? = nil, style: LRCButtonStyle = .secondary) -> UIButton {
    var config = UIButton.Configuration.plain()
    config.title = title.isEmpty ? nil : title
    if let systemImage {
        config.image = UIImage(systemName: systemImage)
        config.imagePadding = title.isEmpty ? 0 : 6
        config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
    }
    config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
        var outgoing = incoming
        outgoing.font = UIFont.systemFont(ofSize: 12, weight: .semibold)
        return outgoing
    }
    config.cornerStyle = .medium

    switch style {
    case .secondary:
        config.contentInsets = NSDirectionalEdgeInsets(top: 7, leading: 12, bottom: 7, trailing: 12)
        config.baseBackgroundColor = LRCEditorDS.secondaryBg
        config.baseForegroundColor = LRCEditorDS.textSilver
    case .primary:
        config.contentInsets = NSDirectionalEdgeInsets(top: 7, leading: 12, bottom: 7, trailing: 12)
        config.baseBackgroundColor = LRCEditorDS.accent.withAlphaComponent(0.12)
        config.baseForegroundColor = LRCEditorDS.accent
    case .dangerGhost:
        config.contentInsets = NSDirectionalEdgeInsets(top: 7, leading: 12, bottom: 7, trailing: 12)
        config.baseBackgroundColor = .clear
        config.baseForegroundColor = LRCEditorDS.danger
    case .icon:
        config.contentInsets = NSDirectionalEdgeInsets(top: 7, leading: 9, bottom: 7, trailing: 9)
        config.baseBackgroundColor = LRCEditorDS.secondaryBg
        config.baseForegroundColor = LRCEditorDS.textSilver
    }

    let button = UIButton(configuration: config)
    button.configurationUpdateHandler = { btn in
        var cfg = btn.configuration
        let base: UIColor = style == .dangerGhost ? .clear
            : (style == .primary ? LRCEditorDS.accent.withAlphaComponent(0.12) : LRCEditorDS.secondaryBg)
        let hover: UIColor = style == .dangerGhost ? LRCEditorDS.danger.withAlphaComponent(0.1)
            : (style == .primary ? LRCEditorDS.accent.withAlphaComponent(0.2) : LRCEditorDS.secondaryHover)
        cfg?.baseBackgroundColor = btn.isHighlighted ? hover : base
        btn.configuration = cfg
    }
    return button
}

// MARK: - Merge modal

protocol LRCMergeViewControllerDelegate: AnyObject {
    func mergeViewController(_ controller: LRCMergeViewController, didProduce mergedText: String)
}

final class LRCMergeViewController: UIViewController {

    weak var delegate: LRCMergeViewControllerDelegate?

    private let timesTextView = UITextView()
    private let lyricsTextView = UITextView()
    private let ignoreEmptySwitch = UISwitch()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = LRCEditorDS.cardBg
        buildUI()
    }

    private func buildUI() {
        let titleLabel = UILabel()
        titleLabel.text = "🔀 Merge Lyrics & Timestamps"
        titleLabel.font = .systemFont(ofSize: 20, weight: .bold)
        titleLabel.textColor = LRCEditorDS.textBright

        let closeButton = UIButton(type: .system)
        closeButton.setImage(UIImage(systemName: "xmark"), for: .normal)
        closeButton.tintColor = LRCEditorDS.textSilver
        closeButton.addTarget(self, action: #selector(close), for: .touchUpInside)

        let headerStack = UIStackView(arrangedSubviews: [titleLabel, UIView(), closeButton])
        headerStack.axis = .horizontal
        headerStack.alignment = .center

        let infoLabel = UILabel()
        infoLabel.text = "Paste timestamps on top and lyrics below. They'll be merged line-by-line."
        infoLabel.font = .systemFont(ofSize: 14)
        infoLabel.textColor = LRCEditorDS.textSilver
        infoLabel.numberOfLines = 0

        let timesLabel = makeFieldLabel("Timestamps (one per line)")
        configureMergeTextView(timesTextView, placeholder: "[01:00.00]\n[01:05.00]\n01:10.00", tint: LRCEditorDS.accent)

        let lyricsLabel = makeFieldLabel("Lyrics (one per line)")
        configureMergeTextView(lyricsTextView, placeholder: "First line of lyrics\nSecond line of lyrics", tint: LRCEditorDS.textBright)

        ignoreEmptySwitch.isOn = true
        ignoreEmptySwitch.onTintColor = LRCEditorDS.accent

        let ignoreLabel = UILabel()
        ignoreLabel.text = "Ignore empty lines"
        ignoreLabel.font = .systemFont(ofSize: 14)
        ignoreLabel.textColor = LRCEditorDS.textSilver

        let checkboxStack = UIStackView(arrangedSubviews: [ignoreEmptySwitch, ignoreLabel])
        checkboxStack.axis = .horizontal
        checkboxStack.spacing = 10
        checkboxStack.alignment = .center

        let mergeButton = makeToolButton(title: "Merge & Replace Editor", style: .primary)
        mergeButton.addTarget(self, action: #selector(executeMerge), for: .touchUpInside)

        let footerStack = UIStackView(arrangedSubviews: [checkboxStack, UIView(), mergeButton])
        footerStack.axis = .horizontal
        footerStack.alignment = .center

        let stack = UIStackView(arrangedSubviews: [
            headerStack, infoLabel,
            timesLabel, timesTextView,
            lyricsLabel, lyricsTextView,
            footerStack
        ])
        stack.axis = .vertical
        stack.spacing = 10
        stack.setCustomSpacing(18, after: infoLabel)
        stack.setCustomSpacing(20, after: lyricsTextView)
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 20),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -20),
            timesTextView.heightAnchor.constraint(equalToConstant: 140),
            lyricsTextView.heightAnchor.constraint(equalToConstant: 140)
        ])
    }

    private func makeFieldLabel(_ text: String) -> UILabel {
        let label = UILabel()
        label.text = text
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = LRCEditorDS.textSilver
        return label
    }

    private func configureMergeTextView(_ textView: UITextView, placeholder: String, tint: UIColor) {
        textView.backgroundColor = LRCEditorDS.inputBg
        textView.textColor = tint
        textView.font = LRCEditorDS.monoFont
        textView.layer.cornerRadius = 8
        textView.layer.borderWidth = 1
        textView.layer.borderColor = LRCEditorDS.border.cgColor
        textView.textContainerInset = UIEdgeInsets(top: 10, left: 8, bottom: 10, right: 8)
        textView.autocapitalizationType = .none
        textView.autocorrectionType = .no
        textView.smartQuotesType = .no
    }

    @objc private func close() {
        dismiss(animated: true)
    }

    @objc private func executeMerge() {
        let ignoreEmpty = ignoreEmptySwitch.isOn
        var times = (timesTextView.text ?? "").components(separatedBy: "\n")
        var lyrics = (lyricsTextView.text ?? "").components(separatedBy: "\n")

        if ignoreEmpty {
            times = times.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            lyrics = lyrics.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        }

        let maxLength = max(times.count, lyrics.count)
        var result: [String] = []
        for i in 0..<maxLength {
            let time = i < times.count ? times[i].trimmingCharacters(in: .whitespaces) : "[00:00.00]"
            let lyric = i < lyrics.count ? lyrics[i].trimmingCharacters(in: .whitespaces) : "(Instrumental)"

            if !(time.hasPrefix("[") || time.hasPrefix("(") || time.hasPrefix("<") || time.hasPrefix("{")) {
                result.append("[\(time)] \(lyric)")
            } else {
                result.append("\(time) \(lyric)")
            }
        }

        delegate?.mergeViewController(self, didProduce: result.joined(separator: "\n"))
        dismiss(animated: true)
    }
}

// MARK: - Main editor view controller

final class LRCEditorViewController: UIViewController {

    // Same seed content as the HTML's `originalData`.
    private let originalData = """
    [0:57.00] Oh traveler to the homeland, carry my message
    [1:07] Tell them I miss them and deliver my greetings
    (01:16.5) Oh traveler to the homeland, carry my message
    <01:22.50> Tell them I miss them and deliver my greetings
    {01:28} Tell them the longing and exile
    [01:35.456] Tortures me, melts my body, and my heart never stops crying
    01:42.00 This line has no brackets at the start
    [1:00:50.00] And this line contains hours
    """

    /// Lyrics currently loaded in the Corrector (pushed in by LyricsCorrectorHostView).
    var loadedLyrics: [LRCLoadedLine] = []

    /// When set, the editor opens this file instead of the sample text, and `saveToSource()` writes back to it.
    var fileURL: URL?

    convenience init(fileURL: URL?) {
        self.init(nibName: nil, bundle: nil)
        self.fileURL = fileURL
    }

    // MARK: UI

    private let scrollView = UIScrollView()
    private let contentStack = UIStackView()

    private let fileDotView = UIView()
    private let shiftSecondsField = UITextField()

    private let lineNumbersTextView = UITextView()
    private let editorTextView = UITextView()
    private let placeholderLabel = UILabel()

    private let cursorPosLabel = UILabel()
    private let lineCountLabel = UILabel()
    private let tagCountLabel = UILabel()

    private let toastLabel = LRCToastLabel()
    private var toastBottomConstraint: NSLayoutConstraint?
    private var toastHideWorkItem: DispatchWorkItem?

    // MARK: Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Pro Editor Workspace"
        view.backgroundColor = LRCEditorDS.bgColor

        buildLayout()
        registerForKeyboardNotifications()

        if let url = fileURL {
            editorTextView.text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            title = url.lastPathComponent
        } else {
            editorTextView.text = originalData
        }
        updateEditor()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: Layout

    private func buildLayout() {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.keyboardDismissMode = .interactive
        view.addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        contentStack.axis = .vertical
        contentStack.spacing = 20
        contentStack.isLayoutMarginsRelativeArrangement = true
        contentStack.layoutMargins = UIEdgeInsets(top: 24, left: 20, bottom: 40, right: 20)
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(contentStack)
        NSLayoutConstraint.activate([
            contentStack.topAnchor.constraint(equalTo: scrollView.topAnchor),
            contentStack.leadingAnchor.constraint(equalTo: scrollView.leadingAnchor),
            contentStack.trailingAnchor.constraint(equalTo: scrollView.trailingAnchor),
            contentStack.bottomAnchor.constraint(equalTo: scrollView.bottomAnchor),
            contentStack.widthAnchor.constraint(equalTo: scrollView.widthAnchor)
        ])

        contentStack.addArrangedSubview(makeSectionHeader())
        contentStack.addArrangedSubview(makeEditorCard())

        buildToast()
    }

    private func makeSectionHeader() -> UIView {
        let titleLabel = UILabel()
        titleLabel.text = "Pro Editor Workspace"
        titleLabel.font = .systemFont(ofSize: 26, weight: .bold)
        titleLabel.textColor = LRCEditorDS.textBright
        titleLabel.textAlignment = .center

        let subtitleLabel = UILabel()
        subtitleLabel.text = "A built-in IDE experience for precise lyric synchronization."
        subtitleLabel.font = .systemFont(ofSize: 15)
        subtitleLabel.textColor = LRCEditorDS.textSilver
        subtitleLabel.textAlignment = .center
        subtitleLabel.numberOfLines = 0

        let stack = UIStackView(arrangedSubviews: [titleLabel, subtitleLabel])
        stack.axis = .vertical
        stack.spacing = 8
        return stack
    }

    private func makeEditorCard() -> UIView {
        let card = UIView()
        card.backgroundColor = LRCEditorDS.editorBg
        card.layer.cornerRadius = 12
        card.layer.borderWidth = 1
        card.layer.borderColor = LRCEditorDS.border.cgColor
        card.layer.masksToBounds = true

        let topBar = makeTopBar()
        let body = makeEditorBody()
        let statusBar = makeStatusBar()

        let separator1 = makeHairline()
        let separator2 = makeHairline()

        let stack = UIStackView(arrangedSubviews: [topBar, separator1, body, separator2, statusBar])
        stack.axis = .vertical
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: card.topAnchor),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor),
            body.heightAnchor.constraint(greaterThanOrEqualToConstant: 380)
        ])
        return card
    }

    private func makeHairline() -> UIView {
        let line = UIView()
        line.backgroundColor = LRCEditorDS.border
        line.heightAnchor.constraint(equalToConstant: 1).isActive = true
        return line
    }

    // MARK: Top bar (file tab + toolbar)

    private func makeTopBar() -> UIView {
        let container = UIView()
        container.backgroundColor = LRCEditorDS.cardBg

        // File tab
        fileDotView.backgroundColor = LRCEditorDS.accent
        fileDotView.layer.cornerRadius = 4
        fileDotView.translatesAutoresizingMaskIntoConstraints = false
        fileDotView.widthAnchor.constraint(equalToConstant: 8).isActive = true
        fileDotView.heightAnchor.constraint(equalToConstant: 8).isActive = true
        startPulseAnimation(on: fileDotView)

        let fileLabel = UILabel()
        fileLabel.text = "lyrics.lrc"
        fileLabel.font = LRCEditorDS.monoFont
        fileLabel.textColor = LRCEditorDS.textBright

        let fileTabStack = UIStackView(arrangedSubviews: [fileDotView, fileLabel])
        fileTabStack.axis = .horizontal
        fileTabStack.spacing = 8
        fileTabStack.alignment = .center
        fileTabStack.isLayoutMarginsRelativeArrangement = true
        fileTabStack.layoutMargins = UIEdgeInsets(top: 6, left: 12, bottom: 6, right: 12)
        fileTabStack.backgroundColor = UIColor.white.withAlphaComponent(0.05)
        fileTabStack.layer.cornerRadius = 6

        // Toolbar buttons (horizontally scrollable, like the CSS flex-wrap toolbar)
        let normalizeButton = makeToolButton(title: "Normalize", systemImage: "checkmark", style: .primary)
        normalizeButton.addTarget(self, action: #selector(normalizeAll), for: .touchUpInside)

        let sortButton = makeToolButton(title: "Sort", systemImage: "arrow.down", style: .secondary)
        sortButton.addTarget(self, action: #selector(sortLyrics), for: .touchUpInside)

        let mergeButton = makeToolButton(title: "Merge", systemImage: "arrow.left.arrow.right", style: .secondary)
        mergeButton.addTarget(self, action: #selector(openMergeModal), for: .touchUpInside)

        let fetchButton = makeToolButton(title: "Fetch", systemImage: "arrow.down.doc", style: .secondary)
        fetchButton.addTarget(self, action: #selector(fetchLoadedLyrics), for: .touchUpInside)

        let srtButton = makeToolButton(title: "SRT", systemImage: "captions.bubble", style: .secondary)
        srtButton.addTarget(self, action: #selector(convertSRTToLRC), for: .touchUpInside)

        let shiftBackButton = makeToolButton(systemImage: "chevron.left.2", style: .icon)
        shiftBackButton.addTarget(self, action: #selector(shiftBackward), for: .touchUpInside)

        shiftSecondsField.text = "0.5"
        shiftSecondsField.font = LRCEditorDS.monoFont
        shiftSecondsField.textColor = LRCEditorDS.accent
        shiftSecondsField.backgroundColor = LRCEditorDS.inputBg
        shiftSecondsField.textAlignment = .center
        shiftSecondsField.keyboardType = .decimalPad
        shiftSecondsField.layer.cornerRadius = 6
        shiftSecondsField.layer.borderWidth = 1
        shiftSecondsField.layer.borderColor = LRCEditorDS.border.cgColor
        shiftSecondsField.translatesAutoresizingMaskIntoConstraints = false
        shiftSecondsField.widthAnchor.constraint(equalToConstant: 54).isActive = true
        shiftSecondsField.heightAnchor.constraint(equalToConstant: 30).isActive = true
        shiftSecondsField.addTarget(self, action: #selector(dismissKeyboardTapped), for: .editingDidEndOnExit)
        shiftSecondsField.returnKeyType = .done

        let shiftForwardButton = makeToolButton(systemImage: "chevron.right.2", style: .icon)
        shiftForwardButton.addTarget(self, action: #selector(shiftForward), for: .touchUpInside)

        let clearButton = makeToolButton(title: "Clear", systemImage: "trash", style: .dangerGhost)
        clearButton.addTarget(self, action: #selector(clearText), for: .touchUpInside)

        let resetButton = makeToolButton(systemImage: "arrow.counterclockwise", style: .secondary)
        resetButton.addTarget(self, action: #selector(resetText), for: .touchUpInside)

        let divider1 = makeVerticalDivider()
        let divider2 = makeVerticalDivider()

        let toolbarStack = UIStackView(arrangedSubviews: [
            normalizeButton, sortButton, mergeButton, srtButton, fetchButton,
            divider1,
            shiftBackButton, shiftSecondsField, shiftForwardButton,
            divider2,
            clearButton, resetButton
        ])
        toolbarStack.axis = .horizontal
        toolbarStack.spacing = 8
        toolbarStack.alignment = .center

        let toolbarScroll = UIScrollView()
        toolbarScroll.showsHorizontalScrollIndicator = false
        toolbarScroll.translatesAutoresizingMaskIntoConstraints = false
        toolbarScroll.addSubview(toolbarStack)
        toolbarStack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            toolbarStack.topAnchor.constraint(equalTo: toolbarScroll.topAnchor),
            toolbarStack.bottomAnchor.constraint(equalTo: toolbarScroll.bottomAnchor),
            toolbarStack.leadingAnchor.constraint(equalTo: toolbarScroll.leadingAnchor),
            toolbarStack.trailingAnchor.constraint(equalTo: toolbarScroll.trailingAnchor),
            toolbarStack.heightAnchor.constraint(equalTo: toolbarScroll.heightAnchor)
        ])

        let topStack = UIStackView(arrangedSubviews: [fileTabStack, toolbarScroll])
        topStack.axis = .vertical
        topStack.spacing = 12
        topStack.isLayoutMarginsRelativeArrangement = true
        topStack.layoutMargins = UIEdgeInsets(top: 10, left: 15, bottom: 10, right: 15)
        topStack.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(topStack)
        NSLayoutConstraint.activate([
            topStack.topAnchor.constraint(equalTo: container.topAnchor),
            topStack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            topStack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            topStack.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])

        return container
    }

    private func makeVerticalDivider() -> UIView {
        let line = UIView()
        line.backgroundColor = LRCEditorDS.border
        line.translatesAutoresizingMaskIntoConstraints = false
        line.widthAnchor.constraint(equalToConstant: 1).isActive = true
        line.heightAnchor.constraint(equalToConstant: 24).isActive = true
        return line
    }

    private func startPulseAnimation(on view: UIView) {
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = 1.0
        animation.toValue = 0.5
        animation.duration = 1.0
        animation.autoreverses = true
        animation.repeatCount = .infinity
        view.layer.add(animation, forKey: "pulse")
    }

    // MARK: Editor body (line numbers + text view)

    private func makeEditorBody() -> UIView {
        let container = UIView()
        container.backgroundColor = LRCEditorDS.editorBg

        lineNumbersTextView.isEditable = false
        lineNumbersTextView.isSelectable = false
        lineNumbersTextView.isScrollEnabled = false
        lineNumbersTextView.backgroundColor = LRCEditorDS.editorBg
        lineNumbersTextView.textColor = LRCEditorDS.lineNumberText
        lineNumbersTextView.font = LRCEditorDS.monoFont
        lineNumbersTextView.textAlignment = .right
        lineNumbersTextView.textContainerInset = UIEdgeInsets(top: 20, left: 8, bottom: 20, right: 12)
        lineNumbersTextView.textContainer.lineFragmentPadding = 0
        lineNumbersTextView.translatesAutoresizingMaskIntoConstraints = false
        lineNumbersTextView.widthAnchor.constraint(equalToConstant: 45).isActive = true

        let rightBorder = UIView()
        rightBorder.backgroundColor = LRCEditorDS.border

        editorTextView.backgroundColor = .clear
        editorTextView.textColor = LRCEditorDS.textSilver
        editorTextView.font = LRCEditorDS.monoFont
        editorTextView.tintColor = LRCEditorDS.textBright // caret color
        editorTextView.textContainerInset = UIEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        editorTextView.textContainer.lineFragmentPadding = 0
        editorTextView.autocapitalizationType = .none
        editorTextView.autocorrectionType = .no
        editorTextView.smartQuotesType = .no
        editorTextView.smartDashesType = .no
        editorTextView.delegate = self
        editorTextView.translatesAutoresizingMaskIntoConstraints = false

        placeholderLabel.text = "Paste your lyrics and timestamps here..."
        placeholderLabel.font = LRCEditorDS.monoFont
        placeholderLabel.textColor = LRCEditorDS.textDim
        placeholderLabel.isHidden = true
        placeholderLabel.translatesAutoresizingMaskIntoConstraints = false

        let editorContainer = UIView()
        editorContainer.addSubview(editorTextView)
        editorContainer.addSubview(placeholderLabel)
        NSLayoutConstraint.activate([
            editorTextView.topAnchor.constraint(equalTo: editorContainer.topAnchor),
            editorTextView.leadingAnchor.constraint(equalTo: editorContainer.leadingAnchor),
            editorTextView.trailingAnchor.constraint(equalTo: editorContainer.trailingAnchor),
            editorTextView.bottomAnchor.constraint(equalTo: editorContainer.bottomAnchor),
            placeholderLabel.topAnchor.constraint(equalTo: editorTextView.topAnchor, constant: 20),
            placeholderLabel.leadingAnchor.constraint(equalTo: editorTextView.leadingAnchor, constant: 21)
        ])

        let hStack = UIStackView(arrangedSubviews: [lineNumbersTextView, rightBorder, editorContainer])
        hStack.axis = .horizontal
        hStack.spacing = 0
        hStack.translatesAutoresizingMaskIntoConstraints = false
        rightBorder.translatesAutoresizingMaskIntoConstraints = false
        rightBorder.widthAnchor.constraint(equalToConstant: 1).isActive = true

        container.addSubview(hStack)
        NSLayoutConstraint.activate([
            hStack.topAnchor.constraint(equalTo: container.topAnchor),
            hStack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            hStack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            hStack.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])

        return container
    }

    // MARK: Status bar

    private func makeStatusBar() -> UIView {
        let container = UIView()
        container.backgroundColor = LRCEditorDS.cardBg

        let formatIcon = UIImageView(image: UIImage(systemName: "doc.text"))
        formatIcon.tintColor = LRCEditorDS.textSilver
        formatIcon.contentMode = .scaleAspectFit
        formatIcon.translatesAutoresizingMaskIntoConstraints = false
        formatIcon.widthAnchor.constraint(equalToConstant: 12).isActive = true
        formatIcon.heightAnchor.constraint(equalToConstant: 12).isActive = true

        let formatLabel = UILabel()
        formatLabel.text = "LRC Format"
        formatLabel.font = .systemFont(ofSize: 12)
        formatLabel.textColor = LRCEditorDS.textSilver

        cursorPosLabel.text = "Ln 1, Col 1"
        cursorPosLabel.font = .systemFont(ofSize: 12)
        cursorPosLabel.textColor = LRCEditorDS.textSilver

        let leftStack = UIStackView(arrangedSubviews: [formatIcon, formatLabel, cursorPosLabel])
        leftStack.axis = .horizontal
        leftStack.spacing = 15
        leftStack.alignment = .center

        let lineCountText = UILabel()
        lineCountText.font = .systemFont(ofSize: 12)
        lineCountText.textColor = LRCEditorDS.textSilver
        lineCountLabel.font = .systemFont(ofSize: 12)
        lineCountLabel.textColor = LRCEditorDS.textSilver
        let lineStat = statLine(prefix: "Lines: ", valueLabel: lineCountLabel)

        let tagStat = statLine(prefix: "Tags: ", valueLabel: tagCountLabel)
        tagCountLabel.font = .systemFont(ofSize: 12)
        tagCountLabel.textColor = LRCEditorDS.textSilver

        let exportButton = makeToolButton(title: "Export", systemImage: "square.and.arrow.down", style: .secondary)
        exportButton.addTarget(self, action: #selector(downloadLRC), for: .touchUpInside)

        let copyButton = makeToolButton(title: "Copy All", systemImage: "doc.on.doc", style: .primary)
        copyButton.addTarget(self, action: #selector(copyText), for: .touchUpInside)

        let actionGroup = UIStackView(arrangedSubviews: [exportButton, copyButton])
        actionGroup.axis = .horizontal
        actionGroup.spacing = 8

        let rightStack = UIStackView(arrangedSubviews: [lineStat, tagStat, actionGroup])
        rightStack.axis = .horizontal
        rightStack.spacing = 15
        rightStack.alignment = .center

        let outerStack = UIStackView(arrangedSubviews: [leftStack, rightStack])
        outerStack.axis = .vertical
        outerStack.spacing = 10
        outerStack.isLayoutMarginsRelativeArrangement = true
        outerStack.layoutMargins = UIEdgeInsets(top: 8, left: 15, bottom: 8, right: 15)
        outerStack.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(outerStack)
        NSLayoutConstraint.activate([
            outerStack.topAnchor.constraint(equalTo: container.topAnchor),
            outerStack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            outerStack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            outerStack.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])

        return container
    }

    private func statLine(prefix: String, valueLabel: UILabel) -> UIView {
        let prefixLabel = UILabel()
        prefixLabel.text = prefix
        prefixLabel.font = .systemFont(ofSize: 12)
        prefixLabel.textColor = LRCEditorDS.textSilver
        let stack = UIStackView(arrangedSubviews: [prefixLabel, valueLabel])
        stack.axis = .horizontal
        stack.spacing = 2
        return stack
    }

    // MARK: Toast

    private func buildToast() {
        toastLabel.translatesAutoresizingMaskIntoConstraints = false
        toastLabel.alpha = 0
        view.addSubview(toastLabel)
        toastBottomConstraint = toastLabel.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: 60)
        NSLayoutConstraint.activate([
            toastLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            toastBottomConstraint!
        ])
    }

    private func showToast(_ message: String) {
        toastHideWorkItem?.cancel()
        toastLabel.text = message
        toastBottomConstraint?.constant = -30
        UIView.animate(withDuration: 0.35, delay: 0, usingSpringWithDamping: 0.8, initialSpringVelocity: 0.5, options: [], animations: {
            self.toastLabel.alpha = 1
            self.view.layoutIfNeeded()
        })

        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.toastBottomConstraint?.constant = 60
            UIView.animate(withDuration: 0.3, animations: {
                self.toastLabel.alpha = 0
                self.view.layoutIfNeeded()
            })
        }
        toastHideWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: workItem)
    }

    // MARK: Keyboard handling

    private func registerForKeyboardNotifications() {
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardWillShow), name: UIResponder.keyboardWillShowNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardWillHide), name: UIResponder.keyboardWillHideNotification, object: nil)
    }

    @objc private func keyboardWillShow(_ notification: Notification) {
        guard let frame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
        scrollView.contentInset.bottom = frame.height
        scrollView.verticalScrollIndicatorInsets.bottom = frame.height
    }

    @objc private func keyboardWillHide(_ notification: Notification) {
        scrollView.contentInset.bottom = 0
        scrollView.verticalScrollIndicatorInsets.bottom = 0
    }

    @objc private func dismissKeyboardTapped() {
        view.endEditing(true)
    }

    // MARK: - Editor logic (ports of the HTML/JS functions)

    private func updateEditor() {
        applySyntaxHighlighting()
        updateLineNumbers()
        updateStats()
        placeholderLabel.isHidden = !(editorTextView.text?.isEmpty ?? true)
    }

    private func applySyntaxHighlighting() {
        let text = editorTextView.text ?? ""
        let attributed = NSMutableAttributedString(
            string: text,
            attributes: [.font: LRCEditorDS.monoFont, .foregroundColor: LRCEditorDS.textSilver]
        )

        let patterns = [
            "[\\[<({]\\d{1,2}[:.,]\\d{1,2}(?:[:.,]\\d{1,2})?(?:[:.,]\\d{1,3})?[\\]>)}]",
            "^\\d{1,2}[:.,]\\d{1,2}(?:[:.,]\\d{1,2})?(?:[:.,]\\d{1,3})?(?=\\s)"
        ]
        let ns = text as NSString
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines]) else { continue }
            regex.enumerateMatches(in: text, range: NSRange(location: 0, length: ns.length)) { match, _, _ in
                guard let range = match?.range else { return }
                attributed.addAttribute(.foregroundColor, value: LRCEditorDS.accent, range: range)
                attributed.addAttribute(.font, value: LRCEditorDS.monoFontBold, range: range)
                attributed.addAttribute(.backgroundColor, value: LRCEditorDS.accent.withAlphaComponent(0.1), range: range)
            }
        }

        let selectedRange = editorTextView.selectedRange
        editorTextView.attributedText = attributed
        editorTextView.selectedRange = selectedRange
        editorTextView.typingAttributes = [.font: LRCEditorDS.monoFont, .foregroundColor: LRCEditorDS.textSilver]
    }

    private func updateLineNumbers() {
        let lineCount = (editorTextView.text ?? "").components(separatedBy: "\n").count
        lineNumbersTextView.text = (1...max(lineCount, 1)).map(String.init).joined(separator: "\n")
    }

    private func updateStats() {
        let text = editorTextView.text ?? ""
        let nonEmptyLines = text.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        lineCountLabel.text = "\(nonEmptyLines.count)"

        let ns = text as NSString
        let tagRegex = try? NSRegularExpression(pattern: "\\[\\d{1,2}:\\d{1,2}\\.\\d{1,2}\\]")
        let tagCount = tagRegex?.numberOfMatches(in: text, range: NSRange(location: 0, length: ns.length)) ?? 0
        tagCountLabel.text = "\(tagCount)"
    }

    private func updateCursorPos() {
        let text = editorTextView.text ?? ""
        let ns = text as NSString
        let cursorLocation = min(editorTextView.selectedRange.location, ns.length)
        let prefix = ns.substring(to: cursorLocation)
        let lines = prefix.components(separatedBy: "\n")
        let line = lines.count
        let col = (lines.last?.count ?? 0) + 1
        cursorPosLabel.text = "Ln \(line), Col \(col)"
    }

    // MARK: Timestamp parsing (mirrors parseTimestamp / parseFraction)

    private func parseFraction(_ frac: String) -> Int {
        guard let val = Int(frac) else { return 0 }
        switch frac.count {
        case 3: return Int((Double(val) / 10.0).rounded())
        case 2: return val
        case 1: return val * 10
        default: return 0
        }
    }

    private func parseTimestamp(_ timeStr: String) -> String? {
        let parts = timeStr.matches("\\d+")
        guard parts.count >= 2, parts.count <= 4 else { return nil }
        let seps = timeStr.matches("[^0-9]+")

        var hours = 0, minutes = 0, seconds = 0, centiseconds = 0

        switch parts.count {
        case 2:
            minutes = Int(parts[0]) ?? 0
            seconds = Int(parts[1]) ?? 0
        case 3:
            let lastSep = seps.last ?? ""
            if lastSep == "." || lastSep == "," {
                minutes = Int(parts[0]) ?? 0
                seconds = Int(parts[1]) ?? 0
                centiseconds = parseFraction(parts[2])
            } else {
                hours = Int(parts[0]) ?? 0
                minutes = Int(parts[1]) ?? 0
                seconds = Int(parts[2]) ?? 0
            }
        case 4:
            hours = Int(parts[0]) ?? 0
            minutes = Int(parts[1]) ?? 0
            seconds = Int(parts[2]) ?? 0
            centiseconds = parseFraction(parts[3])
        default:
            return nil
        }

        let totalSecs = Double(hours * 3600 + minutes * 60 + seconds) + Double(centiseconds) / 100.0
        var newMins = Int(totalSecs / 60)
        var newSecs = Int(totalSecs.truncatingRemainder(dividingBy: 60))
        var newCs = Int((totalSecs.truncatingRemainder(dividingBy: 1) * 100).rounded())

        if newCs == 100 {
            newCs = 0
            newSecs += 1
            if newSecs == 60 { newSecs = 0; newMins += 1 }
        }

        return String(format: "[%02d:%02d.%02d]", newMins, newSecs, newCs)
    }

    private func extractSeconds(_ line: String) -> Double {
        let ns = line as NSString
        guard let regex = try? NSRegularExpression(pattern: "\\[(\\d+):(\\d+)\\.(\\d+)\\]"),
              let match = regex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length))
        else { return 999_999 }

        let mins = Int(ns.substring(with: match.range(at: 1))) ?? 0
        let secs = Int(ns.substring(with: match.range(at: 2))) ?? 0
        let millis = Int(ns.substring(with: match.range(at: 3))) ?? 0
        return Double(mins * 60 + secs) + Double(millis) / 100.0
    }

    // MARK: Actions

    @objc private func normalizeAll() {
        var text = editorTextView.text ?? ""

        let bracketPattern = "[\\[<({]\\s*(\\d{1,3}[:.,]\\d{1,2}(?:[:.,]\\d{1,2}(?:[:.,]\\d{1,3})?)?)\\s*[\\]>)}]"
        text = text.replacingMatches(of: bracketPattern) { _, groups in
            guard let timeStr = groups.first else { return nil }
            return self.parseTimestamp(timeStr)
        }

        let unbracketedPattern = "^(\\d{1,3}[:.,]\\d{1,2}(?:[:.,]\\d{1,2}(?:[:.,]\\d{1,3})?)?)(?=\\s)"
        text = text.replacingMatches(of: unbracketedPattern, options: [.anchorsMatchLines]) { _, groups in
            guard let timeStr = groups.first else { return nil }
            return self.parseTimestamp(timeStr)
        }

        editorTextView.text = text
        updateEditor()
        showToast("All timestamps normalized!")
    }

    @objc private func shiftBackward() { shiftTime(direction: -1) }
    @objc private func shiftForward() { shiftTime(direction: 1) }

    private func shiftTime(direction: Double) {
        view.endEditing(true)
        guard let val = Double(shiftSecondsField.text ?? ""), val != 0 else {
            showToast("Please enter a valid number")
            return
        }

        let offset = val * direction
        let lines = (editorTextView.text ?? "").components(separatedBy: "\n")
        let regex = try? NSRegularExpression(pattern: "\\[(\\d+):(\\d+)\\.(\\d+)\\]")

        let updatedLines = lines.map { line -> String in
            let ns = line as NSString
            guard let regex,
                  let match = regex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length))
            else { return line }

            let mins = Int(ns.substring(with: match.range(at: 1))) ?? 0
            let secs = Int(ns.substring(with: match.range(at: 2))) ?? 0
            let cs = Int(ns.substring(with: match.range(at: 3))) ?? 0

            var totalSecs = Double(mins * 60 + secs) + Double(cs) / 100.0 + offset
            if totalSecs < 0 { totalSecs = 0 }

            var nMins = Int(totalSecs / 60)
            var nSecs = Int(totalSecs.truncatingRemainder(dividingBy: 60))
            var nCs = Int((totalSecs.truncatingRemainder(dividingBy: 1) * 100).rounded())
            if nCs == 100 { nCs = 0; nSecs += 1 }
            if nSecs == 60 { nSecs = 0; nMins += 1 }

            let formatted = String(format: "[%02d:%02d.%02d]", nMins, nSecs, nCs)
            return ns.replacingCharacters(in: match.range, with: formatted)
        }

        editorTextView.text = updatedLines.joined(separator: "\n")
        updateEditor()
        let trimmedVal = val.truncatingRemainder(dividingBy: 1) == 0 ? String(Int(val)) : String(val)
        showToast("Timestamps \(direction > 0 ? "delayed" : "advanced") by \(trimmedVal)s")
    }

    // MARK: SRT -> LRC

    /// Converts SRT cues to LRC lines. Returns nil if no SRT timing lines are found.
    private func srtToLRC(_ input: String) -> String? {
        let normalized = input
            .replacingOccurrences(of: "\u{FEFF}", with: "")
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")

        let timingPattern = "(\\d{1,3}):(\\d{1,2}):(\\d{1,2})[,.](\\d{1,3})\\s*-->"
        guard let timingRegex = try? NSRegularExpression(pattern: timingPattern) else { return nil }

        var result: [String] = []
        var i = 0
        while i < lines.count {
            let line = lines[i]
            let ns = line as NSString
            guard let m = timingRegex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else {
                i += 1
                continue
            }

            let h = Int(ns.substring(with: m.range(at: 1))) ?? 0
            let mi = Int(ns.substring(with: m.range(at: 2))) ?? 0
            let sec = Int(ns.substring(with: m.range(at: 3))) ?? 0
            var msStr = ns.substring(with: m.range(at: 4))
            while msStr.count < 3 { msStr += "0" }
            let ms = Int(msStr) ?? 0

            let totalCs = Int((Double((h * 3600 + mi * 60 + sec) * 1000 + ms) / 10.0).rounded())
            let outMin = totalCs / 6000
            let outSec = (totalCs % 6000) / 100
            let outCs = totalCs % 100
            let tag = String(format: "[%02d:%02d.%02d]", outMin, outSec, outCs)

            var textParts: [String] = []
            i += 1
            while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).isEmpty {
                var t = lines[i]
                t = t.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
                t = t.replacingOccurrences(of: "\\{\\\\[^}]*\\}", with: "", options: .regularExpression)
                t = t.trimmingCharacters(in: .whitespaces)
                if !t.isEmpty { textParts.append(t) }
                i += 1
            }

            result.append("\(tag) \(textParts.joined(separator: " "))".trimmingCharacters(in: .whitespaces))
        }

        return result.isEmpty ? nil : result.joined(separator: "\n")
    }

    @objc private func convertSRTToLRC() {
        view.endEditing(true)
        let source = (editorTextView.text ?? "").isEmpty ? (UIPasteboard.general.string ?? "") : (editorTextView.text ?? "")
        guard let lrc = srtToLRC(source) else {
            showToast("No SRT cues found")
            return
        }
        editorTextView.text = lrc
        updateEditor()
        showToast("Converted SRT to LRC!")
    }

    @objc private func fetchLoadedLyrics() {
        view.endEditing(true)
        guard !loadedLyrics.isEmpty else {
            showToast("No loaded lyrics")
            return
        }
        let lines = loadedLyrics.map { line -> String in
            let text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let time = line.time, time.isFinite else { return text }
            let totalCs = Int((max(time, 0) * 100).rounded())
            let tag = String(format: "[%02d:%02d.%02d]", totalCs / 6000, (totalCs % 6000) / 100, totalCs % 100)
            return text.isEmpty ? tag : "\(tag) \(text)"
        }
        editorTextView.text = lines.joined(separator: "\n")
        updateEditor()
        showToast("Fetched \(lines.count) lines")
    }

    @objc private func clearText() {
        editorTextView.text = ""
        updateEditor()
        showToast("Editor cleared")
    }

    @objc private func resetText() {
        editorTextView.text = originalData
        updateEditor()
        showToast("Reset to original")
    }

    @objc private func sortLyrics() {
        var lines = (editorTextView.text ?? "").components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        lines.sort { extractSeconds($0) < extractSeconds($1) }
        editorTextView.text = lines.joined(separator: "\n")
        updateEditor()
        showToast("Sorted by timestamp!")
    }

    /// Writes the editor text back to `fileURL` (no-op without one). Returns true on success.
    @discardableResult
    func saveToSource() -> Bool {
        guard let url = fileURL else { return false }
        do {
            try (editorTextView.text ?? "").write(to: url, atomically: true, encoding: .utf8)
            showToast("Saved \(url.lastPathComponent)")
            return true
        } catch {
            showToast("Failed to save!")
            return false
        }
    }

    @objc private func copyText() {
        UIPasteboard.general.string = editorTextView.text
        showToast("Copied to clipboard!")
    }

    @objc private func downloadLRC() {
        let text = editorTextView.text ?? ""
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("lyrics.lrc")
        do {
            try text.write(to: tempURL, atomically: true, encoding: .utf8)
        } catch {
            showToast("Failed to export!")
            return
        }

        let activityVC = UIActivityViewController(activityItems: [tempURL], applicationActivities: nil)
        if let popover = activityVC.popoverPresentationController {
            popover.sourceView = view
            popover.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.maxY - 40, width: 0, height: 0)
            popover.permittedArrowDirections = []
        }
        present(activityVC, animated: true) { [weak self] in
            self?.showToast("Exported lyrics.lrc")
        }
    }

    @objc private func openMergeModal() {
        let mergeVC = LRCMergeViewController()
        mergeVC.delegate = self
        mergeVC.modalPresentationStyle = .pageSheet
        if let sheet = mergeVC.sheetPresentationController {
            sheet.detents = [.large()]
        }
        present(mergeVC, animated: true)
    }
}

// MARK: - UITextViewDelegate

extension LRCEditorViewController: UITextViewDelegate {
    func textViewDidChange(_ textView: UITextView) {
        guard textView === editorTextView else { return }
        updateEditor()
    }

    func textViewDidChangeSelection(_ textView: UITextView) {
        guard textView === editorTextView else { return }
        updateCursorPos()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView === editorTextView else { return }
        lineNumbersTextView.contentOffset = scrollView.contentOffset
    }
}

// MARK: - LRCMergeViewControllerDelegate

extension LRCEditorViewController: LRCMergeViewControllerDelegate {
    func mergeViewController(_ controller: LRCMergeViewController, didProduce mergedText: String) {
        editorTextView.text = mergedText
        updateEditor()
        showToast("Merged successfully!")
    }
}

// MARK: - Toast label

private final class LRCToastLabel: UILabel {
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = LRCEditorDS.accent
        textColor = LRCEditorDS.bgColor
        font = .systemFont(ofSize: 14, weight: .bold)
        textAlignment = .center
        layer.cornerRadius = 8
        layer.masksToBounds = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func drawText(in rect: CGRect) {
        super.drawText(in: rect.inset(by: UIEdgeInsets(top: -12, left: -24, bottom: -12, right: -24)))
    }

    override var intrinsicContentSize: CGSize {
        let size = super.intrinsicContentSize
        return CGSize(width: size.width + 48, height: size.height + 24)
    }
}
