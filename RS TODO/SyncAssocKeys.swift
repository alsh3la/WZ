//
//  SyncAssocKeys.swift
//  Grim
//
//  Created by rs on 19/10/2026.
//


//
//  RScodviewcontroller+sync.swift
//  RS Infinity
//
//  Sync improvements:
//  • handleReceivedTasks now MERGES instead of replaces:
//      – tasks removed on Mac are removed on iOS
//      – tasks already locally overridden (toggled/deleted from iOS) keep
//        their local state until Mac acknowledges with a newer timestamp
//  • notifyItemToggled / notifyItemDeleted push single-task changes
//    immediately to Mac so state stays in lock-step
//  • Local overrides are stored with a timestamp; once Mac echoes back a
//    version with a newer timestamp, the override is cleared automatically

import UIKit
import ObjectiveC

// MARK: – Associated-object keys for stored properties in extension

private enum SyncAssocKeys {
    static var overrides  = "syncLocalOverrides_v1"
    /// UserDefaults key for the Auto Sync switch (absent = ON by default).
    static let autoSync   = "RSCod.autoSyncEnabled"
}

// MARK: – LocalOverride value

private struct LocalOverride {
    let task:      SyncTask
    let localTime: Date        // when iOS made the change
}

// MARK: – RSCodViewController + Sync

extension RSCodViewController {

    // ----------------------------------------------------------------
    // MARK: Stored-property shims via associated objects
    // ----------------------------------------------------------------

    /// iOS-side mutations that haven't been confirmed back by Mac yet.
    /// Key = task UUID.  Cleared per-entry once Mac echoes a newer timestamp.
    private var syncLocalOverrides: [UUID: LocalOverride] {
        get {
            (objc_getAssociatedObject(self, &SyncAssocKeys.overrides)
             as? [UUID: LocalOverride]) ?? [:]
        }
        set {
            objc_setAssociatedObject(self, &SyncAssocKeys.overrides,
                                     newValue,
                                     .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        }
    }

    // ----------------------------------------------------------------
    // MARK: Convenience
    // ----------------------------------------------------------------

    /// Whether the currently active list is the Mac TASK sync list.
    var isSyncList: Bool {
        guard !lists.isEmpty else { return false }
        return lists[activeIndex].name == syncListName
    }

    private var syncListName: String { "📋 TASK Sync" }

    /// Auto Sync: when ON the app searches for the Mac and connects by itself.
    /// Defaults to ON until the user turns it off in the sync (wifi) popup.
    var isAutoSyncEnabled: Bool {
        get { UserDefaults.standard.object(forKey: SyncAssocKeys.autoSync) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: SyncAssocKeys.autoSync) }
    }

    private func setAutoSync(_ on: Bool) {
        isAutoSyncEnabled = on
        if on {
            syncClient.start()
            showToast("Auto Sync on")
        } else {
            syncClient.stop()          // drops the connection + stops the Mac search
            showToast("Auto Sync off")
        }
    }

    // ----------------------------------------------------------------
    // MARK: Entry point
    // ----------------------------------------------------------------

    func setupSync() {
        syncClient.onReceiveTasks = { [weak self] tasks in
            self?.handleReceivedTasks(tasks)
        }
        syncClient.onConnectionChange = { [weak self] connected in
            DispatchQueue.main.async {
                self?.updateSyncBarButton(connected: connected)
                // Auto-push removed — sync now only happens when the user taps
                // "Push All Lists" or "Select Lists to Push…" from the sync alert.
            }
        }
        var items = navigationItem.rightBarButtonItems ?? []
        items.append(syncBarButton)
        navigationItem.rightBarButtonItems = items
        if isAutoSyncEnabled { syncClient.start() }
    }

    // ----------------------------------------------------------------
    // MARK: Manual list-switch hook (no auto-push)
    // ----------------------------------------------------------------

    /// Call from your list-switcher (didSelectList / viewWillAppear) when
    /// navigating to the TASK Sync list. No longer pushes automatically —
    /// Mac's snapshot still arrives on its own via onReceiveTasks; iOS only
    /// pushes when the user taps Push All / Select Lists to Push.
    func didSwitchToSyncList() { }

    /// No-op now that auto-sync is gone; kept so existing call sites compile.
    func didLeaveSyncList() { }

    // ----------------------------------------------------------------
    // MARK: iOS → Mac  (single-item push-back)
    // ----------------------------------------------------------------

    /// Call when user toggles completion on a TASK Sync list item.
    /// Records a local override and immediately pushes the change to Mac.
    func notifyItemToggled(item: CODItem, category: String) {
        guard syncClient.isConnected else { return }
        let task = makeSyncTask(from: item, category: category, isDeleted: false)
        syncLocalOverrides[task.id] = LocalOverride(task: task, localTime: task.timestamp)
        syncClient.pushSingleTask(task)
    }

