//
//  RSMiniTerminalViewController.swift
//  Grim
//
//  Created by rs on 11/10/2026.
//


//
//  RSMiniTerminalViewController.swift
//  RS Infinity
//
//  Created by rs on 11/06/2026.
//


//
//  RSMiniTerminalViewController.swift
//  RS Infinity
//
//  A compact sheet-style terminal that slides up when the user taps
//  the path label (• ~/Documents) inside the My Files header card.
//
//  Presentation
//  ────────────
//  • iOS 16+  →  UISheetPresentationController with .medium() / .large() detents
//  • iOS 15   →  .pageSheet fallback (half-size looks great too)
//
//  Commands
//  ────────
//  ls  pwd  cd  mkdir  rm  cp  mv  cat  find  echo  new  clear  help
//  rsclone  srtsub  srtpatch  hisgen  ask  dupes  tidy
//

import UIKit

// MARK: - ============================================
// MARK: RSMiniTerminalViewController
// MARK: ============================================

final class RSMiniTerminalViewController: UIViewController {

    // MARK: - State
     let documents: URL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].resolvingSymlinksInPath()
     var cwd: URL
    private var outputLines: [TerminalLine] = []
    private var history:      [String] = []
    private var historyIndex: Int = 0

    // RS Clone multi-step state
    private enum CloneStep { case idle, awaitingFilename, awaitingCount }
    private var cloneStep:     CloneStep = .idle
    private var cloneSrcName:  String    = ""   // e.g. "MyMovie.S01.E01.mp4"



    /// Set by the SwiftUI wrapper; called instead of UIKit dismissal.
    var onClose: (() -> Void)?

    // MARK: - Init
    init(startDirectory: URL? = nil) {
        self.cwd = (startDirectory
            ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0])
            .resolvingSymlinksInPath()
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: - UI

    // ── Handle bar ────────────────────────────────────────────────────────────
    private let handleBar: UIView = {
        let v = UIView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.backgroundColor = UIColor(white: 1, alpha: 0.18)
        v.layer.cornerRadius = 2.5
        return v
    }()

    // ── Header row ───────────────────────────────────────────────────────────
    private let headerView: UIView = {
        let v = UIView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.backgroundColor = UIColor(white: 0.07, alpha: 1)
        v.layer.borderWidth = 0.5
        v.layer.borderColor = UIColor(white: 1, alpha: 0.09).cgColor
        return v
    }()

    private let terminalIconView: UIImageView = {
        let iv = UIImageView()
        iv.translatesAutoresizingMaskIntoConstraints = false
        iv.image = UIImage(systemName: "terminal.fill",
                           withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .medium))
        iv.tintColor = UIColor(rsHex: "#00FF85")
        iv.contentMode = .scaleAspectFit
        return iv
    }()

    private let titleLabel: UILabel = {
        let l = UILabel()
        l.translatesAutoresizingMaskIntoConstraints = false
        l.text = "Terminal"
        l.font = .systemFont(ofSize: 13, weight: .semibold)
        l.textColor = .white
        return l
    }()

    private let headerPathLabel: UILabel = {
        let l = UILabel()
        l.translatesAutoresizingMaskIntoConstraints = false
        l.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        l.textColor = UIColor(white: 0.50, alpha: 1)
        l.textAlignment = .right
        l.lineBreakMode = .byTruncatingMiddle
        return l
    }()

    private let dismissButton: UIButton = {
        let b = UIButton(type: .system)
        b.translatesAutoresizingMaskIntoConstraints = false
        b.setImage(UIImage(systemName: "xmark.circle.fill",
                           withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .medium)),
                   for: .normal)
        b.tintColor = UIColor(white: 1, alpha: 0.30)
        return b
    }()

    // ── Output ────────────────────────────────────────────────────────────────
    private let outputTextView: UITextView = {
        let tv = UITextView()
        tv.translatesAutoresizingMaskIntoConstraints = false
        tv.isEditable = false
        tv.isSelectable = true
        tv.backgroundColor = .clear
        tv.textContainerInset = UIEdgeInsets(top: 10, left: 14, bottom: 10, right: 14)
        tv.showsVerticalScrollIndicator = true
        tv.alwaysBounceVertical = true
        return tv
    }()

    // ── Input bar ─────────────────────────────────────────────────────────────
    private let inputBar: UIView = {
        let v = UIView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.backgroundColor = UIColor(white: 0.07, alpha: 1)
        v.layer.borderWidth = 0.5
        v.layer.borderColor = UIColor(white: 1, alpha: 0.09).cgColor
        return v
    }()

    private let promptLabel: UILabel = {
        let l = UILabel()
        l.translatesAutoresizingMaskIntoConstraints = false
        l.font = .monospacedSystemFont(ofSize: 13, weight: .semibold)
        l.textColor = UIColor(rsHex: "#00FF85")
        l.text = "$"
        l.setContentHuggingPriority(.required, for: .horizontal)
        l.setContentCompressionResistancePriority(.required, for: .horizontal)
        return l
    }()

    private let inputField: UITextField = {
        let tf = UITextField()
        tf.translatesAutoresizingMaskIntoConstraints = false
        tf.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        tf.textColor = .white
        tf.tintColor = UIColor(rsHex: "#00FF85")
        tf.autocorrectionType = .no
        tf.autocapitalizationType = .none
        tf.spellCheckingType = .no
        tf.smartDashesType = .no
        tf.smartQuotesType = .no
        tf.keyboardType = .asciiCapable
        tf.returnKeyType = .send
        tf.attributedPlaceholder = NSAttributedString(
            string: "enter command…",
            attributes: [.foregroundColor: UIColor(white: 0.35, alpha: 1)]
        )
        return tf
    }()

    private let sendButton: UIButton = {
        let b = UIButton(type: .system)
        b.translatesAutoresizingMaskIntoConstraints = false
        b.setImage(UIImage(systemName: "arrow.up.circle.fill",
                           withConfiguration: UIImage.SymbolConfiguration(pointSize: 22, weight: .medium)),
                   for: .normal)
        b.tintColor = UIColor(rsHex: "#00FF85")
        return b
    }()

    // ── History nav arrows ────────────────────────────────────────────────────
    private let historyBar: UIView = {
        let v = UIView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.backgroundColor = .clear
        return v
    }()

    private let upArrow: UIButton = makeArrow(name: "chevron.up")
    private let downArrow: UIButton = makeArrow(name: "chevron.down")

    private static func makeArrow(name: String) -> UIButton {
        let b = UIButton(type: .system)
        b.translatesAutoresizingMaskIntoConstraints = false
        b.setImage(UIImage(systemName: name,
                           withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)),
                   for: .normal)
        b.tintColor = UIColor(white: 0.60, alpha: 1)
        return b
    }

    // keyboard constraint
    private var inputBarBottom: NSLayoutConstraint!

    // MARK: - Lifecycle
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(white: 0.05, alpha: 1)
        setupUI()
        setupKeyboardObservers()
        printWelcome()
        updatePrompt()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        inputField.becomeFirstResponder()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: - Setup

    private func setupUI() {
        // Handle bar
        view.addSubview(handleBar)

        // Header
        view.addSubview(headerView)
        [terminalIconView, titleLabel, headerPathLabel, dismissButton].forEach {
            headerView.addSubview($0)
        }

        // Output
        view.addSubview(outputTextView)

        // Input bar (history arrows now live inside it)
        view.addSubview(inputBar)
        [upArrow, downArrow, promptLabel, inputField, sendButton].forEach { inputBar.addSubview($0) }
        upArrow.addTarget(self,   action: #selector(historyUp),   for: .touchUpInside)
        downArrow.addTarget(self, action: #selector(historyDown), for: .touchUpInside)
        inputField.delegate = self
        sendButton.addTarget(self, action: #selector(executeCommand), for: .touchUpInside)
        dismissButton.addTarget(self, action: #selector(dismissSelf), for: .touchUpInside)

        inputBarBottom = inputBar.bottomAnchor.constraint(equalTo: view.bottomAnchor)

        NSLayoutConstraint.activate([
            // Handle
            handleBar.topAnchor.constraint(equalTo: view.topAnchor, constant: 8),
            handleBar.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            handleBar.widthAnchor.constraint(equalToConstant: 38),
            handleBar.heightAnchor.constraint(equalToConstant: 5),

            // Header
            headerView.topAnchor.constraint(equalTo: handleBar.bottomAnchor, constant: 8),
            headerView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            headerView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            headerView.heightAnchor.constraint(equalToConstant: 40),

            terminalIconView.leadingAnchor.constraint(equalTo: headerView.leadingAnchor, constant: 16),
            terminalIconView.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),
            terminalIconView.widthAnchor.constraint(equalToConstant: 16),
            terminalIconView.heightAnchor.constraint(equalToConstant: 16),

            titleLabel.leadingAnchor.constraint(equalTo: terminalIconView.trailingAnchor, constant: 7),
            titleLabel.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),

            dismissButton.trailingAnchor.constraint(equalTo: headerView.trailingAnchor, constant: -14),
            dismissButton.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),
            dismissButton.widthAnchor.constraint(equalToConstant: 28),
            dismissButton.heightAnchor.constraint(equalToConstant: 28),

            headerPathLabel.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 10),
            headerPathLabel.trailingAnchor.constraint(equalTo: dismissButton.leadingAnchor, constant: -10),
            headerPathLabel.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),

            // Input bar (history arrows live inside, left of prompt)
            inputBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            inputBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            inputBar.heightAnchor.constraint(equalToConstant: 46),
            inputBarBottom,

            upArrow.leadingAnchor.constraint(equalTo: inputBar.leadingAnchor, constant: 10),
            upArrow.centerYAnchor.constraint(equalTo: inputBar.centerYAnchor),
            upArrow.widthAnchor.constraint(equalToConstant: 26),
            upArrow.heightAnchor.constraint(equalToConstant: 26),

            downArrow.leadingAnchor.constraint(equalTo: upArrow.trailingAnchor, constant: 0),
            downArrow.centerYAnchor.constraint(equalTo: inputBar.centerYAnchor),
            downArrow.widthAnchor.constraint(equalToConstant: 26),
            downArrow.heightAnchor.constraint(equalToConstant: 26),

            promptLabel.leadingAnchor.constraint(equalTo: downArrow.trailingAnchor, constant: 8),
            promptLabel.centerYAnchor.constraint(equalTo: inputBar.centerYAnchor),

            sendButton.trailingAnchor.constraint(equalTo: inputBar.trailingAnchor, constant: -10),
            sendButton.centerYAnchor.constraint(equalTo: inputBar.centerYAnchor),
            sendButton.widthAnchor.constraint(equalToConstant: 36),
            sendButton.heightAnchor.constraint(equalToConstant: 36),

            inputField.leadingAnchor.constraint(equalTo: promptLabel.trailingAnchor, constant: 6),
            inputField.trailingAnchor.constraint(equalTo: sendButton.leadingAnchor, constant: -6),
            inputField.centerYAnchor.constraint(equalTo: inputBar.centerYAnchor),

            // Output (fills between header and input bar)
            outputTextView.topAnchor.constraint(equalTo: headerView.bottomAnchor),
            outputTextView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            outputTextView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            outputTextView.bottomAnchor.constraint(equalTo: inputBar.topAnchor),
        ])
    }

    private func setupKeyboardObservers() {
        NotificationCenter.default.addObserver(
            self, selector: #selector(keyboardWillShow(_:)),
            name: UIResponder.keyboardWillShowNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(keyboardWillHide(_:)),
            name: UIResponder.keyboardWillHideNotification, object: nil)
    }

    @objc private func keyboardWillShow(_ n: Notification) {
        guard let info = n.userInfo,
              let frame = info[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect,
              let dur   = info[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double
        else { return }
        inputBarBottom.constant = -frame.height
        UIView.animate(withDuration: dur) { self.view.layoutIfNeeded() }
    }

    @objc private func keyboardWillHide(_ n: Notification) {
        guard let dur = n.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double else { return }
        inputBarBottom.constant = 0
        UIView.animate(withDuration: dur) { self.view.layoutIfNeeded() }
    }

    // MARK: - Prompt

    private func updatePrompt() {
        let rel = cwd.path.replacingOccurrences(of: documents.path, with: "~/Documents")
        // The full path is already shown in headerPathLabel up top.
        // The inline prompt only needs the trailing "$" so the input field
        // always has room to type, regardless of how deep the cwd is.
        promptLabel.text = "$"
        headerPathLabel.text = rel
    }

    // MARK: - Welcome

    private func printWelcome() {
        append("RS Terminal  (mini)", kind: .system)
        append("Sandbox: ~/Documents", kind: .muted)
        append("'help' for command list.", kind: .muted)
        append("", kind: .plain)
        renderOutput()
    }

    // MARK: - Execute

    @objc private func executeCommand() {
        guard let raw = inputField.text?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return }
        inputField.text = nil

        history.append(raw)
        historyIndex = history.count

        let rel = cwd.path.replacingOccurrences(of: documents.path, with: "~/Documents")
        append("\(rel) $ \(raw)", kind: .input)
        run(raw)
        renderOutput()
        scrollToBottom()
    }

    func run(_ raw: String) {
        // Assistant plan waiting for confirmation: y applies, anything else cancels
        // (and a non-"n" input then runs as a normal command).
      

        // If we're mid-clone wizard, route input there first
        if cloneStep != .idle {
            cmdRsCloneInput(raw)
            return
        }

        let tokens = tokenize(raw)
        guard let cmd = tokens.first?.lowercased() else { return }

        switch cmd {
        case "help":    cmdHelp()
        case "clear":   cmdClear()
        case "pwd":     cmdPwd()
        case "ls":      cmdLs(tokens: tokens)
        case "cd":      cmdCd(tokens: tokens)
        case "mkdir":   cmdMkdir(tokens: tokens)
        case "rm":      cmdRm(tokens: tokens)
        case "cp":      cmdCp(tokens: tokens)
        case "mv":      cmdMv(tokens: tokens)
        case "cat":     cmdCat(tokens: tokens)
        case "find":    cmdFind(tokens: tokens)
        case "new":     cmdNew(tokens: tokens)
        case "echo":    append(tokens.dropFirst().joined(separator: " "), kind: .plain)
        case "rsclone": cmdRsCloneStart()
        case "srtsub":  cmdSrtSub(tokens: tokens)
        case "srtpatch", "hisgen":
            append("\(cmd): not included in this build.", kind: .muted)
  
        default:        append("command not found: \(cmd)  (type 'help')", kind: .error)
        }
    }

    // MARK: - Commands

    private func cmdHelp() {
        let cmds: [(String, String)] = [
            ("ls [path]",              "list directory"),
            ("pwd",                    "print working directory"),
            ("cd <path>",              "change directory"),
            ("mkdir <name>",           "create directory"),
            ("rm [-r] <path>",         "delete file / folder"),
            ("cp <src> <dst>",         "copy file or folder"),
            ("mv <src> <dst>",         "move / rename"),
            ("cat <file>",             "print text file"),
            ("find [path] [-name x]",  "search files"),
            ("new <name.ext>",         "create file with starter content"),
            ("echo <text>",            "print text"),
            ("clear",                  "clear terminal"),
            ("rsclone",                "clone episode/file series (SxxExx)"),
            ("srtsub <file|*.srt>",    "strip {\\an8} tags from SRT subtitle file(s)"),
            ("ask [--ai] <request>",   "plain-English helper (rules → on-device model)"),
            ("dupes [path] [-f] [-a]", "find duplicate files (no delete)"),
            ("tidy [path]",            "suggest clean filenames (preview + y/n)"),
            ("model [download|cancel|delete]", "assistant model"),
            ("help",                   "show this list"),
        ]
        for (c, d) in cmds {
            let padded = c.padding(toLength: 26, withPad: " ", startingAt: 0)
            append("  \(padded)\(d)", kind: .plain)
        }
    }

    private func cmdClear() {
        outputLines.removeAll()
        renderOutput()
    }

    private func cmdPwd() {
        let rel = cwd.path.replacingOccurrences(of: documents.path, with: "~/Documents")
        append(rel, kind: .plain)
    }

    private func cmdLs(tokens: [String]) {
        // Join everything after "ls" so unquoted paths with spaces work.
        let target = tokens.count > 1 ? resolve(tokens.dropFirst().joined(separator: " ")) : cwd
        guard isInsideSandbox(target) else { append("permission denied", kind: .error); return }
        do {
            let items = try FileManager.default.contentsOfDirectory(
                at: target, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
                .sorted { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending }
            if items.isEmpty { append("(empty)", kind: .muted); return }
            for url in items {
                let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                append(url.lastPathComponent + (isDir ? "/" : ""), kind: isDir ? .directory : .plain)
            }
        } catch {
            append("ls: \(error.localizedDescription)", kind: .error)
        }
    }

    private func cmdCd(tokens: [String]) {
        guard tokens.count > 1 else { cwd = documents; updatePrompt(); return }
        // Join everything after "cd" so unquoted names with spaces work.
        // e.g. `cd RS Infinity`  →  "RS Infinity"
        let arg = tokens.dropFirst().joined(separator: " ")
        var target: URL
        if arg == ".." {
            target = cwd.deletingLastPathComponent().resolvingSymlinksInPath()
        } else if arg == "~" || arg == "~/Documents" {
            target = documents
        } else {
            target = resolve(arg)
        }
        guard isInsideSandbox(target) else { append("permission denied: outside sandbox", kind: .error); return }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: target.path, isDirectory: &isDir), isDir.boolValue else {
            append("cd: no such directory: \(arg)", kind: .error); return
        }
        cwd = target.standardized
        updatePrompt()
    }

    private func cmdMkdir(tokens: [String]) {
        guard tokens.count > 1 else { append("usage: mkdir <name>", kind: .error); return }
        // Join everything after "mkdir" so unquoted names with spaces work.
        // e.g. `mkdir RS Infinity`  →  "RS Infinity"
        let name = tokens.dropFirst().joined(separator: " ")
        let target = resolve(name)
        guard isInsideSandbox(target) else { append("permission denied", kind: .error); return }
        do {
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            append("created: \(target.lastPathComponent)", kind: .success)
        } catch {
            append("mkdir: \(error.localizedDescription)", kind: .error)
        }
    }

    private func cmdRm(tokens: [String]) {
        var recursive = false
        var args = Array(tokens.dropFirst())
        if let i = args.firstIndex(of: "-r")  { recursive = true; args.remove(at: i) }
        if let i = args.firstIndex(of: "-rf") { recursive = true; args.remove(at: i) }
        guard !args.isEmpty else { append("usage: rm [-r] <path>", kind: .error); return }
        // Join everything after the flags so unquoted names with spaces work.
        // e.g. `rm RS Infinity.txt`  →  "RS Infinity.txt"
        // Quoted names (`rm "RS Infinity.txt"`) also work via tokenize().
        let pathArg = args.joined(separator: " ")
        let target = resolve(pathArg)
        guard isInsideSandbox(target) else { append("permission denied", kind: .error); return }
        guard FileManager.default.fileExists(atPath: target.path) else {
            append("rm: no such file: \(pathArg)", kind: .error); return
        }
        var isDir: ObjCBool = false
        FileManager.default.fileExists(atPath: target.path, isDirectory: &isDir)
        if isDir.boolValue && !recursive {
            append("rm: \(target.lastPathComponent) is a directory — use rm -r", kind: .error); return
        }
        do {
            try FileManager.default.removeItem(at: target)
            append("removed: \(target.lastPathComponent)", kind: .success)
            NotificationCenter.default.post(name: NSNotification.Name("FileDownloaded"), object: nil)
        } catch {
            append("rm: \(error.localizedDescription)", kind: .error)
        }
    }

    /// Splits a "src dst" token list into a (source, destination) pair,
    /// allowing either side to contain unquoted spaces. Tries every split
    /// point left→right and picks the first one whose left-hand side
    /// resolves to something that actually exists on disk; falls back to
    /// treating the last token alone as the destination.
    /// e.g. `RS Infinity.txt renamed.txt` → ("RS Infinity.txt", "renamed.txt")
    private func splitSourceDestination(_ args: [String]) -> (src: String, dst: String)? {
        guard args.count >= 2 else { return nil }
        for i in 1..<args.count {
            let candidateSrc = args[0..<i].joined(separator: " ")
            let candidateDst = args[i...].joined(separator: " ")
            if FileManager.default.fileExists(atPath: resolve(candidateSrc).path) {
                return (candidateSrc, candidateDst)
            }
        }
        // Nothing matched an existing path — fall back to "last token is dest".
        let src = args.dropLast().joined(separator: " ")
        let dst = args.last!
        return (src, dst)
    }

    private func cmdCp(tokens: [String]) {
        let args = Array(tokens.dropFirst())
        guard let (srcArg, dstArg) = splitSourceDestination(args) else {
            append("usage: cp <src> <dst>", kind: .error); return
        }
        let src = resolve(srcArg)
        var dst = resolve(dstArg)
        guard isInsideSandbox(src), isInsideSandbox(dst) else { append("permission denied", kind: .error); return }
        guard FileManager.default.fileExists(atPath: src.path) else {
            append("cp: no such file: \(srcArg)", kind: .error); return
        }
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: dst.path, isDirectory: &isDir), isDir.boolValue {
            dst = dst.appendingPathComponent(src.lastPathComponent)
        }
        do {
            try FileManager.default.copyItem(at: src, to: dst)
            append("copied \(src.lastPathComponent) → \(dst.lastPathComponent)", kind: .success)
        } catch {
            append("cp: \(error.localizedDescription)", kind: .error)
        }
    }

    private func cmdMv(tokens: [String]) {
        let args = Array(tokens.dropFirst())
        guard let (srcArg, dstArg) = splitSourceDestination(args) else {
            append("usage: mv <src> <dst>", kind: .error); return
        }
        let src = resolve(srcArg)
        var dst = resolve(dstArg)
        guard isInsideSandbox(src), isInsideSandbox(dst) else { append("permission denied", kind: .error); return }
        guard FileManager.default.fileExists(atPath: src.path) else {
            append("mv: no such file: \(srcArg)", kind: .error); return
        }
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: dst.path, isDirectory: &isDir), isDir.boolValue {
            dst = dst.appendingPathComponent(src.lastPathComponent)
        }
        do {
            try FileManager.default.moveItem(at: src, to: dst)
            append("moved \(src.lastPathComponent) → \(dst.lastPathComponent)", kind: .success)
            NotificationCenter.default.post(name: NSNotification.Name("FileDownloaded"), object: nil)
        } catch {
            append("mv: \(error.localizedDescription)", kind: .error)
        }
    }

    private func cmdCat(tokens: [String]) {
        guard tokens.count > 1 else { append("usage: cat <file>", kind: .error); return }
        // Join everything after "cat" so unquoted names with spaces work.
        let name = tokens.dropFirst().joined(separator: " ")
        let target = resolve(name)
        guard isInsideSandbox(target) else { append("permission denied", kind: .error); return }
        guard FileManager.default.fileExists(atPath: target.path) else {
            append("cat: no such file: \(name)", kind: .error); return
        }
        guard let content = try? String(contentsOf: target, encoding: .utf8) else {
            append("cat: cannot read (not UTF-8 text?)", kind: .error); return
        }
        let lines = content.components(separatedBy: .newlines)
        let cap = 150
        for line in lines.prefix(cap) { append(line, kind: .plain) }
        if lines.count > cap { append("… (\(lines.count - cap) more lines truncated)", kind: .muted) }
    }

    private func cmdFind(tokens: [String]) {
        var searchRoot = cwd
        var namePattern: String? = nil
        var args = Array(tokens.dropFirst())

        if let ni = args.firstIndex(of: "-name"), ni + 1 < args.count {
            namePattern = args[ni + 1]
            args.removeSubrange(ni...(ni + 1))
        }
        // Join any remaining tokens so an unquoted path with spaces works,
        // e.g. `find RS Infinity -name *.txt`.
        if !args.isEmpty {
            searchRoot = resolve(args.joined(separator: " "))
        }

        guard isInsideSandbox(searchRoot) else { append("permission denied", kind: .error); return }
        guard let enumerator = FileManager.default.enumerator(
            at: searchRoot, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
        ) else { append("find: cannot enumerate", kind: .error); return }

        var results: [URL] = []
        for case let url as URL in enumerator {
            let rel = url.path.replacingOccurrences(of: searchRoot.path, with: "")
            let depth = rel.components(separatedBy: "/").filter { !$0.isEmpty }.count
            if depth > 4 { enumerator.skipDescendants(); continue }
            if let pat = namePattern {
                if url.lastPathComponent.localizedCaseInsensitiveContains(pat) { results.append(url) }
            } else {
                results.append(url)
            }
            if results.count >= 200 { break }
        }

        if results.isEmpty { append("(no results)", kind: .muted); return }
        for url in results {
            let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            let rel = url.path.replacingOccurrences(of: documents.path, with: "~/Documents")
            append(rel + (isDir ? "/" : ""), kind: isDir ? .directory : .plain)
        }
        if results.count == 200 { append("(result capped at 200)", kind: .muted) }
    }

    private func cmdNew(tokens: [String]) {
        guard tokens.count > 1 else {
            append("usage: new <filename.ext>", kind: .error)
            append("  supported: txt  py  html  css  js  json  md  sh  swift  csv  xml  yaml", kind: .muted)
            return
        }
        // Join everything after "new" so unquoted names with spaces work.
        // e.g. `new RS Infinity.txt`  →  "RS Infinity.txt"
        // Quoted names (`new "RS Infinity.txt"`) also work via tokenize().
        let name = tokens.dropFirst().joined(separator: " ")
        let target = resolve(name)
        guard isInsideSandbox(target) else { append("permission denied: outside sandbox", kind: .error); return }
        guard !FileManager.default.fileExists(atPath: target.path) else {
            append("new: file already exists: \(name)", kind: .error); return
        }

        let ext      = target.pathExtension.lowercased()
        let baseName = target.deletingPathExtension().lastPathComponent
        let fileName = target.lastPathComponent
        let starter: String

        switch ext {
        case "txt":   starter = ""
        case "py":
            starter = "#!/usr/bin/env python3\n\ndef main():\n    print(\"Hello, World!\")\n\nif __name__ == \"__main__\":\n    main()\n"
        case "html":
            starter = "<!DOCTYPE html>\n<html lang=\"en\">\n<head>\n    <meta charset=\"UTF-8\">\n    <title>\(baseName)</title>\n</head>\n<body>\n    <h1>\(baseName)</h1>\n</body>\n</html>\n"
        case "css":
            starter = "/* \(fileName) */\n\n* { box-sizing: border-box; margin: 0; padding: 0; }\n\nbody {\n    font-family: system-ui, sans-serif;\n}\n"
        case "js":
            starter = "// \(fileName)\n\n(function () {\n    \"use strict\";\n\n    function main() {\n\n    }\n\n    main();\n})();\n"
        case "json":  starter = "{\n}\n"
        case "md":    starter = "# \(baseName)\n"
        case "sh":    starter = "#!/usr/bin/env bash\nset -euo pipefail\n\necho \"Hello from \(fileName)\"\n"
        case "swift": starter = "import Foundation\n\n// \(fileName)\n\n"
        case "csv":   starter = "column1,column2,column3\n"
        case "xml":   starter = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<root>\n\n</root>\n"
        case "yaml", "yml": starter = "# \(fileName)\n"
        default:      starter = ""
        }

        do {
            try starter.write(to: target, atomically: true, encoding: .utf8)
            let rel = target.path.replacingOccurrences(of: documents.path, with: "~/Documents")
            append("created: \(rel)", kind: .success)
            NotificationCenter.default.post(name: NSNotification.Name("FileDownloaded"), object: nil)
        } catch {
            append("new: \(error.localizedDescription)", kind: .error)
        }
    }

    // MARK: - SRT Subtitle Tag Cleaner

    /// Reads an SRT file trying multiple encodings in order:
    /// UTF-8 (with/without BOM) → UTF-16 → Windows-1256 (Arabic) →
    /// Windows-1252 (Western) → ISO-8859-1 → lossy fallback.
    /// Returns nil only if the file cannot be read from disk at all.
    private static func readSRT(at url: URL) -> String? {
        guard let data = try? Data(contentsOf: url) else { return nil }

        // UTF-8 BOM: EF BB BF
        if data.count >= 3,
           data[0] == 0xEF, data[1] == 0xBB, data[2] == 0xBF,
           let s = String(data: data.dropFirst(3), encoding: .utf8) { return s }

        // Plain UTF-8
        if let s = String(data: data, encoding: .utf8) { return s }

        // UTF-16 (handles both LE and BE BOMs)
        if let s = String(data: data, encoding: .utf16) { return s }

        // Windows-1256 — Arabic / Farsi SRT files
        if let s = String(data: data, encoding: .init(rawValue: 1256)) { return s }

        // Windows-1252 — Western European (covers most Latin-script SRTs)
        if let s = String(data: data, encoding: .windowsCP1252) { return s }

        // ISO-8859-1 — strict Latin-1
        if let s = String(data: data, encoding: .isoLatin1) { return s }

        // Last resort: map non-ASCII bytes to '?' so we can still strip tags
        return String(bytes: data.map { $0 < 0x80 ? $0 : 0x3F }, encoding: .ascii)
    }

    /// srtsub [file.srt | *.srt | directory]
    ///
    /// Strips ASS-style positioning/style override blocks from SRT files.
    /// Targets include:
    ///   • {\an8}  {\an1}  … any {\...} block
    ///   • <font ...> / </font>  (common in some SRT encoders)
    ///
    /// If no argument is given, processes every *.srt in cwd.
    /// Originals are overwritten in-place (UTF-8).
    private func cmdSrtSub(tokens: [String]) {
        // ── Collect target URLs ────────────────────────────────────────────────
        var targets: [URL] = []

        if tokens.count == 1 {
            // No argument → all .srt files in cwd
            if let items = try? FileManager.default.contentsOfDirectory(
                at: cwd, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                targets = items.filter { $0.pathExtension.lowercased() == "srt" }
            }
            if targets.isEmpty {
                append("srtsub: no .srt files found in current directory.", kind: .muted)
                return
            }
        } else {
            // Argument provided
            let arg = tokens.dropFirst().joined(separator: " ")

            // Wildcard: *.srt  (only supports simple "*.srt" glob in cwd)
            if arg == "*.srt" {
                if let items = try? FileManager.default.contentsOfDirectory(
                    at: cwd, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                    targets = items.filter { $0.pathExtension.lowercased() == "srt" }
                }
                if targets.isEmpty {
                    append("srtsub: no .srt files found in current directory.", kind: .muted)
                    return
                }
            } else {
                let url = resolve(arg)
                var isDir: ObjCBool = false
                if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                    // Directory → all .srt inside
                    if let items = try? FileManager.default.contentsOfDirectory(
                        at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                        targets = items.filter { $0.pathExtension.lowercased() == "srt" }
                    }
                    if targets.isEmpty {
                        append("srtsub: no .srt files found in '\(arg)'.", kind: .muted)
                        return
                    }
                } else {
                    // Single file
                    guard url.pathExtension.lowercased() == "srt" else {
                        append("srtsub: '\(arg)' is not an .srt file.", kind: .error)
                        return
                    }
                    guard FileManager.default.fileExists(atPath: url.path) else {
                        append("srtsub: no such file: \(arg)", kind: .error)
                        return
                    }
                    targets = [url]
                }
            }
        }

        // ── Sandbox check ──────────────────────────────────────────────────────
        for url in targets {
            guard isInsideSandbox(url) else {
                append("srtsub: permission denied: \(url.lastPathComponent)", kind: .error)
                return
            }
        }

        // ── Process each file ─────────────────────────────────────────────────
        var cleaned = 0
        var unchanged = 0
        var failed = 0

        // Regex patterns to strip:
        //   1. {\an8}  {\an1}  {\pos(x,y)}  — any {…} block
        //   2. <font color="…">  </font>      — font tags common in srt
        let curlPattern  = try? NSRegularExpression(pattern: "\\{[^}]*\\}", options: [])
        let fontPattern  = try? NSRegularExpression(pattern: "</?font[^>]*>", options: [.caseInsensitive])

        for url in targets {
            guard let original = Self.readSRT(at: url) else {
                append("  ✗ \(url.lastPathComponent): cannot read (unrecognised encoding)", kind: .error)
                failed += 1
                continue
            }

            var result = original
            let nsResult = result as NSString
            let fullRange = NSRange(location: 0, length: nsResult.length)

            // Strip {…} blocks
            if let re = curlPattern {
                result = re.stringByReplacingMatches(in: result, range: NSRange(result.startIndex..., in: result), withTemplate: "")
            }
            // Strip <font …> / </font>
            if let re = fontPattern {
                result = re.stringByReplacingMatches(in: result, range: NSRange(result.startIndex..., in: result), withTemplate: "")
            }

            if result == original {
                append("  – \(url.lastPathComponent): no tags found", kind: .muted)
                unchanged += 1
                continue
            }

            do {
                try result.write(to: url, atomically: true, encoding: .utf8)
                append("  ✓ \(url.lastPathComponent): cleaned", kind: .success)
                cleaned += 1
            } catch {
                append("  ✗ \(url.lastPathComponent): \(error.localizedDescription)", kind: .error)
                failed += 1
            }
        }

        // ── Summary ───────────────────────────────────────────────────────────
        append("Done — \(cleaned) cleaned, \(unchanged) unchanged, \(failed) failed.", kind: .system)
        if cleaned > 0 {
            NotificationCenter.default.post(name: NSNotification.Name("FileDownloaded"), object: nil)
        }
    }

    // MARK: - RS Clone

    /// Step 1 – user typed "rsclone": ask for filename
    private func cmdRsCloneStart() {
        cloneStep = .awaitingFilename
        append("── RS Clone ──────────────────────────", kind: .system)
        append("Enter source filename (e.g. MyMovie.S01.E01.mp4):", kind: .muted)
        append("  Supported extensions: mp4  srt  mkv  avi  mov", kind: .muted)
    }

    /// Step 2 / 3 – receives each line of user input during the wizard
    private func cmdRsCloneInput(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)

        // Allow aborting at any step
        if trimmed.lowercased() == "cancel" || trimmed.lowercased() == "q" {
            cloneStep    = .idle
            cloneSrcName = ""
            append("rsclone: cancelled.", kind: .muted)
            return
        }

        switch cloneStep {

        // ── Awaiting filename ────────────────────────────────────────────────
        case .awaitingFilename:
            let ext = (trimmed as NSString).pathExtension.lowercased()
            let allowed = ["mp4", "srt", "mkv", "avi", "mov"]
            guard allowed.contains(ext) else {
                append("rsclone: unsupported extension '\(ext)'.", kind: .error)
                append("  Use: mp4  srt  mkv  avi  mov  — or type 'cancel'", kind: .muted)
                return
            }
            // Verify it contains a recognisable SxxExx pattern
            guard rscloneEpisodeRange(in: trimmed) != nil else {
                append("rsclone: no SxxExx pattern found in '\(trimmed)'.", kind: .error)
                append("  Example: MyShow.S01.E01.mp4  or  Show_S02E05.srt", kind: .muted)
                return
            }
            cloneSrcName = trimmed
            cloneStep    = .awaitingCount
            append("Source: \(trimmed)", kind: .success)
            append("How many clones to generate? (e.g. 12  →  creates E02…E12):", kind: .muted)

        // ── Awaiting count ───────────────────────────────────────────────────
        case .awaitingCount:
            guard let count = Int(trimmed), count >= 1, count <= 999 else {
                append("rsclone: enter a number between 1 and 999  (or 'cancel')", kind: .error)
                return
            }
            cloneStep = .idle
            rscloneGenerate(sourceName: cloneSrcName, cloneCount: count)
            cloneSrcName = ""

        case .idle:
            break
        }
    }

    // ── Helpers ──────────────────────────────────────────────────────────────

    /// Returns the range of the episode-number token inside `name`, e.g. "E01"
    private func rscloneEpisodeRange(in name: String) -> Range<String.Index>? {
        // Matches E01, E001, e01, e001 — preceded by a dot, underscore, word
        // boundary, or directly by "Sxx" (e.g. "S01E01" with no separator)
        let pattern = "(?i)(?<=[._]|\\b|S\\d{1,3})E(\\d{2,3})(?=[._]|$|\\b)"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = name as NSString
        let match = regex.firstMatch(in: name, range: NSRange(location: 0, length: ns.length))
        guard let m = match, let range = Range(m.range, in: name) else { return nil }
        return range
    }

    /// Reads the episode number digits from the source name
    private func rscloneEpisodeNumber(from name: String) -> (digits: String, width: Int)? {
        let pattern = "(?i)(?<=[._]|\\b|S\\d{1,3})E(\\d{2,3})(?=[._]|$|\\b)"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = name as NSString
        guard let m = regex.firstMatch(in: name, range: NSRange(location: 0, length: ns.length)),
              m.numberOfRanges > 1,
              let captureRange = Range(m.range(at: 1), in: name)
        else { return nil }
        let digits = String(name[captureRange])
        return (digits, digits.count)
    }

    /// Creates `cloneCount` files in cwd, incrementing the episode number each time
    private func rscloneGenerate(sourceName: String, cloneCount: Int) {
        guard let (epDigits, padWidth) = rscloneEpisodeNumber(from: sourceName) else {
            append("rsclone: internal parse error.", kind: .error); return
        }
        guard let startEp = Int(epDigits) else {
            append("rsclone: could not read episode number.", kind: .error); return
        }

        // Determine empty content stub for the extension
        let ext = (sourceName as NSString).pathExtension.lowercased()
        let stub: Data = rscloneStub(for: ext)

        var created = 0
        var skipped = 0
        append("Generating \(cloneCount) file(s)…", kind: .muted)

        for i in 1...cloneCount {
            let newEp   = startEp + i
            let newEpStr = String(format: "%0\(padWidth)d", newEp)

            // Replace e.g. "E01" → "E02", preserving original case prefix
            let episodeToken = rscloneEpisodeToken(in: sourceName) ?? ("E" + epDigits)
            let prefix       = String(episodeToken.prefix(1))          // "E" or "e"
            let newToken     = prefix + newEpStr
            let newName      = sourceName.replacingOccurrences(
                of: episodeToken, with: newToken,
                options: .caseInsensitive,
                range: sourceName.range(of: episodeToken, options: .caseInsensitive))

            let target = cwd.appendingPathComponent(newName)
            guard isInsideSandbox(target) else {
                append("rsclone: sandbox violation for \(newName)", kind: .error)
                skipped += 1
                continue
            }
            if FileManager.default.fileExists(atPath: target.path) {
                append("  skip (exists): \(newName)", kind: .muted)
                skipped += 1
                continue
            }
            do {
                try stub.write(to: target)
                append("  + \(newName)", kind: .success)
                created += 1
            } catch {
                append("  ✗ \(newName): \(error.localizedDescription)", kind: .error)
                skipped += 1
            }
        }

        append("Done — \(created) created, \(skipped) skipped.", kind: .system)
        if created > 0 {
            NotificationCenter.default.post(name: NSNotification.Name("FileDownloaded"), object: nil)
        }
    }

    /// Returns the full episode token as it appears in the string (e.g. "E01", "e003")
    private func rscloneEpisodeToken(in name: String) -> String? {
        let pattern = "(?i)(?<=[._]|\\b|S\\d{1,3})(E\\d{2,3})(?=[._]|$|\\b)"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = name as NSString
        guard let m = regex.firstMatch(in: name, range: NSRange(location: 0, length: ns.length)),
              let range = Range(m.range(at: 1), in: name)
        else { return nil }
        return String(name[range])
    }

    /// Returns minimal valid stub bytes for the given extension
    private func rscloneStub(for ext: String) -> Data {
        switch ext {
        case "srt":
            // Minimal valid SRT — one empty subtitle entry
            let srt = "1\n00:00:00,000 --> 00:00:01,000\n\n\n"
            return Data(srt.utf8)
        case "mp4", "m4v":
            // Minimal ISO Base Media / MP4 ftyp box (28 bytes)
            let ftyp: [UInt8] = [
                0x00, 0x00, 0x00, 0x1C,             // box size = 28
                0x66, 0x74, 0x79, 0x70,             // "ftyp"
                0x69, 0x73, 0x6F, 0x6D,             // major brand: isom
                0x00, 0x00, 0x02, 0x00,             // minor version
                0x69, 0x73, 0x6F, 0x6D,             // compatible: isom
                0x69, 0x73, 0x6F, 0x32,             // compatible: iso2
                0x61, 0x76, 0x63, 0x31              // compatible: avc1
            ]
            return Data(ftyp)
        case "mkv":
            // Minimal EBML header magic for MKV
            let ebml: [UInt8] = [0x1A, 0x45, 0xDF, 0xA3]
            return Data(ebml)
        case "avi":
            // RIFF header stub
            let riff: [UInt8] = [
                0x52, 0x49, 0x46, 0x46,  // "RIFF"
                0x00, 0x00, 0x00, 0x00,  // chunk size (0 = empty)
                0x41, 0x56, 0x49, 0x20   // "AVI "
            ]
            return Data(riff)
        case "mov":
            // Minimal QuickTime ftyp
            let qt: [UInt8] = [
                0x00, 0x00, 0x00, 0x14,
                0x66, 0x74, 0x79, 0x70,
                0x71, 0x74, 0x20, 0x20,  // "qt  "
                0x00, 0x00, 0x00, 0x00,
                0x71, 0x74, 0x20, 0x20
            ]
            return Data(qt)
        default:
            return Data()
        }
    }

    // MARK: - History Navigation

    @objc private func historyUp() {
        guard !history.isEmpty else { return }
        historyIndex = max(0, historyIndex - 1)
        inputField.text = history.indices.contains(historyIndex) ? history[historyIndex] : ""
    }

    @objc private func historyDown() {
        guard !history.isEmpty else { return }
        historyIndex = min(history.count, historyIndex + 1)
        inputField.text = historyIndex < history.count ? history[historyIndex] : ""
    }

    @objc private func dismissSelf() {
        if let onClose { onClose() } else { dismiss(animated: true) }
    }

    // MARK: - Path Helpers

     func resolve(_ path: String) -> URL {
        let raw: URL
        if path.hasPrefix("/") {
            raw = URL(fileURLWithPath: path).standardized
        } else if path.hasPrefix("~/Documents") {
            raw = URL(fileURLWithPath: path.replacingOccurrences(of: "~/Documents", with: documents.path)).standardized
        } else if path.hasPrefix("~") {
            raw = URL(fileURLWithPath: path.replacingOccurrences(of: "~", with: documents.path)).standardized
        } else {
            raw = cwd.appendingPathComponent(path).standardized
        }
        return raw.resolvingSymlinksInPath()
    }

     func isInsideSandbox(_ url: URL) -> Bool {
        let real    = url.resolvingSymlinksInPath().path
        let sandbox = documents.resolvingSymlinksInPath().path
        return real.hasPrefix(sandbox)
    }

    private func tokenize(_ raw: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var inQuote = false
        var quoteChar: Character = "\""
        for ch in raw {
            if inQuote {
                if ch == quoteChar { inQuote = false } else { current.append(ch) }
            } else if ch == "\"" || ch == "'" {
                inQuote = true; quoteChar = ch
            } else if ch == " " {
                if !current.isEmpty { tokens.append(current); current = "" }
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty { tokens.append(current) }
        return tokens
    }

    // MARK: - Output

     struct TerminalLine {
        enum Kind { case plain, input, success, error, muted, system, directory }
        var text: String { _text }
        var kind: Kind   { _kind }
        private let _text: String
        private let _kind: Kind
        init(_ text: String, kind: Kind) { _text = text; _kind = kind }
    }

     func append(_ text: String, kind: TerminalLine.Kind) {
        outputLines.append(TerminalLine(text, kind: kind))
    }

    func renderOutput() {
        let full  = NSMutableAttributedString()
        let mono  = UIFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        let monoB = UIFont.monospacedSystemFont(ofSize: 12, weight: .semibold)

        for line in outputLines {
            let color: UIColor
            let font: UIFont
            switch line.kind {
            case .plain:     color = UIColor(white: 0.85, alpha: 1);     font = mono
            case .input:     color = UIColor(rsHex: "#A8E6CF");            font = monoB
            case .success:   color = UIColor(rsHex: "#00FF85");            font = mono
            case .error:     color = UIColor(rsHex: "#FF5C5C");            font = mono
            case .muted:     color = UIColor(white: 0.45, alpha: 1);     font = mono
            case .system:    color = UIColor(rsHex: "#00FF85");            font = monoB
            case .directory: color = UIColor(rsHex: "#79B8FF");            font = mono
            }
            full.append(NSAttributedString(
                string: line.text + "\n",
                attributes: [.font: font, .foregroundColor: color]
            ))
        }
        outputTextView.attributedText = full
    }

    func scrollToBottom() {
        guard outputTextView.text.count > 0 else { return }
        let range = NSRange(location: outputTextView.text.count - 1, length: 1)
        outputTextView.scrollRangeToVisible(range)
    }
}

// MARK: - UITextFieldDelegate

extension RSMiniTerminalViewController: UITextFieldDelegate {
    func textFieldShouldReturn(_ tf: UITextField) -> Bool {
        executeCommand()
        return true
    }
}


// MARK: - Hex colour helper (renamed so it can't clash with an existing UIColor(hex:))

extension UIColor {
    convenience init(rsHex hex: String) {
        let h = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        var v: UInt64 = 0
        Scanner(string: h).scanHexInt64(&v)
        self.init(red: CGFloat((v >> 16) & 0xFF) / 255,
                  green: CGFloat((v >> 8) & 0xFF) / 255,
                  blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }
}
