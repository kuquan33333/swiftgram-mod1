import Foundation
import UIKit
import QuickLook
import UniformTypeIdentifiers
import AsyncDisplayKit
import Display
import SwiftSignalKit
import AccountContext
import TelegramPresentationData
import SGSimpleSettings
import SGStrings
import SGToolsCore
import TelegramCore
import SGProUI
import LegacyMediaPickerUI
import InviteLinksUI
import ChatInterfaceState
import Network
import Security

/// A dedicated one-task session. Its serial delegate queue owns the buffer.
private final class SGBoundedAPIResponse: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private var buffer: BoundedResponseBuffer
    private var completion: ((Data?) -> Void)?
    init(maximumBytes: Int, completion: @escaping (Data?) -> Void) {
        self.buffer = BoundedResponseBuffer(maximumBytes: maximumBytes)
        self.completion = completion
        super.init()
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        self.buffer.reject()
        completionHandler(nil)
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse,
              self.buffer.accept(statusCode: http.statusCode, expectedBytes: response.expectedContentLength) else {
            self.buffer.reject()
            completionHandler(.cancel)
            return
        }
        completionHandler(.allow)
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        if !self.buffer.append(data) { dataTask.cancel() }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let body = error == nil ? self.buffer.completedBody() : nil
        self.buffer.reject()
        let callback = self.completion
        self.completion = nil
        session.finishTasksAndInvalidate()
        callback?(body)
    }
}

/// Quick Look uses weak data source/delegate references; retain the session
/// separately instead of subclassing the system preview controller.
private final class SGStudioMediaPreview: NSObject, QLPreviewControllerDataSource, QLPreviewControllerDelegate {
    private let files: [URL]
    var onDismiss: (() -> Void)?
    init(files: [URL]) { self.files = files; super.init() }
    func numberOfPreviewItems(in controller: QLPreviewController) -> Int { self.files.count }
    func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
        self.files[index] as NSURL
    }
    func previewControllerDidDismiss(_ controller: QLPreviewController) { self.onDismiss?() }
}

/// Business tools: local task summary and native account/connectivity management.
final class SGBusinessToolsController: ViewController {
    private let context: AccountContext
    private let accountID: Int64
    private var accountsDisposable: Disposable?
    private var logoutDisposable: Disposable?
    private var accounts: [AccountWithInfo] = []
    private var primaryID: Int64?
    private let crmButton = UIButton(type: .system)
    private let crmHost = UIStackView()
    private var crmPanel: SGCRMPanel?
    private let crmImport = UIButton(type: .system)
    private let crmConfirmImport = UIButton(type: .system)
    private let crmExportCSV = UIButton(type: .system)
    private let crmExportXLSX = UIButton(type: .system)
    private let crmBackup = UIButton(type: .system)
    private let crmRestore = UIButton(type: .system)
    private let crmRestoreConfirm = UIButton(type: .system)
    private var pendingRestore: CRMStore.RestorePreview?
    private let crmStatus = UILabel()
    private var pendingImport: [CRMCustomer] = []
    private var crmBusy = false
    private var crmWriteRequest: UUID?
    private var crmWriteAdmission: AccountGate?
    private let groupHeading = UILabel()
    private let groupSearch = UITextField()
    private let groupChooseExisting = UIButton(type: .system)
    private var selectedGroupPeer: (id: EnginePeer.Id, title: String)?
    private let groupCheck = UIButton(type: .system)
    private let groupManaged = UIButton(type: .system)
    private let groupStatus = UILabel()
    private var groupDisposable: Disposable?
    private var crmPeerDisposable: Disposable?
    private var campaignDisposable: Disposable?
    private var groupRequestID: UUID?
    private let groupRoster = UIButton(type: .system)
    private let groupRosterFilter = UIButton(type: .system)
    private let groupRosterRows = UIStackView()
    private let groupRosterStatus = UILabel()
    private let groupRosterPrevious = UIButton(type: .system)
    private let groupRosterNext = UIButton(type: .system)
    private let groupCopyInvite = UIButton(type: .system)
    private var groupRosterPeers: [EnginePeer] = []
    private var groupRosterHasMore = false
    private var groupRosterLoaded = false
    private var groupRosterAdminOnly = false
    private var groupRosterPage = 0
    private var createdGroupInvite: String?
    private var automationDisposable: Disposable?
    private let inboxEventQueue = DispatchQueue(label: "swiftgram.business.inbox-events", qos: .utility)
    private var automationEngine = AutomationEngine()
    private let accountGate = AccountGate()
    private let aiHeading = UILabel()
    private let aiProvider = UISegmentedControl(items: ["OpenAI", "Gemini", "Claude", "DeepSeek", "API"])
    private let aiTaskPicker = UIButton(type: .system)
    private var selectedAITask: AITask = .draft
    private let aiModel = UITextField()
    private let aiBaseURL = UITextField()
    private let aiKey = UITextField()
    private let aiInput = UITextView()
    private let aiGenerate = UIButton(type: .system)
    private let aiSaveDraft = UIButton(type: .system)
    private let aiStatus = UILabel()
    private var aiTask: URLSessionDataTask?
    private var aiSession: URLSession?
    private var aiRequestID: UUID?
    private var aiDraftSaveRequest: UUID?
    private var aiDraftAdmission: AccountGate?
    private var aiSavedOutput: String?
    private var botTask: URLSessionDataTask?
    private var botSession: URLSession?
    private var botRequestID: UUID?
    private var aiBusy = false
    private var aiOutput = ""
    private let publishHeading = UILabel()
    private let publishDestination = UITextField()
    private let publishChooseChat = UIButton(type: .system)
    private var selectedPublishPeer: (id: EnginePeer.Id, title: String)?
    private let publishText = UITextView()
    private let publishButton = UIButton(type: .system)
    private let contentUseDraft = UIButton(type: .system)
    private let publishStatus = UILabel()
    private var publishLookupID: UUID?
    private var publishLookupDisposable: Disposable?
    private let taskHeading = UILabel()
    private let taskRefresh = UIButton(type: .system)
    private let taskStatus = UILabel()
    private let taskReviewRows = UILabel()
    private let taskReviewNext = UIButton(type: .system)
    private let taskReviewPrevious = UIButton(type: .system)
    private let taskSelection = UIButton(type: .system)
    private let taskDetail = UILabel()
    private let taskDetailExport = UIButton(type: .system)
    private var taskDetailExportRequest: UUID?
    private let taskFilter = UIButton(type: .system)
    private var taskJobs: [ToolsJob] = []
    private var selectedTask: ToolsJob? {
        didSet { self.selectedTaskReport = self.selectedTask.map { Self.taskReport($0) } }
    }
    private var selectedTaskReport: TaskReviewReport?
    private var taskFilterState: ToolsState?
    private var taskReviewPage = 0
    private var taskReviewRequest: UUID?
    private let automationHeading = UILabel()
    private let automationNote = UILabel()
    private let automationCreate = UIButton(type: .system)
    private let automationNativeBusiness = UIButton(type: .system)
    private let automationStatus = UILabel()
    private let flagsHeading = UILabel()
    private let flagsStack = UIStackView()
    private let killButton = UIButton(type: .system)
    private let purgeButton = UIButton(type: .system)
    private let flagsStatus = UILabel()
    private var flags = ToolsFeatureFlags()
    private var hasOpenedWorkspace = false
    private var cachedFlagsStore: ToolsFlagsStore?
    private var purgeArmed = false
    private let inboxHeading = UILabel()
    private let inboxSync = UIButton(type: .system)
    private let inboxOverview = UIButton(type: .system)
    private let inboxOverviewClose = UIButton(type: .system)
    private let inboxOverviewStatus = UILabel()
    private let inboxOverviewRows = UIStackView()
    private let inboxOverviewScopeButton = UIButton(type: .system)
    private let inboxOverviewFilterButton = UIButton(type: .system)
    private let inboxOverviewPrevious = UIButton(type: .system)
    private let inboxOverviewNext = UIButton(type: .system)
    private let inboxOverviewConversations = UIStackView()
    private let inboxOverviewPageLabel = UILabel()
    private var inboxOverviewItems: [InboxOverviewItem] = []
    private var inboxOverviewScopeID: Int64?
    private var inboxOverviewFilter: InboxStatus?
    private var inboxOverviewPage = 0
    private var inboxOverviewRequest: UUID?
    private var inboxOverviewAccountIDs: Set<Int64> = []
    private var inboxOverviewVisible = false
    private let inboxSearchField = UITextField()
    private let inboxSearchButton = UIButton(type: .system)
    private var inboxQuery = ""
    private let inboxFilterButton = UIButton(type: .system)
    private let inboxPrevious = UIButton(type: .system)
    private let inboxNext = UIButton(type: .system)
    private let inboxScope = UILabel()
    private let quickReplyPicker = UIButton(type: .system)
    private let quickReplyCopy = UIButton(type: .system)
    private let quickReplyDelete = UIButton(type: .system)
    private var inboxDueOnly = false
    private var inboxRequestID: UUID?
    private var inboxEntries: [InboxEntry] = []
    private var inboxNames: [Int64: String] = [:]
    private var inboxReplies: [QuickReply] = []
    private var reviewedQuickReply: QuickReply?
    private var inboxFilter: InboxStatus?
    private var inboxPage = 0
    private var inboxFilteredCount = 0
    private let inboxStack = UIStackView()
    private let inboxStatus = UILabel()
    private let groupTitle = UITextField()
    private let groupCreateChannel = UIButton(type: .system)
    private let groupCreateGroup = UIButton(type: .system)
    private let groupInvite = UIButton(type: .system)
    private let groupJoin = UIButton(type: .system)
    private let groupMembers = UIButton(type: .system)
    private let groupJoinRequest = UIButton(type: .system)
    private let groupOpenRequests = UIButton(type: .system)
    private let groupOpenInfo = UIButton(type: .system)
    private let contentHeading = UILabel()
    private let contentTitle = UITextField()
    private let contentBody = UITextView()
    private let contentDate = UIDatePicker()
    private let contentNew = UIButton(type: .system)
    private let contentUnplan = UIButton(type: .system)
    private let contentDelete = UIButton(type: .system)
    private let contentDraftRows = UIStackView()
    private let contentNext = UIButton(type: .system)
    private var reviewedDraft: ContentDraft?
    private var reviewedTemplate: ContentTemplate?
    private var contentDeleteArmed = false
    private var contentPage = 0
    private var contentRequest: UUID?
    private var contentSnapshot: (drafts: [ContentDraft], templates: [ContentTemplate])?
    private let contentPrevious = UIButton(type: .system)
    private let contentSave = UIButton(type: .system)
    private let contentTemplate = UIButton(type: .system)
    private let contentUpdateTemplate = UIButton(type: .system)
    private let contentMedia = UIButton(type: .system)
    private let contentClearMedia = UIButton(type: .system)
    private let contentMediaCount = UILabel()
    private let contentReviewMedia = UIButton(type: .system)
    private let contentPlan = UIButton(type: .system)
    private let contentList = UIButton(type: .system)
    private let contentStatus = UILabel()
    private var contentMediaRefs: [String] = []
    private var mediaBusy = false
    private var mediaReviewRequest: UUID?
    private var mediaPreviewSession: SGStudioMediaPreview?
    private var mediaSelectionID: UUID?
    private let storyHeading = UILabel()
    private let storyCaption = UITextField()
    private let storyPrivacy = UISegmentedControl(items: ["Contacts", "Close", "Everyone"])
    private let storyDuration = UISegmentedControl(items: ["6h", "12h", "24h", "48h"])
    private let storyCheck = UIButton(type: .system)
    private let storySave = UIButton(type: .system)
    private let storyOpen = UIButton(type: .system)
    private let storyChannelOpen = UIButton(type: .system)
    private var storyTargetRequest: UUID?
    private var storyTargetDisposable: MetaDisposable?
    private let storyNew = UIButton(type: .system)
    private let storyList = UIButton(type: .system)
    private let storyNext = UIButton(type: .system)
    private let storyAttach = UIButton(type: .system)
    private let storyPickMedia = UIButton(type: .system)
    private let storyCopyCaption = UIButton(type: .system)
    private let storyMediaCount = UILabel()
    private let storyReviewMedia = UIButton(type: .system)
    private let storyClearMedia = UIButton(type: .system)
    private let storyDelete = UIButton(type: .system)
    private let storyRows = UIStackView()
    private var reviewedStory: StoryPlan?
    private var storyMediaRefs: [String] = []
    private var storyPage = 0
    private var storyRequest: UUID?
    private var storySnapshot: [StoryPlan]?
    private let storyPrevious = UIButton(type: .system)
    private var storyDeleteArmed = false
    var openNativeStory: ((EnginePeer.Id?) -> Bool)?
    var openReviewedNativeStory: ((EnginePeer.Id?, SGStoryDraftMedia, String, Int32) -> Bool)?
    private let storyStatus = UILabel()
    private let campaignHeading = UILabel()
    private let campaignPurpose = UITextField()
    private let campaignTemplate = UITextView()
    private let campaignPreview = UIButton(type: .system)
    private let campaignRun = UIButton(type: .system)
    private let campaignStop = UIButton(type: .system)
    private let campaignStatus = UILabel()
    private var campaignWorker = CampaignWorker()
    private var campaignRunning = false
    private var campaignPreviewConfirmed = false
    private var campaignPreviewFingerprint: String?
    private let taskPause = UIButton(type: .system)
    private let taskCancel = UIButton(type: .system)
    private let taskExport = UIButton(type: .system)
    private let botHeading = UILabel()
    private let botToken = UITextField()
    private let botWebhook = UITextField()
    private let botCheck = UIButton(type: .system)
    private let botSetWebhook = UIButton(type: .system)
    private let botDetach = UIButton(type: .system)
    private let botStatus = UILabel()
    private let rulePeer = UITextField()
    private let ruleKeyword = UITextField()
    private let ruleReply = UITextField()
    private let ruleCreate = UIButton(type: .system)
    private let ruleTest = UIButton(type: .system)
    private let ruleList = UIButton(type: .system)
    private let ruleDelete = UIButton(type: .system)
    private let ruleSelection = UIButton(type: .system)
    private let ruleDisable = UIButton(type: .system)
    private let ruleEdit = UIButton(type: .system)
    private var ruleReviewRequest: UUID?
    private var reviewedRule: AutomationRule?
    private var reviewedRules: [AutomationRule] = []
    private let ruleActivity = UILabel()
    private let rulePause = UIButton(type: .system)
    private let ruleResume = UIButton(type: .system)
    private let backupPreview = UIButton(type: .system)
    private let quickReplyTitle = UITextField()
    private let quickReplyText = UITextField()
    private let quickReplySave = UIButton(type: .system)
    private let crmMapping = UITextField()
    private let taskRetry = UIButton(type: .system)
    private let accountHeading = UILabel()
    private let accountSearch = UITextField()
    private let accountLabel = UITextField()
    private let accountGroup = UITextField()
    private let saveAccountMeta = UIButton(type: .system)
    private var accountMeta: [Int64: ToolsAccountMeta] = [:]
    private let accountRows = UIStackView()
    private let accountSettings = UIButton(type: .system)
    private let accountAdd = UIButton(type: .system)
    private let accountEditProfile = UIButton(type: .system)
    private let accountMetaStatus = UILabel()
    private var accountMetaRequest: UUID?
    private var accountMetaLoadGeneration = 0
    private let backup = UIButton(type: .system)
    private let backupNote = UILabel()
    private var backupPreviewRequest: UUID?
    private var backupPreviewEntries: [String]?
    private var backupPreviewStatusKey: String?
    private let security = UIButton(type: .system)
    private let proxy = UIButton(type: .system)
    private let proxyNote = UILabel()
    private let importProxy = UIButton(type: .system)
    private let saveProxy = UIButton(type: .system)
    private let testProxy = UIButton(type: .system)
    private var proxyTestResults: [String: String] = [:]
    private let proxyStatus = UILabel()
    private var pendingProxies: [ToolsProxyProfile] = []
    private var pendingProxySummary: String?
    private var proxyStatusKey: String?
    private var proxyBusy = false
    private var presentationData: PresentationData
    private var presentationDisposable: Disposable?
    private let scroll = UIScrollView()
    private let heading = UILabel()
    private let dashboardNav = UIStackView()
    private let moduleBack = UIButton(type: .system)
    private let workspaceStatus = UILabel()
    private let toolsHeading = UILabel()
    private let tasksHeading = UILabel()
    private var taskCard: UIStackView?
    private let modulePage = UIView()
    private let moduleTitle = UILabel()
    private let moduleStatus = UIButton(type: .system)
    private let moduleKill = UIButton(type: .system)
    private let moduleBody = UIView()
    private let analyticsSummary = UILabel()
    private let analyticsStatus = UILabel()
    private var analyticsRequest: UUID?
    private let analyticsRefresh = UIButton(type: .system)
    private var moduleScrolls: [Int: UIScrollView] = [:]
    private var navButtons: [UIButton] = []
    private var dashboardGroupLabels: [(key: String, label: UILabel)] = []
    private var selectedModule: Int?
    private var returnFromFlags: Int?
    // UI-only navigation: the root controller continues to own the account
    // gate, stores, subscriptions and existing native action handlers.
    private let screens: [(key: String, icon: String, module: ToolsModule?)] = [
        ("ScreenAccounts", "person.crop.circle", .account),
        ("ScreenProxy", "network", .proxy),
        ("ScreenCRM", "person.2", .crm),
        ("ScreenInbox", "tray", .inbox),
        ("ScreenGroups", "person.3", .group),
        ("ScreenContent", "square.and.pencil", .content),
        ("ScreenStory", "camera", .story),
        ("ScreenCampaign", "megaphone", .campaign),
        ("ScreenTasks", "checklist", .task),
        ("ScreenAI", "sparkles", .ai),
        ("ScreenBot", "cpu", .bot),
        ("ScreenAutomation", "bolt.circle", .automation),
        ("ScreenAnalytics", "chart.bar", .analytics),
        ("ScreenSecurity", "lock.shield", nil)
    ]
    private let descriptionLabel = UILabel()
    private let summary = UILabel()
    private let refresh = UIButton(type: .system)
    private var generation = 0
    private enum SummaryState { case loading, ready(Int, Int, Int, Int), unavailable, disabled }
    private var state: SummaryState = .loading