    /// Call when user swipe-deletes a TASK Sync list item.
    /// Records a local override, pushes a deletion tombstone to Mac,
    /// and removes the override once the next receive confirms the deletion.
    func notifyItemDeleted(item: CODItem, category: String) {
        guard syncClient.isConnected else { return }
        var task       = makeSyncTask(from: item, category: category, isDeleted: true)
        task.isDeleted = true
        syncLocalOverrides[task.id] = LocalOverride(task: task, localTime: task.timestamp)
        syncClient.pushSingleTask(task)
        // The item is already removed from `categories` by RScod.swift before
        // this is called, so no extra UI work needed here.
    }
    /// Call when user edits a TASK Sync list item (name or value changed).
    /// Records a local override and immediately pushes the updated task to Mac.
    func notifyItemEdited(item: CODItem, category: String) {
        guard syncClient.isConnected else { return }
        let task = makeSyncTask(from: item, category: category, isDeleted: false)
        syncLocalOverrides[task.id] = LocalOverride(task: task, localTime: task.timestamp)
        syncClient.pushSingleTask(task)
    }
    // ----------------------------------------------------------------
    // MARK: Mac → iOS  (receive + merge)
    // ----------------------------------------------------------------

    /// Replaces the "📋 TASK Sync" list with a smart merge of the incoming
    /// payload, local overrides, and implicit deletions (items missing from
    /// Mac broadcast are removed on iOS too).
    private func handleReceivedTasks(_ tasks: [SyncTask]) {
        guard !tasks.isEmpty else { return }

        // ── 1. Build lookup dict of what Mac just sent (non-deleted) ──────
        let macByID: [UUID: SyncTask] = Dictionary(
            uniqueKeysWithValues: tasks
                .filter { !$0.isDeleted }
                .map    { ($0.id, $0) }
        )

        // ── 2. Expire overrides that Mac has caught up with ───────────────
        var overrides = syncLocalOverrides
        for (id, override) in overrides {
            if let mac = macByID[id], mac.timestamp >= override.localTime {
                overrides.removeValue(forKey: id)
            }
        }
        // Also clear overrides for items Mac explicitly deleted
        for task in tasks where task.isDeleted {
            overrides.removeValue(forKey: task.id)
        }
        syncLocalOverrides = overrides

        // ── 3. Build merged category structure ────────────────────────────
        //     • Start from Mac's list (preserves Mac's category/order)
        //     • Apply active local overrides on top
        //     • Skip items locally marked deleted

        var categoryOrder: [String]      = []
        var grouped: [String: [CODItem]] = [:]

        for var syncTask in tasks {
            // Item was already pushed as deleted from iOS — skip it
            if let override = overrides[syncTask.id] {
                if override.task.isDeleted { continue }
                // iOS made a local change (toggle) not yet confirmed — use local state
                syncTask.completed = override.task.completed
                syncTask.timestamp = override.task.timestamp
            }

            var item       = CODItem(name: syncTask.title, value: syncTask.value)
            item.id        = syncTask.id
            item.isChecked = syncTask.completed

            if grouped[syncTask.category] == nil {
                categoryOrder.append(syncTask.category)
                grouped[syncTask.category] = []
            }
            grouped[syncTask.category]!.append(item)
        }

        let categories: [CODCategory] = categoryOrder.compactMap { name in
            grouped[name].map { CODCategory(name: name, items: $0) }
        }

        // ── 4. Write into lists & refresh UI ─────────────────────────────
        let wasActive: Bool
        if let idx = lists.firstIndex(where: { $0.name == syncListName }) {
            wasActive           = (idx == activeIndex)
            lists[idx].categories = categories
        } else {
            lists.append(CODList(name: syncListName, categories: categories))
            wasActive = false
        }

        saveLists()

        if wasActive {
            tableView.reloadData()
            refreshEmpty()
        }

        let count = tasks.filter { !$0.isDeleted }.count
        showToast("⇄ \(count) task\(count == 1 ? "" : "s") synced")
    }

    // ----------------------------------------------------------------
    // MARK: iOS → Mac  (full push)
    // ----------------------------------------------------------------

    func pushLocalTasks(filter: Set<String>? = nil) {
        let payload: [SyncTask] = lists
            .filter { list in
                guard list.name != syncListName else { return false }
                if let filter { return filter.contains(list.name) }
                return true
            }
            .flatMap { list in
                list.categories.flatMap { cat in
                    cat.items.map { item in
                        makeSyncTask(from: item, category: cat.name,
                                     isDeleted: false, listName: list.name)
                    }
                }
            }

        guard !payload.isEmpty else { return }
        syncClient.pushTasks(payload)
    }

