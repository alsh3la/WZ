import UIKit

/// Root of the inspector sheet: header + tab bar + hosted panels.
/// Presented by `WebInspector.present(from:)` inside a navigation controller so panels
/// can push detail screens (network request, element, text editor).
@MainActor
final class InspectorViewController: UIViewController, UIAdaptivePresentationControllerDelegate {

    enum Tab: Int, CaseIterable {
        case console, network, elements, storage, playground

        /// The Playground tab follows the "Addon Playground" setting.
        static var visible: [Tab] {
            BrowserSettingsStore.shared.playgroundEnabled ? allCases : allCases.filter { $0 != .playground }
        }

        var title: String {
            switch self {
            case .console: return "Console"
            case .network: return "Network"
            case .elements: return "Elements"
            case .storage: return "Storage"
            case .playground: return "Playground"
            }
        }

        var symbol: String {
            switch self {
            case .console: return "terminal"
            case .network: return "antenna.radiowaves.left.and.right"
            case .elements: return "square.stack.3d.up"
            case .storage: return "internaldrive"
            case .playground: return "hammer"
            }
        }
    }

    private let inspector: WebInspector
    private let theme = InspectorTheme.current

    private var current: Tab = .console
    private var hasAppeared = false
    private var panels: [Tab: any InspectorPanel] = [:]
    private var tabButtons: [Tab: UIButton] = [:]

    private let tabBar = UIView()
    private let container = UIView()
    private let indicator = UIView()

    init(inspector: WebInspector) {
        self.inspector = inspector
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = theme.background
        buildHeaderAndTabs()
        select(.console)

        inspector.onPicked = { [weak self] id in
            guard let self else { return }
            self.select(.elements)
            (self.panel(for: .elements) as? ElementsPanelViewController)?.didPick(id)
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(true, animated: animated)
        navigationController?.presentationController?.delegate = self
        if hasAppeared { panels[current]?.panelWillShow() }   // coming back from a pushed detail
        hasAppeared = true
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        panels[current]?.panelDidHide()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if navigationController?.isBeingDismissed == true { inspector.endInspection() }
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        inspector.endInspection()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        layoutIndicator(animated: false)
    }

    // MARK: UI

    private func buildHeaderAndTabs() {
        let title = UILabel()
        title.translatesAutoresizingMaskIntoConstraints = false
        let attributed = NSMutableAttributedString(string: "Web", attributes: [
            .font: UIFont.systemFont(ofSize: 18, weight: .regular), .foregroundColor: theme.accent
        ])
        attributed.append(NSAttributedString(string: "Inspector", attributes: [
            .font: UIFont.systemFont(ofSize: 18, weight: .bold), .foregroundColor: theme.text
        ]))
        title.attributedText = attributed

        let close = InspectorUI.iconButton("xmark", theme: theme, size: 36)
        close.configuration?.cornerStyle = .capsule
        close.addAction(UIAction { [weak self] _ in
            self?.navigationController?.dismiss(animated: true)
        }, for: .touchUpInside)

        tabBar.translatesAutoresizingMaskIntoConstraints = false
        let stack = UIStackView()
        stack.axis = .horizontal
        stack.distribution = .fillEqually
        stack.translatesAutoresizingMaskIntoConstraints = false

        // Five tabs don't fit with icons: drop them and shrink the title instead.
        let tabs = Tab.visible
        let compact = tabs.count > 4
        for tab in tabs {
            var c = UIButton.Configuration.plain()
            c.title = tab.title
            c.image = compact ? nil : UIImage(systemName: tab.symbol)
            c.imagePadding = 5
            c.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 4)
            c.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 13, weight: .medium)
            c.titleLineBreakMode = .byTruncatingTail
            c.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attrs in
                var a = attrs
                a.font = .systemFont(ofSize: compact ? 13 : 14, weight: .semibold)
                return a
            }
            let button = UIButton(configuration: c, primaryAction: UIAction { [weak self] _ in self?.select(tab) })
            tabButtons[tab] = button
            stack.addArrangedSubview(button)
        }

        indicator.backgroundColor = theme.accent
        indicator.layer.cornerRadius = 1
        tabBar.addSubview(stack)
        tabBar.addSubview(indicator)

        let line = InspectorUI.separator(theme: theme)
        container.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(title)
        view.addSubview(close)
        view.addSubview(tabBar)
        view.addSubview(line)
        view.addSubview(container)

        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            title.centerYAnchor.constraint(equalTo: close.centerYAnchor),
            close.topAnchor.constraint(equalTo: guide.topAnchor, constant: 14),
            close.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),

            tabBar.topAnchor.constraint(equalTo: close.bottomAnchor, constant: 8),
            tabBar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
            tabBar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            tabBar.heightAnchor.constraint(equalToConstant: 42),

            stack.topAnchor.constraint(equalTo: tabBar.topAnchor),
            stack.bottomAnchor.constraint(equalTo: tabBar.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: tabBar.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: tabBar.trailingAnchor),

            line.topAnchor.constraint(equalTo: tabBar.bottomAnchor),
            line.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            line.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            container.topAnchor.constraint(equalTo: line.bottomAnchor),
            container.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            container.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            container.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    private func refreshTabs() {
        for (tab, button) in tabButtons {
            var c = button.configuration
            c?.baseForegroundColor = tab == current ? theme.accent : theme.secondaryText
            button.configuration = c
        }
        tabBar.layoutIfNeeded()
        layoutIndicator(animated: hasAppeared)
    }

    private func layoutIndicator(animated: Bool) {
        guard let button = tabButtons[current] else { return }
        let frame = button.convert(button.bounds, to: tabBar)
        let target = CGRect(x: frame.minX + 14, y: tabBar.bounds.height - 2, width: max(0, frame.width - 28), height: 2)
        if animated {
            UIView.animate(withDuration: 0.2) { self.indicator.frame = target }
        } else {
            indicator.frame = target
        }
    }

    // MARK: Panels

    private func panel(for tab: Tab) -> any InspectorPanel {
        if let existing = panels[tab] { return existing }
        let created: any InspectorPanel
        switch tab {
        case .console: created = ConsolePanelViewController(inspector: inspector)
        case .network: created = NetworkPanelViewController(inspector: inspector)
        case .elements: created = ElementsPanelViewController(inspector: inspector)
        case .storage: created = StoragePanelViewController(inspector: inspector)
        case .playground: created = PlaygroundPanelViewController(inspector: inspector)
        }
        panels[tab] = created
        return created
    }

    func select(_ tab: Tab) {
        if tab != current, let old = panels[current], old.parent != nil {
            old.view.isHidden = true
            old.panelDidHide()
        }
        current = tab

        let panel = panel(for: tab)
        if panel.parent == nil {
            addChild(panel)
            panel.view.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(panel.view)
            NSLayoutConstraint.activate([
                panel.view.topAnchor.constraint(equalTo: container.topAnchor),
                panel.view.bottomAnchor.constraint(equalTo: container.bottomAnchor),
                panel.view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                panel.view.trailingAnchor.constraint(equalTo: container.trailingAnchor)
            ])
            panel.didMove(toParent: self)
        }
        panel.view.isHidden = false
        panel.panelWillShow()
        refreshTabs()
    }
}