    init(context: AccountContext) {
        self.context = context
        self.accountID = context.account.id.int64
        self.presentationData = context.sharedContext.currentPresentationData.with { $0 }
        super.init(navigationBarPresentationData: nil)
        let icon = UIImage(systemName: "square.grid.2x2")?.withRenderingMode(.alwaysTemplate)
        self.tabBarItem.image = icon
        self.tabBarItem.selectedImage = icon
        self.updatePresentation()
        self.scrollToTop = { [weak self] in self?.visibleScroll.setContentOffset(.zero, animated: true) }
        self.presentationDisposable = (context.sharedContext.presentationData |> deliverOnMainQueue).start(next: { [weak self] data in
            guard let self else { return }
            self.presentationData = data
            self.updatePresentation()
        })
        // Observe the existing native logout signal without modifying Telegram authentication.
        self.logoutDisposable = (context.account.loggedOut |> deliverOnMainQueue).start(next: { [weak self] loggedOut in
            if loggedOut { self?.invalidateBusinessAccount() }
        })
        // Read-only account availability for native CRM and opt-in Inbox.
        // Do not instantiate module layouts or start automated replies on startup.
        if SGSimpleSettings.shared.businessToolsEnabled, self.accountGate.allows(accountID: self.accountID) {
            self.flags = (try? self.flagsStore().flags()) ?? ToolsFeatureFlags()
            self.observeAccountsIfNeeded()
        }
    }
    required init(coder aDecoder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    deinit {
        self.presentationDisposable?.dispose()
        self.accountsDisposable?.dispose()
        self.logoutDisposable?.dispose()
        self.groupDisposable?.dispose()
        self.crmPeerDisposable?.dispose()
        self.campaignDisposable?.dispose()
        self.automationDisposable?.dispose()
        self.aiTask?.cancel()
        self.aiSession?.invalidateAndCancel()
        self.botTask?.cancel()
        self.botSession?.invalidateAndCancel()
        self.publishLookupDisposable?.dispose()
        self.storyTargetDisposable?.dispose()
    }

    /// Stop new local work for this controller/account. Does not delay native
    /// logout or claim to revoke operations already accepted by the server.
    func invalidateBusinessAccount() {
        guard self.accountGate.allows(accountID: self.accountID) else { return }
        self.accountGate.invalidate(accountID: self.accountID)
        self.generation += 1
        self.accountsDisposable?.dispose()
        self.accountsDisposable = nil
        self.logoutDisposable?.dispose()
        self.logoutDisposable = nil
        self.campaignWorker.cancelRequested = true
        self.campaignRunning = false
        self.automationDisposable?.dispose()
        self.automationDisposable = nil
        self.clearRuleReview()
        self.clearGroupWorkspace()
        self.campaignDisposable?.dispose()
        self.campaignDisposable = nil
        self.crmPeerDisposable?.dispose()
        self.crmPeerDisposable = nil
        self.stopProviderRequests()
        // Local subscriptions are stopped. Persist uncertain outcomes, not
        // a false remote cancellation or a resumable pending send.
        do { _ = try self.ledger().quiesceAccount() }
        catch { self.flagsStatus.text = self.text("TasksUnavailable") }
        self.clearPublishLookup()
        self.selectedPublishPeer = nil
        self.publishDestination.text = nil
        self.publishText.text = ""
        self.publishStatus.text = nil
        self.primaryID = nil
        self.accounts = []
        self.accountMeta = [:]
        self.clearBackupPreview()
        self.accountMetaLoadGeneration += 1
        self.accountMetaRequest = nil
        self.accountMetaStatus.text = nil
        self.analyticsRequest = nil
        self.analyticsStatus.text = nil
        for view in self.accountRows.arrangedSubviews {
            self.accountRows.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        self.aiInput.text = ""
        self.aiOutput = ""
        self.aiStatus.text = nil
        self.botStatus.text = nil
        self.automationStatus.text = nil
        self.cancelCRMWriteReview()
        self.pendingImport.removeAll()
        self.pendingRestore = nil
        self.mediaSelectionID = nil
        self.contentMediaRefs.removeAll()
        self.contentStatus.text = nil
        self.reviewedDraft = nil
        self.reviewedTemplate = nil
        self.contentDeleteArmed = false
        self.contentTitle.text = nil
        self.contentBody.text = ""
        for view in self.contentDraftRows.arrangedSubviews { self.contentDraftRows.removeArrangedSubview(view); view.removeFromSuperview() }
        self.pendingProxies.removeAll()
        self.proxyTestResults.removeAll()
        self.accountLabel.text = nil
        self.accountGroup.text = nil
        self.storyCaption.text = nil
        self.reviewedStory = nil
        self.storyMediaRefs = []
        self.storyDeleteArmed = false
        for view in self.storyRows.arrangedSubviews { self.storyRows.removeArrangedSubview(view); view.removeFromSuperview() }
        self.storyStatus.text = nil
        self.clearTaskReview()
        self.clearInboxView()
        self.clearStudioSnapshots()
        self.clearStoryTargetLookup()
        self.state = .disabled
        if self.isNodeLoaded {
            self.closeCRM()
            self.renderSummary()
            self.updateAccountTools()
        }
    }

    private func stopAIRequest() {
        self.aiDraftAdmission?.invalidate(accountID: self.accountID)
        self.aiSavedOutput = nil
        self.aiRequestID = nil
        self.aiTask?.cancel()
        self.aiTask = nil
        self.aiSession?.invalidateAndCancel()
        self.aiSession = nil
        self.aiBusy = false
        self.aiKey.text = nil
        self.aiOutput = ""
        self.aiStatus.text = nil
    }
    private func stopBotRequest() {
        self.botRequestID = nil
        self.botTask?.cancel()
        self.botTask = nil
        self.botSession?.invalidateAndCancel()
        self.botSession = nil
        self.botToken.text = nil
        self.botStatus.text = nil
    }
    private func stopProviderRequests() {
        self.stopAIRequest()
        self.stopBotRequest()
    }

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
        self.updateAccountTools()
    }

    override func loadDisplayNode() {
        self.displayNode = ASDisplayNode()
        self.scroll.contentInsetAdjustmentBehavior = .never
        self.displayNode.view.addSubview(self.scroll)
        self.heading.font = .preferredFont(forTextStyle: .largeTitle)
        self.descriptionLabel.font = .preferredFont(forTextStyle: .body)
        self.summary.font = .preferredFont(forTextStyle: .body)
        for label in [self.heading, self.descriptionLabel, self.flagsHeading, self.flagsStatus, self.summary] {
            label.numberOfLines = 0
            label.adjustsFontForContentSizeCategory = true
        }
        self.heading.accessibilityTraits.insert(.header)
        self.summary.accessibilityIdentifier = "businessTools.taskSummary"
        self.refresh.accessibilityIdentifier = "businessTools.refresh"
        self.refresh.addTarget(self, action: #selector(refreshSummary), for: .touchUpInside)
        self.accountHeading.font = .preferredFont(forTextStyle: .headline)
        self.accountHeading.accessibilityTraits.insert(.header)
        for label in [self.accountHeading, self.backupNote, self.proxyNote, self.proxyStatus] {
            label.numberOfLines = 0
            label.adjustsFontForContentSizeCategory = true
        }
        self.crmHost.axis = .vertical; self.crmHost.spacing = 12
        self.crmButton.titleLabel?.font = .preferredFont(forTextStyle: .body)
        self.crmButton.titleLabel?.adjustsFontForContentSizeCategory = true
        self.crmButton.titleLabel?.numberOfLines = 0
        self.crmButton.addTarget(self, action: #selector(toggleCRM), for: .touchUpInside)
        self.crmImport.addTarget(self, action: #selector(pickCRMImport), for: .touchUpInside)
        self.crmConfirmImport.addTarget(self, action: #selector(confirmCRMImport), for: .touchUpInside)
        self.crmExportCSV.addTarget(self, action: #selector(exportCRMCSV), for: .touchUpInside)
        self.crmExportXLSX.addTarget(self, action: #selector(exportCRMXLSX), for: .touchUpInside)
        self.crmBackup.titleLabel?.font = .preferredFont(forTextStyle: .body)
        self.crmBackup.titleLabel?.adjustsFontForContentSizeCategory = true
        self.crmBackup.addTarget(self, action: #selector(backupCRM), for: .touchUpInside)
        self.crmRestore.addTarget(self, action: #selector(previewCRMRestore), for: .touchUpInside)
        self.crmRestoreConfirm.addTarget(self, action: #selector(confirmCRMRestore), for: .touchUpInside)
        for button in [self.crmImport, self.crmConfirmImport, self.crmExportCSV, self.crmExportXLSX, self.crmRestore, self.crmRestoreConfirm] {
            button.titleLabel?.font = .preferredFont(forTextStyle: .body)
            button.titleLabel?.adjustsFontForContentSizeCategory = true
            button.titleLabel?.numberOfLines = 0
        }
        self.crmStatus.numberOfLines = 0
        self.crmStatus.font = .preferredFont(forTextStyle: .footnote)
        self.crmStatus.adjustsFontForContentSizeCategory = true
        self.flagsHeading.font = .preferredFont(forTextStyle: .headline)
        self.flagsHeading.accessibilityTraits.insert(.header)
        self.flagsStack.axis = .vertical
        self.flagsStack.spacing = 6
        self.flagsStatus.numberOfLines = 0
        self.flagsStatus.font = .preferredFont(forTextStyle: .footnote)
        self.flagsStatus.adjustsFontForContentSizeCategory = true
        for button in [self.killButton, self.purgeButton] {
            button.titleLabel?.font = .preferredFont(forTextStyle: .body)
            button.titleLabel?.adjustsFontForContentSizeCategory = true
            button.titleLabel?.numberOfLines = 0
        }
        self.killButton.addTarget(self, action: #selector(activateKillSwitch), for: .touchUpInside)
        self.purgeButton.addTarget(self, action: #selector(purgeAccountData), for: .touchUpInside)
        self.loadFlags()
        self.accountRows.axis = .vertical
        self.accountRows.spacing = 8
        for field in [self.accountSearch, self.accountLabel, self.accountGroup] {
            field.borderStyle = .roundedRect
            field.font = .preferredFont(forTextStyle: .body)
            field.adjustsFontForContentSizeCategory = true
            field.autocorrectionType = .no
        }
        self.accountSearch.addTarget(self, action: #selector(accountSearchChanged), for: .editingChanged)
        self.groupSearch.borderStyle = .roundedRect
        self.groupSearch.font = .preferredFont(forTextStyle: .body)
        self.groupSearch.adjustsFontForContentSizeCategory = true
        self.groupSearch.autocorrectionType = .no
        self.groupSearch.autocapitalizationType = .none
        self.groupHeading.font = .preferredFont(forTextStyle: .headline)
        self.groupHeading.accessibilityTraits.insert(.header)
        self.groupStatus.numberOfLines = 0
        self.groupStatus.font = .preferredFont(forTextStyle: .footnote)
        self.groupStatus.adjustsFontForContentSizeCategory = true
        self.aiHeading.font = .preferredFont(forTextStyle: .headline)
        self.aiHeading.accessibilityTraits.insert(.header)
        self.aiProvider.selectedSegmentIndex = 0
        self.aiTaskPicker.showsMenuAsPrimaryAction = true
        self.aiTaskPicker.titleLabel?.font = .preferredFont(forTextStyle: .body)
        self.aiTaskPicker.titleLabel?.adjustsFontForContentSizeCategory = true
        self.aiTaskPicker.titleLabel?.numberOfLines = 0
        self.aiProvider.addTarget(self, action: #selector(aiProviderChanged), for: .valueChanged)
        for field in [self.aiModel, self.aiBaseURL, self.aiKey] {
            field.borderStyle = .roundedRect
            field.font = .preferredFont(forTextStyle: .body)
            field.adjustsFontForContentSizeCategory = true
            field.autocorrectionType = .no
            field.autocapitalizationType = .none
        }
        self.aiKey.isSecureTextEntry = true
        self.aiInput.font = .preferredFont(forTextStyle: .body)
        self.aiInput.adjustsFontForContentSizeCategory = true
        self.aiInput.layer.borderWidth = 1
        self.aiInput.layer.cornerRadius = 8
        self.aiInput.heightAnchor.constraint(equalToConstant: 90).isActive = true
        self.aiStatus.numberOfLines = 0
        self.aiStatus.font = .preferredFont(forTextStyle: .footnote)
        self.aiStatus.adjustsFontForContentSizeCategory = true
        self.aiGenerate.addTarget(self, action: #selector(generateAI), for: .touchUpInside)
        self.aiSaveDraft.addTarget(self, action: #selector(saveAIDraft), for: .touchUpInside)
        for button in [self.aiGenerate, self.aiSaveDraft] {
            button.titleLabel?.font = .preferredFont(forTextStyle: .body)
            button.titleLabel?.adjustsFontForContentSizeCategory = true
            button.titleLabel?.numberOfLines = 0
        }
        self.aiProviderChanged()
        self.publishHeading.font = .preferredFont(forTextStyle: .headline)
        self.publishHeading.accessibilityTraits.insert(.header)
        self.publishDestination.borderStyle = .roundedRect
        self.publishDestination.font = .preferredFont(forTextStyle: .body)
        self.publishDestination.adjustsFontForContentSizeCategory = true
        self.publishDestination.autocorrectionType = .no
        self.publishDestination.autocapitalizationType = .none
        self.publishText.font = .preferredFont(forTextStyle: .body)
        self.publishText.adjustsFontForContentSizeCategory = true
        self.publishText.layer.borderWidth = 1
        self.publishText.layer.cornerRadius = 8
        self.publishText.heightAnchor.constraint(equalToConstant: 90).isActive = true
        self.publishStatus.numberOfLines = 0
        self.publishStatus.font = .preferredFont(forTextStyle: .footnote)
        self.publishStatus.adjustsFontForContentSizeCategory = true
        self.publishButton.titleLabel?.font = .preferredFont(forTextStyle: .body)
        self.publishButton.titleLabel?.adjustsFontForContentSizeCategory = true
        self.publishButton.titleLabel?.numberOfLines = 0
        self.publishButton.addTarget(self, action: #selector(publishPost), for: .touchUpInside)
        self.publishChooseChat.addTarget(self, action: #selector(choosePublishChat), for: .touchUpInside)
        self.publishDestination.addTarget(self, action: #selector(publishDestinationEdited), for: .editingChanged)
        self.taskHeading.font = .preferredFont(forTextStyle: .headline)
        self.taskHeading.accessibilityTraits.insert(.header)
        self.taskStatus.numberOfLines = 0
        self.taskStatus.font = .preferredFont(forTextStyle: .footnote)
        self.taskStatus.adjustsFontForContentSizeCategory = true
        self.taskRefresh.titleLabel?.font = .preferredFont(forTextStyle: .body)
        self.taskRefresh.titleLabel?.adjustsFontForContentSizeCategory = true
        self.taskRefresh.titleLabel?.numberOfLines = 0
        self.taskRefresh.addTarget(self, action: #selector(refreshTaskCenter), for: .touchUpInside)
        self.taskReviewRows.numberOfLines = 0
        self.taskReviewRows.font = .preferredFont(forTextStyle: .footnote)
        self.taskReviewRows.adjustsFontForContentSizeCategory = true
        self.taskReviewNext.titleLabel?.font = .preferredFont(forTextStyle: .body)
        self.taskReviewNext.titleLabel?.adjustsFontForContentSizeCategory = true
        self.taskReviewNext.addTarget(self, action: #selector(nextTaskReviewPage), for: .touchUpInside)
        self.taskReviewPrevious.addTarget(self, action: #selector(previousTaskReviewPage), for: .touchUpInside)
        self.taskDetail.numberOfLines = 0
        self.taskDetail.font = .preferredFont(forTextStyle: .footnote)
        self.taskDetail.adjustsFontForContentSizeCategory = true
        self.taskDetailExport.addTarget(self, action: #selector(exportSelectedTaskReport), for: .touchUpInside)
        self.taskSelection.showsMenuAsPrimaryAction = true
        self.taskFilter.showsMenuAsPrimaryAction = true
        self.taskReviewNext.isHidden = true
        self.automationHeading.font = .preferredFont(forTextStyle: .headline)
        self.automationHeading.accessibilityTraits.insert(.header)
        for label in [self.automationNote, self.automationStatus] {
            label.numberOfLines = 0
            label.font = .preferredFont(forTextStyle: .footnote)
            label.adjustsFontForContentSizeCategory = true
        }
        self.automationCreate.titleLabel?.font = .preferredFont(forTextStyle: .body)
        self.automationCreate.titleLabel?.adjustsFontForContentSizeCategory = true
        self.automationCreate.titleLabel?.numberOfLines = 0
        self.automationCreate.addTarget(self, action: #selector(createWelcomeRule), for: .touchUpInside)
        self.inboxHeading.font = .preferredFont(forTextStyle: .headline)
        self.inboxHeading.accessibilityTraits.insert(.header)
        self.inboxStack.axis = .vertical
        self.inboxStack.spacing = 6
        self.inboxStatus.numberOfLines = 0
        self.inboxStatus.font = .preferredFont(forTextStyle: .footnote)
        self.inboxStatus.adjustsFontForContentSizeCategory = true
        self.inboxSync.titleLabel?.font = .preferredFont(forTextStyle: .body)
        self.inboxSync.titleLabel?.adjustsFontForContentSizeCategory = true
        self.inboxSync.titleLabel?.numberOfLines = 0
        self.inboxSync.addTarget(self, action: #selector(syncInbox), for: .touchUpInside)
        self.inboxOverview.addTarget(self, action: #selector(loadInboxOverview), for: .touchUpInside)
        self.inboxOverviewClose.addTarget(self, action: #selector(closeInboxOverview), for: .touchUpInside)
        self.inboxOverviewScopeButton.showsMenuAsPrimaryAction = true
        self.inboxOverviewFilterButton.showsMenuAsPrimaryAction = true
        self.inboxOverviewPrevious.addTarget(self, action: #selector(previousOverviewPage), for: .touchUpInside)
        self.inboxOverviewNext.addTarget(self, action: #selector(nextOverviewPage), for: .touchUpInside)
        self.inboxOverviewConversations.axis = .vertical
        self.inboxOverviewConversations.spacing = 8
        self.inboxOverviewPageLabel.font = .preferredFont(forTextStyle: .footnote)
        self.inboxOverviewPageLabel.adjustsFontForContentSizeCategory = true
        self.inboxOverviewPageLabel.numberOfLines = 0
        self.inboxOverviewRows.axis = .vertical
        self.inboxOverviewRows.spacing = 8
        self.inboxOverviewRows.isHidden = true
        self.inboxOverviewStatus.numberOfLines = 0
        self.inboxOverviewStatus.font = .preferredFont(forTextStyle: .footnote)
        self.inboxOverviewStatus.adjustsFontForContentSizeCategory = true
        self.inboxOverviewStatus.isHidden = true
        self.inboxOverviewClose.isHidden = true
        self.contentHeading.font = .preferredFont(forTextStyle: .headline)
        self.contentHeading.accessibilityTraits.insert(.header)
        self.contentTitle.borderStyle = .roundedRect
        self.contentTitle.font = .preferredFont(forTextStyle: .body)
        self.contentTitle.adjustsFontForContentSizeCategory = true
        self.contentStatus.numberOfLines = 0
        self.contentStatus.font = .preferredFont(forTextStyle: .footnote)
        self.contentStatus.adjustsFontForContentSizeCategory = true
        self.contentBody.font = .preferredFont(forTextStyle: .body)
        self.contentBody.adjustsFontForContentSizeCategory = true
        self.contentBody.layer.borderWidth = 1
        self.contentBody.layer.cornerRadius = 8
        self.contentBody.heightAnchor.constraint(greaterThanOrEqualToConstant: 110).isActive = true
        self.contentDate.datePickerMode = .dateAndTime
        self.contentDate.date = Date().addingTimeInterval(86400)
        self.contentDraftRows.axis = .vertical
        self.contentDraftRows.spacing = 8
        self.contentNext.isHidden = true
        self.contentMediaCount.font = .preferredFont(forTextStyle: .footnote)
        self.contentMediaCount.adjustsFontForContentSizeCategory = true
        self.contentMediaCount.numberOfLines = 0
        for button in [self.contentSave, self.contentTemplate, self.contentMedia, self.contentClearMedia, self.contentPlan, self.contentList, self.contentNew, self.contentUnplan, self.contentDelete, self.contentNext] {
            button.titleLabel?.font = .preferredFont(forTextStyle: .body)
            button.titleLabel?.adjustsFontForContentSizeCategory = true
            button.titleLabel?.numberOfLines = 0
        }
        self.contentSave.addTarget(self, action: #selector(saveContentDraft), for: .touchUpInside)
        self.contentTemplate.addTarget(self, action: #selector(saveContentTemplate), for: .touchUpInside)
        self.contentUpdateTemplate.addTarget(self, action: #selector(updateSelectedContentTemplate), for: .touchUpInside)
        self.contentMedia.addTarget(self, action: #selector(pickContentMedia), for: .touchUpInside)
        self.contentReviewMedia.addTarget(self, action: #selector(reviewContentMedia), for: .touchUpInside)
        self.contentClearMedia.addTarget(self, action: #selector(clearContentMedia), for: .touchUpInside)
        self.contentPlan.addTarget(self, action: #selector(planContentDraft), for: .touchUpInside)
        self.contentList.addTarget(self, action: #selector(listContent), for: .touchUpInside)
        self.contentUseDraft.addTarget(self, action: #selector(useContentDraftText), for: .touchUpInside)
        self.contentNew.addTarget(self, action: #selector(newContentDraft), for: .touchUpInside)
        self.contentUnplan.addTarget(self, action: #selector(unplanContentDraft), for: .touchUpInside)
        self.contentDelete.addTarget(self, action: #selector(deleteSelectedContent), for: .touchUpInside)
        self.contentNext.addTarget(self, action: #selector(nextContentPage), for: .touchUpInside)
        self.contentPrevious.addTarget(self, action: #selector(previousContentPage), for: .touchUpInside)
        self.contentPrevious.isHidden = true
        self.storyHeading.font = .preferredFont(forTextStyle: .headline)
        self.storyHeading.accessibilityTraits.insert(.header)
        self.storyCaption.borderStyle = .roundedRect
        self.storyCaption.font = .preferredFont(forTextStyle: .body)
        self.storyCaption.adjustsFontForContentSizeCategory = true
        self.storyPrivacy.selectedSegmentIndex = 0
        self.storyDuration.selectedSegmentIndex = 2
        self.storyStatus.numberOfLines = 0
        self.storyStatus.font = .preferredFont(forTextStyle: .footnote)
        self.storyStatus.adjustsFontForContentSizeCategory = true
        self.storyRows.axis = .vertical
        self.storyRows.spacing = 8
        self.storyNext.isHidden = true
        for button in [self.storyCheck, self.storySave, self.storyOpen, self.storyNew, self.storyList, self.storyNext, self.storyAttach, self.storyClearMedia, self.storyDelete] {
            button.titleLabel?.font = .preferredFont(forTextStyle: .body)
            button.titleLabel?.adjustsFontForContentSizeCategory = true
            button.titleLabel?.numberOfLines = 0
        }
        self.storyCheck.addTarget(self, action: #selector(checkStory), for: .touchUpInside)
        self.storySave.addTarget(self, action: #selector(saveStoryDraft), for: .touchUpInside)
        self.storyOpen.addTarget(self, action: #selector(openStoryComposer), for: .touchUpInside)
        self.storyChannelOpen.addTarget(self, action: #selector(openChannelStoryComposer), for: .touchUpInside)
        self.storyNew.addTarget(self, action: #selector(newStoryDraft), for: .touchUpInside)
        self.storyList.addTarget(self, action: #selector(listStoryDrafts), for: .touchUpInside)
        self.storyNext.addTarget(self, action: #selector(nextStoryPage), for: .touchUpInside)
        self.storyPrevious.addTarget(self, action: #selector(previousStoryPage), for: .touchUpInside)
        self.storyPrevious.isHidden = true
        self.storyAttach.addTarget(self, action: #selector(attachStoryMedia), for: .touchUpInside)
        self.storyPickMedia.addTarget(self, action: #selector(pickStoryMedia), for: .touchUpInside)
        self.storyReviewMedia.addTarget(self, action: #selector(reviewStoryMedia), for: .touchUpInside)
        self.storyCopyCaption.addTarget(self, action: #selector(copyStoryCaption), for: .touchUpInside)
        self.storyClearMedia.addTarget(self, action: #selector(clearStoryMedia), for: .touchUpInside)
        self.storyDelete.addTarget(self, action: #selector(deleteStoryDraft), for: .touchUpInside)
        self.campaignHeading.font = .preferredFont(forTextStyle: .headline)
        self.campaignHeading.accessibilityTraits.insert(.header)
        self.campaignPurpose.borderStyle = .roundedRect
        self.campaignPurpose.font = .preferredFont(forTextStyle: .body)
        self.campaignPurpose.adjustsFontForContentSizeCategory = true
        self.campaignPurpose.text = "campaign"
        self.campaignTemplate.font = .preferredFont(forTextStyle: .body)
        self.campaignTemplate.adjustsFontForContentSizeCategory = true
        self.campaignTemplate.layer.borderWidth = 1
        self.campaignTemplate.layer.cornerRadius = 8
        self.campaignTemplate.heightAnchor.constraint(equalToConstant: 80).isActive = true
        self.campaignStatus.numberOfLines = 0
        self.campaignStatus.font = .preferredFont(forTextStyle: .footnote)
        self.campaignStatus.adjustsFontForContentSizeCategory = true
        for button in [self.campaignPreview, self.campaignRun, self.campaignStop, self.taskPause, self.taskCancel, self.taskExport] {
            button.titleLabel?.font = .preferredFont(forTextStyle: .body)
            button.titleLabel?.adjustsFontForContentSizeCategory = true
            button.titleLabel?.numberOfLines = 0
        }
        self.campaignPreview.addTarget(self, action: #selector(previewCampaign), for: .touchUpInside)
        self.campaignRun.addTarget(self, action: #selector(runCampaign), for: .touchUpInside)
        self.campaignStop.addTarget(self, action: #selector(stopCampaign), for: .touchUpInside)
        self.taskPause.addTarget(self, action: #selector(pauseLatestTask), for: .touchUpInside)
        self.taskCancel.addTarget(self, action: #selector(cancelLatestTask), for: .touchUpInside)
        self.taskExport.addTarget(self, action: #selector(exportAnalytics), for: .touchUpInside)
        self.botHeading.font = .preferredFont(forTextStyle: .headline)
        self.botHeading.accessibilityTraits.insert(.header)
        for field in [self.botToken, self.botWebhook, self.rulePeer, self.ruleKeyword, self.ruleReply] {
            field.borderStyle = .roundedRect
            field.font = .preferredFont(forTextStyle: .body)
            field.adjustsFontForContentSizeCategory = true
            field.autocorrectionType = .no
            field.autocapitalizationType = .none
        }
        self.botToken.isSecureTextEntry = true
        self.botStatus.numberOfLines = 0
        self.botStatus.font = .preferredFont(forTextStyle: .footnote)
        self.botStatus.adjustsFontForContentSizeCategory = true
        for button in [self.botCheck, self.botSetWebhook, self.botDetach, self.ruleCreate, self.ruleTest] {
            button.titleLabel?.font = .preferredFont(forTextStyle: .body)
            button.titleLabel?.adjustsFontForContentSizeCategory = true
            button.titleLabel?.numberOfLines = 0
        }
        self.botCheck.addTarget(self, action: #selector(checkBot), for: .touchUpInside)
        self.botSetWebhook.addTarget(self, action: #selector(setBotWebhook), for: .touchUpInside)
        self.botDetach.addTarget(self, action: #selector(detachBot), for: .touchUpInside)
        self.ruleCreate.addTarget(self, action: #selector(createKeywordRule), for: .touchUpInside)
        self.automationNativeBusiness.addTarget(self, action: #selector(openNativeBusinessSettings), for: .touchUpInside)
        self.automationNativeBusiness.titleLabel?.font = .preferredFont(forTextStyle: .body)
        self.automationNativeBusiness.titleLabel?.adjustsFontForContentSizeCategory = true
        self.automationNativeBusiness.titleLabel?.numberOfLines = 0
        self.ruleTest.addTarget(self, action: #selector(testKeywordRule), for: .touchUpInside)
        for button in [self.ruleList, self.ruleDelete] {
            button.titleLabel?.font = .preferredFont(forTextStyle: .body)
            button.titleLabel?.adjustsFontForContentSizeCategory = true
            button.titleLabel?.numberOfLines = 0
        }
        self.ruleList.addTarget(self, action: #selector(listRules), for: .touchUpInside)
        self.ruleDelete.addTarget(self, action: #selector(deleteSelectedRule), for: .touchUpInside)
        self.ruleDisable.addTarget(self, action: #selector(disableSelectedRule), for: .touchUpInside)
        self.ruleEdit.addTarget(self, action: #selector(editSelectedRule), for: .touchUpInside)
        self.ruleSelection.showsMenuAsPrimaryAction = true
        for field in [self.quickReplyTitle, self.quickReplyText] {
            field.borderStyle = .roundedRect
            field.font = .preferredFont(forTextStyle: .body)
            field.adjustsFontForContentSizeCategory = true
        }
        for button in [self.backupPreview, self.quickReplySave] {
            button.titleLabel?.font = .preferredFont(forTextStyle: .body)
            button.titleLabel?.adjustsFontForContentSizeCategory = true
            button.titleLabel?.numberOfLines = 0
        }
        self.backupPreview.addTarget(self, action: #selector(previewBackup), for: .touchUpInside)
        self.quickReplySave.addTarget(self, action: #selector(saveQuickReply), for: .touchUpInside)
        self.inboxPrevious.addTarget(self, action: #selector(previousInboxPage), for: .touchUpInside)
        self.inboxNext.addTarget(self, action: #selector(nextInboxPage), for: .touchUpInside)
        self.quickReplyCopy.addTarget(self, action: #selector(copyQuickReply), for: .touchUpInside)
        self.quickReplyDelete.addTarget(self, action: #selector(deleteSelectedQuickReply), for: .touchUpInside)
        self.inboxScope.numberOfLines = 0
        self.inboxScope.font = .preferredFont(forTextStyle: .footnote)
        self.inboxScope.adjustsFontForContentSizeCategory = true
        self.inboxSearchField.borderStyle = .roundedRect
        self.inboxSearchField.font = .preferredFont(forTextStyle: .body)
        self.inboxSearchField.adjustsFontForContentSizeCategory = true
        self.inboxSearchField.returnKeyType = .search
        self.inboxSearchField.clearButtonMode = .whileEditing
        self.inboxSearchField.addTarget(self, action: #selector(applyInboxSearch), for: .editingDidEndOnExit)
        self.inboxSearchButton.addTarget(self, action: #selector(applyInboxSearch), for: .touchUpInside)
        self.inboxFilterButton.showsMenuAsPrimaryAction = true
        self.quickReplyPicker.showsMenuAsPrimaryAction = true
        self.dashboardNav.axis = .vertical
        self.dashboardNav.spacing = 8
        let groupStarts = [0: "WorkspaceGroupCustomers", 4: "WorkspaceGroupOperations", 9: "WorkspaceGroupAutomation", 12: "WorkspaceGroupSystem"]
        for index in self.screens.indices {
            if let key = groupStarts[index] {
                let label = UILabel()
                label.font = .preferredFont(forTextStyle: .subheadline)
                label.adjustsFontForContentSizeCategory = true
                label.numberOfLines = 0
                label.accessibilityTraits.insert(.header)
                self.dashboardGroupLabels.append((key, label))
                self.dashboardNav.addArrangedSubview(label)
            }
            let button = UIButton(type: .system)
            button.tag = index
            button.titleLabel?.font = .preferredFont(forTextStyle: .headline)
            button.titleLabel?.adjustsFontForContentSizeCategory = true
            button.contentHorizontalAlignment = .leading
            button.titleLabel?.numberOfLines = 0
            button.titleLabel?.lineBreakMode = .byWordWrapping
            button.setImage(UIImage(systemName: self.screens[index].icon), for: .normal)
            button.imageEdgeInsets = UIEdgeInsets(top: 0, left: 0, bottom: 0, right: 8)
            button.contentEdgeInsets = UIEdgeInsets(top: 12, left: 14, bottom: 12, right: 14)
            button.layer.cornerRadius = 12
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 48).isActive = true
            button.accessibilityIdentifier = "businessTools.screen." + self.screens[index].key
            button.addTarget(self, action: #selector(dashboardJump(_:)), for: .touchUpInside)
            self.navButtons.append(button)
            self.dashboardNav.addArrangedSubview(button)
        }
        self.crmMapping.borderStyle = .roundedRect
        self.crmMapping.font = .preferredFont(forTextStyle: .body)
        self.crmMapping.adjustsFontForContentSizeCategory = true
        self.crmMapping.autocorrectionType = .no
        self.crmMapping.autocapitalizationType = .none
        self.taskRetry.titleLabel?.font = .preferredFont(forTextStyle: .body)
        self.taskRetry.titleLabel?.adjustsFontForContentSizeCategory = true
        self.taskRetry.titleLabel?.numberOfLines = 0
        self.taskRetry.addTarget(self, action: #selector(retryLatestFailedTask), for: .touchUpInside)
        self.groupCheck.addTarget(self, action: #selector(checkGroupLink), for: .touchUpInside)
        self.groupChooseExisting.addTarget(self, action: #selector(chooseExistingGroup), for: .touchUpInside)
        self.groupSearch.addTarget(self, action: #selector(groupSearchEdited), for: .editingChanged)
        self.groupTitle.borderStyle = .roundedRect
        self.groupTitle.font = .preferredFont(forTextStyle: .body)
        self.groupTitle.adjustsFontForContentSizeCategory = true
        for button in [self.groupCreateChannel, self.groupCreateGroup, self.groupInvite, self.groupJoin, self.groupMembers] {
            button.titleLabel?.font = .preferredFont(forTextStyle: .body)
            button.titleLabel?.adjustsFontForContentSizeCategory = true
            button.titleLabel?.numberOfLines = 0
        }
        self.groupCreateChannel.addTarget(self, action: #selector(createChannelTapped), for: .touchUpInside)
        self.groupCreateGroup.addTarget(self, action: #selector(createGroupTapped), for: .touchUpInside)
        self.groupInvite.addTarget(self, action: #selector(createInviteTapped), for: .touchUpInside)
        self.groupJoin.addTarget(self, action: #selector(joinGroupTapped), for: .touchUpInside)
        self.groupMembers.addTarget(self, action: #selector(membersTapped), for: .touchUpInside)
        self.groupJoinRequest.titleLabel?.font = .preferredFont(forTextStyle: .body)
        self.groupJoinRequest.titleLabel?.adjustsFontForContentSizeCategory = true
        self.groupJoinRequest.titleLabel?.numberOfLines = 0
        self.groupJoinRequest.addTarget(self, action: #selector(joinRequestTapped), for: .touchUpInside)
        self.groupManaged.addTarget(self, action: #selector(loadManagedChannels), for: .touchUpInside)
        self.groupRoster.addTarget(self, action: #selector(loadGroupRoster), for: .touchUpInside)
        self.groupRosterFilter.addTarget(self, action: #selector(toggleGroupRosterFilter), for: .touchUpInside)
        self.groupRosterPrevious.addTarget(self, action: #selector(previousGroupRosterPage), for: .touchUpInside)
        self.groupRosterNext.addTarget(self, action: #selector(nextGroupRosterPage), for: .touchUpInside)
        self.groupCopyInvite.addTarget(self, action: #selector(copyGroupInvite), for: .touchUpInside)
        self.groupRosterRows.axis = .vertical
        self.groupRosterRows.spacing = 8
        self.groupRosterStatus.font = .preferredFont(forTextStyle: .footnote)
        self.groupRosterStatus.adjustsFontForContentSizeCategory = true
        self.groupRosterStatus.numberOfLines = 0
        self.groupRosterPrevious.isHidden = true
        self.groupRosterNext.isHidden = true
        self.groupRosterFilter.isHidden = true
        self.groupCopyInvite.isHidden = true
        self.groupOpenRequests.addTarget(self, action: #selector(openGroupRequests), for: .touchUpInside)
        self.groupOpenInfo.addTarget(self, action: #selector(openGroupInfo), for: .touchUpInside)
        for button in [self.groupCheck, self.groupManaged, self.groupOpenRequests, self.groupOpenInfo] {
            button.titleLabel?.font = .preferredFont(forTextStyle: .body)
            button.titleLabel?.adjustsFontForContentSizeCategory = true
            button.titleLabel?.numberOfLines = 0
        }
        self.saveAccountMeta.addTarget(self, action: #selector(saveMeta), for: .touchUpInside)
        self.testProxy.addTarget(self, action: #selector(testPendingProxies), for: .touchUpInside)
        self.accountSettings.addTarget(self, action: #selector(openAccountSettings), for: .touchUpInside)
        self.accountAdd.addTarget(self, action: #selector(addNativeAccount), for: .touchUpInside)
        self.accountEditProfile.addTarget(self, action: #selector(editAccountProfile), for: .touchUpInside)
        self.backup.addTarget(self, action: #selector(openBackup), for: .touchUpInside)
        self.security.addTarget(self, action: #selector(openSecurity), for: .touchUpInside)
        self.proxy.addTarget(self, action: #selector(openProxy), for: .touchUpInside)
        self.importProxy.addTarget(self, action: #selector(pickProxy), for: .touchUpInside)
        self.saveProxy.addTarget(self, action: #selector(confirmProxy), for: .touchUpInside)
        for button in [self.accountSettings, self.accountAdd, self.accountEditProfile, self.backup, self.security, self.proxy, self.importProxy, self.saveProxy, self.testProxy, self.saveAccountMeta] {
            button.titleLabel?.font = .preferredFont(forTextStyle: .body)
            button.titleLabel?.adjustsFontForContentSizeCategory = true
            button.titleLabel?.numberOfLines = 0
        }
        self.configureWorkspace()
        self.rulePause.addTarget(self, action: #selector(pauseSelectedPeer), for: .touchUpInside)
        self.ruleResume.addTarget(self, action: #selector(resumeSelectedPeer), for: .touchUpInside)
        for button in [self.rulePause, self.ruleResume] {
            button.titleLabel?.font = .preferredFont(forTextStyle: .body)
            button.titleLabel?.adjustsFontForContentSizeCategory = true
            button.titleLabel?.numberOfLines = 0
        }
        self.displayNodeDidLoad()
        self.updatePresentation()
        self.showModule(nil)
    }

    override func containerLayoutUpdated(_ layout: ContainerViewLayout, transition: ContainedViewLayoutTransition) {
        super.containerLayoutUpdated(layout, transition: transition)
        let insets = layout.insets(options: [.input, .statusBar])
        let top = max(insets.top, layout.safeInsets.top)
        let bottom = max(insets.bottom, layout.safeInsets.bottom)
        let frame = CGRect(x: layout.safeInsets.left, y: top, width: max(0, layout.size.width - layout.safeInsets.left - layout.safeInsets.right), height: max(0, layout.size.height - top - bottom))
        self.scroll.frame = frame
        self.modulePage.frame = frame
    }

    private func observeAccountsIfNeeded() {
        guard SGSimpleSettings.shared.businessToolsEnabled, self.accountGate.allows(accountID: self.accountID),
              self.accountsDisposable == nil else { return }
        self.accountsDisposable = (self.context.sharedContext.activeAccountsWithInfo |> deliverOnMainQueue).start(next: { [weak self] value in
            guard let self, self.accountGate.allows(accountID: self.accountID) else { return }
            self.primaryID = value.primary?.int64
            self.accounts = value.accounts
            if self.inboxOverviewVisible && Set(value.accounts.map { $0.account.id.int64 }) != self.inboxOverviewAccountIDs {
                self.clearInboxOverview()
            }
            if self.isNodeLoaded && self.hasOpenedWorkspace {
                self.updateAccountTools()
                self.openCRMIfVisible()
            } else {
                // The root owns this controller for the primary account. An
                // explicitly enabled Inbox must not require visiting Tools.
                self.startAutomationCoordinator()
            }
        })
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        self.hasOpenedWorkspace = true
        self.loadFlags()
        self.observeAccountsIfNeeded()
        self.refreshSummary()
        self.loadAccountMeta()
        self.updateAccountTools()
        self.openCRMIfVisible()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        self.closeCRM()
        self.clearInboxOverview()
        self.clearPublishLookup()
        self.clearStoryTargetLookup()
        self.taskDetailExportRequest = nil
        self.mediaReviewRequest = nil
        self.analyticsRequest = nil
        self.analyticsStatus.text = nil
    }

    private func crmText(_ key: String) -> String {
        i18n("BusinessCRM." + key, self.presentationData.strings.baseLanguageCode)
    }

    private func closeCRM() {
        self.crmPeerDisposable?.dispose()
        self.crmPeerDisposable = nil
        if let panel = self.crmPanel {
            panel.onPageChanged = nil
            panel.clear()
            self.crmHost.removeArrangedSubview(panel)
            panel.removeFromSuperview()
        }
        self.crmPanel = nil
        self.crmButton.setTitle(self.crmText("Title"), for: .normal)
    }

    @objc private func toggleCRM() { self.openCRMPanel() }

    private func openCRMPanel(reviewedLink: (id: UUID, peerID: Int64)? = nil, nativePeer: (id: Int64, name: String)? = nil) {
        guard self.moduleEnabled(.crm) else { return }
        if let panel = self.crmPanel {
            if let reviewedLink { panel.openReviewedCustomer(id: reviewedLink.id, peerID: reviewedLink.peerID) }
            else if let nativePeer { panel.openNativeCustomer(peerID: nativePeer.id, displayName: nativePeer.name) }
            else { self.closeCRM() }
            return
        }
        guard let flags = try? self.flagsStore() else { self.crmStatus.text = self.crmText("Error"); self.updateAccountTools(); return }
        let panel = SGCRMPanel(accountID: self.accountID, accountGate: self.accountGate, flagsStore: flags, allowed: { [weak self] in
            self?.moduleEnabled(.crm) == true
        }, text: { [weak self] key in
            self?.crmText(key) ?? key
        })
        panel.onPageChanged = { [weak self, weak panel] in
            guard let self, let panel, self.crmPanel === panel,
                  self.selectedModule.flatMap({ self.screens[$0].module }) == .crm else { return }
            self.visibleScroll.setContentOffset(.zero, animated: false)
        }
        panel.openChat = { [weak self, weak panel] customer in
            guard let self, let panel, self.crmPanel === panel, self.moduleEnabled(.crm),
                  customer.accountID == self.accountID, let peerID = customer.peerID,
                  self.selectedModule.flatMap({ self.screens[$0].module }) == .crm else { return }
            let id = EnginePeer.Id(peerID)
            guard id.namespace == Namespaces.Peer.CloudUser, id != self.context.account.peerId else {
                self.crmStatus.text = self.crmText("LinkInvalid")
                self.updateAccountTools()
                return
            }
            let chat = self.context.sharedContext.makeChatController(context: self.context, chatLocation: .peer(id: id), subject: nil, botStart: nil, mode: .standard(.default), params: nil)
            self.present(chat, in: .window(.root))
        }
        panel.resolveLink = { [weak self, weak panel] username, completion in
            guard let self, let panel, self.crmPanel === panel, self.moduleEnabled(.crm),
                  case .username(let name) = GroupLink.parse(username) else { completion(nil, nil); return }
            self.crmPeerDisposable?.dispose()
            self.crmPeerDisposable = (self.context.engine.peers.resolvePeerByName(name: name, referrer: nil)
                |> deliverOnMainQueue).start(next: { [weak self, weak panel] result in
                guard let self, let panel, self.crmPanel === panel, self.moduleEnabled(.crm) else { return }
                guard case .result(let peer) = result else { return }
                guard let peer, peer.id.namespace == Namespaces.Peer.CloudUser,
                      peer.id != self.context.account.peerId else { completion(nil, nil); return }
                completion(peer.id.toInt64(), peer.debugDisplayTitle)
            })
        }
        self.crmPanel = panel
        self.crmHost.addArrangedSubview(panel)
        self.crmButton.setTitle(self.crmText("Close"), for: .normal)
        panel.applyColors(primary: self.presentationData.theme.list.itemPrimaryTextColor, accent: self.presentationData.theme.list.itemAccentColor)
        if let reviewedLink { panel.openReviewedCustomer(id: reviewedLink.id, peerID: reviewedLink.peerID) }
        else if let nativePeer { panel.openNativeCustomer(peerID: nativePeer.id, displayName: nativePeer.name) }
        else { panel.reload() }
    }

    private func crmStore() throws -> CRMStore {
        let directory = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true).appendingPathComponent("SGCRM-v1", isDirectory: true)
        return CRMStore(directory: directory, accountID: self.accountID)
    }
    @objc private func pickCRMImport() {
        guard self.moduleEnabled(.crm), !self.crmBusy else { return }
        self.pendingRestore = nil
        self.pendingImport = []
        self.crmStatus.text = nil
        self.updateAccountTools()
        let types = ["public.comma-separated-values-text", "public.plain-text", "public.vcard", "org.openxmlformats.spreadsheetml.sheet"]
        let picker = legacyICloudFilePicker(theme: self.presentationData.theme, documentTypes: types, completion: { [weak self] urls in
            guard let self, self.moduleEnabled(.crm), let url = urls.first else { return }
            self.crmBusy = true
            self.crmStatus.text = self.crmText("Loading")
            self.updateAccountTools()
            let accountID = self.accountID
            var mapping: [String: String] = [:]
            for pair in (self.crmMapping.text ?? "").split(separator: ",") {
                let parts = pair.split(separator: "=").map { $0.trimmingCharacters(in: .whitespaces) }
                if parts.count == 2 { mapping[parts[0]] = parts[1] }
            }
            DispatchQueue.global(qos: .utility).async { [weak self] in
                var result: (customers: [CRMCustomer], duplicates: Int, invalid: Int)?
                let accessing = url.startAccessingSecurityScopedResource()
                defer { if accessing { url.stopAccessingSecurityScopedResource() } }
                do {
                    guard let store = try self?.crmStore() else { throw CRMError.invalid }
                    let existing = try store.customers()
                    let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                    guard values.isRegularFile == true, let size = values.fileSize, size <= CRMCSV.maximumBytes else { throw CRMError.tooLarge }
                    let handle = try FileHandle(forReadingFrom: url)
                    defer { try? handle.close() }
                    let data = try handle.read(upToCount: CRMCSV.maximumBytes + 1) ?? Data()
                    guard data.count <= CRMCSV.maximumBytes else { throw CRMError.tooLarge }
                    switch url.pathExtension.lowercased() {
                    case "csv":
                        let preview = try CRMCSV.preview(data, accountID: accountID, existing: existing, mapping: mapping)
                        result = (preview.customers, preview.duplicateRows.count, preview.invalidRows.count)
                    case "vcf":
                        let preview = try CRMImport.previewVCard(data, accountID: accountID, existing: existing)
                        result = (preview.customers, preview.duplicateRows.count, preview.invalidRows.count)
                    case "xlsx":
                        let preview = try CRMImport.previewXLSX(data, accountID: accountID, existing: existing, mapping: mapping)
                        result = (preview.customers, preview.duplicateRows.count, preview.invalidRows.count)
                    default:
                        let preview = try CRMImport.previewTXT(data, accountID: accountID, existing: existing)
                        result = (preview.customers, preview.duplicateRows.count, preview.invalidRows.count)
                    }
                } catch { result = nil }
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.crmBusy = false
                    if let result, self.moduleEnabled(.crm), !result.customers.isEmpty {
                        self.pendingImport = result.customers
                        self.crmStatus.text = self.crmText("ImportPreview") + ": " + String(result.customers.count)
                            + " · " + self.crmText("ImportDuplicates") + ": " + String(result.duplicates)
                            + " · " + self.crmText("ImportInvalid") + ": " + String(result.invalid)
                    } else {
                        self.pendingImport = []
                        self.crmStatus.text = self.crmText("ImportInvalidFile")
                    }
                    self.updateAccountTools()
                }
            }
        })
        self.present(picker, in: .window(.root))
    }
    private func cancelCRMWriteReview() {
        if self.crmWriteRequest != nil {
            // Reject queued work even if the module is re-enabled before it starts.
            self.crmWriteAdmission?.invalidate(accountID: self.accountID)
        }
    }

    /// A reviewed local write is admitted under the account gate, off the UI queue.
    private func performCRMWrite(successKey: String, failureKey: String, operation: @escaping (CRMStore) throws -> Void) {
        guard self.moduleEnabled(.crm), !self.crmBusy, self.crmWriteRequest == nil,
              let store = try? self.crmStore(), let flags = try? self.flagsStore() else {
            self.crmStatus.text = self.crmText(failureKey)
            self.updateAccountTools()
            return
        }
        let request = UUID()
        let gate = self.accountGate
        let accountID = self.accountID
        let admission = AccountGate()
        self.crmWriteAdmission = admission
        self.crmWriteRequest = request
        self.crmBusy = true
        self.crmStatus.text = self.crmText("Loading")
        self.updateAccountTools()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let ok: Bool
            do {
                try gate.withLocalAccess(accountID: accountID) {
                    guard admission.allows(accountID: accountID), flags.isEnabled(.crm) else { throw CRMError.invalid }
                    try operation(store)
                }
                ok = true
            } catch { ok = false }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.crmWriteRequest == request else { return }
                self.crmWriteRequest = nil
                self.crmWriteAdmission = nil
                self.crmBusy = false
                guard admission.allows(accountID: accountID), self.moduleEnabled(.crm) else { self.updateAccountTools(); return }
                self.crmStatus.text = self.crmText(ok ? successKey : failureKey)
                if ok { self.crmPanel?.reload() }
                self.updateAccountTools()
            }
        }
    }

    @objc private func confirmCRMImport() {
        guard self.moduleEnabled(.crm), !self.crmBusy, !self.pendingImport.isEmpty else { return }
        let batch = self.pendingImport
        self.pendingImport = []
        self.performCRMWrite(successKey: "ImportDone", failureKey: "Error") { store in
            try store.insertImported(batch)
        }
    }
    @objc private func previewCRMRestore() {
        guard self.moduleEnabled(.crm), !self.crmBusy else { return }
        self.pendingRestore = nil
        self.pendingImport = []
        self.crmStatus.text = nil
        self.updateAccountTools()
        let picker = legacyICloudFilePicker(theme: self.presentationData.theme, documentTypes: ["public.json"], completion: { [weak self] urls in
            guard let self, self.moduleEnabled(.crm), let url = urls.first else { return }
            self.crmBusy = true
            self.crmStatus.text = self.crmText("Loading")
            self.updateAccountTools()
            DispatchQueue.global(qos: .utility).async { [weak self] in
                let accessing = url.startAccessingSecurityScopedResource()
                defer { if accessing { url.stopAccessingSecurityScopedResource() } }
                let preview: CRMStore.RestorePreview?
                do {
                    let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                    guard values.isRegularFile == true, let size = values.fileSize, size <= CRMStore.maximumBytes else { throw CRMError.tooLarge }
                    let handle = try FileHandle(forReadingFrom: url)
                    defer { try? handle.close() }
                    let data = try handle.read(upToCount: CRMStore.maximumBytes + 1) ?? Data()
                    guard let store = try self?.crmStore() else { throw CRMError.invalid }
                    preview = try store.previewRestore(data)
                } catch { preview = nil }
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.crmBusy = false
                    guard self.moduleEnabled(.crm) else { self.pendingRestore = nil; self.updateAccountTools(); return }
                    self.pendingRestore = preview
                    if let preview {
                        self.crmStatus.text = self.crmText("RestorePreview") + ": " + String(preview.readyCount)
                            + " · " + self.crmText("ImportDuplicates") + ": " + String(preview.skippedCount)
                            + "\n" + self.crmText("RestoreSafety")
                    } else { self.crmStatus.text = self.crmText("RestoreInvalid") }
                    self.updateAccountTools()
                }
            }
        })
        self.present(picker, in: .window(.root))
    }

    @objc private func confirmCRMRestore() {
        guard self.moduleEnabled(.crm), !self.crmBusy, let preview = self.pendingRestore, preview.readyCount > 0 else { return }
        self.pendingRestore = nil
        self.performCRMWrite(successKey: "RestoreDone", failureKey: "RestoreInvalid") { store in
            try store.confirmRestore(preview)
        }
    }

    @objc private func backupCRM() {
        guard self.moduleEnabled(.crm), let data = try? self.crmStore().backupData() else { return }
        do {
            let url = try PrivateExportFile.create(data, fileExtension: "json")
            let share = UIActivityViewController(activityItems: [url], applicationActivities: nil)
            share.completionWithItemsHandler = { _, _, _, _ in try? PrivateExportFile.remove(url) }
            self.presentNativeShare(share)
        } catch {
            self.crmStatus.text = self.crmText("Error")
            self.updateAccountTools()
        }
    }
    @objc private func exportCRMCSV() { self.exportCRM(xlsx: false) }
    @objc private func exportCRMXLSX() { self.exportCRM(xlsx: true) }
    private func exportCRM(xlsx: Bool) {
        guard self.moduleEnabled(.crm), !self.crmBusy else { return }
        self.crmBusy = true
        self.updateAccountTools()
        let accountID = self.accountID
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var fileURL: URL?
            do {
                guard let store = try self?.crmStore() else { throw CRMError.invalid }
                let customers = try store.customers()
                let data = xlsx ? try CRMImport.exportXLSX(customers, accountID: accountID)
                                : try CRMCSV.export(customers, accountID: accountID)
                fileURL = try PrivateExportFile.create(data, fileExtension: xlsx ? "xlsx" : "csv")
            } catch { fileURL = nil }
            DispatchQueue.main.async { [weak self] in
                guard let self else {
                    if let fileURL { try? PrivateExportFile.remove(fileURL) }
                    return
                }
                self.crmBusy = false
                self.updateAccountTools()
                guard self.moduleEnabled(.crm), let fileURL else {
                    if let fileURL { try? PrivateExportFile.remove(fileURL) }
                    self.crmStatus.text = self.crmText("Error")
                    self.updateAccountTools()
                    return
                }
                let share = UIActivityViewController(activityItems: [fileURL], applicationActivities: nil)
                share.completionWithItemsHandler = { _, _, _, _ in try? PrivateExportFile.remove(fileURL) }
                self.presentNativeShare(share)
            }
        }
    }

    private func inboxStore() throws -> InboxStore {
        let directory = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true).appendingPathComponent("SGToolsInbox-v1", isDirectory: true)
        return InboxStore(directory: directory, accountID: self.accountID)
    }
    private func contentStore() throws -> ContentStore {
        let directory = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true).appendingPathComponent("SGToolsContent-v1", isDirectory: true)
        return ContentStore(directory: directory, accountID: self.accountID)
    }
    /// Local store writes only; do not hold the account gate across network
    /// operations, presentation or callbacks. Reject obsolete UI results.
    private func performStudioWrite<T>(module: ToolsModule, operation: @escaping () throws -> T, onSuccess: @escaping (T) -> Void) {
        let story = module == .story
        guard self.moduleEnabled(module), !self.mediaBusy,
              (story ? self.storyRequest : self.contentRequest) == nil else { return }
        let status = story ? self.storyStatus : self.contentStatus
        guard let flags = try? self.flagsStore() else {
            status.text = self.text("TasksUnavailable"); self.updateAccountTools(); return
        }
        let request = UUID(), accountID = self.accountID, gate = self.accountGate
        if story { self.storyRequest = request } else { self.contentRequest = request }
        status.text = self.text("Loading")
        self.updateAccountTools()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let result = Result {
                try gate.withLocalAccess(accountID: accountID) {
                    guard flags.isEnabled(module) else { throw ToolsStoreError.authorizationRequired }
                    return try operation()
                }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, (story ? self.storyRequest : self.contentRequest) == request else { return }
                if story { self.storyRequest = nil } else { self.contentRequest = nil }
                guard self.moduleEnabled(module) else { self.updateAccountTools(); return }
                switch result {
                case let .success(value): onSuccess(value)
                case .failure: (story ? self.storyStatus : self.contentStatus).text = self.text("ContentReviewError")
                }
                self.updateAccountTools()
            }
        }
    }

    private func currentDraft(plannedAt: Date?) -> ContentDraft? {
        let title = (self.contentTitle.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let text = (self.contentBody.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard self.moduleEnabled(.content), !self.mediaBusy, self.contentRequest == nil, !title.isEmpty, !text.isEmpty || !self.contentMediaRefs.isEmpty else { return nil }
        var draft = self.reviewedDraft ?? ContentDraft(accountID: self.accountID, title: title, text: text)
        draft.title = title
        draft.text = text
        draft.mediaRefs = self.contentMediaRefs
        draft.plannedAt = plannedAt
        return draft
    }
    @objc private func saveContentDraft() { self.saveContent(plannedAt: self.reviewedDraft?.plannedAt) }
    @objc private func planContentDraft() {
        guard self.contentDate.date > Date() else { self.contentStatus.text = self.text("ContentFutureDate"); self.updateAccountTools(); return }
        self.saveContent(plannedAt: self.contentDate.date)
    }
    @objc private func unplanContentDraft() { self.saveContent(plannedAt: nil) }
    private func saveContent(plannedAt: Date?) {
        guard let draft = self.currentDraft(plannedAt: plannedAt), let store = try? self.contentStore() else {
            self.contentStatus.text = self.text("ContentInvalid")
            self.updateAccountTools()
            return
        }
        let baseline = self.reviewedDraft
        self.performStudioWrite(module: .content, operation: {
            try store.saveReviewedDraft(draft, replacing: baseline)
        }, onSuccess: { [weak self] saved in
            guard let self else { return }
            self.reviewedDraft = saved
            self.reviewedTemplate = nil
            self.contentDeleteArmed = false
            if var snapshot = self.contentSnapshot {
                snapshot.drafts.removeAll { $0.id == saved.id }
                snapshot.drafts.insert(saved, at: 0)
                self.contentSnapshot = snapshot
                self.renderContentSnapshot()
            }
            self.contentStatus.text = self.text(plannedAt == nil ? "ContentSaved" : "ContentLocalPlan")
        })
    }
    @objc private func saveContentTemplate() { self.writeContentTemplate(update: false) }
    @objc private func updateSelectedContentTemplate() { self.writeContentTemplate(update: true) }
    private func writeContentTemplate(update: Bool) {
        guard self.moduleEnabled(.content), !self.mediaBusy, self.contentRequest == nil,
              let store = try? self.contentStore() else { return }
        let name = (self.contentTitle.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let text = self.contentBody.text ?? ""
        guard !name.isEmpty, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            self.contentStatus.text = self.text("ContentInvalid"); self.updateAccountTools(); return
        }
        let baseline = update ? self.reviewedTemplate : nil
        if update && baseline == nil { return }
        var template = baseline ?? ContentTemplate(name: name, text: text)
        template.name = name
        template.text = text
        let candidate = template
        self.performStudioWrite(module: .content, operation: {
            if let baseline { return try store.saveReviewedTemplate(candidate, replacing: baseline) }
            try store.saveTemplate(candidate)
            return candidate
        }, onSuccess: { [weak self] saved in
            guard let self else { return }
            // Saving a template copy must not detach the draft being edited.
            if self.reviewedDraft == nil { self.reviewedTemplate = saved }
            self.contentDeleteArmed = false
            if var snapshot = self.contentSnapshot {
                if let index = snapshot.templates.firstIndex(where: { $0.id == saved.id }) {
                    snapshot.templates[index] = saved
                } else { snapshot.templates.append(saved) }
                self.contentSnapshot = snapshot
                self.renderContentSnapshot()
            }
            self.contentStatus.text = self.text("ContentTemplateSaved")
        })
    }
    @objc private func newContentDraft() {
        guard self.moduleEnabled(.content), !self.mediaBusy, self.contentRequest == nil else { return }
        self.mediaSelectionID = nil
        self.reviewedDraft = nil
        self.reviewedTemplate = nil
        self.contentDeleteArmed = false
        self.contentTitle.text = nil
        self.contentBody.text = ""
        self.contentMediaRefs = []
        self.contentDate.date = Date().addingTimeInterval(86400)
        self.contentStatus.text = self.text("ContentEditorNew")
        self.updateAccountTools()
    }
    @objc private func deleteSelectedContent() {
        guard self.moduleEnabled(.content), !self.mediaBusy, self.contentRequest == nil,
              self.reviewedDraft != nil || self.reviewedTemplate != nil else { return }
        guard self.contentDeleteArmed else {
            self.contentDeleteArmed = true
            self.contentStatus.text = self.text("ContentDeleteReview")
            self.updateAccountTools()
            return
        }
        self.contentDeleteArmed = false
        guard let store = try? self.contentStore() else { return }
        let draft = self.reviewedDraft, template = self.reviewedTemplate
        self.performStudioWrite(module: .content, operation: {
            if let draft { try store.deleteReviewedDraft(draft) }
            else if let template { try store.deleteReviewedTemplate(template) }
        }, onSuccess: { [weak self] _ in
            guard let self else { return }
            self.newContentDraft()
            if var snapshot = self.contentSnapshot {
                snapshot.drafts.removeAll { $0.id == draft?.id }
                snapshot.templates.removeAll { $0.id == template?.id }
                self.contentSnapshot = snapshot
                self.renderContentSnapshot()
            }
            self.contentStatus.text = self.text("ContentDeleted")
        })
    }

    @objc private func clearContentMedia() {
        guard self.moduleEnabled(.content), !self.mediaBusy, self.contentRequest == nil else { return }
        self.mediaSelectionID = nil
        // Detach only from the editor. Other drafts may reference these files.
        self.contentMediaRefs.removeAll()
        self.contentDeleteArmed = false
        self.contentStatus.text = self.text("ContentMediaCleared")
        self.updateAccountTools()
    }

    @objc private func pickContentMedia() { self.pickStudioMedia(forStory: false) }
    @objc private func pickStoryMedia() { self.pickStudioMedia(forStory: true) }

    /// Both studios use the existing protected account media library. Each
    /// picker keeps its own destination; neither transfers files to Telegram.
    private func pickStudioMedia(forStory: Bool) {
        let module: ToolsModule = forStory ? .story : .content
        let existing = forStory ? self.storyMediaRefs.count : self.contentMediaRefs.count
        guard self.moduleEnabled(module), !self.mediaBusy, (forStory ? self.storyRequest : self.contentRequest) == nil, existing < 10 else { return }
        let selectionID = UUID()
        self.mediaSelectionID = selectionID
        let types = forStory ? ["public.image", "public.movie"] : ["public.image", "public.movie", "public.data"]
        let picker = legacyICloudFilePicker(theme: self.presentationData.theme, documentTypes: types, completion: { [weak self] urls in
            guard let self, self.mediaSelectionID == selectionID, self.moduleEnabled(module), !self.mediaBusy, (forStory ? self.storyRequest : self.contentRequest) == nil else { return }
            let current = forStory ? self.storyMediaRefs.count : self.contentMediaRefs.count
            let capacity = max(0, 10 - current)
            guard !urls.isEmpty, capacity > 0, let flags = try? self.flagsStore() else { self.mediaSelectionID = nil; return }
            self.mediaBusy = true
            let status = forStory ? self.storyStatus : self.contentStatus
            status.text = self.text(forStory ? "StoryMediaImporting" : "MediaImporting")
            self.updateAccountTools()
            let accountID = self.accountID
            let gate = self.accountGate
            DispatchQueue.global(qos: .utility).async { [weak self] in
                var refs: [String] = []
                if let base = try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true) {
                    let library = AccountMediaLibrary(base: base.appendingPathComponent("SGToolsMedia-v1", isDirectory: true), accountID: accountID)
                    for url in urls.prefix(capacity) {
                        guard gate.allows(accountID: accountID), flags.isEnabled(module) else { break }
                        let scoped = url.startAccessingSecurityScopedResource()
                        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                        if let ref = try? gate.withLocalAccess(accountID: accountID, {
                            guard flags.isEnabled(module) else { throw ToolsStoreError.authorizationRequired }
                            return try library.importFile(url)
                        }) {
                            refs.append(ref)
                        }
                    }
                }
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.mediaBusy = false
                    guard self.mediaSelectionID == selectionID, self.moduleEnabled(module) else { self.updateAccountTools(); return }
                    self.mediaSelectionID = nil
                    if forStory {
                        self.storyMediaRefs.append(contentsOf: refs.prefix(max(0, 10 - self.storyMediaRefs.count)))
                        self.storyDeleteArmed = false
                    } else {
                        self.contentMediaRefs.append(contentsOf: refs.prefix(max(0, 10 - self.contentMediaRefs.count)))
                        self.contentDeleteArmed = false
                    }
                    let count = forStory ? self.storyMediaRefs.count : self.contentMediaRefs.count
                    let status = forStory ? self.storyStatus : self.contentStatus
                    status.text = self.text(forStory ? "StoryMediaCount" : "ContentMediaCount") + ": " + String(count)
                        + " · " + self.text("MediaRejected") + ": " + String(urls.count - refs.count)
                    self.updateAccountTools()
                }
            }
        })
        self.present(picker, in: .window(.root))
    }

    @objc private func reviewContentMedia() { self.reviewStudioMedia(forStory: false) }
    @objc private func reviewStoryMedia() { self.reviewStudioMedia(forStory: true) }

    private func studioMediaReviewIsActive(forStory: Bool, refs: [String]) -> Bool {
        let module: ToolsModule = forStory ? .story : .content
        guard self.moduleEnabled(module), !self.mediaBusy,
              let index = self.selectedModule, self.screens.indices.contains(index),
              self.screens[index].module == module,
              (forStory ? self.storyRequest : self.contentRequest) == nil else { return false }
        return (forStory ? self.storyMediaRefs : self.contentMediaRefs) == refs && !refs.isEmpty && refs.count <= 10
    }

    /// Review or explicitly share already imported account-local files.
    /// No message is enqueued; the user chooses the native sharing destination.
    private func reviewStudioMedia(forStory: Bool) {
        let refs = forStory ? self.storyMediaRefs : self.contentMediaRefs
        guard self.mediaReviewRequest == nil, self.mediaPreviewSession == nil, self.studioMediaReviewIsActive(forStory: forStory, refs: refs) else { return }
        let alert = UIAlertController(title: self.text("MediaReview"), message: self.text("MediaReviewNote"), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: self.text("InboxCancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: self.text("MediaPreviewNative"), style: .default) { [weak self] _ in
            self?.openStudioMedia(forStory: forStory, refs: refs, share: false)
        })
        alert.addAction(UIAlertAction(title: self.text("MediaShareNative"), style: .default) { [weak self] _ in
            self?.openStudioMedia(forStory: forStory, refs: refs, share: true)
        })
        if !forStory {
            alert.addAction(UIAlertAction(title: self.text("ContentMediaTelegram"), style: .default) { [weak self] _ in
                self?.chooseTelegramAttachment(refs: refs)
            })
        }
        self.present(alert, animated: true)
    }

    private func chooseTelegramAttachment(refs: [String]) {
        guard self.mediaReviewRequest == nil, self.studioMediaReviewIsActive(forStory: false, refs: refs) else { return }
        let caption = self.contentBody.text ?? ""
        let alert = UIAlertController(title: self.text("ContentMediaTelegram"), message: self.text("ContentMediaTelegramNote"), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: self.text("InboxCancel"), style: .cancel))
        for (index, reference) in refs.enumerated() {
            let ext = URL(fileURLWithPath: reference).pathExtension.uppercased()
            let title = self.text("StoryAttachment") + " " + String(index + 1) + (ext.isEmpty ? "" : " · " + ext)
            alert.addAction(UIAlertAction(title: title, style: .default) { [weak self] _ in
                self?.openTelegramAttachment(reference: reference, refs: refs, caption: caption, index: index)
            })
        }
        self.present(alert, animated: true)
    }

    /// User-reviewed, account-local file. The existing Telegram share UI owns
    /// destination selection and confirmation; merely opening it never sends.
    private func openTelegramAttachment(reference: String, refs: [String], caption: String, index: Int) {
        guard self.mediaReviewRequest == nil, self.studioMediaReviewIsActive(forStory: false, refs: refs),
              refs.indices.contains(index), refs[index] == reference,
              (self.contentBody.text ?? "") == caption,
              let flags = try? self.flagsStore() else { return }
        guard caption.utf8.count <= 8192 else {
            self.contentStatus.text = self.text("ContentMediaCaptionTooLong")
            self.updateAccountTools()
            return
        }
        let request = UUID(), accountID = self.accountID, gate = self.accountGate
        self.mediaReviewRequest = request
        self.updateAccountTools()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let result = Result {
                try gate.withLocalAccess(accountID: accountID) {
                    guard flags.isEnabled(.content) else { throw ToolsStoreError.authorizationRequired }
                    let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
                    let library = AccountMediaLibrary(base: base.appendingPathComponent("SGToolsMedia-v1", isDirectory: true), accountID: accountID)
                    let url = try library.resolve(reference)
                    let values = try url.resourceValues(forKeys: [.fileSizeKey])
                    guard let bytes = values.fileSize, bytes > 0, bytes <= AccountMediaLibrary.maximumFileBytes else { throw ToolsStoreError.invalid }
                    return (url, Int64(bytes))
                }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.mediaReviewRequest == request else { return }
                self.mediaReviewRequest = nil
                guard self.studioMediaReviewIsActive(forStory: false, refs: refs),
                      (self.contentBody.text ?? "") == caption, self.isNodeLoaded,
                      self.displayNode.view.window != nil else { self.updateAccountTools(); return }
                guard case let .success((url, bytes)) = result else {
                    self.contentStatus.text = self.text("MediaPreviewUnavailable")
                    self.updateAccountTools()
                    return
                }
                let ext = url.pathExtension.lowercased()
                let name = "attachment-" + String(index + 1) + (ext.isEmpty ? "" : "." + ext)
                let mime = UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream"
                let resource = LocalFileReferenceMediaResource(localFilePath: url.path,
                    randomId: Int64.random(in: Int64.min ... Int64.max), isUniquelyReferencedTemporaryFile: false, size: bytes)
                let file = TelegramMediaFile(fileId: EngineMedia.Id(namespace: Namespaces.Media.LocalFile, id: Int64.random(in: Int64.min ... Int64.max)),
                    partialReference: nil, resource: resource, previewRepresentations: [], videoThumbnails: [],
                    immediateThumbnailData: nil, mimeType: mime, size: bytes, attributes: [.FileName(fileName: name)], alternativeRepresentations: [])
                let controller = self.context.sharedContext.makeShareController(context: self.context,
                    params: ShareControllerParams(subject: .media(.standalone(media: file), nil),
                        presetText: caption.isEmpty ? nil : caption, externalShare: false,
                        immediateExternalShare: false, immediatePeerId: nil))
                self.contentStatus.text = self.text("ContentMediaTelegramReview")
                self.updateAccountTools()
                self.present(controller, in: .window(.root))
            }
        }
    }

    private func openStudioMedia(forStory: Bool, refs: [String], share: Bool) {
        let module: ToolsModule = forStory ? .story : .content
        guard self.mediaReviewRequest == nil, self.mediaPreviewSession == nil, self.studioMediaReviewIsActive(forStory: forStory, refs: refs),
              let flags = try? self.flagsStore() else { return }
        let request = UUID(), accountID = self.accountID, gate = self.accountGate
        self.mediaReviewRequest = request
        self.updateAccountTools()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let result = Result {
                try gate.withLocalAccess(accountID: accountID) {
                    guard flags.isEnabled(module) else { throw ToolsStoreError.authorizationRequired }
                    let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
                    let library = AccountMediaLibrary(base: base.appendingPathComponent("SGToolsMedia-v1", isDirectory: true), accountID: accountID)
                    return try refs.map { try library.resolve($0) }
                }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.mediaReviewRequest == request else { return }
                self.mediaReviewRequest = nil
                guard self.studioMediaReviewIsActive(forStory: forStory, refs: refs), self.isNodeLoaded,
                      self.displayNode.view.window != nil else { self.updateAccountTools(); return }
                switch result {
                case let .success(urls):
                    self.updateAccountTools()
                    if share {
                        self.presentNativeShare(UIActivityViewController(activityItems: urls, applicationActivities: nil))
                    } else {
                        let supported = urls.filter { QLPreviewController.canPreview($0 as NSURL) }
                        guard !supported.isEmpty else {
                            (forStory ? self.storyStatus : self.contentStatus).text = self.text("MediaPreviewUnavailable")
                            self.updateAccountTools()
                            return
                        }
                        if supported.count != urls.count {
                            (forStory ? self.storyStatus : self.contentStatus).text = self.text("MediaPreviewPartial")
                            self.updateAccountTools()
                        }
                        let session = SGStudioMediaPreview(files: supported)
                        session.onDismiss = { [weak self, weak session] in
                            guard let self, let session, self.mediaPreviewSession === session else { return }
                            self.mediaPreviewSession = nil
                        }
                        self.mediaPreviewSession = session
                        let preview = QLPreviewController()
                        preview.dataSource = session
                        preview.delegate = session
                        self.present(preview, animated: true)
                    }
                case .failure:
                    (forStory ? self.storyStatus : self.contentStatus).text = self.text("MediaPreviewUnavailable")
                    self.updateAccountTools()
                }
            }
        }
    }

    @objc private func copyStoryCaption() {
        guard self.moduleEnabled(.story), let caption = self.storyCaption.text, !caption.isEmpty else { return }
        UIPasteboard.general.setItems([["public.utf8-plain-text": caption]], options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(300)])
        self.storyStatus.text = self.text("StoryCaptionCopied")
        self.updateAccountTools()
    }

    @objc private func nextContentPage() {
        guard self.moduleEnabled(.content), !self.mediaBusy, self.contentRequest == nil else { return }
        self.contentPage += 1
        self.renderContentSnapshot()
    }
    @objc private func previousContentPage() {
        guard self.moduleEnabled(.content), !self.mediaBusy, self.contentRequest == nil, self.contentPage > 0 else { return }
        self.contentPage -= 1
        self.renderContentSnapshot()
    }
    @objc private func listContent() {
        guard self.moduleEnabled(.content), !self.mediaBusy, self.contentRequest == nil else { return }
        guard let store = try? self.contentStore(), let flags = try? self.flagsStore() else {
            self.contentStatus.text = self.text("TasksUnavailable"); self.updateAccountTools(); return
        }
        let request = UUID(), gate = self.accountGate, accountID = self.accountID
        self.contentRequest = request
        self.contentStatus.text = self.text("Loading")
        self.updateAccountTools()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let result = Result {
                try gate.withLocalAccess(accountID: accountID) {
                    guard flags.isEnabled(.content) else { throw ToolsStoreError.authorizationRequired }
                    return try store.workspaceSnapshot()
                }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.contentRequest == request else { return }
                self.contentRequest = nil
                guard self.moduleEnabled(.content) else { self.contentSnapshot = nil; self.clearContentRows(); self.updateAccountTools(); return }
                switch result {
                case let .success(snapshot):
                    self.contentSnapshot = snapshot
                    self.renderContentSnapshot()
                case .failure:
                    self.contentSnapshot = nil
                    self.clearContentRows()
                    self.contentStatus.text = self.text("TasksUnavailable")
                }
                self.updateAccountTools()
            }
        }
    }
    private func clearContentRows() {
        for view in self.contentDraftRows.arrangedSubviews { self.contentDraftRows.removeArrangedSubview(view); view.removeFromSuperview() }
        self.contentNext.isHidden = true
        self.contentPrevious.isHidden = true
    }
    private func renderContentSnapshot() {
        self.clearContentRows()
        guard let snapshot = self.contentSnapshot else { return }
        let drafts = snapshot.drafts
        let templates = snapshot.templates
        let planned = drafts.filter { $0.plannedAt != nil }.sorted { ($0.plannedAt ?? .distantFuture) < ($1.plannedAt ?? .distantFuture) }
        // Calendar entries are local reminders, not scheduled Telegram sends.
        let ordered = planned + drafts.filter { $0.plannedAt == nil }
        let total = ordered.count + templates.count
        let pages = max(1, (total + 19) / 20)
        self.contentPage = min(max(0, self.contentPage), pages - 1)
        let lower = self.contentPage * 20
        let upper = min(total, lower + 20)
        for index in lower..<upper {
            let button = UIButton(type: .system)
            button.titleLabel?.font = .preferredFont(forTextStyle: .body)
            button.titleLabel?.adjustsFontForContentSizeCategory = true
            button.titleLabel?.numberOfLines = 0
            button.contentHorizontalAlignment = .leading
            button.tintColor = self.presentationData.theme.list.itemAccentColor
            if index < ordered.count {
                let draft = ordered[index]
                let date = draft.plannedAt.map { " · " + DateFormatter.localizedString(from: $0, dateStyle: .medium, timeStyle: .short) } ?? ""
                button.setTitle(self.text("ContentLoadDraft") + ": " + draft.title + date, for: .normal)
                button.addAction(UIAction { [weak self] _ in
                    guard let self, self.moduleEnabled(.content), !self.mediaBusy, self.contentRequest == nil else { return }
                    self.mediaSelectionID = nil
                    self.reviewedDraft = draft
                    self.reviewedTemplate = nil
                    self.contentDeleteArmed = false
                    self.contentTitle.text = draft.title
                    self.contentBody.text = draft.text
                    self.contentMediaRefs = draft.mediaRefs
                    self.contentDate.date = draft.plannedAt ?? Date().addingTimeInterval(86400)
                    self.contentStatus.text = draft.preview
                    self.updateAccountTools()
                }, for: .touchUpInside)
            } else {
                let template = templates[index - ordered.count]
                button.setTitle(self.text("ContentLoadTemplate") + ": " + template.name, for: .normal)
                button.addAction(UIAction { [weak self] _ in
                    guard let self, self.moduleEnabled(.content), !self.mediaBusy, self.contentRequest == nil else { return }
                    self.mediaSelectionID = nil
                    self.reviewedDraft = nil
                    self.reviewedTemplate = template
                    self.contentDeleteArmed = false
                    self.contentTitle.text = template.name
                    self.contentBody.text = template.text
                    self.contentMediaRefs = []
                    self.contentDate.date = Date().addingTimeInterval(86400)
                    self.contentStatus.text = self.text("ContentTemplateLoaded")
                    self.updateAccountTools()
                }, for: .touchUpInside)
            }
            self.contentDraftRows.addArrangedSubview(button)
        }
        self.contentNext.isHidden = self.contentPage + 1 >= pages
        self.contentPrevious.isHidden = self.contentPage == 0
        self.contentStatus.text = self.text("ContentDrafts") + ": " + String(drafts.count)
            + " · " + self.text("ContentTemplates") + ": " + String(templates.count)
            + " · " + self.text("ContentPlannedCount") + ": " + String(planned.count)
            + "\n" + self.text("ContentLocalOnly") + " · " + String(self.contentPage + 1) + "/" + String(pages)
        self.updateAccountTools()
    }

    private func currentStoryPlan() -> StoryPlan {
        var plan = self.reviewedStory ?? StoryPlan(accountID: self.accountID)
        plan.caption = self.storyCaption.text ?? ""
        plan.mediaRefs = self.storyMediaRefs
        plan.privacy = ["contacts", "closeFriends", "everyone"][max(0, min(2, self.storyPrivacy.selectedSegmentIndex))]
        plan.durationHours = [6, 12, 24, 48][max(0, min(3, self.storyDuration.selectedSegmentIndex))]
        return plan
    }
    @objc private func checkStory() {
        guard self.moduleEnabled(.story) else { return }
        // The local editor only models a personal Story. A channel count
        // cannot establish rights for an individual destination.
        let eligibility = self.currentStoryPlan().eligibility(isPremium: self.context.isPremium, channelCanPostStories: false)
        let verdict: String
        switch eligibility {
        case .eligible: verdict = self.text("StoryLocalValid")
        case .needsPremium: verdict = self.text("StoryNeedsPremium")
        case .channelNeedsBoostOrRights: verdict = self.text("StoryNeedsRights")
        case .invalid: verdict = self.text("StoryInvalid")
        }
        self.storyStatus.text = verdict + "\n" + self.text("StoryManualHandoff")
        self.updateAccountTools()
    }

    private func clearStoryTargetLookup() {
        self.storyTargetRequest = nil
        self.storyTargetDisposable?.dispose()
        self.storyTargetDisposable = nil
    }

    private func storyTargetSelectionIsActive() -> Bool {
        guard let index = self.selectedModule, self.screens.indices.contains(index),
              self.screens[index].module == .story else { return false }
        return self.moduleEnabled(.story) && !self.mediaBusy && self.storyRequest == nil
    }

    @objc private func openStoryComposer() {
        guard self.storyTargetSelectionIsActive(), self.storyTargetRequest == nil else { return }
        self.presentNativeStoryTarget(nil)
    }

    private func openStoryCameraOnly(_ peerID: EnginePeer.Id?) {
        guard self.storyTargetSelectionIsActive(), self.storyTargetRequest == nil else { return }
        self.displayNode.view.endEditing(true)
        self.storyStatus.text = self.text("StoryManualHandoff")
        self.updateAccountTools()
        if self.openNativeStory?(peerID) != true {
            self.storyStatus.text = self.text("TasksUnavailable")
            self.updateAccountTools()
        }
    }

    private func presentNativeStoryTarget(_ peerID: EnginePeer.Id?) {
        guard self.storyTargetSelectionIsActive(), self.storyTargetRequest == nil else { return }
        let refs = self.storyMediaRefs
        let caption = self.storyCaption.text ?? ""
        guard !refs.isEmpty, self.openReviewedNativeStory != nil else {
            self.openStoryCameraOnly(peerID)
            return
        }
        let alert = UIAlertController(title: self.text("StoryUseAttachment"), message: self.text("StoryUseAttachmentNote"), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: self.text("InboxCancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: self.text("StoryCameraOnly"), style: .default) { [weak self] _ in
            self?.openStoryCameraOnly(peerID)
        })
        for (index, reference) in refs.prefix(10).enumerated() {
            let ext = URL(fileURLWithPath: reference).pathExtension.uppercased()
            let title = self.text("StoryAttachment") + " " + String(index + 1) + (ext.isEmpty ? "" : " · " + ext)
            alert.addAction(UIAlertAction(title: title, style: .default) { [weak self] _ in
                guard let self, self.storyMediaRefs == refs, (self.storyCaption.text ?? "") == caption else { return }
                self.prepareReviewedStory(peerID: peerID, reference: reference, refs: refs, caption: caption)
            })
        }
        self.present(alert, animated: true)
    }

    private func prepareReviewedStory(peerID: EnginePeer.Id?, reference: String, refs: [String], caption: String) {
        guard self.storyTargetSelectionIsActive(), self.storyTargetRequest == nil,
              refs.contains(reference), self.storyMediaRefs == refs, (self.storyCaption.text ?? "") == caption,
              caption.utf16.count <= Int(self.context.userLimits.maxStoryCaptionLength),
              let flags = try? self.flagsStore() else {
            self.storyStatus.text = self.text("StoryInvalid")
            self.updateAccountTools()
            return
        }
        let request = UUID(), accountID = self.accountID, gate = self.accountGate
        let disposable = MetaDisposable()
        self.storyTargetRequest = request
        self.storyTargetDisposable = disposable
        self.storyStatus.text = self.text("Loading")
        self.updateAccountTools()
        let target: Stories.PendingTarget = peerID.map { .peer($0) } ?? .myStories
        disposable.set((self.context.engine.messages.checkStoriesUploadAvailability(target: target)
            |> take(1)
            |> timeout(20.0, queue: .mainQueue(), alternate: .single(.unknownLimit))
            |> deliverOnMainQueue).start(next: { [weak self] availability in
            guard let self, self.storyTargetRequest == request else { return }
            guard case let .available(remaining) = availability, remaining > 0,
                  self.storyTargetSelectionIsActive(), self.storyMediaRefs == refs,
                  (self.storyCaption.text ?? "") == caption else {
                self.clearStoryTargetLookup()
                self.storyStatus.text = self.text("StoryNativeQuotaUnavailable")
                self.updateAccountTools()
                return
            }
            DispatchQueue.global(qos: .utility).async { [weak self] in
                let url = try? gate.withLocalAccess(accountID: accountID) {
                    guard flags.isEnabled(.story) else { throw ToolsStoreError.authorizationRequired }
                    let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
                    let library = AccountMediaLibrary(base: base.appendingPathComponent("SGToolsMedia-v1", isDirectory: true), accountID: accountID)
                    return try library.resolve(reference)
                }
                let prepared = url.flatMap { try? SGStoryDraftMedia.prepare(url: $0) }
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.storyTargetRequest == request else { return }
                    self.clearStoryTargetLookup()
                    guard self.storyTargetSelectionIsActive(), self.storyMediaRefs == refs,
                          (self.storyCaption.text ?? "") == caption else { self.updateAccountTools(); return }
                    guard let prepared, self.openReviewedNativeStory?(peerID, prepared, caption, remaining) == true else {
                        self.storyStatus.text = self.text("StoryAttachmentUnavailable")
                        self.updateAccountTools()
                        return
                    }
                    self.storyStatus.text = self.text("StoryNativeReview")
                    self.updateAccountTools()
                }
            }
        }))
    }

    func storyNativeHandoffFailed() {
        guard self.moduleEnabled(.story) else { return }
        self.storyStatus.text = self.text("StoryNativeQuotaUnavailable")
        self.updateAccountTools()
    }

    @objc private func openChannelStoryComposer() {
        guard self.storyTargetSelectionIsActive(), self.storyTargetRequest == nil else { return }
        self.loadStoryTargets(confirming: nil)
    }

    /// Use the existing engine list, not guessed Premium/boost rights. Recheck
    /// the selected peer before presenting the original Telegram Story editor.
    private func loadStoryTargets(confirming peerID: EnginePeer.Id?) {
        guard self.storyTargetSelectionIsActive(), self.storyTargetRequest == nil else { return }
        let request = UUID()
        let disposable = MetaDisposable()
        self.storyTargetRequest = request
        self.storyTargetDisposable = disposable
        self.storyStatus.text = self.text("Loading")
        self.updateAccountTools()
        disposable.set((self.context.engine.peers.channelsForStories()
            |> take(1)
            |> deliverOnMainQueue).start(next: { [weak self] peers in
            guard let self, self.storyTargetRequest == request else { return }
            self.clearStoryTargetLookup()
            guard self.storyTargetSelectionIsActive() else { self.updateAccountTools(); return }
            if let peerID {
                guard peers.contains(where: { $0.id == peerID }) else {
                    self.storyStatus.text = self.text("StoryNeedsRights")
                    self.updateAccountTools()
                    return
                }
                self.presentNativeStoryTarget(peerID)
                return
            }
            guard !peers.isEmpty else {
                self.storyStatus.text = self.text("GroupNoStoryChannels")
                self.updateAccountTools()
                return
            }
            self.storyStatus.text = self.text("StoryManualHandoff")
            self.updateAccountTools()
            let alert = UIAlertController(title: self.text("StoryChannelTitle"),
                message: self.text("StoryChannelNote"), preferredStyle: .alert)
            for peer in peers.prefix(20) {
                let id = peer.id
                alert.addAction(UIAlertAction(title: peer.debugDisplayTitle, style: .default) { [weak self] _ in
                    self?.loadStoryTargets(confirming: id)
                })
            }
            alert.addAction(UIAlertAction(title: self.text("InboxCancel"), style: .cancel))
            self.present(alert, animated: true)
        }))
    }
    private func storyStore() throws -> StoryPlanStore {
        let directory = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true).appendingPathComponent("SGToolsContent-v1", isDirectory: true)
        return StoryPlanStore(directory: directory, accountID: self.accountID)
    }
    @objc private func saveStoryDraft() {
        guard self.moduleEnabled(.story), !self.mediaBusy, self.storyRequest == nil,
              let store = try? self.storyStore() else { return }
        let plan = self.currentStoryPlan(), baseline = self.reviewedStory
        self.performStudioWrite(module: .story, operation: {
            try store.saveReviewed(plan, replacing: baseline)
            return plan
        }, onSuccess: { [weak self] saved in
            guard let self else { return }
            self.reviewedStory = saved
            self.storyDeleteArmed = false
            if var snapshot = self.storySnapshot {
                if let index = snapshot.firstIndex(where: { $0.id == saved.id }) { snapshot[index] = saved }
                else { snapshot.append(saved) }
                self.storySnapshot = snapshot
                self.renderStorySnapshot()
            }
            self.storyStatus.text = self.text("StorySaved") + "\n" + self.text("StoryManualHandoff")
        })
    }
    @objc private func newStoryDraft() {
        guard self.moduleEnabled(.story), !self.mediaBusy, self.storyRequest == nil else { return }
        self.mediaSelectionID = nil
        self.reviewedStory = nil
        self.storyMediaRefs = []
        self.storyDeleteArmed = false
        self.storyCaption.text = nil
        self.storyPrivacy.selectedSegmentIndex = 0
        self.storyDuration.selectedSegmentIndex = 2
        self.storyStatus.text = self.text("StoryManualHandoff")
        self.updateAccountTools()
    }
    @objc private func attachStoryMedia() {
        guard self.moduleEnabled(.story), !self.mediaBusy, self.storyRequest == nil else { return }
        self.storyMediaRefs = self.contentMediaRefs
        self.storyStatus.text = self.text("ContentMediaCount") + ": " + String(self.storyMediaRefs.count)
        self.updateAccountTools()
    }
    @objc private func clearStoryMedia() {
        guard self.moduleEnabled(.story), !self.mediaBusy, self.storyRequest == nil else { return }
        self.storyMediaRefs = []
        self.storyStatus.text = self.text("ContentMediaCount") + ": 0"
        self.updateAccountTools()
    }
    @objc private func deleteStoryDraft() {
        guard self.moduleEnabled(.story), !self.mediaBusy, self.storyRequest == nil, let reviewed = self.reviewedStory else { return }
        if !self.storyDeleteArmed {
            self.storyDeleteArmed = true
            self.storyStatus.text = self.text("ContentDeleteReview")
            self.updateAccountTools()
            return
        }
        self.storyDeleteArmed = false
        guard let store = try? self.storyStore() else { return }
        self.performStudioWrite(module: .story, operation: {
            try store.deleteReviewed(reviewed)
        }, onSuccess: { [weak self] _ in
            guard let self else { return }
            self.newStoryDraft()
            if var snapshot = self.storySnapshot {
                snapshot.removeAll { $0.id == reviewed.id }
                self.storySnapshot = snapshot
                self.renderStorySnapshot()
            }
            self.storyStatus.text = self.text("ContentDeleted")
        })
    }
    @objc private func nextStoryPage() {
        guard self.moduleEnabled(.story), !self.mediaBusy, self.storyRequest == nil else { return }
        self.storyPage += 1
        self.renderStorySnapshot()
    }
    @objc private func previousStoryPage() {
        guard self.moduleEnabled(.story), !self.mediaBusy, self.storyRequest == nil, self.storyPage > 0 else { return }
        self.storyPage -= 1
        self.renderStorySnapshot()
    }
    @objc private func listStoryDrafts() {
        guard self.moduleEnabled(.story), !self.mediaBusy, self.storyRequest == nil else { return }
        guard let store = try? self.storyStore(), let flags = try? self.flagsStore() else {
            self.storyStatus.text = self.text("TasksUnavailable"); self.updateAccountTools(); return
        }
        let request = UUID(), gate = self.accountGate, accountID = self.accountID
        self.storyRequest = request
        self.storyStatus.text = self.text("Loading")
        self.updateAccountTools()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let result = Result {
                try gate.withLocalAccess(accountID: accountID) {
                    guard flags.isEnabled(.story) else { throw ToolsStoreError.authorizationRequired }
                    return try store.load()
                }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.storyRequest == request else { return }
                self.storyRequest = nil
                guard self.moduleEnabled(.story) else { self.storySnapshot = nil; self.clearStoryRows(); self.updateAccountTools(); return }
                switch result {
                case let .success(plans):
                    self.storySnapshot = plans
                    self.renderStorySnapshot()
                case .failure:
                    self.storySnapshot = nil
                    self.clearStoryRows()
                    self.storyStatus.text = self.text("TasksUnavailable")
                }
                self.updateAccountTools()
            }
        }
    }
    private func clearStoryRows() {
        for view in self.storyRows.arrangedSubviews { self.storyRows.removeArrangedSubview(view); view.removeFromSuperview() }
        self.storyNext.isHidden = true
        self.storyPrevious.isHidden = true
    }
    private func renderStorySnapshot() {
        self.clearStoryRows()
        guard let all = self.storySnapshot else { return }
        let privacy = ["contacts", "closeFriends", "everyone"]
        let durations = [6, 12, 24, 48]
        let plans = Array(all.reversed().filter { $0.peerID == nil && privacy.contains($0.privacy) && durations.contains($0.durationHours) })
        let pages = max(1, (plans.count + 19) / 20)
        self.storyPage = min(max(0, self.storyPage), pages - 1)
        let lower = self.storyPage * 20
        for plan in plans[lower..<min(plans.count, lower + 20)] {
            let button = UIButton(type: .system)
            button.titleLabel?.font = .preferredFont(forTextStyle: .body)
            button.titleLabel?.adjustsFontForContentSizeCategory = true
            button.titleLabel?.numberOfLines = 0
            button.contentHorizontalAlignment = .leading
            button.tintColor = self.presentationData.theme.list.itemAccentColor
            let caption = plan.caption.isEmpty ? self.text("StoryUntitled") : String(plan.caption.prefix(80))
            button.setTitle(caption + " · " + String(plan.mediaRefs.count), for: .normal)
            button.addAction(UIAction { [weak self] _ in
                guard let self, self.moduleEnabled(.story), !self.mediaBusy, self.storyRequest == nil, let privacyIndex = privacy.firstIndex(of: plan.privacy),
                      let durationIndex = durations.firstIndex(of: plan.durationHours) else { return }
                self.reviewedStory = plan
                self.storyDeleteArmed = false
                self.storyCaption.text = plan.caption
                self.storyPrivacy.selectedSegmentIndex = privacyIndex
                self.storyDuration.selectedSegmentIndex = durationIndex
                self.storyMediaRefs = plan.mediaRefs
                self.storyStatus.text = self.text("StoryManualHandoff")
                self.updateAccountTools()
            }, for: .touchUpInside)
            self.storyRows.addArrangedSubview(button)
        }
        self.storyNext.isHidden = self.storyPage + 1 >= pages
        self.storyPrevious.isHidden = self.storyPage == 0
        self.storyStatus.text = self.text("StoryList") + ": " + String(plans.count)
            + " · " + String(self.storyPage + 1) + "/" + String(pages)
            + "\n" + self.text("StoryUnsupportedCount") + ": " + String(all.count - plans.count)
        self.updateAccountTools()
    }
    private func clearStudioSnapshots() {
        self.mediaReviewRequest = nil
        self.contentRequest = nil
        self.storyRequest = nil
        self.contentSnapshot = nil
        self.storySnapshot = nil
        self.contentPage = 0
        self.storyPage = 0
        self.clearContentRows()
        self.clearStoryRows()
    }

    private func ledger() throws -> ToolsLedger {
        let directory = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true).appendingPathComponent("SGToolsLedger-v1", isDirectory: true)
        return ToolsLedger(directory: directory, accountID: self.accountID)
    }
    private func currentCampaign(customers: [CRMCustomer]) -> Campaign? {
        let purpose = (self.campaignPurpose.text ?? "").trimmingCharacters(in: .whitespaces)
        let template = (self.campaignTemplate.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard self.moduleEnabled(.campaign), !purpose.isEmpty, !template.isEmpty else { return nil }
        return Campaign(accountID: self.accountID, name: purpose, purpose: purpose,
                        template: template, customerIDs: customers.map(\.id))
    }
    @objc private func previewCampaign() {
        do {
            let customers = try self.crmStore().customers()
            guard let campaign = self.currentCampaign(customers: customers) else {
                self.campaignStatus.text = self.text("CampaignInvalid")
                self.updateAccountTools()
                return
            }
            let eligibility = campaign.eligibility(customers: customers)
            self.campaignPreviewConfirmed = true
            self.campaignPreviewFingerprint = campaign.purpose + "|" + campaign.template + "|" + eligibility.eligible.map { $0.id.uuidString }.sorted().joined(separator: ",")
            self.campaignStatus.text = self.text("CampaignEligible") + ": " + String(eligibility.eligible.count)
                + " · " + self.text("CampaignSkipped") + ": " + String(eligibility.skippedNoConsent + eligibility.skippedMissing + eligibility.skippedNoPeer)
        } catch { self.campaignStatus.text = self.text("TasksUnavailable") }
        self.updateAccountTools()
    }
    @objc private func stopCampaign() {
        self.campaignWorker.cancelRequested = true
        self.campaignStatus.text = self.text("CampaignStopping")
        self.updateAccountTools()
    }
    @objc private func runCampaign() {
        guard !self.campaignRunning else { return }
        do {
            let customers = try self.crmStore().customers()
            guard let campaign = self.currentCampaign(customers: customers) else {
                self.campaignStatus.text = self.text("CampaignInvalid")
                self.updateAccountTools()
                return
            }
            let eligibility = campaign.eligibility(customers: customers)
            guard !eligibility.eligible.isEmpty else {
                self.campaignStatus.text = self.text("CampaignNoneEligible")
                self.updateAccountTools()
                return
            }
            let job = try campaign.makeJob(customers: customers)
            let ledger = try self.ledger()
            try ledger.insert(job)
            let fingerprint = campaign.purpose + "|" + campaign.template + "|" + eligibility.eligible.map { $0.id.uuidString }.sorted().joined(separator: ",")
            guard self.campaignPreviewFingerprint == fingerprint else {
                self.campaignStatus.text = self.text("CampaignPreview")
                self.updateAccountTools()
                return
            }
            let policy = AuthorizationPolicy(flags: self.flags, module: .campaign, accountID: self.accountID,
                                             isPrimaryAccount: self.primaryID == self.accountID,
                                             previewConfirmed: self.campaignPreviewConfirmed,
                                             consentGranted: !eligibility.eligible.isEmpty,
                                             restricted: false)
            let authorization = policy.authorization(kind: .campaign)
            _ = try ledger.startJob(id: job.id, authorization: authorization)
            self.campaignWorker = CampaignWorker()
            self.campaignRunning = true
            self.campaignStatus.text = self.text("CampaignRunning") + ": " + String(eligibility.eligible.count)
            self.updateAccountTools()
            self.sendNextCampaignItem(jobID: job.id, campaign: campaign, customers: eligibility.eligible)
        } catch {
            self.campaignStatus.text = self.text("CampaignFailed")
            self.updateAccountTools()
        }
    }
    private func sendNextCampaignItem(jobID: UUID, campaign: Campaign, customers: [CRMCustomer]) {
        guard self.toolsActive, self.moduleEnabled(.campaign) else {
            self.campaignRunning = false
            return
        }
        do {
            let ledger = try self.ledger()
            guard let job = try ledger.jobs().first(where: { $0.id == jobID }) else { self.campaignRunning = false; return }
            let (item, stop) = self.campaignWorker.nextItem(job: job)
            guard let item else {
                self.campaignRunning = false
                if stop == .completed { _ = try ledger.finalizeJob(id: jobID) }
                if stop == .cancelled {
                    if job.state == .running || job.state == .paused { try ledger.cancelJob(id: jobID) }
                    try ledger.confirmCancelJob(id: jobID)
                }
                let final = try ledger.jobs().first(where: { $0.id == jobID })?.state ?? job.state
                self.campaignStatus.text = self.text(final == .succeeded ? "CampaignDone" : final == .unknown ? "CampaignUncertain" : final == .failed ? "CampaignFailed" : "CampaignStopped")
                self.updateAccountTools()
                return
            }
            let customerID = item.targetRef.replacingOccurrences(of: "customer:", with: "")
            guard let customer = customers.first(where: { $0.id.uuidString == customerID }),
                  let peerID = customer.peerID else {
                _ = try ledger.updateItem(jobID: jobID, itemID: item.id, state: .failed, error: "missing-peer")
                self.sendNextCampaignItem(jobID: jobID, campaign: campaign, customers: customers)
                return
            }
            // Recheck consent at execution time.
            let fresh = try self.crmStore().customers().first { $0.id == customer.id }
            guard fresh?.consent[campaign.purpose]?.isGranted(at: Date()) == true else {
                _ = try ledger.updateItem(jobID: jobID, itemID: item.id, state: .failed, error: "consent-revoked")
                self.sendNextCampaignItem(jobID: jobID, campaign: campaign, customers: customers)
                return
            }
            _ = try ledger.updateItem(jobID: jobID, itemID: item.id, state: .running)
            let text = campaign.rendered(for: customer)
            let account = self.context.account
            self.campaignDisposable?.dispose()
            self.campaignDisposable = (enqueueMessages(account: account, peerId: EnginePeer.Id(peerID), messages: [EnqueueMessage.message(text: text, attributes: [], inlineStickers: [:], mediaReference: nil, threadId: nil, replyToMessageId: nil, replyToStoryId: nil, localGroupingKey: nil, correlationId: nil, bubbleUpEmojiOrStickersets: [])])
                |> deliverOnMainQueue).start(completed: { [weak self] in
                guard let self, self.accountGate.allows(accountID: self.accountID) else { return }
                // Enqueue is local only: item becomes unknown pending server
                // confirmation, never reported as sent.
                do {
                    try self.ledger().recordSendOutcome(jobID: jobID, itemID: item.id, outcome: .enqueuedLocally)
                    guard self.moduleEnabled(.campaign) else { self.campaignRunning = false; return }
                    self.sendNextCampaignItem(jobID: jobID, campaign: campaign, customers: customers)
                } catch {
                    self.campaignRunning = false
                    self.campaignStatus.text = self.text("TasksUnavailable")
                    self.updateAccountTools()
                }
            })
        } catch {
            self.campaignRunning = false
            self.campaignStatus.text = self.text("CampaignFailed")
            self.updateAccountTools()
        }
    }
    @objc private func pauseLatestTask() { self.actOnLatestTask(pause: true) }
    @objc private func cancelLatestTask() { self.actOnLatestTask(pause: false) }
    private func actOnLatestTask(pause: Bool) {
        guard self.moduleEnabled(.task), self.taskReviewRequest == nil,
              let job = self.selectedTask, job.accountID == self.accountID else { return }
        let alert = UIAlertController(title: self.text("TaskReviewedStop"), message: self.taskTitle(job) + "\n" + self.text("TaskLocalStopNote"), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: self.text("InboxCancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: self.text(pause ? "TaskPause" : "TaskCancel"), style: pause ? .default : .destructive) { [weak self] _ in
            guard let self, self.moduleEnabled(.task), self.taskReviewRequest == nil,
                  self.selectedTask?.id == job.id, self.selectedTask?.revision == job.revision,
                  let ledger = try? self.ledger(), let flags = try? self.flagsStore() else { return }
            let request = UUID()
            let gate = self.accountGate
            let accountID = self.accountID
            self.taskReviewRequest = request
            self.updateTaskControls()
            DispatchQueue.global(qos: .utility).async { [weak self] in
                let result = Result {
                    try gate.withLocalAccess(accountID: accountID) {
                        guard flags.isEnabled(.task) else { throw ToolsStoreError.authorizationRequired }
                        return try ledger.stopReviewedJob(id: job.id, revision: job.revision, pause: pause)
                    }
                }
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.taskReviewRequest == request else { return }
                    self.taskReviewRequest = nil
                    guard self.moduleEnabled(.task) else { self.clearTaskReview(); return }
                    self.selectedTask = nil
                    switch result {
                    case .success: self.refreshTaskCenter(notice: self.text("TaskStopRequested"))
                    case .failure: self.refreshTaskCenter(notice: self.text("TaskChanged"))
                    }
                }
            }
        })
        self.present(alert, animated: true)
    }
    @objc private func retryLatestFailedTask() {
        // A local failure is not proof that the server did not accept it.
        // No requeue until an authorized native reconciliation path exists.
        self.taskStatus.text = self.text("TaskRetryUnavailable")
        self.updateAccountTools()
    }
    @objc private func exportAnalytics() {
        guard self.moduleEnabled(.analytics), self.analyticsRequest == nil,
              let ledger = try? self.ledger(), let flags = try? self.flagsStore() else { return }
        let request = UUID()
        let accountID = self.accountID
        let gate = self.accountGate
        self.analyticsRequest = request
        self.analyticsStatus.text = self.text("Loading")
        self.taskExport.isEnabled = false
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let result = Result {
                try gate.withLocalAccess(accountID: accountID) {
                    guard flags.isEnabled(.analytics) else { throw ToolsStoreError.authorizationRequired }
                    let csv = AnalyticsSummary.from(jobs: try ledger.jobs()).csv()
                    return try PrivateExportFile.create(Data(csv.utf8), fileExtension: "csv")
                }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.analyticsRequest == request,
                      self.moduleEnabled(.analytics), let selected = self.selectedModule,
                      self.screens.indices.contains(selected), self.screens[selected].module == .analytics else {
                    if case let .success(url) = result { try? PrivateExportFile.remove(url) }
                    if let self, self.analyticsRequest == request { self.analyticsRequest = nil; self.analyticsStatus.text = nil }
                    return
                }
                self.analyticsRequest = nil
                self.taskExport.isEnabled = true
                switch result {
                case let .success(url):
                    self.analyticsStatus.text = nil
                    let share = UIActivityViewController(activityItems: [url], applicationActivities: nil)
                    share.completionWithItemsHandler = { _, _, _, _ in try? PrivateExportFile.remove(url) }
                    self.presentNativeShare(share)
                case .failure:
                    self.analyticsStatus.text = self.text("TasksUnavailable")
                }
            }
        }
    }

    private func botKeychainToken() -> String? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: "sg-business-bot",
                                    kSecAttrAccount as String: String(self.accountID),
                                    kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
    private func storeBotKeychainToken(_ token: String?) -> Bool {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                   kSecAttrService as String: "sg-business-bot",
                                   kSecAttrAccount as String: String(self.accountID)]
        guard let token, !token.isEmpty else {
            let status = SecItemDelete(base as CFDictionary)
            return status == errSecSuccess || status == errSecItemNotFound
        }
        let values: [String: Any] = [kSecValueData as String: Data(token.utf8),
                                     kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        let status = SecItemUpdate(base as CFDictionary, values as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }
        var add = base
        for (key, value) in values { add[key] = value }
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    private func botRequest(method: BotAPIMethod, parameters: [String: Any] = [:], completion: @escaping (Data?) -> Void) {
        guard self.moduleEnabled(.bot), self.botTask == nil else { return }
        var token = (self.botToken.text ?? "").trimmingCharacters(in: .whitespaces)
        if token.isEmpty { token = self.botKeychainToken() ?? "" }
        guard let spec = try? BotAPI.build(token: token, method: method, parameters: parameters) else {
            self.botStatus.text = self.text("BotInvalid")
            self.updateAccountTools()
            return
        }
        let reviewedToken = token
        var request = URLRequest(url: spec.url, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.httpBody = spec.body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let requestID = UUID()
        self.botRequestID = requestID
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        self.botStatus.text = self.text("Loading")
        let delegate = SGBoundedAPIResponse(maximumBytes: 1024 * 1024) { [weak self] data in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.botRequestID == requestID else { return }
                self.botRequestID = nil
                self.botTask = nil
                self.botSession = nil
                guard self.moduleEnabled(.bot) else { return }
                guard let data, BotAPI.parseOk(data) else {
                    // Never display a transport error or URL containing credentials.
                    self.botStatus.text = self.text("BotFailed")
                    self.updateAccountTools()
                    return
                }
                // A rejected token must never overwrite an existing valid credential.
                // Delete-webhook completion handles local removal separately.
                if method != .deleteWebhook {
                    guard self.storeBotKeychainToken(reviewedToken) else {
                        self.botStatus.text = self.text("BotStorageFailed")
                        self.updateAccountTools()
                        return
                    }
                    self.botToken.text = nil
                }
                completion(data)
            }
        }
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        self.botSession = session
        self.botTask = session.dataTask(with: request)
        self.updateAccountTools()
        self.botTask?.resume()
    }
    @objc private func checkBot() {
        self.botRequest(method: .getMe) { [weak self] data in
            guard let self else { return }
            if let data, let info = try? BotAPI.parseGetMe(data) {
                self.botStatus.text = "@" + info.username + " · " + self.text(info.canJoinGroups ? "BotCanJoin" : "BotCannotJoin")
            } else {
                self.botStatus.text = self.text("BotFailed")
            }
            self.updateAccountTools()
        }
    }
    @objc private func setBotWebhook() {
        let url = (self.botWebhook.text ?? "").trimmingCharacters(in: .whitespaces)
        let secret = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        guard let parameters = try? BotAPI.setWebhookParameters(url: url, secretToken: secret) else {
            self.botStatus.text = self.text("BotWebhookInvalid")
            self.updateAccountTools()
            return
        }
        self.botRequest(method: .setWebhook, parameters: parameters) { [weak self] data in
            guard let self else { return }
            self.botStatus.text = data.map(BotAPI.parseOk) == true
                ? self.text("BotWebhookSet") + " Secret: " + secret
                : self.text("BotFailed")
            self.updateAccountTools()
        }
    }
    @objc private func detachBot() {
        guard self.moduleEnabled(.bot), self.botTask == nil else { return }
        let entered = (self.botToken.text ?? "").trimmingCharacters(in: .whitespaces)
        if let stored = self.botKeychainToken(), !entered.isEmpty, entered != stored {
            self.botStatus.text = self.text("BotInvalid")
            self.updateAccountTools()
            return
        }
        self.botRequest(method: .deleteWebhook) { [weak self] data in
            guard let self else { return }
            if data.map(BotAPI.parseOk) == true {
                self.botToken.text = nil
                self.botStatus.text = self.text(self.storeBotKeychainToken(nil) ? "BotDetached" : "BotStorageFailed")
            } else {
                self.botStatus.text = self.text("BotFailed")
            }
            self.updateAccountTools()
        }
    }
    private func takeoverStore() throws -> TakeoverStore {
        let directory = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true).appendingPathComponent("SGToolsAutomation-v1", isDirectory: true)
        return TakeoverStore(directory: directory, accountID: self.accountID)
    }
    private func automationStore() throws -> AutomationStore {
        let directory = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true).appendingPathComponent("SGToolsAutomation-v1", isDirectory: true)
        return AutomationStore(directory: directory, accountID: self.accountID)
    }
    /// Only an explicitly selected, already linked CRM customer with reply consent.
    private func scopedReplyPeer() throws -> Int64 {
        let input = (self.rulePeer.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else { throw CRMError.invalid }
        let username = input.trimmingCharacters(in: CharacterSet(charactersIn: "@")).lowercased()
        let matches = try self.crmStore().customers().filter { customer in
            guard let peer = customer.peerID,
                  customer.consent["reply"]?.isGranted(at: Date()) == true else { return false }
            if let id = Int64(input) { return peer == id }
            return !username.isEmpty && customer.username.trimmingCharacters(in: CharacterSet(charactersIn: "@")).lowercased() == username
        }
        guard matches.count == 1, let peer = matches.first?.peerID else { throw CRMError.invalid }
        return peer
    }
    /// Keep Telegram's own Business feature eligibility and server-side
    /// configuration in the official screen. Do not mirror or enable rules.
    @objc private func openNativeBusinessSettings() {
        guard self.moduleEnabled(.automation),
              let index = self.selectedModule, self.screens.indices.contains(index),
              self.screens[index].module == .automation else { return }
        let alert = UIAlertController(title: self.text("AutomationNativeBusiness"),
            message: self.text("AutomationNativeBusinessNote"), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: self.text("InboxCancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: self.text("AutomationNativeOpen"), style: .default) { [weak self] _ in
            guard let self, self.moduleEnabled(.automation),
                  self.selectedModule == index else { return }
            self.push(self.context.sharedContext.makeBusinessSetupScreen(context: self.context))
        })
        self.present(alert, animated: true)
    }

    @objc private func createKeywordRule() {
        guard self.moduleEnabled(.automation) else { self.automationStatus.text = self.text("ModuleOff"); self.updateAccountTools(); return }
        let keyword = (self.ruleKeyword.text ?? "").trimmingCharacters(in: .whitespaces)
        let reply = (self.ruleReply.text ?? "").trimmingCharacters(in: .whitespaces)
        guard !keyword.isEmpty, !reply.isEmpty else { self.automationStatus.text = self.text("RuleInvalid"); self.updateAccountTools(); return }
        do {
            var rule = AutomationRule(accountID: self.accountID, name: keyword, trigger: .keyword)
            rule.keywords = [keyword]
            rule.replyText = reply
            rule.enabled = true
            rule.allowAllPrivateChats = false
            rule.peerScope = [try self.scopedReplyPeer()]
            try self.automationStore().saveRule(rule)
            self.automationStatus.text = self.text("RuleCreated")
        } catch { self.automationStatus.text = self.text("RuleScopeRequired") }
        self.updateAccountTools()
    }
    // Explicit local takeover. NotificationMessages does not prove a
    // manually sent message; never infer takeover from a scheduled send.
    @objc private func pauseSelectedPeer() { self.setSelectedPeerTakeover(true) }
    @objc private func resumeSelectedPeer() { self.setSelectedPeerTakeover(false) }
    private func setSelectedPeerTakeover(_ paused: Bool) {
        guard self.moduleEnabled(.automation) else { return }
        do {
            let input = (self.rulePeer.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !input.isEmpty else { throw CRMError.invalid }
            let username = input.trimmingCharacters(in: CharacterSet(charactersIn: "@")).lowercased()
            let matches = try self.crmStore().customers().filter { customer in
                guard let peer = customer.peerID else { return false }
                if let id = Int64(input) { return peer == id }
                return !username.isEmpty && customer.username.trimmingCharacters(in: CharacterSet(charactersIn: "@")).lowercased() == username
            }
            guard matches.count == 1, let peer = matches.first?.peerID else { throw CRMError.invalid }
            if !paused {
                guard matches[0].consent["reply"]?.isGranted(at: Date()) == true else { throw CRMError.invalid }
            }
            try self.takeoverStore().set(peer, takenOver: paused)
            if paused { self.automationEngine.manualTakeoverPeers.insert(peer) }
            else { self.automationEngine.manualTakeoverPeers.remove(peer) }
            self.automationStatus.text = self.text(paused ? "TakeoverPaused" : "TakeoverResumed")
        } catch { self.automationStatus.text = self.text("RuleScopeRequired") }
        self.updateAccountTools()
    }

    private func clearRuleReview() {
        self.ruleReviewRequest = nil
        self.reviewedRule = nil
        self.reviewedRules.removeAll()
        self.ruleSelection.menu = nil
        self.ruleActivity.text = nil
        self.ruleActivity.isHidden = true
    }

    private func ruleReviewTitle(_ rule: AutomationRule) -> String {
        rule.name + " · " + self.text(rule.enabled ? "RuleEnabledState" : "RuleDisabledState")
            + " · " + String(rule.id.uuidString.prefix(8))
    }

    private func updateRuleReviewControls() {
        let enabled = self.moduleEnabled(.automation) && self.ruleReviewRequest == nil
        let theme = self.presentationData.theme
        self.ruleSelection.setTitle(self.reviewedRule.map { self.ruleReviewTitle($0) } ?? self.text("RuleSelect"), for: .normal)
        self.ruleSelection.tintColor = theme.list.itemAccentColor
        self.ruleSelection.isEnabled = enabled && !self.reviewedRules.isEmpty
        self.ruleDisable.setTitle(self.text("RuleDisable"), for: .normal)
        self.ruleDisable.tintColor = theme.list.itemAccentColor
        self.ruleDisable.isEnabled = enabled && self.reviewedRule?.enabled == true
        self.ruleEdit.setTitle(self.text("RuleEditSelected"), for: .normal)
        self.ruleEdit.tintColor = theme.list.itemAccentColor
        self.ruleEdit.isEnabled = enabled && self.reviewedRule.map { Self.canEditRule($0) } == true
        self.ruleDelete.setTitle(self.text("RuleDeleteSelected"), for: .normal)
        self.ruleDelete.isEnabled = enabled && self.reviewedRule != nil
        self.ruleActivity.font = .preferredFont(forTextStyle: .footnote)
        self.ruleActivity.adjustsFontForContentSizeCategory = true
        self.ruleActivity.numberOfLines = 0
        self.ruleActivity.textColor = theme.list.itemSecondaryTextColor
        self.ruleActivity.isHidden = self.ruleActivity.text == nil
    }

    @objc private func listRules() { self.loadRuleReview(notice: nil) }

    private func loadRuleReview(notice: String?) {
        guard self.moduleEnabled(.automation), self.ruleReviewRequest == nil else { return }
        guard let store = try? self.automationStore(), let flags = try? self.flagsStore() else {
            self.automationStatus.text = self.text("RuleChanged"); self.updateAccountTools(); return
        }
        let request = UUID(), gate = self.accountGate, accountID = self.accountID
        self.ruleReviewRequest = request
        self.reviewedRule = nil
        self.reviewedRules.removeAll()
        self.ruleSelection.menu = nil
        self.ruleActivity.text = nil
        self.automationStatus.text = self.text("Loading")
        self.updateAccountTools()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let result = Result {
                try gate.withLocalAccess(accountID: accountID) {
                    guard flags.isEnabled(.automation) else { throw CRMError.invalid }
                    let snapshot = try store.reviewSnapshot()
                    let rules = snapshot.rules.sorted {
                        let order = $0.name.localizedStandardCompare($1.name)
                        return order == .orderedSame ? $0.id.uuidString < $1.id.uuidString : order == .orderedAscending
                    }
                    return (rules, snapshot.recent, snapshot.total)
                }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.ruleReviewRequest == request else { return }
                self.ruleReviewRequest = nil
                guard self.moduleEnabled(.automation) else { self.clearRuleReview(); self.updateAccountTools(); return }
                switch result {
                case let .success((rules, recent, total)):
                    self.reviewedRules = rules
                    self.renderRuleActivity(recent, total: total, rules: rules)
                    self.ruleSelection.menu = UIMenu(children: rules.map { rule in
                        UIAction(title: self.ruleReviewTitle(rule)) { [weak self] _ in
                            guard let self, self.moduleEnabled(.automation), self.ruleReviewRequest == nil else { return }
                            self.reviewedRule = rule
                            self.updateRuleReviewControls()
                        }
                    })
                    self.automationStatus.text = notice ?? (rules.isEmpty ? self.text("RuleNone") : self.text("RuleList") + ": " + String(rules.count))
                case .failure:
                    self.automationStatus.text = self.text("RuleChanged")
                }
                self.updateAccountTools()
            }
        }
    }

    private func renderRuleActivity(_ entries: [AutomationLogEntry], total: Int, rules: [AutomationRule]) {
        let names = rules.reduce(into: [UUID: String]()) { $0[$1.id] = $1.name }
        var lines = [self.text("RuleActivity") + " (" + String(entries.count) + "/" + String(total) + ")",
                     self.text("RuleActivityScope")]
        if entries.isEmpty { lines.append(self.text("RuleActivityNone")) }
        for entry in entries {
            let date = DateFormatter.localizedString(from: entry.date, dateStyle: .short, timeStyle: .short)
            let name = names[entry.ruleID] ?? String(entry.ruleID.uuidString.prefix(8))
            let outcome = self.text(entry.outcome == "claimed" ? "RuleActivityClaimed" : "RuleActivityOther")
            lines.append(date + " · " + name + "\n" + outcome)
        }
        self.ruleActivity.text = lines.joined(separator: "\n\n")
    }

    private static func canEditRule(_ rule: AutomationRule) -> Bool {
        rule.trigger == .keyword && rule.replyMode == .scripted && rule.peerScope.count == 1
            && rule.keywords.count == 1 && !rule.allowAllPrivateChats
    }

    @objc private func editSelectedRule() {
        guard self.moduleEnabled(.automation), self.ruleReviewRequest == nil,
              let reviewed = self.reviewedRule, Self.canEditRule(reviewed),
              reviewed.accountID == self.accountID else { return }
        let alert = UIAlertController(title: self.text("RuleEditSelected"), message: self.text("RuleEditNote"), preferredStyle: .alert)
        alert.addTextField { field in
            field.placeholder = self.text("RuleKeyword")
            field.text = reviewed.keywords.first
        }
        alert.addTextField { field in
            field.placeholder = self.text("RuleReply")
            field.text = reviewed.replyText
        }
        alert.addAction(UIAlertAction(title: self.text("InboxCancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: self.text("RuleEditSave"), style: .default) { [weak self, weak alert] _ in
            guard let self, self.moduleEnabled(.automation), self.ruleReviewRequest == nil,
                  self.reviewedRule == reviewed, let peer = reviewed.peerScope.first,
                  let fields = alert?.textFields, fields.count == 2,
                  let keyword = fields[0].text, let reply = fields[1].text,
                  let store = try? self.automationStore(), let crm = try? self.crmStore(),
                  let flags = try? self.flagsStore() else { return }
            let request = UUID(), accountID = self.accountID, gate = self.accountGate
            self.ruleReviewRequest = request
            self.automationStatus.text = self.text("Loading")
            self.updateAccountTools()
            DispatchQueue.global(qos: .utility).async { [weak self] in
                let result = Result {
                    try gate.withLocalAccess(accountID: accountID) {
                        guard flags.isEnabled(.automation) else { throw CRMError.invalid }
                        let matches = try crm.customers().filter { $0.peerID == peer }
                        guard matches.count == 1, matches[0].consent["reply"]?.isGranted(at: Date()) == true else { throw CRMError.invalid }
                        try store.editReviewedKeywordRule(reviewed, keyword: keyword, reply: reply)
                    }
                }
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.ruleReviewRequest == request else { return }
                    self.ruleReviewRequest = nil
                    guard self.moduleEnabled(.automation) else { self.clearRuleReview(); self.updateAccountTools(); return }
                    switch result {
                    case .success: self.loadRuleReview(notice: self.text("RuleEditDone"))
                    case .failure: self.loadRuleReview(notice: self.text("RuleChanged"))
                    }
                }
            }
        })
        self.present(alert, animated: true)
    }

    @objc private func deleteSelectedRule() { self.confirmRuleStop(delete: true) }
    @objc private func disableSelectedRule() { self.confirmRuleStop(delete: false) }
    private func confirmRuleStop(delete: Bool) {
        guard self.moduleEnabled(.automation), self.ruleReviewRequest == nil,
              let reviewed = self.reviewedRule, reviewed.accountID == self.accountID else { return }
        let title = self.text(delete ? "RuleDeleteSelected" : "RuleDisable")
        let alert = UIAlertController(title: title,
            message: self.ruleReviewTitle(reviewed) + "\n" + self.text("RuleStopReview"), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: self.text("InboxCancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: title, style: delete ? .destructive : .default) { [weak self] _ in
            guard let self, self.moduleEnabled(.automation), self.ruleReviewRequest == nil,
                  self.reviewedRule == reviewed,
                  let store = try? self.automationStore(), let flags = try? self.flagsStore() else { return }
            let request = UUID(), gate = self.accountGate, accountID = self.accountID
            self.ruleReviewRequest = request
            self.automationStatus.text = self.text("Loading")
            self.updateAccountTools()
            DispatchQueue.global(qos: .utility).async { [weak self] in
                let result = Result {
                    try gate.withLocalAccess(accountID: accountID) {
                        guard flags.isEnabled(.automation) else { throw CRMError.invalid }
                        try store.stopReviewedRule(reviewed, delete: delete)
                    }
                }
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.ruleReviewRequest == request else { return }
                    self.ruleReviewRequest = nil
                    guard self.moduleEnabled(.automation) else { self.clearRuleReview(); self.updateAccountTools(); return }
                    switch result {
                    case .success: self.loadRuleReview(notice: self.text(delete ? "RuleDeleted" : "RuleDisabled"))
                    case .failure: self.loadRuleReview(notice: self.text("RuleChanged"))
                    }
                }
            }
        })
        self.present(alert, animated: true)
    }
    @objc private func testKeywordRule() {
        guard self.moduleEnabled(.automation) else { self.automationStatus.text = self.text("ModuleOff"); self.updateAccountTools(); return }
        do {
            let rules = try self.automationStore().rules().filter { $0.enabled && $0.trigger == .keyword }
            var engine = AutomationEngine()
            let event = IncomingEvent(accountID: self.accountID, peerID: try self.scopedReplyPeer(), messageID: Int64(Date().timeIntervalSince1970),
                                      text: self.ruleKeyword.text ?? "")
            var outcomes: [String] = []
            for rule in rules {
                switch engine.evaluate(rule: rule, event: event) {
                case .reply(let text): outcomes.append(text)
                case .skip(let reason): outcomes.append("skip:" + reason.rawValue)
                case .aiDraftNeeded: outcomes.append("ai-draft")
                case .tag(let tag): outcomes.append("tag:" + tag)
                }
                // Preview is not an actual delivery; never persist sample reply text as an event.
            }
            self.automationStatus.text = outcomes.isEmpty ? self.text("RuleNoneEnabled") : outcomes.joined(separator: "\n")
        } catch { self.automationStatus.text = self.text("TasksUnavailable") }
        self.updateAccountTools()
    }

    /// UIKit share sheets use the native presentation overload, not Display.ViewController.
    private func presentNativeShare(_ share: UIActivityViewController) {
        if let popover = share.popoverPresentationController {
            popover.sourceView = self.view
            popover.sourceRect = CGRect(x: self.view.bounds.midX, y: self.view.bounds.midY, width: 1, height: 1)
            popover.permittedArrowDirections = []
        }
        self.present(share, animated: true)
    }

    private func clearBackupPreview() {
        self.backupPreviewRequest = nil
        self.backupPreviewEntries = nil
        self.backupPreviewStatusKey = nil
    }

    private func accountWorkspaceIsActive() -> Bool {
        guard let index = self.selectedModule, self.screens.indices.contains(index),
              self.screens[index].module == .account else { return false }
        return self.moduleEnabled(.account)
    }

    @objc private func previewBackup() {
        guard self.accountWorkspaceIsActive(), self.backupPreviewRequest == nil else { return }
        let picker = legacyICloudFilePicker(theme: self.presentationData.theme, documentTypes: ["public.zip-archive"], completion: { [weak self] urls in
            guard let self, self.accountWorkspaceIsActive(), self.backupPreviewRequest == nil, let url = urls.first else { return }
            let request = UUID()
            self.backupPreviewRequest = request
            self.backupPreviewEntries = nil
            self.backupPreviewStatusKey = "Loading"
            self.updateAccountTools()
            DispatchQueue.global(qos: .utility).async { [weak self] in
                var entries: [String]?
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                if let handle = try? FileHandle(forReadingFrom: url) {
                    defer { try? handle.close() }
                    if let data = try? handle.read(upToCount: CRMCSV.maximumBytes + 1),
                       data.count <= CRMCSV.maximumBytes,
                       let preview = try? BackupPreview.preview(zip: data) {
                        entries = preview.entries.prefix(20).map { String($0.prefix(256)) }
                    }
                }
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.backupPreviewRequest == request else { return }
                    self.backupPreviewRequest = nil
                    guard self.accountWorkspaceIsActive() else { self.clearBackupPreview(); self.updateAccountTools(); return }
                    self.backupPreviewEntries = entries
                    self.backupPreviewStatusKey = entries == nil ? "BackupPreviewFailed" : "BackupPreviewOnly"
                    self.updateAccountTools()
                }
            }
        })
        self.present(picker, in: .window(.root))
    }
    @objc private func saveQuickReply() {
        guard self.moduleEnabled(.inbox), self.inboxRequestID == nil else { return }
        let title = (self.quickReplyTitle.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let body = (self.quickReplyText.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, !body.isEmpty else {
            self.setInboxStatus(self.text("RuleInvalid")); return
        }
        let reviewed = self.reviewedQuickReply
        let reply = QuickReply(id: reviewed?.id ?? UUID(), title: title, text: body)
        self.runInboxOperation(successKey: "QuickReplySaved") { store, _ in
            try store.saveReviewedQuickReply(reply, reviewed: reviewed)
        }
    }

    @objc private func deleteSelectedQuickReply() {
        guard self.moduleEnabled(.inbox), self.inboxRequestID == nil,
              let reviewed = self.reviewedQuickReply else { return }
        let alert = UIAlertController(title: self.text("InboxDeleteReply"), message: reviewed.title + "\n" + self.text("InboxDeleteReplyConfirm"), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: self.text("InboxCancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: self.text("InboxDeleteReply"), style: .destructive) { [weak self] _ in
            guard let self, self.reviewedQuickReply == reviewed else { return }
            self.runInboxOperation(successKey: "InboxReplyDeleted") { store, _ in
                try store.deleteReviewedQuickReply(reviewed)
            }
        })
        self.present(alert, animated: true)
    }

    @objc private func copyQuickReply() {
        guard self.moduleEnabled(.inbox), self.inboxRequestID == nil,
              let value = self.quickReplyText.text, !value.isEmpty else { return }
        // Explicit user action only; never enqueue a message from this control.
        UIPasteboard.general.setItems([["public.utf8-plain-text": value]], options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(300)])
        self.setInboxStatus(self.text("InboxQuickReplyCopied"))
    }

    /// Native account-owned notification subscription. Local Inbox metadata
    /// may be collected when explicitly enabled, before the Tools UI opens.
    /// Automated reply eligibility is unchanged and still requires opening it.
    func startAutomationCoordinator() {
        guard self.moduleEnabled(.inbox) || (self.hasOpenedWorkspace && self.moduleEnabled(.automation)) else {
            self.automationDisposable?.dispose()
            self.automationDisposable = nil
            return
        }
        guard self.automationDisposable == nil else { return }
        self.automationDisposable = (self.context.account.stateManager.notificationMessages
            |> deliverOnMainQueue).start(next: { [weak self] messageList in
            guard let self else { return }
            let inboxEnabled = self.moduleEnabled(.inbox)
            let automationEnabled = self.hasOpenedWorkspace && self.moduleEnabled(.automation)
            guard inboxEnabled || automationEnabled else { return }
            var inboxEvents: [InboxStore.InboundEvent] = []
            for (messages, _, _, _) in messageList {
                for message in messages {
                    let engineMessage = EngineMessage(message)
                    guard engineMessage.flags.contains(.Incoming) else { continue }
                    if inboxEnabled {
                        inboxEvents.append(InboxStore.InboundEvent(peerID: engineMessage.id.peerId.toInt64(),
                            messageID: Int64(engineMessage.id.id),
                            date: Date(timeIntervalSince1970: TimeInterval(engineMessage.timestamp))))
                    }
                    if automationEnabled { self.handleIncomingMessage(engineMessage) }
                }
            }
            self.persistInboxEvents(inboxEvents)
        })
    }
    private func persistInboxEvents(_ events: [InboxStore.InboundEvent]) {
        guard !events.isEmpty, self.moduleEnabled(.inbox),
              let inbox = try? self.inboxStore(), let flags = try? self.flagsStore() else { return }
        let accountID = self.accountID
        let gate = self.accountGate
        self.inboxEventQueue.async { [weak self] in
            do {
                // Release the local account gate between bounded transactions.
                // Logout does not wait for an entire notification backlog.
                for start in stride(from: 0, to: events.count, by: 256) {
                    let admitted = try gate.withLocalAccess(accountID: accountID) {
                        guard flags.isEnabled(.inbox) else { return false }
                        _ = try inbox.recordInboundBatch(Array(events[start..<min(start + 256, events.count)]))
                        return true
                    }
                    if !admitted { return }
                }
            } catch {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.moduleEnabled(.inbox),
                          let selected = self.selectedModule,
                          self.screens.indices.contains(selected),
                          self.screens[selected].module == .inbox else { return }
                    self.setInboxStatus(self.text("InboxRefreshError"))
                }
            }
        }
    }

    private func handleIncomingMessage(_ message: EngineMessage) {
        let peerID = message.id.peerId.toInt64()
        guard message.flags.contains(.Incoming) else { return }
        let messageID = Int64(message.id.id)
        // Restrict automatic actions to explicitly scoped, consented private
        // human text messages while the app is active. Unsupported triggers
        // and AI modes remain disabled until their real context is available.
        guard self.hasOpenedWorkspace, self.moduleEnabled(.automation), self.accountGate.allows(accountID: self.accountID),
              UIApplication.shared.applicationState == .active,
              message.id.peerId.namespace == Namespaces.Peer.CloudUser,
              case let .user(author)? = message.author, author.botInfo == nil,
              author.id == message.id.peerId,
              !message.text.isEmpty, message.media.isEmpty,
              let customer = try? self.crmStore().customers().first(where: { $0.peerID == peerID }),
              customer.consent["reply"]?.isGranted(at: Date()) == true,
              let store = try? self.automationStore(),
              let rules = try? store.rules() else { return }
        guard let taken = try? self.takeoverStore().peers(), !taken.contains(peerID) else { return }
        let eventDate = Date(timeIntervalSince1970: TimeInterval(message.timestamp))
        let event = IncomingEvent(accountID: self.accountID, peerID: peerID, messageID: messageID,
                                  text: message.text, date: eventDate)
        let scoped = rules.filter {
            $0.enabled && $0.trigger == .keyword && $0.replyMode == .scripted
                && $0.peerScope.contains(peerID)
        }.sorted {
            $0.priority == $1.priority ? $0.id.uuidString < $1.id.uuidString : $0.priority > $1.priority
        }
        for rule in scoped {
            guard case .reply(let text) = self.automationEngine.evaluate(rule: rule, event: event) else { continue }
            guard self.moduleEnabled(.automation),
                  (try? store.claimReviewedDelivery(rule, peerID: peerID, namespace: Int64(message.id.namespace),
                                            messageID: messageID, eventDate: eventDate)) == true else { return }
            // Claim and audit entry are durable in one transaction.
            // Completion is not server acceptance.
            let account = self.context.account
            _ = enqueueMessages(account: account, peerId: message.id.peerId,
                                messages: [EnqueueMessage.message(text: text, attributes: [], inlineStickers: [:], mediaReference: nil, threadId: nil, replyToMessageId: nil, replyToStoryId: nil, localGroupingKey: nil, correlationId: nil, bubbleUpEmojiOrStickersets: [])]).start()
            return
        }
    }

    private func setInboxStatus(_ value: String) {
        self.inboxStatus.text = value
        self.inboxStatus.isHidden = false
    }

    private func clearInboxView() {
        self.clearInboxOverview()
        self.inboxRequestID = nil
        self.inboxEntries.removeAll()
        self.inboxNames.removeAll()
        self.inboxReplies.removeAll()
        self.reviewedQuickReply = nil
        self.inboxFilter = nil
        self.inboxDueOnly = false
        self.inboxPage = 0
        self.inboxQuery = ""
        self.inboxFilteredCount = 0
        self.inboxSearchField.text = nil
        self.quickReplyTitle.text = nil
        self.quickReplyText.text = nil
        self.quickReplyPicker.menu = nil
        self.inboxFilterButton.menu = nil
        self.inboxStatus.text = nil
        self.inboxStatus.isHidden = true
        for view in self.inboxStack.arrangedSubviews {
            self.inboxStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
    }

    private struct InboxOverviewItem {
        let id: Int64
        let name: String
        let counts: (total: Int, unanswered: Int, inProgress: Int, done: Int)?
        let conversations: [InboxOverviewConversation]
    }

    private func clearInboxOverview() {
        self.inboxOverviewRequest = nil
        self.inboxOverviewAccountIDs.removeAll()
        self.inboxOverviewItems.removeAll()
        self.inboxOverviewScopeID = nil
        self.inboxOverviewFilter = nil
        self.inboxOverviewPage = 0
        self.inboxOverviewScopeButton.menu = nil
        self.inboxOverviewFilterButton.menu = nil
        for view in self.inboxOverviewConversations.arrangedSubviews {
            self.inboxOverviewConversations.removeArrangedSubview(view); view.removeFromSuperview()
        }
        self.inboxOverviewPageLabel.text = nil
        for view in [self.inboxOverviewScopeButton as UIView, self.inboxOverviewFilterButton, self.inboxOverviewPrevious, self.inboxOverviewNext, self.inboxOverviewConversations, self.inboxOverviewPageLabel] {
            view.isHidden = true
        }
        self.inboxOverviewVisible = false
        self.inboxOverviewStatus.text = nil
        self.inboxOverviewStatus.isHidden = true
        self.inboxOverviewClose.isHidden = true
        self.inboxOverviewRows.isHidden = true
        for view in self.inboxOverviewRows.arrangedSubviews {
            self.inboxOverviewRows.removeArrangedSubview(view); view.removeFromSuperview()
        }
    }

    @objc private func closeInboxOverview() {
        self.clearInboxOverview()
        self.updateInboxControls()
    }

    @objc private func loadInboxOverview() {
        guard self.moduleEnabled(.inbox), self.inboxOverviewRequest == nil,
              self.inboxRequestID == nil, let flags = try? self.flagsStore(),
              let selected = self.selectedModule, self.screens[selected].module == .inbox else { return }
        let ordered = ToolsAccountRoster.orderedIDs(self.accounts.map { $0.account.id.int64 }, current: self.primaryID)
        let accounts = ordered.prefix(20).compactMap { id -> (Int64, String)? in
            guard let info = self.accounts.first(where: { $0.account.id.int64 == id }) else { return nil }
            return (id, info.peer.debugDisplayTitle)
        }
        self.clearInboxOverview()
        let request = UUID(), gate = self.accountGate, accountID = self.accountID
        self.inboxOverviewRequest = request
        self.inboxOverviewAccountIDs = Set(ordered)
        self.inboxOverviewVisible = true
        self.inboxOverviewStatus.text = self.text("Loading")
        self.updateInboxControls()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var items: [InboxOverviewItem] = []
            if let base = try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false) {
                let directory = base.appendingPathComponent("SGToolsInbox-v1", isDirectory: true)
                for (id, name) in accounts {
                    guard gate.allows(accountID: accountID), flags.isEnabled(.inbox) else { break }
                    let snapshot = try? gate.withLocalAccess(accountID: accountID) {
                        guard flags.isEnabled(.inbox) else { throw CRMError.invalid }
                        return try InboxStore(directory: directory, accountID: id).overviewSnapshot()
                    }
                    items.append(InboxOverviewItem(id: id, name: name, counts: snapshot?.counts,
                                                   conversations: snapshot?.conversations ?? []))
                }
            }
            let result = items
            DispatchQueue.main.async { [weak self] in
                guard let self, self.inboxOverviewRequest == request else { return }
                self.inboxOverviewRequest = nil
                guard self.moduleEnabled(.inbox),
                      let selected = self.selectedModule, self.screens[selected].module == .inbox,
                      self.inboxOverviewAccountIDs == Set(self.accounts.map { $0.account.id.int64 }) else {
                    self.clearInboxOverview(); self.updateInboxControls(); return
                }
                self.renderInboxOverview(result, limited: ordered.count > accounts.count, complete: result.count == accounts.count)
            }
        }
    }

    private func renderInboxOverview(_ items: [InboxOverviewItem], limited: Bool, complete: Bool) {
        for view in self.inboxOverviewRows.arrangedSubviews {
            self.inboxOverviewRows.removeArrangedSubview(view); view.removeFromSuperview()
        }
        self.inboxOverviewItems = items
        var scope = self.text("InboxOverviewConversationScope")
        if limited { scope += "\n" + self.text("InboxOverviewLimit") }
        if !complete { scope += "\n" + self.text("InboxOverviewUnavailable") }
        self.inboxOverviewStatus.text = scope
        let theme = self.presentationData.theme
        for item in items {
            let button = UIButton(type: .system)
            button.contentHorizontalAlignment = .leading
            button.tintColor = theme.list.itemAccentColor
            button.titleLabel?.font = .preferredFont(forTextStyle: .body)
            button.titleLabel?.adjustsFontForContentSizeCategory = true
            button.titleLabel?.numberOfLines = 0
            var title = item.name + (item.id == self.accountID ? " · " + self.text("CurrentAccount") : "")
            if let counts = item.counts {
                title += "\n" + self.text("InboxCount") + ": " + String(counts.total)
                    + " · " + self.text("InboxUnanswered") + ": " + String(counts.unanswered)
                    + " · " + self.text("InboxInProgress") + ": " + String(counts.inProgress)
                    + " · " + self.text("InboxDone") + ": " + String(counts.done)
            } else { title += "\n" + self.text("InboxOverviewUnavailable") }
            button.setTitle(title, for: .normal)
            button.isEnabled = item.id != self.accountID
            button.addAction(UIAction { [weak self] _ in self?.confirmInboxAccountSwitch(item.id, name: item.name) }, for: .touchUpInside)
            self.inboxOverviewRows.addArrangedSubview(button)
        }
        self.renderOverviewConversations()
        self.updateInboxControls()
    }

    @objc private func previousOverviewPage() {
        guard self.moduleEnabled(.inbox), self.inboxOverviewVisible, self.inboxOverviewPage > 0 else { return }
        self.inboxOverviewPage -= 1
        self.renderOverviewConversations()
    }

    @objc private func nextOverviewPage() {
        guard self.moduleEnabled(.inbox), self.inboxOverviewVisible, self.inboxOverviewRequest == nil else { return }
        self.inboxOverviewPage += 1
        self.renderOverviewConversations()
    }

    private func renderOverviewConversations() {
        guard self.moduleEnabled(.inbox), self.inboxOverviewVisible, self.inboxOverviewRequest == nil else { return }
        let theme = self.presentationData.theme
        let rows = InboxOverviewProjection.recent(self.inboxOverviewItems.flatMap { $0.conversations },
            accountID: self.inboxOverviewScopeID, status: self.inboxOverviewFilter)
        let page = InboxOverviewProjection.page(rows, requested: self.inboxOverviewPage)
        self.inboxOverviewPage = page.index
        let names = self.inboxOverviewItems.reduce(into: [Int64: String]()) { $0[$1.id] = $1.name }
        for view in self.inboxOverviewConversations.arrangedSubviews {
            self.inboxOverviewConversations.removeArrangedSubview(view); view.removeFromSuperview()
        }
        for view in [self.inboxOverviewScopeButton as UIView, self.inboxOverviewFilterButton, self.inboxOverviewConversations, self.inboxOverviewPageLabel] {
            view.isHidden = false
        }
        self.inboxOverviewScopeButton.setTitle(self.inboxOverviewScopeID.flatMap { names[$0] } ?? self.text("InboxAllAccounts"), for: .normal)
        self.inboxOverviewFilterButton.setTitle(self.inboxOverviewFilter.map { self.inboxStatusTitle($0) } ?? self.text("InboxFilterAll"), for: .normal)
        let scopeAll = UIAction(title: self.text("InboxAllAccounts"), state: self.inboxOverviewScopeID == nil ? .on : .off) { [weak self] _ in
            guard let self, self.moduleEnabled(.inbox), self.inboxOverviewVisible else { return }
            self.inboxOverviewScopeID = nil
            self.inboxOverviewPage = 0
            self.renderOverviewConversations()
        }
        self.inboxOverviewScopeButton.menu = UIMenu(children: [scopeAll] + self.inboxOverviewItems.map { item in
            UIAction(title: item.name, state: self.inboxOverviewScopeID == item.id ? .on : .off) { [weak self] _ in
                guard let self, self.moduleEnabled(.inbox), self.inboxOverviewVisible,
                      self.inboxOverviewAccountIDs.contains(item.id) else { return }
                self.inboxOverviewScopeID = item.id
                self.inboxOverviewPage = 0
                self.renderOverviewConversations()
            }
        })
        let filterAll = UIAction(title: self.text("InboxFilterAll"), state: self.inboxOverviewFilter == nil ? .on : .off) { [weak self] _ in
            guard let self, self.moduleEnabled(.inbox), self.inboxOverviewVisible else { return }
            self.inboxOverviewFilter = nil
            self.inboxOverviewPage = 0
            self.renderOverviewConversations()
        }
        self.inboxOverviewFilterButton.menu = UIMenu(children: [filterAll] + InboxStatus.allCases.map { status in
            UIAction(title: self.inboxStatusTitle(status), state: self.inboxOverviewFilter == status ? .on : .off) { [weak self] _ in
                guard let self, self.moduleEnabled(.inbox), self.inboxOverviewVisible else { return }
                self.inboxOverviewFilter = status
                self.inboxOverviewPage = 0
                self.renderOverviewConversations()
            }
        })
        self.inboxOverviewPageLabel.textColor = theme.list.itemSecondaryTextColor
        self.inboxOverviewPageLabel.text = page.count == 0 ? self.text("InboxNoMatches")
            : self.text("InboxCount") + ": " + String(page.count) + " · " + self.text("InboxPage") + " " + String(page.index + 1)
        self.inboxOverviewPrevious.isHidden = page.index == 0
        self.inboxOverviewNext.isHidden = (page.index + 1) * InboxOverviewProjection.pageSize >= page.count
        for (button, key) in [(self.inboxOverviewPrevious, "InboxPrevious"), (self.inboxOverviewNext, "InboxNext")] {
            button.setTitle(self.text(key), for: .normal)
        }
        for button in [self.inboxOverviewScopeButton, self.inboxOverviewFilterButton, self.inboxOverviewPrevious, self.inboxOverviewNext] {
            button.tintColor = theme.list.itemAccentColor
        }
        for row in page.rows {
            guard let accountName = names[row.accountID] else { continue }
            let button = UIButton(type: .system)
            button.contentHorizontalAlignment = .leading
            button.tintColor = theme.list.itemAccentColor
            button.titleLabel?.font = .preferredFont(forTextStyle: .body)
            button.titleLabel?.adjustsFontForContentSizeCategory = true
            button.titleLabel?.numberOfLines = 0
            let name = row.accountID == self.accountID ? (self.inboxNames[row.peerID] ?? String(row.peerID)) : String(row.peerID)
            var title = accountName + " · " + name + " · " + self.inboxStatusTitle(row.status)
            title += "\n" + DateFormatter.localizedString(from: row.activity, dateStyle: .short, timeStyle: .short)
            if let date = row.followUp {
                title += " · " + self.text("InboxFollowUp") + ": " + DateFormatter.localizedString(from: date, dateStyle: .short, timeStyle: .short)
            }
            button.setTitle(title, for: .normal)
            button.addAction(UIAction { [weak self] _ in
                guard let self, self.moduleEnabled(.inbox), self.inboxOverviewVisible,
                      self.inboxOverviewRequest == nil, self.inboxOverviewAccountIDs.contains(row.accountID) else { return }
                if row.accountID == self.accountID {
                    let chat = self.context.sharedContext.makeChatController(context: self.context, chatLocation: .peer(id: EnginePeer.Id(row.peerID)), subject: nil, botStart: nil, mode: .standard(.default), params: nil)
                    self.present(chat, in: .window(.root))
                } else {
                    self.confirmInboxAccountSwitch(row.accountID, name: accountName, conversation: row)
                }
            }, for: .touchUpInside)
            self.inboxOverviewConversations.addArrangedSubview(button)
        }
    }

    private func confirmInboxAccountSwitch(_ id: Int64, name: String, conversation: InboxOverviewConversation? = nil) {
        guard self.moduleEnabled(.inbox), self.inboxOverviewVisible, self.inboxOverviewRequest == nil,
              self.inboxOverviewAccountIDs.contains(id), id != self.accountID else { return }
        let detail = conversation.map { name + " · " + String($0.peerID) } ?? name
        let alert = UIAlertController(title: self.text("InboxOverviewSwitch"),
            message: detail + "\n" + self.text(conversation == nil ? "InboxOverviewSwitchNote" : "InboxOverviewOpenChatNote"), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: self.text("InboxCancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: self.text(conversation == nil ? "InboxOverviewSwitchAction" : "InboxOverviewOpenChatAction"), style: .default) { [weak self] _ in
            guard let self, self.moduleEnabled(.inbox), self.inboxOverviewVisible,
                  self.inboxOverviewRequest == nil, self.inboxOverviewAccountIDs.contains(id),
                  ToolsAccountRoster.canSwitch(to: id, current: self.primaryID,
                      available: self.accounts.map { $0.account.id.int64 }, enabled: true),
                  let info = self.accounts.first(where: { $0.account.id.int64 == id }) else { return }
            if let conversation {
                guard conversation.accountID == id,
                      self.inboxOverviewItems.contains(where: { $0.id == id && $0.conversations.contains(conversation) }) else { return }
                // Existing native notification navigation waits for the exact
                // authorized account context before opening its peer.
                self.clearInboxOverview()
                self.context.sharedContext.navigateToChat(accountId: info.account.id, peerId: EnginePeer.Id(conversation.peerID), messageId: nil)
            } else {
                self.switchAccount(id, source: .inbox)
            }
        })
        self.present(alert, animated: true)
    }

    /// Only local storage work here. Account invalidation and persistent flags
    /// are rechecked before the operation. UI state is updated on the main queue.
    private func runInboxOperation(successKey: String? = nil, _ operation: @escaping (InboxStore, [CRMCustomer]) throws -> Void) {
        guard self.moduleEnabled(.inbox), self.inboxRequestID == nil else { return }
        guard let inbox = try? self.inboxStore(), let crm = try? self.crmStore(),
              let flags = try? self.flagsStore() else {
            self.setInboxStatus(self.text("InboxRefreshError")); return
        }
        let request = UUID()
        let accountID = self.accountID
        let gate = self.accountGate
        self.inboxRequestID = request
        self.setInboxStatus(self.text("InboxLoading"))
        self.updateInboxControls()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let result = Result { () throws -> ([InboxEntry], [Int64: String], [QuickReply]) in
                try gate.withLocalAccess(accountID: accountID) {
                    guard flags.isEnabled(.inbox) else { throw CRMError.invalid }
                    let customers = try crm.customers()
                    try operation(inbox, customers)
                    var names: [Int64: String] = [:]
                    for customer in customers {
                        if let peer = customer.peerID { names[peer] = customer.name }
                    }
                    let snapshot = try inbox.workspaceSnapshot()
                    return (snapshot.entries, names, snapshot.replies)
                }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.inboxRequestID == request else { return }
                self.inboxRequestID = nil
                guard self.moduleEnabled(.inbox) else {
                    self.clearInboxView()
                    self.updateInboxControls()
                    return
                }
                switch result {
                case let .success((entries, names, replies)):
                    self.inboxEntries = entries
                    self.inboxNames = names
                    self.inboxReplies = replies
                    self.renderInbox()
                    if let successKey {
                        if successKey == "QuickReplySaved" || successKey == "InboxReplyDeleted" {
                            self.reviewedQuickReply = nil
                            self.quickReplyTitle.text = nil
                            self.quickReplyText.text = nil
                        }
                        self.setInboxStatus(self.text(successKey))
                    }
                case .failure:
                    self.setInboxStatus(self.text("InboxRefreshError"))
                }
                self.updateInboxControls()
            }
        }
    }

    @objc private func syncInbox() {
        self.runInboxOperation { store, customers in
            try store.syncCustomers(customers)
        }
    }

    private func inboxStatusTitle(_ status: InboxStatus) -> String {
        switch status {
        case .unanswered: return self.text("InboxUnanswered")
        case .inProgress: return self.text("InboxInProgress")
        case .done: return self.text("InboxDone")
        }
    }

    private func selectInboxFilter(_ filter: InboxStatus?) {
        guard self.moduleEnabled(.inbox), self.inboxRequestID == nil else { return }
        self.inboxFilter = filter
        self.inboxDueOnly = false
        self.inboxPage = 0
        self.renderInbox()
        self.updateInboxControls()
    }

    @objc private func previousInboxPage() {
        guard self.moduleEnabled(.inbox), self.inboxRequestID == nil, self.inboxPage > 0 else { return }
        self.inboxPage -= 1
        self.renderInbox()
        self.updateInboxControls()
    }

    @objc private func nextInboxPage() {
        guard self.moduleEnabled(.inbox), self.inboxRequestID == nil else { return }
        self.inboxPage += 1
        self.renderInbox()
        self.updateInboxControls()
    }

    @objc private func applyInboxSearch() {
        guard self.moduleEnabled(.inbox), self.inboxRequestID == nil else { return }
        self.inboxSearchField.resignFirstResponder()
        self.inboxQuery = (self.inboxSearchField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        self.inboxPage = 0
        self.renderInbox()
        self.updateInboxControls()
    }

    private func filteredInboxEntries() -> [InboxEntry] {
        let now = Date()
        let search = InboxSearch(query: self.inboxQuery)
        return self.inboxEntries.filter { entry in
            guard entry.accountID == self.accountID else { return false }
            if self.inboxDueOnly {
                guard entry.status != .done && (entry.followUp.map { $0 <= now } ?? false) else { return false }
            } else if let status = self.inboxFilter, entry.status != status {
                return false
            }
            return search.matches(name: self.inboxNames[entry.peerID], peerID: entry.peerID, labels: entry.labels)
        }
    }

    private func editInboxLabels(_ entry: InboxEntry) {
        guard self.moduleEnabled(.inbox), self.inboxRequestID == nil, entry.accountID == self.accountID else { return }
        let alert = UIAlertController(title: self.text("InboxEditLabels"), message: nil, preferredStyle: .alert)
        alert.addTextField { field in
            field.text = entry.labels.joined(separator: ", ")
            field.placeholder = self.text("InboxLabelsHint")
        }
        alert.addAction(UIAlertAction(title: self.text("InboxCancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: self.text("InboxSave"), style: .default) { [weak self, weak alert] _ in
            guard let self, let value = alert?.textFields?.first?.text else { return }
            let labels = value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            self.runInboxOperation(successKey: "InboxSaved") { store, _ in
                _ = try store.update(id: entry.id, revision: entry.revision, labels: labels)
            }
        })
        self.present(alert, animated: true)
    }

    private func setInboxFollowUp(_ entry: InboxEntry, days: Int?) {
        guard self.moduleEnabled(.inbox), self.inboxRequestID == nil, entry.accountID == self.accountID else { return }
        let date: Date?
        if let days {
            guard let value = Calendar.current.date(byAdding: .day, value: days, to: Date()) else { return }
            date = value
        } else { date = nil }
        self.saveInboxFollowUp(entry, date: date)
    }

    private func saveInboxFollowUp(_ entry: InboxEntry, date: Date?) {
        guard self.moduleEnabled(.inbox), self.inboxRequestID == nil, entry.accountID == self.accountID else { return }
        self.runInboxOperation(successKey: "InboxSaved") { store, _ in
            _ = try store.update(id: entry.id, revision: entry.revision, followUp: .some(date))
        }
    }

    private func showInboxFollowUpPicker(_ entry: InboxEntry, in card: UIStackView) {
        guard self.moduleEnabled(.inbox), self.inboxRequestID == nil, entry.accountID == self.accountID,
              card.superview === self.inboxStack else { return }
        // Create one date editor on demand, not one picker per visible conversation.
        guard !card.arrangedSubviews.contains(where: { $0 is UIDatePicker }) else { return }
        let picker = UIDatePicker()
        picker.datePickerMode = .dateAndTime
        picker.preferredDatePickerStyle = .compact
        picker.date = entry.followUp ?? Date()
        let save = UIButton(type: .system)
        save.setTitle(self.text("InboxSave"), for: .normal)
        save.addAction(UIAction { [weak self, weak card, weak picker] _ in
            guard let self, let card, let picker, card.superview === self.inboxStack else { return }
            self.saveInboxFollowUp(entry, date: picker.date)
        }, for: .touchUpInside)
        let cancel = UIButton(type: .system)
        cancel.setTitle(self.text("InboxCancel"), for: .normal)
        let controls = UIStackView(arrangedSubviews: [save, cancel])
        controls.axis = .horizontal
        controls.distribution = .fillEqually
        cancel.addAction(UIAction { [weak card, weak picker, weak controls] _ in
            guard let card, let picker, let controls else { return }
            for view in [picker as UIView, controls as UIView] {
                card.removeArrangedSubview(view)
                view.removeFromSuperview()
            }
        }, for: .touchUpInside)
        card.addArrangedSubview(picker)
        card.addArrangedSubview(controls)
    }

    private func updateInboxControls() {
        guard let selected = self.selectedModule, self.screens.indices.contains(selected),
              self.screens[selected].module == .inbox else { return }
        let enabled = self.moduleEnabled(.inbox) && self.inboxRequestID == nil
        let theme = self.presentationData.theme
        self.inboxOverview.setTitle(self.text("InboxAccountOverview"), for: .normal)
        self.inboxOverview.tintColor = theme.list.itemAccentColor
        self.inboxOverview.isEnabled = enabled && self.inboxOverviewRequest == nil && !self.accounts.isEmpty
        self.inboxOverviewClose.setTitle(self.text("InboxOverviewClose"), for: .normal)
        self.inboxOverviewClose.tintColor = theme.list.itemAccentColor
        self.inboxOverviewClose.isHidden = !self.inboxOverviewVisible
        self.inboxOverviewStatus.textColor = theme.list.itemSecondaryTextColor
        self.inboxOverviewStatus.isHidden = !self.inboxOverviewVisible
        self.inboxOverviewRows.isHidden = !self.inboxOverviewVisible
        self.inboxOverviewRows.isUserInteractionEnabled = enabled && self.inboxOverviewRequest == nil
        self.inboxOverviewConversations.isUserInteractionEnabled = enabled && self.inboxOverviewRequest == nil
        for button in [self.inboxOverviewScopeButton, self.inboxOverviewFilterButton, self.inboxOverviewPrevious, self.inboxOverviewNext] {
            button.isEnabled = enabled && self.inboxOverviewRequest == nil
        }
        self.inboxScope.text = self.text("InboxLocalScope")
        self.inboxScope.textColor = theme.list.itemSecondaryTextColor
        self.inboxSearchField.placeholder = self.text("InboxSearchHint")
        self.inboxSearchField.textColor = theme.list.itemPrimaryTextColor
        self.inboxSearchField.isEnabled = enabled
        self.inboxSearchButton.setTitle(self.text("InboxSearchAction"), for: .normal)
        self.inboxSearchButton.tintColor = theme.list.itemAccentColor
        self.inboxSearchButton.isEnabled = enabled
        for (button, title) in [(self.inboxFilterButton, self.inboxDueOnly ? self.text("InboxDueOnly") : (self.inboxFilter.map { self.inboxStatusTitle($0) } ?? self.text("InboxFilterAll"))),
                                (self.inboxPrevious, self.text("InboxPrevious")),
                                (self.inboxNext, self.text("InboxNext")),
                                (self.quickReplyPicker, self.text("InboxQuickReplies")),
                                (self.quickReplyCopy, self.text("InboxQuickReplyCopy")),
                                (self.quickReplyDelete, self.text("InboxDeleteReply"))] {
            button.setTitle(title, for: .normal)
            button.tintColor = theme.list.itemAccentColor
            button.isEnabled = enabled
        }
        self.inboxSync.isEnabled = enabled
        self.quickReplySave.isEnabled = enabled
        self.quickReplyTitle.isEnabled = enabled
        self.quickReplyText.isEnabled = enabled
        self.inboxStack.isUserInteractionEnabled = enabled
        let count = self.inboxFilteredCount
        self.quickReplyDelete.isEnabled = enabled && self.reviewedQuickReply != nil
        self.inboxPrevious.isHidden = self.inboxPage == 0
        self.inboxNext.isHidden = (self.inboxPage + 1) * 30 >= count
        self.quickReplyPicker.isEnabled = enabled
        guard enabled else { return }
        let all = UIAction(title: self.text("InboxFilterAll"), state: self.inboxFilter == nil && !self.inboxDueOnly ? .on : .off) { [weak self] _ in
            self?.selectInboxFilter(nil)
        }
        let due = UIAction(title: self.text("InboxDueOnly"), state: self.inboxDueOnly ? .on : .off) { [weak self] _ in
            guard let self, self.moduleEnabled(.inbox), self.inboxRequestID == nil else { return }
            self.inboxFilter = nil
            self.inboxDueOnly = true
            self.inboxPage = 0
            self.renderInbox()
            self.updateInboxControls()
        }
        self.inboxFilterButton.menu = UIMenu(children: [all, due] + InboxStatus.allCases.map { status in
            UIAction(title: self.inboxStatusTitle(status), state: self.inboxFilter == status ? .on : .off) { [weak self] _ in
                self?.selectInboxFilter(status)
            }
        })
        let newReply = UIAction(title: self.text("InboxNewReply")) { [weak self] _ in
            guard let self, self.moduleEnabled(.inbox), self.inboxRequestID == nil else { return }
            self.reviewedQuickReply = nil
            self.quickReplyTitle.text = nil
            self.quickReplyText.text = nil
            self.quickReplyDelete.isEnabled = false
        }
        self.quickReplyPicker.menu = UIMenu(children: [newReply] + self.inboxReplies.map { reply in
            UIAction(title: reply.title) { [weak self] _ in
                guard let self, self.moduleEnabled(.inbox), self.inboxRequestID == nil else { return }
                self.reviewedQuickReply = reply
                self.quickReplyTitle.text = reply.title
                self.quickReplyText.text = reply.text
                self.quickReplyDelete.isEnabled = true
            }
        })
    }

    private func renderInbox() {
        for view in self.inboxStack.arrangedSubviews {
            self.inboxStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        let filtered = self.filteredInboxEntries()
        self.inboxFilteredCount = filtered.count
        self.inboxPage = min(max(0, self.inboxPage), max(0, (filtered.count - 1) / 30))
        let start = min(self.inboxPage * 30, filtered.count)
        let end = min(start + 30, filtered.count)
        let theme = self.presentationData.theme
        if filtered.isEmpty {
            self.setInboxStatus(self.text(self.inboxQuery.isEmpty && self.inboxFilter == nil && !self.inboxDueOnly ? "InboxEmpty" : "InboxNoMatches"))
            return
        }
        self.setInboxStatus(self.text("InboxCount") + ": " + String(filtered.count) + " · " + self.text("InboxPage") + " " + String(self.inboxPage + 1))
        for entry in filtered[start..<end] {
            let button = UIButton(type: .system)
            button.setTitle((self.inboxNames[entry.peerID] ?? String(entry.peerID)) + " · " + self.inboxStatusTitle(entry.status), for: .normal)
            button.contentHorizontalAlignment = .leading
            button.tintColor = theme.list.itemAccentColor
            button.titleLabel?.font = .preferredFont(forTextStyle: .body)
            button.titleLabel?.adjustsFontForContentSizeCategory = true
            button.titleLabel?.numberOfLines = 0
            button.addAction(UIAction { [weak self] _ in
                guard let self, self.moduleEnabled(.inbox), entry.accountID == self.accountID else { return }
                let chat = self.context.sharedContext.makeChatController(context: self.context, chatLocation: .peer(id: EnginePeer.Id(entry.peerID)), subject: nil, botStart: nil, mode: .standard(.default), params: nil)
                self.present(chat, in: .window(.root))
            }, for: .touchUpInside)
            let change = UIButton(type: .system)
            change.setTitle(self.text("InboxStatusChange"), for: .normal)
            change.contentHorizontalAlignment = .leading
            change.tintColor = theme.list.itemAccentColor
            change.titleLabel?.font = .preferredFont(forTextStyle: .subheadline)
            change.titleLabel?.adjustsFontForContentSizeCategory = true
            change.menu = UIMenu(children: InboxStatus.allCases.map { status in
                UIAction(title: self.inboxStatusTitle(status), state: entry.status == status ? .on : .off) { [weak self] _ in
                    guard let self, entry.accountID == self.accountID, status != entry.status else { return }
                    self.runInboxOperation { store, _ in
                        _ = try store.update(id: entry.id, revision: entry.revision, status: status)
                    }
                }
            })
            change.showsMenuAsPrimaryAction = true
            let metadata = UILabel()
            metadata.font = .preferredFont(forTextStyle: .footnote)
            metadata.adjustsFontForContentSizeCategory = true
            metadata.numberOfLines = 0
            metadata.textColor = theme.list.itemSecondaryTextColor
            var details = entry.labels
            if let date = entry.followUp {
                details.append(self.text("InboxFollowUp") + ": " + DateFormatter.localizedString(from: date, dateStyle: .medium, timeStyle: .short))
            }
            metadata.text = details.joined(separator: " · ")
            metadata.isHidden = details.isEmpty
            let labels = UIButton(type: .system)
            labels.setTitle(self.text("InboxEditLabels"), for: .normal)
            labels.contentHorizontalAlignment = .leading
            labels.tintColor = theme.list.itemAccentColor
            labels.addAction(UIAction { [weak self] _ in self?.editInboxLabels(entry) }, for: .touchUpInside)
            let followUp = UIButton(type: .system)
            followUp.setTitle(self.text("InboxFollowUp"), for: .normal)
            followUp.contentHorizontalAlignment = .leading
            followUp.tintColor = theme.list.itemAccentColor
            followUp.showsMenuAsPrimaryAction = true
            let card = UIStackView(arrangedSubviews: [button, metadata, change, labels, followUp])
            followUp.menu = UIMenu(title: self.text("InboxLocalFollowUp"), children: [
                UIAction(title: self.text("InboxChooseDate")) { [weak self, weak card] _ in
                    guard let self, let card else { return }
                    self.showInboxFollowUpPicker(entry, in: card)
                },
                UIAction(title: self.text("InboxTomorrow")) { [weak self] _ in self?.setInboxFollowUp(entry, days: 1) },
                UIAction(title: self.text("InboxNextWeek")) { [weak self] _ in self?.setInboxFollowUp(entry, days: 7) },
                UIAction(title: self.text("InboxClearFollowUp")) { [weak self] _ in self?.setInboxFollowUp(entry, days: nil) }
            ])
            if let customerID = entry.customerID {
                let profile = UIButton(type: .system)
                profile.setTitle(self.text("InboxOpenCRM"), for: .normal)
                profile.contentHorizontalAlignment = .leading
                profile.tintColor = theme.list.itemAccentColor
                profile.titleLabel?.font = .preferredFont(forTextStyle: .body)
                profile.titleLabel?.adjustsFontForContentSizeCategory = true
                profile.addAction(UIAction { [weak self] _ in
                    guard let self, self.moduleEnabled(.inbox), self.inboxRequestID == nil, entry.accountID == self.accountID else { return }
                    guard self.moduleEnabled(.crm) else { self.setInboxStatus(self.text("InboxCRMOff")); return }
                    guard let index = self.screens.firstIndex(where: { $0.module == .crm }) else { return }
                    self.showModule(index, reviewedCRM: (id: customerID, peerID: entry.peerID))
                }, for: .touchUpInside)
                card.addArrangedSubview(profile)
            }
            card.axis = .vertical
            card.spacing = 4
            card.isLayoutMarginsRelativeArrangement = true
            card.layoutMargins = UIEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
            card.backgroundColor = theme.list.itemPrimaryTextColor.withAlphaComponent(0.045)
            card.layer.cornerRadius = 10
            self.inboxStack.addArrangedSubview(card)
        }
    }

    private func clearTaskReview() {
        self.taskReviewRequest = nil
        self.taskDetailExportRequest = nil
        self.taskDetail.text = nil
        self.taskDetail.isHidden = true
        self.taskReviewPage = 0
        self.taskJobs.removeAll()
        self.selectedTask = nil
        self.taskFilterState = nil
        self.taskSelection.menu = nil
        self.taskFilter.menu = nil
        self.taskReviewRows.text = nil
        self.taskReviewNext.isHidden = true
        self.taskReviewPrevious.isHidden = true
        self.taskStatus.text = nil
    }

    private func taskTitle(_ job: ToolsJob) -> String {
        self.text("TaskKind_" + job.kind.rawValue) + " · " + String(job.id.uuidString.prefix(8)) + " · " + self.text("TaskState_" + job.state.rawValue)
    }

    private func filteredTaskJobs() -> [ToolsJob] {
        self.taskJobs.filter { self.taskFilterState == nil || $0.state == self.taskFilterState }
    }

    private func updateTaskControls() {
        let enabled = self.moduleEnabled(.task) && self.taskReviewRequest == nil && self.taskDetailExportRequest == nil
        let theme = self.presentationData.theme
        for button in [self.taskSelection, self.taskFilter, self.taskReviewPrevious, self.taskReviewNext] {
            button.tintColor = theme.list.itemAccentColor
            button.isEnabled = enabled
        }
        self.taskSelection.setTitle(self.selectedTask.map { self.text("TaskSelected") + ": " + self.taskTitle($0) } ?? self.text("TaskSelect"), for: .normal)
        self.taskFilter.setTitle(self.taskFilterState.map { self.text("TaskState_" + $0.rawValue) } ?? self.text("TaskFilterAll"), for: .normal)
        self.taskReviewPrevious.setTitle(self.text("TaskPrevious"), for: .normal)
        let state = self.selectedTask?.state
        self.taskPause.isEnabled = enabled && (state == .queued || state == .scheduled || state == .running)
        self.taskCancel.isEnabled = enabled && (state == .queued || state == .scheduled || state == .running || state == .paused)
        self.taskRefresh.isEnabled = enabled
        self.taskDetailExport.setTitle(self.text("TaskReportExport"), for: .normal)
        self.taskDetailExport.tintColor = theme.list.itemAccentColor
        self.taskDetailExport.isEnabled = enabled && self.selectedTask != nil
        self.taskDetail.textColor = theme.list.itemSecondaryTextColor
        if self.moduleEnabled(.task), let job = self.selectedTask, let report = self.selectedTaskReport {
            let states: [ToolsState] = [.succeeded, .failed, .unknown, .cancelled]
            let breakdown = states.map { self.text("TaskState_" + $0.rawValue) + ": " + String(report.count(state: $0)) }.joined(separator: " · ")
            self.taskDetail.text = self.taskTitle(job) + "\n" + breakdown + "\n" + self.text("TaskReportLocalEnqueue") + ": " + String(report.count(evidence: .localEnqueue))
                + "\n" + self.text("TaskReportUnverified") + ": " + String(report.count(evidence: .recordedUnverified))
                + "\n" + self.text("TaskReportNoEvidence") + ": " + String(report.count(evidence: .none))
                + "\n" + self.text("TaskReportDisclaimer")
        } else { self.taskDetail.text = nil }
        self.taskDetail.isHidden = self.taskDetail.text == nil
    }

    private static func taskReport(_ job: ToolsJob) -> TaskReviewReport {
        TaskReviewReport(rows: job.items.map {
            TaskReviewRow(state: $0.state, attempt: $0.attempt, receipt: $0.remoteReceipt, errorRecorded: !($0.lastError ?? "").isEmpty)
        })
    }

    @objc private func exportSelectedTaskReport() {
        guard self.moduleEnabled(.task), self.taskReviewRequest == nil, self.taskDetailExportRequest == nil,
              let reviewed = self.selectedTask, reviewed.accountID == self.accountID,
              let ledger = try? self.ledger(), let flags = try? self.flagsStore() else { return }
        let request = UUID(), accountID = self.accountID, gate = self.accountGate
        self.taskDetailExportRequest = request
        self.updateTaskControls()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let result = Result {
                try gate.withLocalAccess(accountID: accountID) {
                    guard flags.isEnabled(.task) else { throw ToolsStoreError.authorizationRequired }
                    guard let job = try ledger.jobs().first(where: { $0.id == reviewed.id }),
                          job.revision == reviewed.revision else { throw ToolsStoreError.invalid }
                    return try PrivateExportFile.create(Data(Self.taskReport(job).csv().utf8), fileExtension: "csv")
                }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.taskDetailExportRequest == request,
                      self.moduleEnabled(.task), self.selectedTask?.id == reviewed.id,
                      self.selectedTask?.revision == reviewed.revision,
                      let index = self.selectedModule, self.screens.indices.contains(index),
                      self.screens[index].module == .task, self.isNodeLoaded,
                      self.displayNode.view.window != nil else {
                    if case let .success(url) = result { try? PrivateExportFile.remove(url) }
                    if let self, self.taskDetailExportRequest == request { self.taskDetailExportRequest = nil; self.updateTaskControls() }
                    return
                }
                self.taskDetailExportRequest = nil
                self.updateTaskControls()
                switch result {
                case let .success(url):
                    let share = UIActivityViewController(activityItems: [url], applicationActivities: nil)
                    share.completionWithItemsHandler = { _, _, _, _ in try? PrivateExportFile.remove(url) }
                    self.presentNativeShare(share)
                case .failure:
                    self.refreshTaskCenter(notice: self.text("TaskChanged"))
                }
            }
        }
    }

    @objc private func nextTaskReviewPage() {
        guard self.moduleEnabled(.task), self.taskReviewRequest == nil else { return }
        self.taskReviewPage += 1
        self.selectedTask = nil
        self.renderTaskReview()
    }
    @objc private func previousTaskReviewPage() {
        guard self.moduleEnabled(.task), self.taskReviewRequest == nil, self.taskReviewPage > 0 else { return }
        self.taskReviewPage -= 1
        self.selectedTask = nil
        self.renderTaskReview()
    }
    @objc private func refreshTaskCenter() { self.refreshTaskCenter(notice: nil) }
    private func refreshTaskCenter(notice: String?) {
        guard self.moduleEnabled(.task), self.taskReviewRequest == nil,
              let ledger = try? self.ledger(), let flags = try? self.flagsStore() else { return }
        let requestID = UUID()
        self.taskReviewRequest = requestID
        self.selectedTask = nil
        self.taskReviewRows.text = nil
        self.taskStatus.text = self.text("TaskReviewLoading")
        self.taskReviewNext.isHidden = true
        self.taskReviewPrevious.isHidden = true
        self.updateAccountTools()
        let accountID = self.accountID
        let gate = self.accountGate
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let result = Result {
                try gate.withLocalAccess(accountID: accountID) {
                    guard flags.isEnabled(.task) else { throw ToolsStoreError.authorizationRequired }
                    return try ledger.jobs().sorted {
                        if $0.updatedAt != $1.updatedAt { return $0.updatedAt > $1.updatedAt }
                        return $0.id.uuidString < $1.id.uuidString
                    }
                }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.taskReviewRequest == requestID else { return }
                self.taskReviewRequest = nil
                guard self.moduleEnabled(.task) else { self.clearTaskReview(); return }
                switch result {
                case let .success(jobs):
                    self.taskJobs = jobs
                    self.renderTaskReview()
                    if let notice { self.taskStatus.text = notice + "\n" + (self.taskStatus.text ?? "") }
                case .failure:
                    self.taskJobs.removeAll()
                    self.taskSelection.menu = nil
                    self.taskStatus.text = self.text("TasksUnavailable")
                }
                self.updateAccountTools()
            }
        }
    }

    private func renderTaskReview() {
        let ordered = self.filteredTaskJobs()
        let pages = max(1, (ordered.count + 19) / 20)
        self.taskReviewPage = min(max(0, self.taskReviewPage), pages - 1)
        let lower = self.taskReviewPage * 20
        let jobs = Array(ordered[lower..<min(ordered.count, lower + 20)])
        var lines: [String] = []
        for job in jobs {
            let uncertain = job.state == .unknown || job.items.contains(where: { $0.state == .unknown })
            let recorded = job.items.filter { $0.state == .succeeded }.count
            let missingReceipt = job.items.filter { $0.state == .succeeded && TaskReceiptEvidence(receipt: $0.remoteReceipt) != .recordedUnverified }.count
            lines.append(self.taskTitle(job) + "\n" + self.text("TaskReviewItems") + ": " + String(job.items.count)
                + " · " + self.text("TaskReviewRecorded") + ": " + String(recorded)
                + " · " + self.text("TaskReviewNoReceipt") + ": " + String(missingReceipt)
                + (uncertain ? "\n" + self.text("TaskReviewUnknown") : ""))
        }
        self.taskReviewRows.text = lines.isEmpty ? self.text("TaskReviewEmpty") : lines.joined(separator: "\n\n")
        self.taskReviewRows.isHidden = false
        self.taskReviewNext.isHidden = self.taskReviewPage + 1 >= pages
        self.taskReviewPrevious.isHidden = self.taskReviewPage == 0
        self.taskStatus.text = self.text("Tasks") + ": " + String(ordered.count) + " · " + String(self.taskReviewPage + 1) + "/" + String(pages) + "\n" + self.text("TaskReviewLocalOnly")
        self.taskSelection.menu = UIMenu(children: jobs.map { job in
            UIAction(title: self.taskTitle(job)) { [weak self] _ in
                guard let self, self.moduleEnabled(.task), self.taskReviewRequest == nil else { return }
                self.selectedTask = job
                self.updateTaskControls()
            }
        })
        let all = UIAction(title: self.text("TaskFilterAll")) { [weak self] _ in
            guard let self, self.moduleEnabled(.task), self.taskReviewRequest == nil else { return }
            self.taskFilterState = nil
            self.taskReviewPage = 0
            self.selectedTask = nil
            self.renderTaskReview()
        }
        self.taskFilter.menu = UIMenu(children: [all] + ToolsState.allCases.map { state in
            UIAction(title: self.text("TaskState_" + state.rawValue)) { [weak self] _ in
                guard let self, self.moduleEnabled(.task), self.taskReviewRequest == nil else { return }
                self.taskFilterState = state
                self.taskReviewPage = 0
                self.selectedTask = nil
                self.renderTaskReview()
            }
        })
        self.updateTaskControls()
    }

    private func flagsStore() throws -> ToolsFlagsStore {
        if let store = self.cachedFlagsStore { return store }
        let directory = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true).appendingPathComponent("SGToolsFlags-v1", isDirectory: true)
        let store = ToolsFlagsStore(directory: directory)
        self.cachedFlagsStore = store
        return store
    }
    private func loadFlags() {
        do { self.flags = try self.flagsStore().flags() }
        catch { self.flags = ToolsFeatureFlags(); self.flagsStatus.text = self.text("TasksUnavailable") }
        self.rebuildFlagsStack()
    }
    private func rebuildFlagsStack() {
        for view in self.flagsStack.arrangedSubviews { self.flagsStack.removeArrangedSubview(view); view.removeFromSuperview() }
        let master = UISwitch()
        master.isOn = self.flags.masterEnabled
        master.accessibilityLabel = self.text("FlagsMaster")
        master.addTarget(self, action: #selector(masterFlagChanged(_:)), for: .valueChanged)
        self.flagsStack.addArrangedSubview(self.flagRow(title: self.text("FlagsMaster"), control: master))
        for module in ToolsModule.allCases {
            let toggle = UISwitch()
            toggle.isOn = self.flags.enabledModules.contains(module)
            let title = self.screens.first(where: { $0.module == module }).map { self.text($0.key) } ?? module.rawValue
            toggle.accessibilityLabel = title
            toggle.tag = ToolsModule.allCases.firstIndex(of: module) ?? 0
            toggle.addTarget(self, action: #selector(moduleFlagChanged(_:)), for: .valueChanged)
            self.flagsStack.addArrangedSubview(self.flagRow(title: title, control: toggle))
        }
    }
    private func flagRow(title: String, control: UISwitch) -> UIStackView {
        let label = UILabel()
        label.text = title
        label.textColor = self.presentationData.theme.list.itemPrimaryTextColor
        label.numberOfLines = 0
        label.font = .preferredFont(forTextStyle: .body)
        label.adjustsFontForContentSizeCategory = true
        control.setContentCompressionResistancePriority(.required, for: .horizontal)
        let row = UIStackView(arrangedSubviews: [label, control])
        row.axis = .horizontal
        row.spacing = 12
        row.alignment = .center
        row.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        return row
    }
    private func saveFlagChange(_ change: (ToolsFlagsStore) throws -> ToolsFeatureFlags) {
        do {
            self.flags = try change(self.flagsStore())
            self.flagsStatus.text = nil
        } catch {
            self.flags.killSwitch()
            self.stopTrackedRequests()
            _ = try? self.ledger().quiesceAccount()
            self.flagsStatus.text = self.text("TasksUnavailable")
        }
        if !self.flags.masterEnabled { self.stopTrackedRequests() }
        self.rebuildFlagsStack()
        self.updateAccountTools()
    }
    @objc private func masterFlagChanged(_ sender: UISwitch) {
        if !sender.isOn { self.activateKillSwitch(); return }
        guard self.toolsActive else { self.rebuildFlagsStack(); return }
        self.saveFlagChange { try $0.enableMaster() }
    }
    @objc private func moduleFlagChanged(_ sender: UISwitch) {
        guard ToolsModule.allCases.indices.contains(sender.tag) else { return }
        if sender.isOn && !self.toolsActive { self.rebuildFlagsStack(); return }
        let module = ToolsModule.allCases[sender.tag]
        if sender.isOn { self.flags.enabledModules.insert(module) }
        else {
            self.flags.enabledModules.remove(module)
            if module == .account { self.clearBackupPreview() }
            if module == .inbox { self.clearInboxView() }
            if module == .group { self.clearGroupWorkspace() }
            if module == .ai { self.stopAIRequest() }
            if module == .bot { self.stopBotRequest() }
            if module == .automation {
                self.clearRuleReview()
                self.automationStatus.text = nil
                self.rulePeer.text = nil
                self.ruleKeyword.text = nil
                self.ruleReply.text = nil
            }
            if module == .proxy {
                self.pendingProxies.removeAll()
                self.pendingProxySummary = nil
                self.proxyTestResults.removeAll()
                self.proxyStatusKey = nil
            }
            if module == .content { self.mediaReviewRequest = nil; self.mediaSelectionID = nil; self.clearPublishLookup(); self.clearPublishSelection(); self.publishStatus.text = nil }
            if module == .story { self.mediaReviewRequest = nil; self.mediaSelectionID = nil; self.clearStoryTargetLookup() }
            if module == .crm {
                self.closeCRM()
                self.cancelCRMWriteReview()
                self.pendingImport.removeAll()
                self.pendingRestore = nil
            }
        }
        let enabled = sender.isOn
        self.saveFlagChange { try $0.setModule(module, enabled: enabled) }
    }
    private func stopTrackedRequests() {
        self.clearBackupPreview()
        self.mediaSelectionID = nil
        self.campaignWorker.cancelRequested = true
        self.campaignRunning = false
        self.automationDisposable?.dispose()
        self.automationDisposable = nil
        self.clearRuleReview()
        self.stopProviderRequests()
        self.clearPublishLookup()
        self.clearPublishSelection()
        self.clearGroupWorkspace()
        self.campaignDisposable?.dispose()
        self.campaignDisposable = nil
        self.closeCRM()
        self.cancelCRMWriteReview()
        self.pendingImport.removeAll()
        self.pendingRestore = nil
        self.pendingProxies.removeAll()
        self.pendingProxySummary = nil
        self.proxyTestResults.removeAll()
        self.proxyStatusKey = nil
        self.clearInboxView()
        self.clearTaskReview()
        self.clearStudioSnapshots()
        self.clearStoryTargetLookup()
        self.analyticsRequest = nil
        self.analyticsStatus.text = nil
        self.accountMetaLoadGeneration += 1
        self.accountMetaRequest = nil
        self.accountMetaStatus.text = nil
    }
    @objc private func activateKillSwitch() {
        self.flags.killSwitch()
        self.stopTrackedRequests()
        var saved = false
        var quiesced = false
        do {
            try self.flagsStore().killSwitch()
            self.flags = try self.flagsStore().flags()
            saved = true
        } catch { }
        // A flag persistence failure must not skip local task shutdown.
        do { _ = try self.ledger().quiesceAccount(); quiesced = true }
        catch { }
        self.flagsStatus.text = self.text(saved && quiesced ? "KillSwitchDone" : "TasksUnavailable")
        self.rebuildFlagsStack()
        self.updateAccountTools()
    }
    /// Explicit local erasure only; deleting a stored credential is not
    /// revoking a remote bot, API key or Telegram login session.
    private static func eraseLocalProviderCredentials(accountID: Int64) -> Bool {
        var identities: [(String, String)] = [("sg-business-bot", String(accountID))]
        identities += AIProvider.allCases.map { ("sg-business-ai", "\(accountID):\($0.rawValue)") }
        var ok = true
        for (service, account) in identities {
            let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                        kSecAttrService as String: service,
                                        kSecAttrAccount as String: account]
            let result = SecItemDelete(query as CFDictionary)
            if result != errSecSuccess && result != errSecItemNotFound { ok = false }
        }
        return ok
    }

    @objc private func purgeAccountData() {
        guard self.toolsActive, !self.mediaBusy, !self.crmBusy, !self.campaignRunning else { return }
        if !self.purgeArmed {
            self.purgeArmed = true
            self.updateAccountTools()
            return
        }
        self.purgeArmed = false
        // Explicit erase stops local work for this account before removing files.
        // Reopen the account context to use Business Suite again.
        self.invalidateBusinessAccount()
        let accountID = self.accountID
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var ok = false
            do {
                let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                let directories = AccountLifecycle.Directories(
                    ledger: base.appendingPathComponent("SGToolsLedger-v1", isDirectory: true),
                    crm: base.appendingPathComponent("SGCRM-v1", isDirectory: true),
                    inbox: base.appendingPathComponent("SGToolsInbox-v1", isDirectory: true),
                    content: base.appendingPathComponent("SGToolsContent-v1", isDirectory: true),
                    automation: base.appendingPathComponent("SGToolsAutomation-v1", isDirectory: true),
                    groups: base.appendingPathComponent("SGToolsGroups-v1", isDirectory: true),
                    aiUsage: base.appendingPathComponent("SGToolsAI-v1", isDirectory: true),
                    media: base.appendingPathComponent("SGToolsMedia-v1", isDirectory: true),
                    metadata: base.appendingPathComponent("SGToolsMeta-v1", isDirectory: true))
                // The local gate has already been invalidated. Do not let a
                // corrupt ledger prevent the explicitly requested data erase.
                try AccountLifecycle.purge(accountID: accountID, directories: directories)
                ok = true
            } catch { ok = false }
            let keysRemoved = Self.eraseLocalProviderCredentials(accountID: accountID)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.accountMeta.removeValue(forKey: accountID)
                self.accountLabel.text = nil
                self.accountGroup.text = nil
                self.flagsStatus.text = self.text(ok && keysRemoved ? "PurgeLocalDone" : "PurgeLocalPartial")
                self.crmPanel?.reload()
                self.updateAccountTools()
            }
        }
    }
    func moduleEnabled(_ module: ToolsModule) -> Bool {
        guard self.toolsActive, self.flags.isEnabled(module), let store = try? self.flagsStore() else { return false }
        return !store.isStoppedInProcess()
    }

    @objc private func refreshSummary() {
        self.generation += 1
        let generation = self.generation
        guard SGSimpleSettings.shared.businessToolsEnabled, self.accountGate.allows(accountID: self.accountID) else { self.state = .disabled; self.renderSummary(); return }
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

    private var toolsActive: Bool {
        SGSimpleSettings.shared.businessToolsEnabled && self.accountGate.allows(accountID: self.accountID) && self.primaryID == self.accountID
    }

    private func updateAccountTools() {
        self.startAutomationCoordinator()
        if !self.moduleEnabled(.account) { self.clearBackupPreview() }
        if !self.moduleEnabled(.automation), self.ruleReviewRequest != nil || !self.reviewedRules.isEmpty || self.ruleActivity.text != nil { self.clearRuleReview() }
        if !self.moduleEnabled(.group), self.groupRequestID != nil || self.groupRosterLoaded || self.createdGroupInvite != nil || self.selectedGroupPeer != nil { self.clearGroupWorkspace() }
        let theme = self.presentationData.theme
        if !self.moduleEnabled(.content) {
            self.clearPublishLookup(); self.clearPublishSelection(); self.publishStatus.text = nil
            self.contentRequest = nil; self.contentSnapshot = nil; self.clearContentRows()
        }
        if !self.moduleEnabled(.story) { self.clearStoryTargetLookup(); self.storyRequest = nil; self.storySnapshot = nil; self.clearStoryRows() }
        if !self.moduleEnabled(.task) { self.clearTaskReview() }
        if !self.moduleEnabled(.analytics) { self.analyticsRequest = nil; self.analyticsStatus.text = nil }
        if !self.moduleEnabled(.crm) {
            self.closeCRM()
            self.cancelCRMWriteReview()
        }
        if !self.moduleEnabled(.inbox), self.inboxOverviewVisible || self.inboxRequestID != nil || !self.inboxEntries.isEmpty || !self.inboxReplies.isEmpty || !self.inboxQuery.isEmpty || self.inboxSearchField.text != nil || self.quickReplyTitle.text != nil || self.quickReplyText.text != nil { self.clearInboxView() }
        if !self.moduleEnabled(.ai), self.aiTask != nil || self.aiDraftAdmission != nil || !self.aiOutput.isEmpty { self.stopAIRequest() }
        if !self.moduleEnabled(.bot), self.botTask != nil { self.stopBotRequest() }
        self.crmButton.setTitle(self.crmText(self.crmPanel == nil ? "Title" : "Close"), for: .normal)
        self.crmButton.tintColor = theme.list.itemAccentColor
        self.crmButton.isEnabled = self.moduleEnabled(.crm)
        for (button, key) in [(self.crmImport, "Import"), (self.crmConfirmImport, "ConfirmImport"), (self.crmExportCSV, "ExportCSV"), (self.crmExportXLSX, "ExportXLSX"), (self.crmBackup, "Backup"), (self.crmRestore, "Restore"), (self.crmRestoreConfirm, "RestoreConfirm")] {
            button.tintColor = theme.list.itemAccentColor
            button.setTitle(self.crmText(key), for: .normal)
            button.isEnabled = self.moduleEnabled(.crm) && !self.crmBusy
        }
        self.crmConfirmImport.isHidden = self.pendingImport.isEmpty
        self.crmRestoreConfirm.isHidden = (self.pendingRestore?.readyCount ?? 0) == 0
        self.crmRestoreConfirm.isEnabled = self.moduleEnabled(.crm) && !self.crmBusy
        self.crmRestore.isEnabled = self.moduleEnabled(.crm) && !self.crmBusy
        self.crmStatus.textColor = theme.list.itemSecondaryTextColor
        self.crmStatus.isHidden = self.crmStatus.text == nil
        self.crmPanel?.applyColors(primary: theme.list.itemPrimaryTextColor, accent: theme.list.itemAccentColor)
        self.groupHeading.text = self.text("Groups")
        self.groupHeading.textColor = theme.list.itemPrimaryTextColor
        self.groupSearch.placeholder = self.text("GroupSearch")
        self.groupSearch.textColor = theme.list.itemPrimaryTextColor
        self.groupChooseExisting.setTitle(self.text("GroupChooseExisting"), for: .normal)
        self.groupChooseExisting.tintColor = theme.list.itemAccentColor
        self.groupChooseExisting.isEnabled = self.moduleEnabled(.group) && self.groupRequestID == nil
        self.groupSearch.isEnabled = self.moduleEnabled(.group) && self.groupRequestID == nil
        self.groupStatus.textColor = theme.list.itemSecondaryTextColor
        self.groupStatus.isHidden = self.groupStatus.text == nil
        for (button, key) in [(self.groupCheck, "GroupCheck"), (self.groupManaged, "GroupStoryChannels"), (self.groupOpenRequests, "GroupOpenRequests"), (self.groupOpenInfo, "GroupOpenInfo")] {
            button.tintColor = theme.list.itemAccentColor
            button.setTitle(self.text(key), for: .normal)
            button.isEnabled = self.moduleEnabled(.group) && self.groupRequestID == nil
        }
        self.groupTitle.placeholder = self.text("GroupTitle")
        self.groupTitle.isEnabled = self.moduleEnabled(.group) && self.groupRequestID == nil
        for (button, key) in [(self.groupCreateChannel, "GroupCreateChannel"), (self.groupCreateGroup, "GroupCreateGroup"), (self.groupInvite, "GroupInvite"), (self.groupJoin, "GroupJoin"), (self.groupMembers, "GroupMembers"), (self.groupJoinRequest, "GroupJoinRequest")] {
            button.tintColor = theme.list.itemAccentColor
            button.setTitle(self.text(key), for: .normal)
            button.isEnabled = self.moduleEnabled(.group) && self.groupRequestID == nil
        }
        for (button, key) in [(self.groupRoster, "GroupRoster"), (self.groupRosterFilter, self.groupRosterAdminOnly ? "GroupRosterAdminOnly" : "GroupRosterAll"), (self.groupRosterPrevious, "TaskPrevious"), (self.groupRosterNext, "ContentNext"), (self.groupCopyInvite, "GroupCopyInvite")] {
            button.setTitle(self.text(key), for: .normal)
            button.tintColor = theme.list.itemAccentColor
            button.isEnabled = self.moduleEnabled(.group) && self.groupRequestID == nil
        }
        self.groupJoin.setTitle(self.text("GroupNativeJoin"), for: .normal)
        self.groupCopyInvite.isHidden = self.createdGroupInvite == nil
        self.groupRosterRows.isUserInteractionEnabled = self.moduleEnabled(.group) && self.groupRequestID == nil
        self.groupRosterStatus.textColor = theme.list.itemSecondaryTextColor
        self.groupRosterStatus.isHidden = self.groupRosterStatus.text == nil
        self.aiHeading.text = self.text("AI")
        self.aiHeading.textColor = theme.list.itemPrimaryTextColor
        self.aiModel.placeholder = self.text("AIModel")
        self.aiBaseURL.placeholder = self.text("AIBaseURL")
        self.aiKey.placeholder = self.text("AIKey")
        self.aiInput.textColor = theme.list.itemPrimaryTextColor
        self.aiInput.layer.borderColor = theme.list.itemBlocksSeparatorColor.cgColor
        self.aiStatus.textColor = theme.list.itemSecondaryTextColor
        self.aiStatus.isHidden = self.aiStatus.text == nil
        self.aiSaveDraft.isHidden = self.aiOutput.isEmpty
        for (button, key) in [(self.aiGenerate, "AIGenerate"), (self.aiSaveDraft, "AISaveDraft")] {
            button.tintColor = theme.list.itemAccentColor
            button.setTitle(self.text(key), for: .normal)
            button.isEnabled = self.moduleEnabled(.ai) && !self.aiBusy && self.aiDraftSaveRequest == nil
        }
        self.aiSaveDraft.isEnabled = self.aiSaveDraft.isEnabled && !self.aiOutput.isEmpty && self.aiSavedOutput != self.aiOutput
        self.aiProvider.isEnabled = self.moduleEnabled(.ai) && !self.aiBusy && self.aiDraftSaveRequest == nil
        self.updateAITaskMenu()
        for field in [self.aiModel, self.aiKey] { field.isEnabled = self.moduleEnabled(.ai) && !self.aiBusy }
        self.aiBaseURL.isEnabled = self.moduleEnabled(.ai) && !self.aiBusy && self.aiProviderValue == .compatible
        self.aiInput.isEditable = self.moduleEnabled(.ai) && !self.aiBusy
        self.publishHeading.text = self.text("Publish")
        self.publishHeading.textColor = theme.list.itemPrimaryTextColor
        self.publishDestination.placeholder = self.text("PublishSingleDestination")
        self.publishText.textColor = theme.list.itemPrimaryTextColor
        self.publishText.layer.borderColor = theme.list.itemBlocksSeparatorColor.cgColor
        self.publishStatus.textColor = theme.list.itemSecondaryTextColor
        self.publishStatus.isHidden = self.publishStatus.text == nil
        self.publishButton.tintColor = theme.list.itemAccentColor
        self.publishChooseChat.setTitle(self.text("PublishChooseChat"), for: .normal)
        self.publishChooseChat.tintColor = theme.list.itemAccentColor
        self.publishChooseChat.isEnabled = self.moduleEnabled(.content) && self.publishLookupID == nil
        self.publishButton.setTitle(self.text("PublishOpenNative"), for: .normal)
        self.publishButton.isEnabled = self.moduleEnabled(.content) && self.publishLookupID == nil
        self.publishDestination.isEnabled = self.moduleEnabled(.content) && self.publishLookupID == nil
        self.publishText.isEditable = self.moduleEnabled(.content) && self.publishLookupID == nil
        self.contentUseDraft.setTitle(self.text("ContentUseDraftText"), for: .normal)
        self.contentUseDraft.tintColor = theme.list.itemAccentColor
        self.contentUseDraft.isEnabled = self.moduleEnabled(.content) && !self.mediaBusy && self.contentRequest == nil && self.publishLookupID == nil
        self.publishText.accessibilityLabel = self.text("PublishLocalText")
        if self.moduleEnabled(.content), self.publishStatus.text == nil { self.publishStatus.text = self.text("PublishNativeReview") }
        self.publishStatus.isHidden = self.publishStatus.text == nil
        self.taskHeading.text = self.text("Tasks")
        self.taskHeading.textColor = theme.list.itemPrimaryTextColor
        self.taskStatus.textColor = theme.list.itemSecondaryTextColor
        self.taskStatus.isHidden = self.taskStatus.text == nil
        self.taskRefresh.tintColor = theme.list.itemAccentColor
        self.taskRefresh.setTitle(self.text("TasksRefresh"), for: .normal)
        self.taskRefresh.isEnabled = self.moduleEnabled(.task)
        self.taskReviewRows.textColor = theme.list.itemPrimaryTextColor
        self.taskReviewRows.isHidden = self.taskReviewRows.text == nil
        self.taskReviewNext.tintColor = theme.list.itemAccentColor
        self.taskReviewNext.setTitle(self.text("ContentNext"), for: .normal)
        self.taskReviewNext.isEnabled = self.moduleEnabled(.task) && self.taskReviewRequest == nil
        self.automationHeading.text = self.text("Automation")
        self.automationHeading.textColor = theme.list.itemPrimaryTextColor
        self.automationNote.text = self.text("AutomationNote")
        self.automationNote.textColor = theme.list.itemSecondaryTextColor
        self.automationStatus.textColor = theme.list.itemSecondaryTextColor
        self.automationStatus.isHidden = self.automationStatus.text == nil
        self.automationCreate.tintColor = theme.list.itemAccentColor
        self.automationCreate.setTitle(self.text("AutomationCreate"), for: .normal)
        self.automationCreate.isEnabled = self.moduleEnabled(.automation) && self.ruleReviewRequest == nil
        self.automationNativeBusiness.setTitle(self.text("AutomationNativeBusiness"), for: .normal)
        self.automationNativeBusiness.tintColor = theme.list.itemAccentColor
        self.automationNativeBusiness.isEnabled = self.moduleEnabled(.automation)
        self.flagsHeading.text = self.text("Flags")
        self.flagsHeading.textColor = theme.list.itemPrimaryTextColor
        self.flagsStatus.textColor = theme.list.itemSecondaryTextColor
        self.flagsStatus.isHidden = self.flagsStatus.text == nil
        self.killButton.tintColor = theme.list.itemDestructiveColor
        self.killButton.setTitle(self.text("KillSwitch"), for: .normal)
        self.purgeButton.tintColor = theme.list.itemDestructiveColor
        self.purgeButton.setTitle(self.text(self.purgeArmed ? "PurgeConfirm" : "Purge"), for: .normal)
        self.inboxHeading.text = self.text("Inbox")
        self.inboxHeading.textColor = theme.list.itemPrimaryTextColor
        self.inboxStatus.textColor = theme.list.itemSecondaryTextColor
        self.inboxStatus.isHidden = self.inboxStatus.text == nil
        self.inboxSync.tintColor = theme.list.itemAccentColor
        self.inboxSync.setTitle(self.text("InboxSync"), for: .normal)
        self.inboxSync.isEnabled = self.moduleEnabled(.inbox) && self.inboxRequestID == nil
        self.contentHeading.text = self.text("Content")
        self.contentHeading.textColor = theme.list.itemPrimaryTextColor
        self.contentTitle.placeholder = self.text("ContentTitle")
        self.contentTitle.isEnabled = self.moduleEnabled(.content) && !self.mediaBusy && self.contentRequest == nil
        self.contentBody.isEditable = self.moduleEnabled(.content) && !self.mediaBusy && self.contentRequest == nil
        self.contentBody.textColor = theme.list.itemPrimaryTextColor
        self.contentBody.layer.borderColor = theme.list.itemBlocksSeparatorColor.cgColor
        self.contentBody.accessibilityLabel = self.text("ContentBody")
        self.contentDate.isEnabled = self.moduleEnabled(.content) && !self.mediaBusy && self.contentRequest == nil
        self.contentDate.accessibilityLabel = self.text("ContentLocalDate")
        self.contentDraftRows.isUserInteractionEnabled = self.moduleEnabled(.content) && !self.mediaBusy && self.contentRequest == nil
        self.contentStatus.textColor = theme.list.itemSecondaryTextColor
        self.contentStatus.isHidden = self.contentStatus.text == nil
        for (button, key) in [(self.contentSave, "ContentSave"), (self.contentTemplate, "ContentTemplate"), (self.contentUpdateTemplate, "ContentUpdateTemplate"), (self.contentMedia, "ContentMedia"), (self.contentClearMedia, "ContentClearMedia"), (self.contentPlan, "ContentPlan"), (self.contentList, "ContentList"), (self.contentNew, "ContentEditorNew"), (self.contentUnplan, "ContentUnplan"), (self.contentDelete, self.contentDeleteArmed ? "ContentDeleteConfirm" : "ContentDelete"), (self.contentNext, "ContentNext"), (self.contentPrevious, "TaskPrevious")] {
            button.tintColor = theme.list.itemAccentColor
            button.setTitle(self.text(key), for: .normal)
            button.isEnabled = self.moduleEnabled(.content) && !self.mediaBusy && self.contentRequest == nil
        }
        self.contentMediaCount.text = self.text("ContentMediaCount") + ": " + String(self.contentMediaRefs.count) + "/10"
        self.contentMediaCount.textColor = theme.list.itemSecondaryTextColor
        self.contentReviewMedia.setTitle(self.text("MediaReview"), for: .normal)
        self.contentReviewMedia.tintColor = theme.list.itemAccentColor
        self.contentReviewMedia.isEnabled = self.mediaReviewRequest == nil && self.studioMediaReviewIsActive(forStory: false, refs: self.contentMediaRefs)
        self.contentMedia.isEnabled = self.moduleEnabled(.content) && !self.mediaBusy && self.contentRequest == nil && self.contentMediaRefs.count < 10
        self.contentClearMedia.isHidden = self.contentMediaRefs.isEmpty
        self.contentDelete.isHidden = self.reviewedDraft == nil && self.reviewedTemplate == nil
        self.contentUpdateTemplate.isHidden = self.reviewedTemplate == nil
        self.contentUnplan.isHidden = self.reviewedDraft?.plannedAt == nil
        self.storyHeading.text = self.text("Story")
        self.storyHeading.textColor = theme.list.itemPrimaryTextColor
        self.storyCaption.placeholder = self.text("StoryCaption")
        self.storyCaption.isEnabled = self.moduleEnabled(.story) && !self.mediaBusy && self.storyRequest == nil
        self.storyPrivacy.isEnabled = self.moduleEnabled(.story) && !self.mediaBusy && self.storyRequest == nil
        self.storyPrivacy.setTitle(self.text("StoryContacts"), forSegmentAt: 0)
        self.storyPrivacy.setTitle(self.text("StoryCloseFriends"), forSegmentAt: 1)
        self.storyPrivacy.setTitle(self.text("StoryEveryone"), forSegmentAt: 2)
        self.storyDuration.isEnabled = self.moduleEnabled(.story) && !self.mediaBusy && self.storyRequest == nil
        self.storyRows.isUserInteractionEnabled = self.moduleEnabled(.story) && !self.mediaBusy && self.storyRequest == nil
        self.storyStatus.textColor = theme.list.itemSecondaryTextColor
        self.storyStatus.isHidden = self.storyStatus.text == nil
        for (button, key) in [(self.storyCheck, "StoryCheck"), (self.storySave, "StorySave"), (self.storyOpen, "StoryOpenNative"), (self.storyChannelOpen, "StoryOpenChannel"), (self.storyNew, "StoryNew"), (self.storyList, "StoryList"), (self.storyNext, "ContentNext"), (self.storyPrevious, "TaskPrevious"), (self.storyAttach, "StoryAttach"), (self.storyPickMedia, "StoryPickMedia"), (self.storyCopyCaption, "StoryCopyCaption"), (self.storyClearMedia, "StoryClearMedia"), (self.storyDelete, self.storyDeleteArmed ? "ContentDeleteConfirm" : "ContentDelete")] {
            button.tintColor = theme.list.itemAccentColor
            button.setTitle(self.text(key), for: .normal)
            button.isEnabled = self.moduleEnabled(.story) && !self.mediaBusy && self.storyRequest == nil
        }
        self.storyOpen.isEnabled = self.moduleEnabled(.story) && !self.mediaBusy && self.storyRequest == nil && self.storyTargetRequest == nil && self.openNativeStory != nil
        self.storyChannelOpen.isEnabled = self.storyOpen.isEnabled
        self.storyPickMedia.isEnabled = self.moduleEnabled(.story) && !self.mediaBusy && self.storyRequest == nil && self.storyMediaRefs.count < 10
        self.storyMediaCount.text = self.text("StoryMediaCount") + ": " + String(self.storyMediaRefs.count) + "/10"
        self.storyMediaCount.textColor = theme.list.itemSecondaryTextColor
        self.storyReviewMedia.setTitle(self.text("MediaReview"), for: .normal)
        self.storyReviewMedia.tintColor = theme.list.itemAccentColor
        self.storyReviewMedia.isEnabled = self.mediaReviewRequest == nil && self.studioMediaReviewIsActive(forStory: true, refs: self.storyMediaRefs)
        self.storyMediaCount.font = .preferredFont(forTextStyle: .footnote)
        self.storyMediaCount.adjustsFontForContentSizeCategory = true
        self.storyMediaCount.numberOfLines = 0
        self.storyDelete.isHidden = self.reviewedStory == nil
        self.storyAttach.isEnabled = self.moduleEnabled(.story) && !self.mediaBusy && self.storyRequest == nil && !self.contentMediaRefs.isEmpty
        self.storyClearMedia.isHidden = self.storyMediaRefs.isEmpty
        self.campaignHeading.text = self.text("Campaign")
        self.campaignHeading.textColor = theme.list.itemPrimaryTextColor
        self.campaignPurpose.placeholder = self.text("CampaignPurpose")
        self.campaignPurpose.isEnabled = self.moduleEnabled(.campaign)
        self.campaignTemplate.textColor = theme.list.itemPrimaryTextColor
        self.campaignTemplate.layer.borderColor = theme.list.itemBlocksSeparatorColor.cgColor
        self.campaignTemplate.isEditable = self.moduleEnabled(.campaign)
        self.campaignStatus.textColor = theme.list.itemSecondaryTextColor
        self.campaignStatus.isHidden = self.campaignStatus.text == nil
        for (button, key) in [(self.campaignPreview, "CampaignPreview"), (self.campaignRun, "CampaignRun"), (self.campaignStop, "CampaignStop")] {
            button.tintColor = theme.list.itemAccentColor
            button.setTitle(self.text(key), for: .normal)
            button.isEnabled = self.moduleEnabled(.campaign)
        }
        for (button, key) in [(self.taskPause, "TaskPause"), (self.taskCancel, "TaskCancel"), (self.taskExport, "TaskExport")] {
            button.tintColor = theme.list.itemAccentColor
            button.setTitle(self.text(key), for: .normal)
            button.isEnabled = self.moduleEnabled(.task)
        }
        self.botHeading.text = self.text("Bot")
        self.botHeading.textColor = theme.list.itemPrimaryTextColor
        self.botToken.placeholder = self.text("BotToken")
        self.botWebhook.placeholder = self.text("BotWebhook")
        self.rulePeer.placeholder = self.text("RulePeer")
        self.rulePeer.accessibilityLabel = self.text("RulePeer")
        self.ruleKeyword.placeholder = self.text("RuleKeyword")
        self.ruleReply.placeholder = self.text("RuleReply")
        for field in [self.botToken, self.botWebhook] { field.isEnabled = self.moduleEnabled(.bot) && self.botTask == nil }
        for field in [self.rulePeer, self.ruleKeyword, self.ruleReply] { field.isEnabled = self.moduleEnabled(.automation) }
        self.botStatus.textColor = theme.list.itemSecondaryTextColor
        self.botStatus.isHidden = self.botStatus.text == nil
        for (button, key) in [(self.botCheck, "BotCheck"), (self.botSetWebhook, "BotSetWebhook"), (self.botDetach, "BotDetach")] {
            button.tintColor = theme.list.itemAccentColor
            button.setTitle(self.text(key), for: .normal)
            button.isEnabled = self.moduleEnabled(.bot) && self.botTask == nil
        }
        for (button, key) in [(self.ruleCreate, "RuleCreate"), (self.ruleTest, "RuleTest"), (self.ruleList, "RuleList"), (self.ruleDelete, "RuleDelete"), (self.rulePause, "TakeoverPause"), (self.ruleResume, "TakeoverResume")] {
            button.tintColor = theme.list.itemAccentColor
            button.setTitle(self.text(key), for: .normal)
            button.isEnabled = self.moduleEnabled(.automation) && self.ruleReviewRequest == nil
        }
        self.updateRuleReviewControls()
        self.quickReplyTitle.placeholder = self.text("QuickReplyTitle")
        self.quickReplyText.placeholder = self.text("QuickReplyText")
        for field in [self.quickReplyTitle, self.quickReplyText] { field.isEnabled = self.moduleEnabled(.inbox) }
        self.quickReplySave.tintColor = theme.list.itemAccentColor
        self.quickReplySave.setTitle(self.text("QuickReplySave"), for: .normal)
        self.quickReplySave.isEnabled = self.moduleEnabled(.inbox) && self.inboxRequestID == nil
        self.updateInboxControls()
        self.backupPreview.tintColor = theme.list.itemAccentColor
        self.backupPreview.setTitle(self.text("BackupPreview"), for: .normal)
        self.backupPreview.isEnabled = self.moduleEnabled(.account) && self.backupPreviewRequest == nil
        self.crmMapping.placeholder = self.crmText("Mapping")
        self.crmMapping.isEnabled = self.moduleEnabled(.crm)
        self.taskRetry.tintColor = theme.list.itemAccentColor
        self.taskRetry.setTitle(self.text("TaskRetryUnavailable"), for: .normal)
        self.taskRetry.isEnabled = false
        self.updateTaskControls()
        self.updateWorkspacePresentation()
        self.accountHeading.text = self.text("Accounts")
        self.accountSearch.placeholder = self.text("AccountSearch")
        self.accountLabel.placeholder = self.text("AccountLabel")
        self.accountGroup.placeholder = self.text("AccountGroup")
        for field in [self.accountSearch, self.accountLabel, self.accountGroup] {
            field.textColor = theme.list.itemPrimaryTextColor
            field.isEnabled = self.moduleEnabled(.account)
        }
        self.saveAccountMeta.tintColor = theme.list.itemAccentColor
        self.saveAccountMeta.setTitle(self.text("SaveAccountMeta"), for: .normal)
        self.saveAccountMeta.isEnabled = self.moduleEnabled(.account) && self.accountMetaRequest == nil
        self.accountMetaStatus.numberOfLines = 0
        self.accountMetaStatus.font = .preferredFont(forTextStyle: .footnote)
        self.accountMetaStatus.adjustsFontForContentSizeCategory = true
        self.accountMetaStatus.textColor = theme.list.itemSecondaryTextColor
        self.accountMetaStatus.isHidden = self.accountMetaStatus.text == nil
        self.accountLabel.isEnabled = self.saveAccountMeta.isEnabled
        self.accountGroup.isEnabled = self.saveAccountMeta.isEnabled
        self.testProxy.tintColor = theme.list.itemAccentColor
        self.testProxy.setTitle(self.text("TestProxy"), for: .normal)
        self.testProxy.isHidden = self.pendingProxies.isEmpty
        self.testProxy.isEnabled = self.moduleEnabled(.proxy) && !self.proxyBusy && !self.pendingProxies.isEmpty
        self.accountHeading.textColor = theme.list.itemPrimaryTextColor
        for label in [self.backupNote, self.proxyNote, self.proxyStatus] { label.textColor = theme.list.itemSecondaryTextColor }
        var backupText = self.text("BackupNote")
        if let key = self.backupPreviewStatusKey { backupText += "\n\n" + self.text(key) }
        if let entries = self.backupPreviewEntries, !entries.isEmpty { backupText += "\n" + entries.joined(separator: "\n") }
        self.backupNote.text = backupText
        self.proxyNote.text = self.text("ProxyNote")
        for (button, key) in [(self.accountSettings, "AccountSettings"), (self.accountAdd, "AccountAddNative"), (self.accountEditProfile, "AccountEditProfile"), (self.backup, "Backup"), (self.security, "Security"), (self.proxy, "Proxy"), (self.importProxy, "ImportProxy"), (self.saveProxy, "SaveProxy")] {
            button.tintColor = theme.list.itemAccentColor
            button.setTitle(self.text(key), for: .normal)
            let isProxy = button === self.proxy || button === self.importProxy || button === self.saveProxy
            button.isEnabled = button === self.security ? self.toolsActive : self.moduleEnabled(isProxy ? .proxy : .account)
        }
        self.saveProxy.isHidden = self.pendingProxies.isEmpty
        self.saveProxy.isEnabled = self.moduleEnabled(.proxy) && !self.proxyBusy && !self.pendingProxies.isEmpty
        self.importProxy.isEnabled = self.moduleEnabled(.proxy) && !self.proxyBusy
        if !self.pendingProxies.isEmpty {
            let lines = self.pendingProxies.prefix(10).map { profile in profile.redactedDescription + (self.proxyTestResults[profile.dedupeKey].map { " · " + $0 } ?? "") }
            self.proxyStatus.text = self.text("ProxyPreview") + " (" + String(self.pendingProxies.count) + ")" + (self.pendingProxySummary.map { "\n" + $0 } ?? "") + "\n" + lines.joined(separator: "\n")
        } else {
            self.proxyStatus.text = self.proxyStatusKey.map { self.text($0) }
        }
        self.proxyStatus.isHidden = self.proxyStatus.text == nil
        self.updateAccountRows()
    }

    private func updateAccountRows() {
        // Account list construction is only needed when its page is visible.
        guard let selected = self.selectedModule, self.screens.indices.contains(selected),
              self.screens[selected].module == .account else { return }
        let theme = self.presentationData.theme
        for view in self.accountRows.arrangedSubviews { self.accountRows.removeArrangedSubview(view); view.removeFromSuperview() }
        guard SGSimpleSettings.shared.businessToolsEnabled else { return }
        let ids = ToolsAccountRoster.orderedIDs(self.accounts.map { $0.account.id.int64 }, current: self.primaryID)
        if ids.isEmpty {
            let label = UILabel(); label.numberOfLines = 0; label.textColor = theme.list.itemSecondaryTextColor; label.text = self.text("NoAccounts")
            self.accountRows.addArrangedSubview(label)
        }
        for id in ids {
            guard let info = self.accounts.first(where: { $0.account.id.int64 == id }) else { continue }
            guard ToolsAccountMetaStore.matches(query: self.accountSearch.text ?? "", name: info.peer.debugDisplayTitle, meta: self.accountMeta[id]) else { continue }
            let button = UIButton(type: .system)
            button.contentHorizontalAlignment = .leading
            button.tintColor = theme.list.itemAccentColor
            button.titleLabel?.font = .preferredFont(forTextStyle: .body)
            button.titleLabel?.adjustsFontForContentSizeCategory = true
            button.titleLabel?.numberOfLines = 0
            let name = info.peer.debugDisplayTitle
            let environment = self.text(info.account.testingEnvironment ? "TestAccount" : "ProductionAccount")
            let meta = self.accountMeta[id]
            let metaText = [meta?.label ?? "", meta?.group ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
            button.setTitle(name + " · " + environment + (metaText.isEmpty ? "" : " · " + metaText) + (id == self.primaryID ? " · " + self.text("CurrentAccount") : ""), for: .normal)
            button.isEnabled = self.moduleEnabled(.account) && ToolsAccountRoster.canSwitch(to: id, current: self.primaryID, available: ids, enabled: true)
            button.addAction(UIAction { [weak self] _ in self?.switchAccount(id) }, for: .touchUpInside)
            self.accountRows.addArrangedSubview(button)
        }
        if !ids.isEmpty && self.accountRows.arrangedSubviews.isEmpty {
            let empty = UILabel()
            empty.numberOfLines = 0
            empty.font = .preferredFont(forTextStyle: .body)
            empty.adjustsFontForContentSizeCategory = true
            empty.textColor = theme.list.itemSecondaryTextColor
            empty.text = self.text("AccountNoMatches")
            self.accountRows.addArrangedSubview(empty)
        }
    }

    @objc private func accountSearchChanged() { self.updateAccountRows() }

    private func updateAITaskMenu() {
        self.aiTaskPicker.setTitle(self.text("AITaskSelect") + ": " + self.text("AITask_" + self.selectedAITask.rawValue), for: .normal)
        self.aiTaskPicker.tintColor = self.presentationData.theme.list.itemAccentColor
        self.aiTaskPicker.isEnabled = self.moduleEnabled(.ai) && !self.aiBusy && self.aiDraftSaveRequest == nil
        self.aiTaskPicker.menu = UIMenu(children: AITask.allCases.map { task in
            UIAction(title: self.text("AITask_" + task.rawValue), state: self.selectedAITask == task ? .on : .off) { [weak self] _ in
                guard let self, self.moduleEnabled(.ai), !self.aiBusy, self.aiDraftSaveRequest == nil else { return }
                self.selectedAITask = task
                self.updateAITaskMenu()
            }
        })
    }

    private var aiProviderValue: AIProvider {
        [.openAI, .gemini, .claude, .deepSeek, .compatible][max(0, min(4, self.aiProvider.selectedSegmentIndex))]
    }
    @objc private func aiProviderChanged() {
        let provider = self.aiProviderValue
        self.stopAIRequest()
        self.aiBaseURL.text = provider.defaultBaseURL
        self.aiKey.text = provider == .compatible ? nil : self.keychainAIKey(provider: provider)
        self.aiStatus.text = provider == .compatible ? self.text("AICustomPrivacy") : nil
        self.aiBaseURL.isEnabled = provider == .compatible && self.moduleEnabled(.ai)
    }
    private func keychainAIKey(provider: AIProvider) -> String? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: "sg-business-ai",
                                    kSecAttrAccount as String: "\(self.accountID):\(provider.rawValue)",
                                    kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
    private func storeKeychainAIKey(_ key: String, provider: AIProvider) -> Bool {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                   kSecAttrService as String: "sg-business-ai",
                                   kSecAttrAccount as String: "\(self.accountID):\(provider.rawValue)"]
        let update: [String: Any] = [kSecValueData as String: Data(key.utf8)]
        let result = SecItemUpdate(base as CFDictionary, update as CFDictionary)
        if result == errSecSuccess { return true }
        guard result == errSecItemNotFound else { return false }
        var add = base
        add[kSecValueData as String] = Data(key.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }
    @objc private func generateAI() {
        guard self.moduleEnabled(.ai), !self.aiBusy, self.aiDraftSaveRequest == nil else { return }
        var config = AIConfig()
        config.provider = self.aiProviderValue
        config.baseURL = (self.aiBaseURL.text ?? "").trimmingCharacters(in: .whitespaces)
        config.model = (self.aiModel.text ?? "").trimmingCharacters(in: .whitespaces)
        let key = (self.aiKey.text ?? "").trimmingCharacters(in: .whitespaces)
        let input = self.aiInput.text ?? ""
        guard !key.isEmpty, !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let spec = try? AIRequestBuilder.build(config: config, task: self.selectedAITask, input: input, apiKey: key) else {
            self.aiStatus.text = self.text("AIInvalid")
            self.updateAccountTools()
            return
        }
        // A custom server never receives an automatically loaded provider key.
        // Its key stays in this editor only; no cross-host credential reuse.
        if config.provider != .compatible && !self.storeKeychainAIKey(key, provider: config.provider) {
            self.aiStatus.text = self.text("AIKeySaveFailed")
            self.updateAccountTools()
            return
        }
        do {
            let directory = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true).appendingPathComponent("SGToolsAI-v1", isDirectory: true)
            try AIUsageStore(directory: directory, accountID: self.accountID).reserve(limit: config.dailyRequestLimit)
        } catch {
            self.aiStatus.text = self.text("AILimit")
            self.updateAccountTools()
            return
        }
        self.aiBusy = true
        self.aiSavedOutput = nil
        self.aiOutput = ""
        self.aiStatus.text = self.text("AIGenerating")
        self.updateAccountTools()
        var request = URLRequest(url: spec.url, timeoutInterval: TimeInterval(spec.timeoutSeconds))
        request.httpMethod = "POST"
        request.httpBody = spec.body
        for (name, value) in spec.headers { request.setValue(value, forHTTPHeaderField: name) }
        let provider = config.provider
        let maxCharacters = config.maxOutputCharacters
        let requestID = UUID()
        self.aiRequestID = requestID
        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.httpShouldSetCookies = false
        sessionConfig.urlCredentialStorage = nil
        sessionConfig.urlCache = nil
        let delegate = SGBoundedAPIResponse(maximumBytes: 2 * 1024 * 1024) { [weak self] data in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.aiRequestID == requestID else { return }
                self.aiRequestID = nil
                self.aiTask = nil
                self.aiSession = nil
                self.aiBusy = false
                guard self.moduleEnabled(.ai) else { self.updateAccountTools(); return }
                if let data, let output = try? AIRequestBuilder.parseResponse(provider: provider, data: data, maxCharacters: maxCharacters) {
                    self.aiOutput = output
                    self.aiStatus.text = output
                } else {
                    // Transport errors may contain URLs or credentials. Do not display them.
                    self.aiStatus.text = self.text("AIError")
                }
                self.updateAccountTools()
            }
        }
        let session = URLSession(configuration: sessionConfig, delegate: delegate, delegateQueue: nil)
        self.aiSession = session
        self.aiTask = session.dataTask(with: request)
        self.aiTask?.resume()
    }
    @objc private func saveAIDraft() {
        guard self.moduleEnabled(.ai), !self.aiBusy, self.aiDraftSaveRequest == nil,
              !self.aiOutput.isEmpty, self.aiSavedOutput != self.aiOutput,
              let flags = try? self.flagsStore() else { return }
        let output = self.aiOutput, accountID = self.accountID, gate = self.accountGate
        let draft = ContentDraft(accountID: accountID, title: self.text("AIDraftTitle"), text: output)
        let request = UUID(), admission = AccountGate()
        self.aiDraftSaveRequest = request
        self.aiDraftAdmission = admission
        self.aiStatus.text = self.text("Loading")
        self.updateAccountTools()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let result = Result {
                try gate.withLocalAccess(accountID: accountID) {
                    guard admission.allows(accountID: accountID), flags.isEnabled(.ai) else { throw ToolsStoreError.authorizationRequired }
                    let directory = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true).appendingPathComponent("SGToolsContent-v1", isDirectory: true)
                    try ContentStore(directory: directory, accountID: accountID).saveDraft(draft)
                }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.aiDraftSaveRequest == request else { return }
                self.aiDraftSaveRequest = nil
                self.aiDraftAdmission = nil
                guard admission.allows(accountID: accountID), self.moduleEnabled(.ai), self.aiOutput == output else { self.updateAccountTools(); return }
                switch result {
                case .success:
                    self.aiSavedOutput = output
                    self.contentSnapshot = nil
                    self.aiStatus.text = self.text("AISaved") + "\n\n" + output
                case .failure:
                    self.aiStatus.text = self.text("AIError")
                }
                self.updateAccountTools()
            }
        }
    }

    private func clearPublishLookup() {
        self.publishLookupID = nil
        self.publishLookupDisposable?.dispose()
        self.publishLookupDisposable = nil
    }

    @objc private func useContentDraftText() {
        guard self.moduleEnabled(.content), self.publishLookupID == nil else { return }
        self.publishText.text = self.contentBody.text ?? ""
        self.publishStatus.text = self.text("PublishTextReady")
        self.updateAccountTools()
    }

    private func clearPublishSelection() {
        if self.selectedPublishPeer != nil {
            self.selectedPublishPeer = nil
            self.publishDestination.text = nil
        }
    }

    @objc private func publishDestinationEdited() {
        self.selectedPublishPeer = nil
    }

    private func contentPublishIsActive() -> Bool {
        guard let index = self.selectedModule, self.screens.indices.contains(index),
              self.screens[index].module == .content else { return false }
        return self.moduleEnabled(.content)
    }

    /// Native peer picker supports existing private groups and channels without
    /// usernames. Only one explicitly selected member chat may be reviewed.
    @objc private func choosePublishChat() {
        guard self.contentPublishIsActive(), self.publishLookupID == nil else { return }
        let picker = self.context.sharedContext.makePeerSelectionController(PeerSelectionControllerParams(
            context: self.context, filter: [.onlyWriteable, .onlyGroupsAndChannels, .excludeSecretChats, .doNotSearchMessages],
            hasContactSelector: false, hasGlobalSearch: false, title: self.text("PublishChooseChat")))
        picker.peerSelected = { [weak self, weak picker] peer, _ in
            guard let self, self.contentPublishIsActive(), self.publishLookupID == nil else { picker?.dismiss(); return }
            guard self.groupIsMember(peer) else {
                self.publishStatus.text = self.text("PublishMembershipRequired")
                picker?.dismiss()
                self.updateAccountTools()
                return
            }
            self.selectedPublishPeer = (peer.id, peer.debugDisplayTitle)
            self.publishDestination.text = peer.debugDisplayTitle
            self.publishStatus.text = self.text("PublishNativeReview")
            picker?.dismiss()
            self.updateAccountTools()
        }
        self.push(picker)
    }

    /// Open a native chat or its scheduled messages after an explicit review.
    /// Local drafts never become scheduled messages merely by opening this screen.
    @objc private func publishPost() {
        guard self.contentPublishIsActive(), self.publishLookupID == nil else { return }
        let destination = (self.publishDestination.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let reviewedText = self.publishText.text ?? ""
        guard reviewedText.utf8.count <= 65536 else { self.publishStatus.text = self.text("ContentInvalid"); self.updateAccountTools(); return }
        let selectedID = self.selectedPublishPeer.flatMap { $0.title.trimmingCharacters(in: .whitespacesAndNewlines) == destination ? $0.id : nil }
        var publicName: String?
        if selectedID == nil {
            guard !destination.contains(","), case .username(let name) = GroupLink.parse(destination) else {
                self.publishStatus.text = self.text("PublishSingleDestination")
                self.updateAccountTools()
                return
            }
            publicName = name
        }
        self.clearPublishLookup()
        let requestID = UUID()
        let disposable = MetaDisposable()
        self.publishLookupID = requestID
        self.publishLookupDisposable = disposable
        self.publishStatus.text = self.text("GroupChecking")
        self.updateAccountTools()
        let resolved: (EnginePeer?) -> Void = { [weak self] peer in
            guard let self, self.publishLookupID == requestID else { return }
            self.clearPublishLookup()
            guard self.contentPublishIsActive(),
                  (self.publishDestination.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines) == destination,
                  self.selectedPublishPeer?.id == selectedID,
                  (self.publishText.text ?? "") == reviewedText else { self.updateAccountTools(); return }
            guard let peer else {
                self.publishStatus.text = self.text("GroupNotFound")
                self.updateAccountTools()
                return
            }
            guard self.groupIsMember(peer), selectedID == nil || selectedID == peer.id else {
                self.publishStatus.text = self.text("PublishMembershipRequired")
                self.updateAccountTools()
                return
            }
            let openChat: (Bool, Bool) -> Void = { [weak self] transfer, scheduled in
                guard let self, self.contentPublishIsActive(), self.publishLookupID == nil,
                      (self.publishDestination.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines) == destination,
                      self.selectedPublishPeer?.id == selectedID,
                      (self.publishText.text ?? "") == reviewedText else { return }
                if transfer {
                    guard let root = self.context.sharedContext.mainWindow?.viewController as? TelegramRootController else {
                        self.publishStatus.text = self.text("TasksUnavailable")
                        self.updateAccountTools()
                        return
                    }
                    self.context.sharedContext.navigateToChatController(NavigateToChatControllerParams(
                        navigationController: root, context: self.context, chatLocation: .peer(peer),
                        subject: scheduled ? .scheduledMessages : nil,
                        updateTextInputState: ChatTextInputState(inputText: NSAttributedString(string: reviewedText)),
                        activateInput: .text, useExisting: !scheduled))
                } else if scheduled {
                    let chat = self.context.sharedContext.makeChatController(context: self.context, chatLocation: .peer(id: peer.id), subject: .scheduledMessages, botStart: nil, mode: .standard(.default), params: nil)
                    self.push(chat)
                } else {
                    let chat = self.context.sharedContext.makeChatController(context: self.context, chatLocation: .peer(id: peer.id), subject: nil, botStart: nil, mode: .standard(.default), params: nil)
                    self.present(chat, in: .window(.root))
                }
                self.publishStatus.text = self.text("PublishNativeReview")
                self.updateAccountTools()
            }
            self.publishStatus.text = self.text("PublishNativeReview")
            self.updateAccountTools()
            let alert = UIAlertController(title: self.text("PublishTransferTitle"),
                message: peer.debugDisplayTitle + "\n\n" + self.text("PublishTransferNote") + "\n\n" + self.text("PublishTransferScheduledNote"), preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: self.text("InboxCancel"), style: .cancel))
            alert.addAction(UIAlertAction(title: self.text("PublishOpenWithoutText"), style: .default) { _ in openChat(false, false) })
            alert.addAction(UIAlertAction(title: self.text("PublishOpenScheduled"), style: .default) { _ in openChat(false, true) })
            if !reviewedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                alert.addAction(UIAlertAction(title: self.text("PublishTransfer"), style: .default) { _ in openChat(true, false) })
                alert.addAction(UIAlertAction(title: self.text("PublishTransferScheduled"), style: .default) { _ in openChat(true, true) })
            }
            self.present(alert, animated: true)
        }
        if let selectedID {
            disposable.set((self.context.engine.data.get(TelegramEngine.EngineData.Item.Peer.Peer(id: selectedID))
                |> take(1)
                |> deliverOnMainQueue).start(next: resolved))
        } else if let publicName {
            disposable.set((self.context.engine.peers.resolvePeerByName(name: publicName, referrer: nil)
                |> deliverOnMainQueue).start(next: { result in
                if case .result(let peer) = result { resolved(peer) }
            }))
        }
    }

    private func groupIsMember(_ peer: EnginePeer) -> Bool {
        switch peer {
        case let .channel(channel): return channel.participationStatus == .member
        case let .legacyGroup(group): return group.membership == .Member && !group.flags.contains(.deactivated)
        default: return false
        }
    }

    private func groupIsAdmin(_ peer: EnginePeer) -> Bool {
        guard self.groupIsMember(peer) else { return false }
        switch peer {
        case let .channel(channel): return channel.flags.contains(.isCreator) || channel.adminRights != nil
        case let .legacyGroup(group):
            switch group.role {
            case .creator, .admin: return true
            case .member: return false
            }
        default: return false
        }
    }

    private func groupCanInvite(_ peer: EnginePeer) -> Bool {
        guard self.groupIsMember(peer) else { return false }
        switch peer {
        case let .channel(channel):
            return channel.flags.contains(.isCreator) || channel.adminRights?.rights.contains(.canInviteUsers) == true
        case let .legacyGroup(group):
            switch group.role {
            case .creator: return true
            case let .admin(rights, _): return rights.rights.contains(.canInviteUsers)
            case .member: return false
            }
        default: return false
        }
    }

    private func setGroupStatus(_ text: String) {
        self.groupStatus.text = text
        self.updateAccountTools()
    }

    private func beginGroupRequest() -> (UUID, MetaDisposable)? {
        guard self.moduleEnabled(.group), self.groupRequestID == nil else { return nil }
        let request = UUID()
        let disposable = MetaDisposable()
        self.groupRequestID = request
        self.groupDisposable = disposable
        self.setGroupStatus(self.text("GroupChecking"))
        return (request, disposable)
    }

    @discardableResult private func finishGroupRequest(_ request: UUID) -> Bool {
        guard self.groupRequestID == request else { return false }
        self.groupRequestID = nil
        let disposable = self.groupDisposable
        self.groupDisposable = nil
        disposable?.dispose()
        return self.moduleEnabled(.group)
    }

    private func clearGroupWorkspace() {
        let pending = self.groupRequestID != nil
        self.groupRequestID = nil
        self.groupDisposable?.dispose()
        self.groupDisposable = nil
        self.groupRosterPeers.removeAll()
        if self.selectedGroupPeer != nil { self.groupSearch.text = nil }
        self.selectedGroupPeer = nil
        self.groupRosterLoaded = false
        self.groupRosterAdminOnly = false
        self.groupRosterHasMore = false
        self.groupRosterPage = 0
        self.createdGroupInvite = nil
        self.groupRosterStatus.text = nil
        self.groupRosterFilter.isHidden = true
        self.groupRosterPrevious.isHidden = true
        self.groupRosterNext.isHidden = true
        self.groupCopyInvite.isHidden = true
        for view in self.groupRosterRows.arrangedSubviews {
            self.groupRosterRows.removeArrangedSubview(view); view.removeFromSuperview()
        }
        self.groupStatus.text = pending ? self.text("GroupOperationUnknown") : nil
    }

    @objc private func groupSearchEdited() {
        self.selectedGroupPeer = nil
    }

    private func groupWorkspaceIsActive() -> Bool {
        guard let index = self.selectedModule, self.screens.indices.contains(index),
              self.screens[index].module == .group else { return false }
        return self.moduleEnabled(.group)
    }

    @objc private func chooseExistingGroup() {
        guard self.groupWorkspaceIsActive(), self.groupRequestID == nil else { return }
        let picker = self.context.sharedContext.makePeerSelectionController(PeerSelectionControllerParams(
            context: self.context, filter: [.onlyGroupsAndChannels, .excludeSecretChats, .doNotSearchMessages],
            hasContactSelector: false, hasGlobalSearch: false, title: self.text("GroupChooseExisting")))
        picker.peerSelected = { [weak self, weak picker] peer, _ in
            guard let self, self.groupWorkspaceIsActive(), self.groupRequestID == nil else { picker?.dismiss(); return }
            guard self.groupIsMember(peer) else {
                self.setGroupStatus(self.text("PublishMembershipRequired"))
                picker?.dismiss()
                return
            }
            self.selectedGroupPeer = (peer.id, peer.debugDisplayTitle)
            self.groupSearch.text = peer.debugDisplayTitle
            self.setGroupStatus(peer.debugDisplayTitle)
            picker?.dismiss()
        }
        self.push(picker)
    }

    private func withSearchedPeer(_ action: @escaping (EnginePeer) -> Void) {
        guard self.groupWorkspaceIsActive(), self.groupRequestID == nil else { return }
        let raw = self.groupSearch.text ?? ""
        let selectedID = self.selectedGroupPeer.flatMap { $0.title == raw ? $0.id : nil }
        var publicName: String?
        if selectedID == nil {
            guard case .username(let name) = GroupLink.parse(raw) else {
                self.setGroupStatus(self.text("GroupInvalidLink")); return
            }
            publicName = name
        }
        guard let (request, disposable) = self.beginGroupRequest() else { return }
        let resolved: (EnginePeer?) -> Void = { [weak self] peer in
            guard let self, self.finishGroupRequest(request) else { return }
            guard self.groupSearch.text == raw, self.selectedGroupPeer?.id == selectedID,
                  self.groupWorkspaceIsActive() else { self.updateAccountTools(); return }
            guard let peer else { self.setGroupStatus(self.text("GroupNotFound")); return }
            if let selectedID {
                guard peer.id == selectedID, self.groupIsMember(peer) else {
                    self.setGroupStatus(self.text("PublishMembershipRequired")); return
                }
            }
            switch peer {
            case .channel, .legacyGroup: action(peer)
            default: self.setGroupStatus(self.text("GroupInvalidLink"))
            }
            self.updateAccountTools()
        }
        if let selectedID {
            disposable.set((self.context.engine.data.get(TelegramEngine.EngineData.Item.Peer.Peer(id: selectedID))
                |> take(1)
                |> deliverOnMainQueue).start(next: resolved))
        } else if let publicName {
            disposable.set((self.context.engine.peers.resolvePeerByName(name: publicName, referrer: nil)
                |> deliverOnMainQueue).start(next: { result in
                if case .result(let peer) = result { resolved(peer) }
            }))
        }
    }

    private func confirmGroupAction(title: String, detail: String, action: @escaping () -> Void) {
        guard self.moduleEnabled(.group), self.groupRequestID == nil else { return }
        let alert = UIAlertController(title: self.text("GroupReviewAction"), message: title + "\n" + detail, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: self.text("InboxCancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: title, style: .default) { [weak self] _ in
            guard let self, self.moduleEnabled(.group), self.groupRequestID == nil,
                  self.selectedModule.flatMap({ self.screens[$0].module }) == .group else { return }
            action()
        })
        self.present(alert, animated: true)
    }

    @objc private func createChannelTapped() { self.createGroupOrChannel(channel: true) }
    @objc private func createGroupTapped() { self.createGroupOrChannel(channel: false) }
    private func createGroupOrChannel(channel: Bool) {
        guard self.moduleEnabled(.group), self.groupRequestID == nil else { return }
        let title = (self.groupTitle.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { self.setGroupStatus(self.text("GroupTitleNeeded")); return }
        self.confirmGroupAction(title: self.text(channel ? "GroupCreateChannel" : "GroupCreateGroup"), detail: title) { [weak self] in
            guard let self, let (request, disposable) = self.beginGroupRequest() else { return }
            let signal = channel
                ? self.context.engine.peers.createChannel(title: title, description: nil)
                : self.context.engine.peers.createSupergroup(title: title, description: nil)
            disposable.set((signal |> deliverOnMainQueue).start(next: { [weak self] peerId in
                guard let self, self.finishGroupRequest(request) else { return }
                self.setGroupStatus(self.text("GroupCreated") + ": " + title)
                if self.selectedModule.flatMap({ self.screens[$0].module }) == .group {
                    let chat = self.context.sharedContext.makeChatController(context: self.context, chatLocation: .peer(id: peerId), subject: nil, botStart: nil, mode: .standard(.default), params: nil)
                    self.present(chat, in: .window(.root))
                }
            }, error: { [weak self] _ in
                guard let self, self.finishGroupRequest(request) else { return }
                self.setGroupStatus(self.text("GroupCreateFailed"))
            }))
        }
    }

    @objc private func createInviteTapped() {
        self.withSearchedPeer { [weak self] peer in
            guard let self else { return }
            guard self.groupCanInvite(peer) else { self.setGroupStatus(self.text("GroupAdminRequired")); return }
            self.confirmGroupAction(title: self.text("GroupInvite"), detail: peer.debugDisplayTitle) { [weak self] in
                guard let self, let (request, disposable) = self.beginGroupRequest() else { return }
                self.createdGroupInvite = nil
                disposable.set((self.context.engine.peers.createPeerExportedInvitation(peerId: peer.id, title: "Business Suite", expireDate: nil, usageLimit: nil, requestNeeded: true, subscriptionPricing: nil)
                    |> deliverOnMainQueue).start(next: { [weak self] invitation in
                    guard let self, self.finishGroupRequest(request) else { return }
                    self.createdGroupInvite = invitation.map { $0.link }
                    self.setGroupStatus(self.createdGroupInvite ?? self.text("GroupInviteFailed"))
                }, error: { [weak self] _ in
                    guard let self, self.finishGroupRequest(request) else { return }
                    self.setGroupStatus(self.text("GroupInviteFailed"))
                }))
            }
        }
    }

    @objc private func copyGroupInvite() {
        guard self.moduleEnabled(.group), self.groupRequestID == nil, let link = self.createdGroupInvite else { return }
        UIPasteboard.general.setItems([["public.utf8-plain-text": link]], options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(300)])
        self.setGroupStatus(self.text("GroupInviteCopied"))
    }

    @objc private func joinGroupTapped() {
        guard self.groupWorkspaceIsActive(), self.groupRequestID == nil else { return }
        if self.selectedGroupPeer == nil, case let .inviteHash(hash) = GroupLink.parse(self.groupSearch.text ?? "") {
            // Only canonical Telegram invite URLs; never execute raw user URLs.
            guard (8...128).contains(hash.utf8.count),
                  hash.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95 }),
                  let root = self.context.sharedContext.mainWindow?.viewController as? TelegramRootController else {
                self.setGroupStatus(self.text("GroupInvalidLink")); return
            }
            self.setGroupStatus(self.text("GroupNativeJoin"))
            self.context.sharedContext.openExternalUrl(context: self.context, urlContext: .generic,
                url: "https://t.me/+" + hash, forceExternal: false, presentationData: self.presentationData,
                navigationController: root, dismissInput: { [weak self] in self?.displayNode.view.endEditing(true) })
            return
        }
        // Native Telegram performs the join/leave action and displays actual
        // membership or a pending approval; never infer a successful join.
        self.withSearchedPeer { [weak self] peer in
            guard let self else { return }
            self.setGroupStatus(self.text("GroupNativeJoin"))
            let chat = self.context.sharedContext.makeChatController(context: self.context, chatLocation: .peer(id: peer.id), subject: nil, botStart: nil, mode: .standard(.default), params: nil)
            self.present(chat, in: .window(.root))
        }
    }

    @objc private func membersTapped() {
        self.withSearchedPeer { [weak self] peer in
            guard let self, let (request, disposable) = self.beginGroupRequest() else { return }
            disposable.set((self.context.engine.data.get(TelegramEngine.EngineData.Item.Peer.ParticipantCount(id: peer.id))
                |> deliverOnMainQueue).start(next: { [weak self] count in
                guard let self, self.finishGroupRequest(request) else { return }
                self.setGroupStatus(count.map { self.text("GroupCachedCount") + ": " + String($0) } ?? self.text("GroupCachedUnknown"))
            }))
        }
    }

    @objc private func loadGroupRoster() {
        guard let (request, disposable) = self.beginGroupRequest() else { return }
        disposable.set((combineLatest(
            self.context.engine.messages.chatListPeers(group: .root, filterPredicate: nil, count: 200),
            self.context.engine.messages.chatListPeers(group: .archive, filterPredicate: nil, count: 200))
            |> take(1)
            |> deliverOnMainQueue).start(next: { [weak self] root, archive in
                guard let self, self.finishGroupRequest(request) else { return }
                self.groupRosterPeers = GroupRosterProjection.orderedMembers(root.0 + archive.0,
                    id: { $0.id.toInt64() }, title: { $0.debugDisplayTitle }, isMember: { self.groupIsMember($0) })
                self.groupRosterHasMore = root.1 || archive.1
                self.groupRosterLoaded = true
                self.groupRosterPage = 0
                self.groupStatus.text = nil
                self.renderGroupRoster()
            }))
    }

    @objc private func toggleGroupRosterFilter() {
        guard self.moduleEnabled(.group), self.groupRequestID == nil, self.groupRosterLoaded else { return }
        self.groupRosterAdminOnly.toggle()
        self.groupRosterPage = 0
        self.renderGroupRoster()
    }
    @objc private func previousGroupRosterPage() {
        guard self.moduleEnabled(.group), self.groupRequestID == nil, self.groupRosterPage > 0 else { return }
        self.groupRosterPage -= 1
        self.renderGroupRoster()
    }
    @objc private func nextGroupRosterPage() {
        guard self.moduleEnabled(.group), self.groupRequestID == nil, self.groupRosterLoaded else { return }
        self.groupRosterPage += 1
        self.renderGroupRoster()
    }
    private func renderGroupRoster() {
        for view in self.groupRosterRows.arrangedSubviews {
            self.groupRosterRows.removeArrangedSubview(view); view.removeFromSuperview()
        }
        let page = GroupRosterProjection.page(self.groupRosterPeers, adminOnly: self.groupRosterAdminOnly,
            requestedPage: self.groupRosterPage, isAdmin: { self.groupIsAdmin($0) })
        self.groupRosterPage = page.index
        self.groupRosterStatus.text = self.text("GroupRosterScope") + "\n"
            + (page.total == 0 ? self.text("GroupRosterEmpty") : String(page.total) + " · " + String(page.index + 1) + "/" + String(page.pageCount))
            + (self.groupRosterHasMore ? "\n" + self.text("GroupRosterMore") : "")
        for peer in page.rows {
            let button = UIButton(type: .system)
            button.titleLabel?.font = .preferredFont(forTextStyle: .body)
            button.titleLabel?.adjustsFontForContentSizeCategory = true
            button.titleLabel?.numberOfLines = 0
            button.contentHorizontalAlignment = .leading
            button.tintColor = self.presentationData.theme.list.itemAccentColor
            button.setTitle(peer.debugDisplayTitle + " · " + self.text(self.groupIsAdmin(peer) ? "GroupAdmin" : "GroupMember"), for: .normal)
            button.addAction(UIAction { [weak self] _ in
                guard let self, self.moduleEnabled(.group), self.groupRequestID == nil else { return }
                self.presentGroupInfo(peer)
            }, for: .touchUpInside)
            self.groupRosterRows.addArrangedSubview(button)
        }
        self.groupRosterFilter.isHidden = false
        self.groupRosterPrevious.isHidden = !page.hasPrevious
        self.groupRosterNext.isHidden = !page.hasNext
        self.updateAccountTools()
    }

    private var visibleScroll: UIScrollView {
        if let selected = self.selectedModule, let page = self.moduleScrolls[selected] {
            return page
        }
        return self.scroll
    }

    private func installStack(_ stack: UIStackView, in scroll: UIScrollView) {
        stack.axis = .vertical
        stack.spacing = 12
        stack.alignment = .fill
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.keyboardDismissMode = .interactive
        scroll.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -20),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -40)
        ])
    }

    private func configureWorkspace() {
        for label in [self.workspaceStatus, self.toolsHeading, self.tasksHeading, self.moduleTitle, self.analyticsSummary] {
            label.numberOfLines = 0
            label.adjustsFontForContentSizeCategory = true
        }
        self.workspaceStatus.font = .preferredFont(forTextStyle: .subheadline)
        self.toolsHeading.font = .preferredFont(forTextStyle: .headline)
        self.tasksHeading.font = .preferredFont(forTextStyle: .headline)
        self.moduleTitle.font = .preferredFont(forTextStyle: .title2)
        self.analyticsSummary.font = .preferredFont(forTextStyle: .body)
        for label in [self.toolsHeading, self.tasksHeading, self.moduleTitle] {
            label.accessibilityTraits.insert(.header)
        }
        let taskCard = UIStackView(arrangedSubviews: [self.tasksHeading, self.summary, self.refresh])
        taskCard.axis = .vertical
        taskCard.spacing = 8
        taskCard.isLayoutMarginsRelativeArrangement = true
        taskCard.layoutMargins = UIEdgeInsets(top: 12, left: 14, bottom: 12, right: 14)
        taskCard.layer.cornerRadius = 12
        self.taskCard = taskCard
        self.installStack(UIStackView(arrangedSubviews: [self.heading, self.workspaceStatus, self.descriptionLabel, taskCard, self.killButton, self.toolsHeading, self.dashboardNav]), in: self.scroll)

        self.moduleBack.titleLabel?.font = .preferredFont(forTextStyle: .body)
        self.moduleBack.titleLabel?.adjustsFontForContentSizeCategory = true
        self.moduleBack.setImage(UIImage(systemName: "chevron.left"), for: .normal)
        self.moduleBack.contentHorizontalAlignment = .leading
        self.moduleBack.addTarget(self, action: #selector(moduleBackTapped), for: .touchUpInside)
        self.moduleBack.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        self.moduleKill.titleLabel?.font = .preferredFont(forTextStyle: .body)
        self.moduleKill.titleLabel?.adjustsFontForContentSizeCategory = true
        self.moduleKill.addTarget(self, action: #selector(activateKillSwitch), for: .touchUpInside)
        self.moduleKill.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        self.moduleStatus.titleLabel?.font = .preferredFont(forTextStyle: .subheadline)
        self.moduleStatus.titleLabel?.adjustsFontForContentSizeCategory = true
        self.moduleStatus.titleLabel?.numberOfLines = 0
        self.moduleStatus.contentHorizontalAlignment = .leading
        self.moduleStatus.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        self.moduleStatus.addTarget(self, action: #selector(openWorkspaceSettings), for: .touchUpInside)
        let bar = UIStackView(arrangedSubviews: [self.moduleBack, self.moduleKill])
        bar.axis = .horizontal
        bar.distribution = .equalSpacing
        let header = UIStackView(arrangedSubviews: [bar, self.moduleTitle, self.moduleStatus])
        header.axis = .vertical
        header.spacing = 4
        header.translatesAutoresizingMaskIntoConstraints = false
        self.moduleBody.translatesAutoresizingMaskIntoConstraints = false
        self.modulePage.addSubview(header)
        self.modulePage.addSubview(self.moduleBody)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: self.modulePage.topAnchor),
            header.leadingAnchor.constraint(equalTo: self.modulePage.leadingAnchor, constant: 20),
            header.trailingAnchor.constraint(equalTo: self.modulePage.trailingAnchor, constant: -20),
            self.moduleBody.topAnchor.constraint(equalTo: header.bottomAnchor),
            self.moduleBody.bottomAnchor.constraint(equalTo: self.modulePage.bottomAnchor),
            self.moduleBody.leadingAnchor.constraint(equalTo: self.modulePage.leadingAnchor),
            self.moduleBody.trailingAnchor.constraint(equalTo: self.modulePage.trailingAnchor)
        ])
        self.analyticsRefresh.addTarget(self, action: #selector(refreshSummary), for: .touchUpInside)
        self.displayNode.view.addSubview(self.modulePage)
        self.modulePage.isHidden = true
    }

    /// Attach and lay out a module only on its first visit.
    private func prepareModulePage(_ index: Int) {
        guard self.moduleScrolls[index] == nil, self.screens.indices.contains(index) else { return }
        let groups = self.moduleGroups()
        guard groups.indices.contains(index) else { return }
        let pageScroll = UIScrollView()
        pageScroll.translatesAutoresizingMaskIntoConstraints = false
        pageScroll.isHidden = true
        self.moduleBody.addSubview(pageScroll)
        NSLayoutConstraint.activate([
            pageScroll.topAnchor.constraint(equalTo: self.moduleBody.topAnchor),
            pageScroll.bottomAnchor.constraint(equalTo: self.moduleBody.bottomAnchor),
            pageScroll.leadingAnchor.constraint(equalTo: self.moduleBody.leadingAnchor),
            pageScroll.trailingAnchor.constraint(equalTo: self.moduleBody.trailingAnchor)
        ])
        for view in groups[index] {
            if let button = view as? UIButton {
                button.titleLabel?.numberOfLines = 0
                button.titleLabel?.lineBreakMode = .byWordWrapping
                button.contentHorizontalAlignment = .leading
                button.contentEdgeInsets = UIEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
                button.layer.cornerRadius = 10
                let minimum = button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
                // UIStackView collapses hidden arranged subviews to zero.
                minimum.priority = UILayoutPriority(999)
                minimum.isActive = true
            }
        }
        self.installStack(UIStackView(arrangedSubviews: groups[index]), in: pageScroll)
        self.moduleScrolls[index] = pageScroll
    }

    private func updateWorkspacePresentation() {
        let theme = self.presentationData.theme
        let accent = theme.list.itemAccentColor
        let primary = theme.list.itemPrimaryTextColor
        let secondary = theme.list.itemSecondaryTextColor
        self.workspaceStatus.textColor = secondary
        self.toolsHeading.textColor = primary
        self.tasksHeading.textColor = primary
        self.moduleTitle.textColor = primary
        self.analyticsSummary.textColor = primary
        self.toolsHeading.text = self.text("WorkspaceTools")
        self.tasksHeading.text = self.text("WorkspaceTasks")
        for entry in self.dashboardGroupLabels {
            entry.label.text = self.text(entry.key)
            entry.label.textColor = secondary
        }
        self.taskCard?.backgroundColor = primary.withAlphaComponent(0.045)
        let account = self.accounts.first(where: { $0.account.id.int64 == self.accountID })?.peer.debugDisplayTitle ?? self.text("WorkspaceAccountPending")
        let masterActive = self.flags.masterEnabled && ((try? self.flagsStore().isStoppedInProcess()) == false)
        self.workspaceStatus.text = [self.text("WorkspaceAccount") + ": " + account,
                                     self.text("WorkspaceLocal"),
                                     self.text(masterActive ? "WorkspaceMasterOn" : "WorkspaceMasterOff")].joined(separator: "\n")
        for (button, screen) in zip(self.navButtons, self.screens) {
            button.tintColor = accent
            button.backgroundColor = accent.withAlphaComponent(0.07)
            let enabled = screen.module.map { self.moduleEnabled($0) } ?? true
            button.setTitle(self.text(screen.key) + (enabled ? "" : " · " + self.text("WorkspaceModuleDisabledShort")), for: .normal)
            if screen.module != nil {
                button.accessibilityValue = self.text(enabled ? "WorkspaceModuleOn" : "WorkspaceEnableModule")
            }
        }
        for views in self.moduleGroups() {
            for view in views {
                if let field = view as? UITextField {
                    field.textColor = primary
                    field.backgroundColor = primary.withAlphaComponent(0.035)
                } else if let button = view as? UIButton {
                    button.backgroundColor = primary.withAlphaComponent(0.045)
                }
            }
        }
        self.moduleBack.tintColor = accent
        self.moduleBack.setTitle(self.text(self.returnFromFlags == nil ? "WorkspaceBack" : "WorkspaceReturnToModule"), for: .normal)
        self.moduleKill.tintColor = theme.list.itemDestructiveColor
        self.moduleKill.setTitle(self.text("WorkspaceStopShort"), for: .normal)
        self.moduleKill.accessibilityLabel = self.text("KillSwitch")
        self.analyticsRefresh.tintColor = accent
        self.analyticsRefresh.setTitle(self.text("Refresh"), for: .normal)
        self.taskExport.isEnabled = self.moduleEnabled(.analytics) && self.analyticsRequest == nil
        self.analyticsStatus.textColor = secondary
        self.analyticsStatus.font = .preferredFont(forTextStyle: .footnote)
        self.analyticsStatus.adjustsFontForContentSizeCategory = true
        self.analyticsStatus.numberOfLines = 0
        self.modulePage.backgroundColor = theme.list.plainBackgroundColor
        if let index = self.selectedModule, self.screens.indices.contains(index) {
            let screen = self.screens[index]
            self.moduleTitle.text = self.text(screen.key)
            self.moduleStatus.isHidden = screen.module == nil
            self.moduleBody.isHidden = screen.module.map { !self.moduleEnabled($0) } ?? false
            if let module = screen.module {
                let enabled = self.moduleEnabled(module)
                let status = enabled ? "WorkspaceModuleOn" : (!self.toolsActive ? "WorkspaceAccountPending" : (masterActive ? "WorkspaceEnableModule" : "WorkspaceMasterRequired"))
                self.moduleStatus.setTitle(self.text(status), for: .normal)
                self.moduleStatus.tintColor = accent
                self.moduleStatus.setTitleColor(secondary, for: .disabled)
                self.moduleStatus.isEnabled = !enabled && self.toolsActive
            }
        }
    }

    private func moduleGroups() -> [[UIView]] {
        [
            [self.accountHeading, self.accountSearch, self.accountRows, self.accountLabel, self.accountGroup, self.saveAccountMeta, self.accountMetaStatus, self.accountAdd, self.accountSettings, self.accountEditProfile, self.backup, self.backupPreview, self.backupNote],
            [self.proxy, self.proxyNote, self.importProxy, self.proxyStatus, self.testProxy, self.saveProxy],
            [self.crmButton, self.crmHost, self.crmMapping, self.crmImport, self.crmStatus, self.crmConfirmImport, self.crmExportCSV, self.crmExportXLSX, self.crmBackup, self.crmRestore, self.crmRestoreConfirm],
            [self.inboxHeading, self.inboxScope, self.inboxOverview, self.inboxOverviewClose, self.inboxOverviewStatus, self.inboxOverviewRows, self.inboxOverviewScopeButton, self.inboxOverviewFilterButton, self.inboxOverviewPageLabel, self.inboxOverviewConversations, self.inboxOverviewPrevious, self.inboxOverviewNext, self.inboxSync, self.inboxSearchField, self.inboxSearchButton, self.inboxFilterButton, self.inboxStatus, self.inboxStack, self.inboxPrevious, self.inboxNext, self.quickReplyPicker, self.quickReplyTitle, self.quickReplyText, self.quickReplySave, self.quickReplyCopy, self.quickReplyDelete],
            [self.groupHeading, self.groupRoster, self.groupRosterFilter, self.groupRosterStatus, self.groupRosterRows, self.groupRosterPrevious, self.groupRosterNext, self.groupSearch, self.groupChooseExisting, self.groupCheck, self.groupManaged, self.groupStatus, self.groupTitle, self.groupCreateChannel, self.groupCreateGroup, self.groupInvite, self.groupCopyInvite, self.groupJoin, self.groupMembers, self.groupJoinRequest, self.groupOpenInfo, self.groupOpenRequests],
            [self.contentHeading, self.contentNew, self.contentTitle, self.contentBody, self.contentMedia, self.contentMediaCount, self.contentReviewMedia, self.contentClearMedia, self.contentSave, self.contentTemplate, self.contentUpdateTemplate, self.contentDate, self.contentPlan, self.contentUnplan, self.contentDelete, self.contentList, self.contentDraftRows, self.contentPrevious, self.contentNext, self.contentStatus, self.publishHeading, self.publishDestination, self.publishChooseChat, self.contentUseDraft, self.publishText, self.publishButton, self.publishStatus],
            [self.storyHeading, self.storyNew, self.storyCaption, self.storyPrivacy, self.storyDuration, self.storyAttach, self.storyPickMedia, self.storyMediaCount, self.storyReviewMedia, self.storyClearMedia, self.storyCopyCaption, self.storyCheck, self.storySave, self.storyDelete, self.storyList, self.storyRows, self.storyPrevious, self.storyNext, self.storyOpen, self.storyChannelOpen, self.storyStatus],
            [self.campaignHeading, self.campaignPurpose, self.campaignTemplate, self.campaignPreview, self.campaignRun, self.campaignStop, self.campaignStatus],
            [self.taskHeading, self.taskRefresh, self.taskFilter, self.taskStatus, self.taskReviewRows, self.taskReviewPrevious, self.taskReviewNext, self.taskSelection, self.taskDetail, self.taskDetailExport, self.taskPause, self.taskCancel, self.taskRetry],
            [self.aiHeading, self.aiProvider, self.aiTaskPicker, self.aiModel, self.aiBaseURL, self.aiKey, self.aiInput, self.aiGenerate, self.aiStatus, self.aiSaveDraft],
            [self.botHeading, self.botToken, self.botCheck, self.botWebhook, self.botSetWebhook, self.botDetach, self.botStatus],
            [self.automationHeading, self.automationNote, self.automationNativeBusiness, self.automationCreate, self.automationStatus, self.rulePeer, self.ruleKeyword, self.ruleReply, self.ruleCreate, self.ruleTest, self.ruleList, self.ruleSelection, self.ruleEdit, self.ruleDisable, self.ruleDelete, self.rulePause, self.ruleResume, self.ruleActivity],
            [self.analyticsSummary, self.analyticsRefresh, self.taskExport, self.analyticsStatus],
            [self.flagsHeading, self.flagsStack, self.flagsStatus, self.purgeButton, self.security]
        ]
    }

    func nativeCRMMenuTitle(accountID: Int64) -> String? {
        guard accountID == self.accountID, self.moduleEnabled(.crm) else { return nil }
        return self.crmText("NativeChatMenu")
    }

    func openNativeCRM(accountID: Int64, peerID: EnginePeer.Id, displayName: String) {
        guard self.nativeCRMMenuTitle(accountID: accountID) != nil,
              peerID.namespace == Namespaces.Peer.CloudUser, peerID != self.context.account.peerId,
              let index = self.screens.firstIndex(where: { $0.module == .crm }) else { return }
        _ = self.view // Ensure the lazy workspace hierarchy exists before native navigation.
        self.returnFromFlags = nil
        self.closeCRM()
        self.showModule(index, nativeCRM: (id: peerID.toInt64(), name: displayName))
    }

    private func showModule(_ selected: Int?, reviewedCRM: (id: UUID, peerID: Int64)? = nil, nativeCRM: (id: Int64, name: String)? = nil) {
        if let selected {
            guard self.screens.indices.contains(selected) else { return }
            self.prepareModulePage(selected)
            guard self.moduleScrolls[selected] != nil else { return }
        }
        self.visibleScroll.endEditing(true)
        if self.selectedModule != selected {
            self.closeCRM()
            self.clearInboxOverview()
            self.clearPublishLookup()
            self.clearStoryTargetLookup()
            self.taskDetailExportRequest = nil
            self.clearBackupPreview()
            self.mediaReviewRequest = nil
        }
        self.selectedModule = selected
        self.scroll.isHidden = selected != nil
        self.modulePage.isHidden = selected == nil
        for (index, page) in self.moduleScrolls {
            page.isHidden = selected != index
        }
        self.updateWorkspacePresentation()
        self.updateAccountRows()
        if let reviewedCRM, let selected, self.screens[selected].module == .crm {
            self.openCRMPanel(reviewedLink: reviewedCRM)
        } else if let nativeCRM, let selected, self.screens[selected].module == .crm {
            self.openCRMPanel(nativePeer: nativeCRM)
        } else { self.openCRMIfVisible() }
        if let selected, self.screens[selected].module == .inbox {
            self.updateInboxControls()
            if self.moduleEnabled(.inbox) { self.runInboxOperation { _, _ in } }
        }
        if let selected, self.screens[selected].module == .group, self.moduleEnabled(.group), !self.groupRosterLoaded { self.loadGroupRoster() }
        if let selected, self.screens[selected].module == .automation, self.moduleEnabled(.automation) { self.listRules() }
        if let selected, self.screens[selected].module == .task, self.moduleEnabled(.task) { self.refreshTaskCenter() }
        if let selected, self.screens[selected].module == .content, self.moduleEnabled(.content) { self.listContent() }
        if let selected, self.screens[selected].module == .story, self.moduleEnabled(.story) { self.listStoryDrafts() }
        self.visibleScroll.setContentOffset(.zero, animated: false)
        UIAccessibility.post(notification: .screenChanged, argument: selected == nil ? self.heading : self.moduleTitle)
    }

    private func openCRMIfVisible() {
        guard let selected = self.selectedModule, self.screens.indices.contains(selected),
              self.screens[selected].module == .crm, self.crmPanel == nil, self.moduleEnabled(.crm) else { return }
        self.toggleCRM()
    }

    @objc private func dashboardJump(_ sender: UIButton) {
        guard self.screens.indices.contains(sender.tag) else { return }
        self.returnFromFlags = nil
        self.showModule(sender.tag)
    }

    @objc private func openWorkspaceSettings() {
        if let index = self.screens.firstIndex(where: { $0.module == nil }) {
            self.returnFromFlags = self.selectedModule
            self.showModule(index)
        }
    }

    @objc private func moduleBackTapped() {
        let target = self.returnFromFlags
        self.returnFromFlags = nil
        self.showModule(target)
    }

    /// User-driven native administration for the currently resolved group.
    /// The server retains final authorization; no approval runs in this tab.
    @objc private func openGroupRequests() {
        self.withSearchedPeer { [weak self] peer in
            guard let self else { return }
            guard self.groupCanInvite(peer) else { self.setGroupStatus(self.text("GroupAdminRequired")); return }
            self.push(inviteRequestsController(context: self.context, peerId: peer.id))
        }
    }

    private func presentGroupInfo(_ peer: EnginePeer) {
        guard self.moduleEnabled(.group) else { return }
        guard let controller = self.context.sharedContext.makePeerInfoController(context: self.context, updatedPresentationData: nil, peer: peer, mode: .generic, avatarInitiallyExpanded: false, fromChat: false, requestsContext: nil) else {
            self.setGroupStatus(self.text("TasksUnavailable")); return
        }
        self.push(controller)
    }
    @objc private func openGroupInfo() {
        self.withSearchedPeer { [weak self] peer in self?.presentGroupInfo(peer) }
    }

    @objc private func joinRequestTapped() {
        self.withSearchedPeer { [weak self] peer in
            guard let self else { return }
            guard case .channel = peer, self.groupCanInvite(peer) else {
                self.setGroupStatus(self.text("GroupAdminRequired")); return
            }
            self.confirmGroupAction(title: self.text("GroupJoinRequest"), detail: peer.debugDisplayTitle) { [weak self] in
                guard let self, let (request, disposable) = self.beginGroupRequest() else { return }
                disposable.set((self.context.engine.peers.toggleChannelJoinRequest(peerId: peer.id, enabled: true, applyToInvites: true)
                    |> deliverOnMainQueue).start(error: { [weak self] _ in
                    guard let self, self.finishGroupRequest(request) else { return }
                    self.setGroupStatus(self.text("GroupInviteFailed"))
                }, completed: { [weak self] in
                    guard let self, self.finishGroupRequest(request) else { return }
                    self.setGroupStatus(self.text("GroupJoinRequestOn"))
                }))
            }
        }
    }

    @objc private func checkGroupLink() {
        guard self.moduleEnabled(.group), self.groupRequestID == nil else { return }
        if self.selectedGroupPeer != nil {
            self.withSearchedPeer { [weak self] peer in self?.setGroupStatus(peer.debugDisplayTitle) }
            return
        }
        switch GroupLink.parse(self.groupSearch.text ?? "") {
        case .username:
            self.withSearchedPeer { [weak self] peer in
                guard let self else { return }
                self.setGroupStatus(peer.debugDisplayTitle)
            }
        case .inviteHash: self.setGroupStatus(self.text("GroupInviteLink"))
        case .invalid: self.setGroupStatus(self.text("GroupInvalidLink"))
        }
    }
    @objc private func loadManagedChannels() {
        guard let (request, disposable) = self.beginGroupRequest() else { return }
        disposable.set((self.context.engine.peers.channelsForStories()
            |> take(1)
            |> deliverOnMainQueue).start(next: { [weak self] peers in
            guard let self, self.finishGroupRequest(request) else { return }
            if peers.isEmpty {
                self.setGroupStatus(self.text("GroupNoStoryChannels"))
            } else {
                let names = peers.prefix(20).map { $0.debugDisplayTitle }
                self.setGroupStatus(self.text("GroupStoryChannels") + ": " + String(peers.count) + "\n" + names.joined(separator: "\n"))
            }
        }))
    }

    private func metaStore() throws -> ToolsAccountMetaStore {
        let directory = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true).appendingPathComponent("SGToolsMeta-v1", isDirectory: true)
        return ToolsAccountMetaStore(directory: directory)
    }
    private func loadAccountMeta() {
        guard SGSimpleSettings.shared.businessToolsEnabled, self.accountMetaRequest == nil,
              let store = try? self.metaStore() else { return }
        self.accountMetaLoadGeneration += 1
        let generation = self.accountMetaLoadGeneration
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let loaded = try? store.all()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.accountGate.allows(accountID: self.accountID),
                      self.accountMetaLoadGeneration == generation, self.accountMetaRequest == nil, let loaded else { return }
                self.accountMeta = loaded
                if let current = loaded[self.accountID] {
                    if (self.accountLabel.text ?? "").isEmpty && !self.accountLabel.isFirstResponder { self.accountLabel.text = current.label }
                    if (self.accountGroup.text ?? "").isEmpty && !self.accountGroup.isFirstResponder { self.accountGroup.text = current.group }
                }
                self.updateAccountTools()
            }
        }
    }
    @objc private func saveMeta() {
        guard self.moduleEnabled(.account), self.accountMetaRequest == nil else { return }
        guard let store = try? self.metaStore(), let flags = try? self.flagsStore() else {
            self.accountMetaStatus.text = self.text("AccountMetaFailed")
            self.updateAccountTools()
            return
        }
        let meta = ToolsAccountMeta(label: self.accountLabel.text ?? "", group: self.accountGroup.text ?? "")
        let accountID = self.accountID, gate = self.accountGate
        let request = UUID()
        self.accountMetaLoadGeneration += 1
        self.accountMetaRequest = request
        self.accountMetaStatus.text = self.text("Loading")
        self.updateAccountTools()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let result = Result {
                try gate.withLocalAccess(accountID: accountID) {
                    guard flags.isEnabled(.account) else { throw ToolsStoreError.authorizationRequired }
                    try store.set(meta, for: accountID)
                    return try store.all()
                }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.accountMetaRequest == request else { return }
                self.accountMetaRequest = nil
                guard self.moduleEnabled(.account) else { self.accountMetaStatus.text = nil; self.updateAccountTools(); return }
                switch result {
                case let .success(loaded):
                    self.accountMeta = loaded
                    self.accountLabel.text = loaded[accountID]?.label ?? ""
                    self.accountGroup.text = loaded[accountID]?.group ?? ""
                    self.accountMetaStatus.text = self.text("AccountMetaSaved")
                case .failure:
                    self.accountMetaStatus.text = self.text("AccountMetaFailed")
                }
                self.updateAccountTools()
            }
        }
    }

    /// Real TCP reachability + latency for the previewed proxies. This proves
    /// the endpoint accepts a connection; it does not prove SOCKS5/MTProto
    /// authentication, which the native engine verifies when selected.
    @objc private func testPendingProxies() {
        guard self.moduleEnabled(.proxy), !self.proxyBusy, !self.pendingProxies.isEmpty else { return }
        self.proxyBusy = true
        self.proxyTestResults = [:]
        self.updateAccountTools()
        let profiles = Array(self.pendingProxies.prefix(20))
        let group = DispatchGroup()
        var results: [String: String] = [:]
        let resultsLock = NSLock()
        for profile in profiles {
            group.enter()
            let started = Date()
            let connection = NWConnection(host: NWEndpoint.Host(profile.host), port: NWEndpoint.Port(rawValue: UInt16(clamping: profile.port)) ?? 1080, using: .tcp)
            var finished = false
            let finish: (String) -> Void = { value in
                resultsLock.lock()
                if finished { resultsLock.unlock(); return }
                finished = true
                results[profile.dedupeKey] = value
                resultsLock.unlock()
                connection.cancel()
                group.leave()
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    finish(String(Int(Date().timeIntervalSince(started) * 1000)) + " ms")
                case .failed, .cancelled:
                    finish("✕")
                default:
                    break
                }
            }
            connection.start(queue: DispatchQueue.global(qos: .utility))
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 5) { finish("✕") }
        }
        group.notify(queue: .main) { [weak self] in
            guard let self else { return }
            self.proxyBusy = false
            if self.moduleEnabled(.proxy) { self.proxyTestResults = results }
            self.updateAccountTools()
        }
    }

    private func switchAccount(_ id: Int64, source: ToolsModule = .account) {
        guard self.moduleEnabled(source), ToolsAccountRoster.canSwitch(to: id, current: self.primaryID, available: self.accounts.map({ $0.account.id.int64 }), enabled: true), let info = self.accounts.first(where: { $0.account.id.int64 == id }) else { return }
        self.closeCRM()
        self.pendingProxies = []
        self.pendingProxySummary = nil
        self.context.sharedContext.switchToAccount(id: info.account.id, fromSettingsController: nil, withChatListController: nil)
    }

    @objc private func addNativeAccount() {
        guard self.accountWorkspaceIsActive() else { return }
        let alert = UIAlertController(title: self.text("AccountAddNative"), message: self.text("AccountAddNativeNote"), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: self.text("InboxCancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: self.text("AccountAddNative"), style: .default) { [weak self] _ in
            guard let self, self.accountWorkspaceIsActive() else { return }
            self.context.sharedContext.beginNewAuth(testingEnvironment: self.context.account.testingEnvironment)
        })
        self.present(alert, animated: true)
    }

    @objc private func openAccountSettings() {
        guard self.moduleEnabled(.account) else { return }
        (self.context.sharedContext.mainWindow?.viewController as? TelegramRootController)?.openSettings(edit: false)
    }

    @objc private func editAccountProfile() {
        guard self.moduleEnabled(.account) else { return }
        (self.context.sharedContext.mainWindow?.viewController as? TelegramRootController)?.openSettings(edit: true)
    }

    @objc private func openBackup() {
        guard self.moduleEnabled(.account) else { return }
        if self.context.sharedContext.immediateSGStatus.status > 1 {
            self.push(sgSessionBackupManagerController(context: self.context, presentationData: self.presentationData))
        } else {
            self.backupPreviewStatusKey = "BackupNativeUnavailable"
            self.updateAccountTools()
        }
    }

    @objc private func openSecurity() {
        // Native privacy/security settings do not depend on an optional business module.
        guard self.toolsActive else { return }
        self.push(self.context.sharedContext.makePrivacyAndSecurityController(context: self.context))
    }

    @objc private func openProxy() {
        guard self.moduleEnabled(.proxy) else { return }
        self.push(self.context.sharedContext.makeProxySettingsController(context: self.context))
    }

    @objc private func pickProxy() {
        guard self.moduleEnabled(.proxy), !self.proxyBusy else { return }
        self.pendingProxies = []
        self.pendingProxySummary = nil
        self.proxyStatusKey = nil
        self.updateAccountTools()
        let picker = legacyICloudFilePicker(theme: self.presentationData.theme, documentTypes: ["public.plain-text", "public.comma-separated-values-text"], completion: { [weak self] urls in
            guard let self, self.moduleEnabled(.proxy), let url = urls.first else { return }
            self.proxyBusy = true
            self.proxyStatusKey = "ProxyReading"
            self.updateAccountTools()
            DispatchQueue.global(qos: .utility).async { [weak self] in
                var preview: ToolsProxyBulk.Preview?
                let accessing = url.startAccessingSecurityScopedResource()
                defer { if accessing { url.stopAccessingSecurityScopedResource() } }
                do {
                    let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                    guard values.isRegularFile == true, let size = values.fileSize, size <= ToolsProxyBulk.maximumBytes else { throw ToolsProxyImportError.tooLarge }
                    let handle = try FileHandle(forReadingFrom: url)
                    defer { try? handle.close() }
                    let data = try handle.read(upToCount: ToolsProxyBulk.maximumBytes + 1) ?? Data()
                    preview = try ToolsProxyBulk.preview(data)
                } catch { preview = nil }
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.proxyBusy = false
                    if let preview, self.moduleEnabled(.proxy), !preview.profiles.isEmpty {
                        self.pendingProxies = preview.profiles
                        self.pendingProxySummary = self.text("ProxyDuplicates") + ": " + String(preview.duplicateRows.count) + " · " + self.text("ProxyInvalidRows") + ": " + String(preview.invalidRows.count)
                        self.proxyStatusKey = nil
                    } else {
                        self.pendingProxies = []
                        self.pendingProxySummary = nil
                        self.proxyStatusKey = "ProxyInvalid"
                    }
                    self.updateAccountTools()
                }
            }
        })
        self.present(picker, in: .window(.root))
    }

    @objc private func confirmProxy() {
        guard self.moduleEnabled(.proxy), !self.proxyBusy, !self.pendingProxies.isEmpty else { return }
        let profiles = self.pendingProxies
        self.pendingProxies = []
        self.pendingProxySummary = nil
        self.proxyBusy = true
        self.proxyStatusKey = "ProxySaving"
        self.updateAccountTools()
        let servers: [ProxyServerSettings] = profiles.compactMap { profile in
            switch profile.kind {
            case .socks5:
                return ProxyServerSettings(host: profile.host, port: profile.port, connection: .socks5(username: profile.username, password: profile.password))
            case .mtproto:
                guard let secret = profile.secretData else { return nil }
                return ProxyServerSettings(host: profile.host, port: profile.port, connection: .mtp(secret: secret))
            }
        }
        let _ = (updateProxySettingsInteractively(accountManager: self.context.sharedContext.accountManager, { current in
            var updated = current
            for server in servers where !updated.servers.contains(server) {
                updated.servers.append(server)
            }
            return updated // Never change enabled, activeServer or call routing.
        }) |> deliverOnMainQueue).start(next: { [weak self] changed in
            guard let self else { return }
            self.proxyBusy = false
            self.proxyStatusKey = changed ? "ProxySaved" : "ProxyExists"
            self.updateAccountTools()
        })
    }

    private func renderSummary() {
        switch self.state {
        case .loading: self.summary.text = self.text("Loading")
        case .unavailable: self.summary.text = self.text("Unavailable")
        case .disabled: self.summary.text = self.text("Disabled")
        case let .ready(total, active, completed, attention):
            self.summary.text = ["\(self.text("Total")): \(total)", "\(self.text("Active")): \(active)", "\(self.text("Completed")): \(completed)", "\(self.text("Attention")): \(attention)"].joined(separator: "\n")
        }
        self.refresh.isEnabled = SGSimpleSettings.shared.businessToolsEnabled && self.accountGate.allows(accountID: self.accountID)
        self.analyticsSummary.text = self.summary.text
        self.analyticsRefresh.isEnabled = self.refresh.isEnabled && self.moduleEnabled(.analytics)
    }
}