    // ----------------------------------------------------------------
    // MARK: Sync bar button
    // ----------------------------------------------------------------

    func makeSyncBarButton() -> UIBarButtonItem {
        UIBarButtonItem(
            image:  disconnectedIcon,
            style:  .plain,
            target: self,
            action: #selector(syncButtonTapped)
        ).then { $0.tintColor = CODDS.textMuted }
    }

    @objc func syncButtonTapped() {
        let connected = syncClient.isConnected
        let dateStr: String = {
            guard let d = syncClient.lastSyncDate else { return "Never" }
            let f = RelativeDateTimeFormatter(); f.unitsStyle = .full
            return f.localizedString(for: d, relativeTo: Date())
        }()
        let autoOn = isAutoSyncEnabled
        let status = connected ? "Connected"
                   : (autoOn ? "Searching for TASK app on your Mac…" : "Not connected")
        let alert = UIAlertController(
            title:          connected ? "⇄ Connected to TASK" : "WiFi Sync",
            message:        "Last sync: \(dateStr)\n\nStatus: \(status)\nAuto Sync: \(autoOn ? "On" : "Off")",
            preferredStyle: .alert
        )
        if connected {
            alert.addAction(UIAlertAction(title: "Push All Lists", style: .default) { [weak self] _ in
                self?.pushLocalTasks()
                self?.showToast("Pushed to Mac ✓")
            })
            alert.addAction(UIAlertAction(title: "Select Lists to Push…", style: .default) { [weak self] _ in
                self?.showSyncListSelector()
            })
        }
        if !connected && !autoOn {
            alert.addAction(UIAlertAction(title: "Connect Now", style: .default) { [weak self] _ in
                self?.syncClient.start()
                self?.showToast("Searching for Mac…")
            })
        }
        alert.addAction(UIAlertAction(title: autoOn ? "Turn Off Auto Sync" : "Turn On Auto Sync",
                                      style: autoOn ? .destructive : .default) { [weak self] _ in
            self?.setAutoSync(!autoOn)
        })
        alert.addAction(UIAlertAction(title: "OK", style: .cancel))
        present(alert, animated: true)
    }

    // ----------------------------------------------------------------
    // MARK: List selector sheet
    // ----------------------------------------------------------------

    private var syncSelectedListNames: Set<String>? {
        get {
            guard let arr = UserDefaults.standard.object(forKey: "RSCod.syncSelectedLists") as? [String]
            else { return nil }
            return Set(arr)
        }
        set {
            if let names = newValue {
                UserDefaults.standard.set(Array(names), forKey: "RSCod.syncSelectedLists")
            } else {
                UserDefaults.standard.removeObject(forKey: "RSCod.syncSelectedLists")
            }
        }
    }

    func showSyncListSelector() {
        let pushable = lists.filter { $0.name != syncListName }.map { $0.name }
        guard !pushable.isEmpty else { showToast("No lists to push"); return }

        let initial = syncSelectedListNames ?? Set(pushable)
        let vc = SyncListSelectorViewController(allLists: pushable, selected: initial) { [weak self] chosen in
            guard let self else { return }
            self.syncSelectedListNames = chosen
            self.pushLocalTasks(filter: chosen)
            self.showToast("Pushed \(chosen.count) list\(chosen.count == 1 ? "" : "s") ✓")
        }

        let nav = UINavigationController(rootViewController: vc)
        if let sheet = nav.sheetPresentationController {
            sheet.detents               = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
        }
        present(nav, animated: true)
    }

    // ----------------------------------------------------------------
    // MARK: Nav bar button
    // ----------------------------------------------------------------

    private func updateSyncBarButton(connected: Bool) {
        syncBarButton.image     = connected ? connectedIcon : disconnectedIcon
        syncBarButton.tintColor = connected ? CODDS.success : CODDS.textMuted
        guard connected else { return }
        UIView.animate(withDuration: 0.12, animations: {
            self.syncBarButton.customView?.transform = CGAffineTransform(scaleX: 1.3, y: 1.3)
        }, completion: { _ in
            UIView.animate(withDuration: 0.12) {
                self.syncBarButton.customView?.transform = .identity
            }
        })
    }

    // ----------------------------------------------------------------
    // MARK: Toast
    // ----------------------------------------------------------------

