import Foundation
import UIKit
import AsyncDisplayKit
import Display
import SwiftSignalKit
import AccountContext
import TelegramPresentationData
import SGSimpleSettings
import SGStrings
import SGToolsCore

/// Phase 1: real local task ledger summary; no external actions or placeholder tools.
final class SGBusinessToolsController: ViewController {
    private let accountID: Int64
    private var presentationData: PresentationData
    private var presentationDisposable: Disposable?
    private let scroll = UIScrollView()
    private let heading = UILabel()
    private let descriptionLabel = UILabel()
    private let summary = UILabel()
    private let refresh = UIButton(type: .system)
    private var generation = 0
    private enum SummaryState { case loading, ready(Int, Int, Int, Int), unavailable, disabled }
    private var state: SummaryState = .loading

    init(context: AccountContext) {
        self.accountID = context.account.id.int64
        self.presentationData = context.sharedContext.currentPresentationData.with { $0 }
        super.init(navigationBarPresentationData: nil)
        let icon = UIImage(systemName: "square.grid.2x2")?.withRenderingMode(.alwaysTemplate)
        self.tabBarItem.image = icon
        self.tabBarItem.selectedImage = icon
        self.updatePresentation()
        self.scrollToTop = { [weak self] in self?.scroll.setContentOffset(.zero, animated: true) }
        self.presentationDisposable = (context.sharedContext.presentationData |> deliverOnMainQueue).start(next: { [weak self] data in
            guard let self else { return }
            self.presentationData = data
            self.updatePresentation()
        })
    }
    required init(coder aDecoder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    deinit { self.presentationDisposable?.dispose() }

    private func text(_ key: String) -> String { i18n("BusinessTools." + key, self.presentationData.strings.baseLanguageCode) }

    private func updatePresentation() {
        let theme = self.presentationData.theme
        self.statusBar.statusBarStyle = theme.rootController.statusBarStyle.style
        self.title = self.text("Title")
        self.tabBarItem.title = self.text("Title")
        guard self.isNodeLoaded else { return }
        self.displayNode.backgroundColor = theme.list.plainBackgroundColor
        self.heading.textColor = theme.list.itemPrimaryTextColor
        self.summary.textColor = theme.list.itemPrimaryTextColor
        self.descriptionLabel.textColor = theme.list.itemSecondaryTextColor
        self.refresh.tintColor = theme.list.itemAccentColor
        self.heading.text = self.text("Title")
        self.descriptionLabel.text = self.text("Description")
        self.refresh.setTitle(self.text("Refresh"), for: .normal)
        self.renderSummary()
    }

    override func loadDisplayNode() {
        self.displayNode = ASDisplayNode()
        self.scroll.contentInsetAdjustmentBehavior = .never
        self.displayNode.view.addSubview(self.scroll)
        self.heading.font = .preferredFont(forTextStyle: .largeTitle)
        self.descriptionLabel.font = .preferredFont(forTextStyle: .body)
        self.summary.font = .preferredFont(forTextStyle: .body)
        for label in [self.heading, self.descriptionLabel, self.summary] {
            label.numberOfLines = 0
            label.adjustsFontForContentSizeCategory = true
        }
        self.heading.accessibilityTraits.insert(.header)
        self.summary.accessibilityIdentifier = "businessTools.taskSummary"
        self.refresh.accessibilityIdentifier = "businessTools.refresh"
        self.refresh.addTarget(self, action: #selector(refreshSummary), for: .touchUpInside)
        let stack = UIStackView(arrangedSubviews: [self.heading, self.descriptionLabel, self.summary, self.refresh])
        stack.axis = .vertical; stack.spacing = 20; stack.alignment = .fill
        stack.translatesAutoresizingMaskIntoConstraints = false
        self.scroll.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: self.scroll.contentLayoutGuide.topAnchor, constant: 20),
            stack.bottomAnchor.constraint(equalTo: self.scroll.contentLayoutGuide.bottomAnchor, constant: -20),
            stack.leadingAnchor.constraint(equalTo: self.scroll.contentLayoutGuide.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: self.scroll.contentLayoutGuide.trailingAnchor, constant: -20),
            stack.widthAnchor.constraint(equalTo: self.scroll.frameLayoutGuide.widthAnchor, constant: -40)
        ])
        self.displayNodeDidLoad()
        self.updatePresentation()
    }

    override func containerLayoutUpdated(_ layout: ContainerViewLayout, transition: ContainedViewLayoutTransition) {
        super.containerLayoutUpdated(layout, transition: transition)
        let insets = layout.insets(options: [.input])
        let top = max(insets.top, layout.statusBarHeight ?? 0)
        self.scroll.frame = CGRect(x: layout.safeInsets.left, y: top, width: max(0, layout.size.width - layout.safeInsets.left - layout.safeInsets.right), height: max(0, layout.size.height - top - insets.bottom))
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        self.refreshSummary()
    }

    @objc private func refreshSummary() {
        self.generation += 1
        let generation = self.generation
        guard SGSimpleSettings.shared.businessToolsEnabled else { self.state = .disabled; self.renderSummary(); return }
        self.state = .loading; self.renderSummary()
        let accountID = self.accountID
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let result: SummaryState
            do {
                let directory = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false).appendingPathComponent("SGToolsLedger-v1", isDirectory: true)
                let jobs = try ToolsLedger(directory: directory, accountID: accountID).jobs()
                result = .ready(jobs.count, jobs.filter { [.queued, .scheduled, .running, .paused, .cancelRequested].contains($0.state) }.count, jobs.filter { $0.state == .succeeded }.count, jobs.filter { $0.state == .unknown || $0.state == .failed }.count)
            } catch { result = .unavailable }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == generation else { return }
                self.state = SGSimpleSettings.shared.businessToolsEnabled ? result : .disabled
                self.renderSummary()
            }
        }
    }

    private func renderSummary() {
        switch self.state {
        case .loading: self.summary.text = self.text("Loading")
        case .unavailable: self.summary.text = self.text("Unavailable")
        case .disabled: self.summary.text = self.text("Disabled")
        case let .ready(total, active, completed, attention):
            self.summary.text = ["\(self.text("Total")): \(total)", "\(self.text("Active")): \(active)", "\(self.text("Completed")): \(completed)", "\(self.text("Attention")): \(attention)"].joined(separator: "\n")
        }
        self.refresh.isEnabled = SGSimpleSettings.shared.businessToolsEnabled
    }
}