    func showToast(_ message: String) {
        guard let windowScene = UIApplication.shared.connectedScenes
            .first(where: { $0.activationState == .foregroundActive }) as? UIWindowScene,
              let rootView = windowScene.windows.first?.rootViewController?.view ?? view
        else { return }

        let label                  = UILabel()
        label.text                 = message
        label.font                 = .systemFont(ofSize: 13, weight: .semibold)
        label.textColor            = CODDS.success
        label.textAlignment        = .center
        label.backgroundColor      = CODDS.success.withAlphaComponent(0.12)
        label.layer.cornerRadius   = 12
        label.layer.borderWidth    = 1
        label.layer.borderColor    = CODDS.success.withAlphaComponent(0.25).cgColor
        label.clipsToBounds        = true
        label.translatesAutoresizingMaskIntoConstraints = false
        label.alpha                = 0

        rootView.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: rootView.centerXAnchor),
            label.bottomAnchor.constraint(equalTo: rootView.safeAreaLayoutGuide.bottomAnchor, constant: -24),
            label.heightAnchor.constraint(equalToConstant: 36),
            label.widthAnchor.constraint(greaterThanOrEqualToConstant: 120),
        ])
        label.layoutIfNeeded()
        label.frame = label.frame.insetBy(dx: -20, dy: 0)

        UIView.animate(withDuration: 0.25) { label.alpha = 1 } completion: { _ in
            UIView.animate(withDuration: 0.3, delay: 2.0) { label.alpha = 0 } completion: { _ in
                label.removeFromSuperview()
            }
        }
    }

    // ----------------------------------------------------------------
    // MARK: Icons
    // ----------------------------------------------------------------

    private var connectedIcon: UIImage? {
        UIImage(systemName: "wifi",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .medium))
    }
    private var disconnectedIcon: UIImage? {
        UIImage(systemName: "wifi.slash",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .medium))
    }

    // ----------------------------------------------------------------
    // MARK: Helpers
    // ----------------------------------------------------------------

    /// Builds a SyncTask from a CODItem.
    /// priority is derived from value if it matches a known tag, else "Medium".
    private func makeSyncTask(from item: CODItem,
                               category: String,
                              isDeleted: Bool,
                               listName: String? = nil) -> SyncTask {
        let knownPriorities = ["Low", "Medium", "High"]
        let priority        = knownPriorities.contains(item.value) ? item.value : "Medium"
        return SyncTask(
            id:        item.id,
            title:     item.name,
            priority:  priority,
            value:     item.value,
            completed: item.isChecked,
            timestamp: Date(),
            category:  listName.map { "\($0)/\(category)" } ?? category,
            isDeleted: isDeleted
        )
    }
}

// ----------------------------------------------------------------
// MARK: UIBarButtonItem convenience
// ----------------------------------------------------------------

private extension UIBarButtonItem {
    @discardableResult func then(_ configure: (UIBarButtonItem) -> Void) -> UIBarButtonItem {
        configure(self); return self
    }
}

// ============================================================
// MARK: – SyncListSelectorViewController
// ============================================================

private final class SyncListSelectorViewController: UITableViewController {

    private let allLists: [String]
    private var selected: Set<String>
    private let onDone:   (Set<String>) -> Void

    private lazy var pushButton: UIBarButtonItem = {
        let btn = UIBarButtonItem(title: "Push", style: .done,
                                  target: self, action: #selector(done))
        btn.isEnabled = !selected.isEmpty
        return btn
    }()

    init(allLists: [String], selected: Set<String>, onDone: @escaping (Set<String>) -> Void) {
        self.allLists = allLists
        self.selected = selected
        self.onDone   = onDone
        super.init(style: .insetGrouped)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Select Lists to Push"
        navigationItem.leftBarButtonItem  = UIBarButtonItem(title: "Cancel", style: .plain,
                                                            target: self, action: #selector(cancel))
        navigationItem.rightBarButtonItem = pushButton
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        allLists.count
    }

    override func tableView(_ tableView: UITableView,
                            cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        let name = allLists[indexPath.row]
        cell.textLabel?.text = name
        cell.accessoryType   = selected.contains(name) ? .checkmark : .none
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let name = allLists[indexPath.row]
        if selected.contains(name) { selected.remove(name) } else { selected.insert(name) }
        tableView.reloadRows(at: [indexPath], with: .automatic)
        pushButton.isEnabled = !selected.isEmpty
    }

    override func tableView(_ tableView: UITableView,
                            titleForHeaderInSection section: Int) -> String? { "Lists" }
    override func tableView(_ tableView: UITableView,
                            titleForFooterInSection section: Int) -> String? {
        "\(selected.count) of \(allLists.count) selected"
    }

    @objc private func cancel() { dismiss(animated: true) }
    @objc private func done() {
        let chosen = selected
        dismiss(animated: true) { self.onDone(chosen) }
    }
}
