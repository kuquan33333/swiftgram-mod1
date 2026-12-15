import Foundation
import UIKit
import SGToolsCore

/// Local-only CRM panel. The host owns the feature/account gate.
final class SGCRMPanel: UIStackView {
    private let accountID: Int64
    private let accountGate: AccountGate
    private let flagsStore: ToolsFlagsStore
    private let allowed: () -> Bool
    private let text: (String) -> String
    var openChat: ((CRMCustomer) -> Void)?
    var resolveLink: ((String, @escaping (Int64?, String?) -> Void) -> Void)?
    private var reviewedLink: (customer: CRMCustomer, peerID: Int64)?
    private let confirmLink = UIButton(type: .system)
    private let consentEvidence = UITextField()
    private let query = UITextField()
    private let name = UITextField()
    private let username = UITextField()
    private let phone = UITextField()
    private let labels = UITextField()
    private let source = UITextField()
    private let followUpDate = UIDatePicker()
    private let notes = UITextView()
    private let stage = UIButton(type: .system)
    private let status = UILabel()
    private let results = UIStackView()
    private let listPage = UIStackView()
    private let profilePage = UIStackView()
    private let existingActions = UIStackView()
    private let deleteSection = UIStackView()
    private let filter = UIButton(type: .system)
    private let sort = UIButton(type: .system)
    private var stageFilter: CRMStage?
    private var sortOrder: CRMListSort = .original
    var onPageChanged: (() -> Void)?
    private var selection: CRMCustomer?
    private var pendingNativePeerID: Int64?
    private var selectedStage: CRMStage = .new
    private var records: [CRMCustomer] = []
    private var page = 0
    private var generation = 0
    private var busy = false
    private let saveButton = UIButton(type: .system)
    private let deleteButton = UIButton(type: .system)
    private let confirmDelete = UIButton(type: .system)
    private let purpose = UITextField()
    private let historyInput = UITextField()
    private let detail = UILabel()
    private let mergeButton = UIButton(type: .system)
    private var mergeCandidate: CRMCustomer?
    private var colorsApplied = false
    private var primaryColor: UIColor = .label
    private var accentColor: UIColor = .systemBlue

    init(accountID: Int64, accountGate: AccountGate, flagsStore: ToolsFlagsStore, allowed: @escaping () -> Bool, text: @escaping (String) -> String) {
        self.accountID = accountID; self.accountGate = accountGate; self.flagsStore = flagsStore; self.allowed = allowed; self.text = text
        super.init(frame: .zero)
        self.axis = .vertical; self.spacing = 12; self.alignment = .fill
        for stack in [listPage, profilePage, results, existingActions, deleteSection] {
            stack.axis = .vertical
            stack.spacing = 10
            stack.alignment = .fill
        }
        self.addArrangedSubview(status)
        status.numberOfLines = 0
        status.font = .preferredFont(forTextStyle: .footnote)
        status.adjustsFontForContentSizeCategory = true
        status.isHidden = true
        self.addArrangedSubview(listPage)
        self.addArrangedSubview(profilePage)

        listPage.addArrangedSubview(sectionTitle("ListTitle"))
        configureField(query, key: "Search")
        query.returnKeyType = .search
        query.addAction(UIAction { [weak self] _ in self?.reload() }, for: .editingDidEndOnExit)
        listPage.addArrangedSubview(query)
        listPage.addArrangedSubview(makeButton("Search", action: { [weak self] in self?.reload() }))
        styleButton(filter)
        styleButton(sort)
        listPage.addArrangedSubview(filter)
        listPage.addArrangedSubview(sort)
        listPage.addArrangedSubview(makeButton("New", action: { [weak self] in self?.beginEdit(nil) }))
        listPage.addArrangedSubview(results)
        updateFilterMenus()

        profilePage.addArrangedSubview(makeButton("BackToList", action: { [weak self] in
            guard let self, self.allowed(), !self.busy else { return }
            self.showList()
            self.reload()
        }))
        profilePage.addArrangedSubview(sectionTitle("ProfileTitle"))
        profilePage.addArrangedSubview(sectionTitle("DetailsSection"))
        for (field, key) in [(name, "Name"), (username, "Username"), (phone, "Phone"), (labels, "Labels"), (source, "Source")] {
            configureField(field, key: key)
            profilePage.addArrangedSubview(field)
        }
        phone.keyboardType = .phonePad
        username.autocapitalizationType = .none
        username.autocorrectionType = .no
        profilePage.addArrangedSubview(sectionTitle("Notes"))
        notes.font = .preferredFont(forTextStyle: .body)
        notes.adjustsFontForContentSizeCategory = true
        notes.accessibilityLabel = text("Notes")
        notes.layer.borderWidth = 1
        notes.layer.cornerRadius = 8
        notes.heightAnchor.constraint(greaterThanOrEqualToConstant: 96).isActive = true
        profilePage.addArrangedSubview(notes)
        styleButton(stage)
        profilePage.addArrangedSubview(stage)
        configure(saveButton, key: "Save", action: { [weak self] in self?.save() })
        profilePage.addArrangedSubview(saveButton)
        profilePage.addArrangedSubview(existingActions)

        existingActions.addArrangedSubview(sectionTitle("LinkSection"))
        existingActions.addArrangedSubview(makeButton("OpenChat", action: { [weak self] in
            guard let self, self.allowed(), !self.busy, let selection = self.selection else { return }
            guard let peerID = selection.peerID else { self.setStatus(self.text("LinkBeforeChat")); return }
            self.perform({ try $0.customerForReviewedLink(id: selection.id, peerID: peerID) }, errorKey: "ReviewedLinkUnavailable") { [weak self] reviewed in
                self?.openChat?(reviewed)
            }
        }))
        existingActions.addArrangedSubview(makeButton("LinkPreview", action: { [weak self] in self?.previewPeerLink() }))
        configure(confirmLink, key: "LinkConfirm", action: { [weak self] in self?.confirmPeerLink() })
        existingActions.addArrangedSubview(confirmLink)
        configure(mergeButton, key: "Merge", action: { [weak self] in self?.mergeSelected() })
        existingActions.addArrangedSubview(mergeButton)
        detail.numberOfLines = 0
        detail.font = .preferredFont(forTextStyle: .footnote)
        detail.adjustsFontForContentSizeCategory = true
        existingActions.addArrangedSubview(detail)

        existingActions.addArrangedSubview(sectionTitle("ConsentSection"))
        for (field, key) in [(purpose, "ConsentPurpose"), (consentEvidence, "ConsentEvidence")] {
            configureField(field, key: key)
            existingActions.addArrangedSubview(field)
        }
        purpose.text = "campaign"
        existingActions.addArrangedSubview(makeButton("ConsentGrant", action: { [weak self] in self?.setConsent(granted: true) }))
        existingActions.addArrangedSubview(makeButton("ConsentRevoke", action: { [weak self] in self?.setConsent(granted: false) }))
        existingActions.addArrangedSubview(sectionTitle("FollowUpSection"))
        configureField(historyInput, key: "HistoryNote")
        existingActions.addArrangedSubview(historyInput)
        existingActions.addArrangedSubview(sectionTitle("FollowUpDate"))
        followUpDate.datePickerMode = .dateAndTime
        followUpDate.preferredDatePickerStyle = .compact
        followUpDate.accessibilityLabel = text("FollowUpDate")
        existingActions.addArrangedSubview(followUpDate)
        existingActions.addArrangedSubview(makeButton("FollowUpSaveDate", action: { [weak self] in
            guard let self else { return }
            guard self.followUpDate.date > Date() else { self.setStatus(self.text("FollowUpFuture")); return }
            self.saveFollowUp(self.followUpDate.date)
        }))
        existingActions.addArrangedSubview(makeButton("FollowUpTomorrow", action: { [weak self] in self?.setFollowUp(days: 1) }))
        existingActions.addArrangedSubview(makeButton("FollowUpWeek", action: { [weak self] in self?.setFollowUp(days: 7) }))
        existingActions.addArrangedSubview(makeButton("FollowUpClear", action: { [weak self] in self?.setFollowUp(days: nil) }))
        existingActions.addArrangedSubview(makeButton("HistoryAdd", action: { [weak self] in self?.addHistory() }))
        configure(deleteButton, key: "Delete", action: { [weak self] in self?.confirmDelete.isHidden = false })
        configure(confirmDelete, key: "ConfirmDelete", action: { [weak self] in self?.removeSelected() })
        deleteButton.setTitleColor(.systemRed, for: .normal)
        confirmDelete.setTitleColor(.systemRed, for: .normal)
        deleteSection.addArrangedSubview(sectionTitle("DeleteSection"))
        deleteSection.addArrangedSubview(deleteButton)
        deleteSection.addArrangedSubview(confirmDelete)
        existingActions.addArrangedSubview(deleteSection)
        self.edit(nil)
        self.profilePage.isHidden = true
    }
    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func applyColors(primary: UIColor, accent: UIColor) {
        // Frequent account/presentation updates must not rebuild customer rows
        // unless their colors actually changed. Data changes render via reload.
        guard !colorsApplied || !primaryColor.isEqual(primary) || !accentColor.isEqual(accent) else { return }
        colorsApplied = true
        primaryColor = primary; accentColor = accent
        for field in [query, name, username, phone, labels, source, purpose, consentEvidence, historyInput] {
            field.textColor = primary
            field.backgroundColor = primary.withAlphaComponent(0.035)
        }
        notes.textColor = primary
        notes.backgroundColor = primary.withAlphaComponent(0.035)
        notes.layer.borderColor = primary.withAlphaComponent(0.3).cgColor
        func color(_ stack: UIStackView) {
            for view in stack.arrangedSubviews {
                if let child = view as? UIStackView { color(child) }
                if let button = view as? UIButton {
                    button.tintColor = accent
                    button.backgroundColor = primary.withAlphaComponent(0.045)
                }
                (view as? UILabel)?.textColor = primary
            }
        }
        color(self)
        render()
    }
    private func sectionTitle(_ key: String) -> UILabel {
        let label = UILabel()
        label.text = text(key)
        label.font = .preferredFont(forTextStyle: .headline)
        label.numberOfLines = 0
        label.adjustsFontForContentSizeCategory = true
        label.accessibilityTraits.insert(.header)
        label.textColor = primaryColor
        return label
    }
    private func configureField(_ field: UITextField, key: String) {
        field.borderStyle = .roundedRect
        field.font = .preferredFont(forTextStyle: .body)
        field.adjustsFontForContentSizeCategory = true
        field.placeholder = text(key)
        field.accessibilityLabel = text(key)
        field.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
    }
    private func styleButton(_ button: UIButton) {
        button.tintColor = accentColor
        button.backgroundColor = primaryColor.withAlphaComponent(0.045)
        button.titleLabel?.font = .preferredFont(forTextStyle: .body)
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        button.titleLabel?.numberOfLines = 0
        button.titleLabel?.lineBreakMode = .byWordWrapping
        button.contentHorizontalAlignment = .leading
        button.contentEdgeInsets = UIEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
        button.layer.cornerRadius = 10
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
    }
    private func configure(_ button: UIButton, key: String, action: @escaping () -> Void) {
        button.setTitle(text(key), for: .normal)
        styleButton(button)
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
    }
    private func makeButton(_ key: String, action: @escaping () -> Void) -> UIButton {
        let button = UIButton(type: .system); configure(button, key: key, action: action); return button
    }
    private func setStatus(_ value: String?) {
        status.text = value
        status.isHidden = value == nil
    }
    private func beginEdit(_ customer: CRMCustomer?) {
        guard allowed(), !busy else { return }
        self.edit(customer)
        self.listPage.isHidden = true
        self.profilePage.isHidden = false
        self.setStatus(nil)
        self.onPageChanged?()
        UIAccessibility.post(notification: .screenChanged, argument: self.profilePage)
    }
    private func showList() {
        guard !busy else { return }
        self.endEditing(true)
        self.edit(nil)
        self.profilePage.isHidden = true
        self.listPage.isHidden = false
        self.setStatus(nil)
        self.onPageChanged?()
        UIAccessibility.post(notification: .screenChanged, argument: self.listPage)
    }
    private func updateFilterMenus() {
        filter.setTitle(stageFilter.map { text($0.rawValue) } ?? text("FilterAll"), for: .normal)
        let all = UIAction(title: text("FilterAll"), state: stageFilter == nil ? .on : .off) { [weak self] _ in
            guard let self, self.allowed(), !self.busy else { return }
            self.stageFilter = nil
            self.page = 0
            self.updateFilterMenus()
            self.render()
        }
        filter.menu = UIMenu(children: [all] + CRMStage.allCases.map { stage in
            UIAction(title: text(stage.rawValue), state: stageFilter == stage ? .on : .off) { [weak self] _ in
                guard let self, self.allowed(), !self.busy else { return }
                self.stageFilter = stage
                self.page = 0
                self.updateFilterMenus()
                self.render()
            }
        })
        filter.showsMenuAsPrimaryAction = true
        let sortKeys = ["SortDefault", "SortAZ", "SortZA"]
        let orders = CRMListSort.allCases
        sort.setTitle(text(sortKeys[orders.firstIndex(of: sortOrder) ?? 0]), for: .normal)
        sort.menu = UIMenu(children: zip(orders, sortKeys).map { order, key in
            UIAction(title: text(key), state: self.sortOrder == order ? .on : .off) { [weak self] _ in
                guard let self, self.allowed(), !self.busy else { return }
                self.sortOrder = order
                self.page = 0
                self.updateFilterMenus()
                self.render()
            }
        })
        sort.showsMenuAsPrimaryAction = true
    }
    private func updateStage() {
        stage.setTitle(text("Stage") + ": " + text(selectedStage.rawValue), for: .normal)
        stage.menu = UIMenu(children: CRMStage.allCases.map { value in
            UIAction(title: text(value.rawValue), state: selectedStage == value ? .on : .off) { [weak self] _ in
                guard let self, self.allowed(), !self.busy else { return }; self.selectedStage = value; self.updateStage()
            }
        }); stage.showsMenuAsPrimaryAction = true
    }
    private func edit(_ customer: CRMCustomer?) {
        pendingNativePeerID = nil
        reviewedLink = nil; confirmLink.isHidden = true; consentEvidence.text = nil
        if selection?.id != customer?.id {
            historyInput.text = nil
            purpose.text = "campaign"
        }
        selection = customer; name.text = customer?.name; username.text = customer?.username
        source.text = customer?.source
        let now = Date()
        followUpDate.minimumDate = now
        followUpDate.date = max(customer?.followUp ?? now, now)
        phone.text = customer?.phone; labels.text = customer?.labels.joined(separator: ", "); notes.text = customer?.notes ?? ""
        selectedStage = customer?.stage ?? .new; updateStage()
        existingActions.isHidden = customer == nil
        deleteButton.isHidden = customer == nil; confirmDelete.isHidden = true
        mergeCandidate = nil
        renderDetail()
        updateMergeMenu()
    }
    func clear() {
        generation += 1; busy = false; isUserInteractionEnabled = true
        endEditing(true); query.text = nil; records = []; page = 0; stageFilter = nil; sortOrder = .original
        showList(); updateFilterMenus(); render()
    }
    private func perform<T>(_ work: @escaping (CRMStore) throws -> T, errorKey: String = "Error", completion: @escaping (T) -> Void) {
        guard allowed(), !busy else { return }
        endEditing(true); busy = true; isUserInteractionEnabled = false; setStatus(text("Loading"))
        let token = generation, account = accountID, gate = accountGate, flags = flagsStore
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let result = Result { () throws -> T in
                try gate.withLocalAccess(accountID: account) {
                    guard flags.isEnabled(.crm) else { throw CRMError.invalid }
                    let directory = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true).appendingPathComponent("SGCRM-v1", isDirectory: true)
                    return try work(CRMStore(directory: directory, accountID: account))
                }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == token else { return }
                guard self.allowed() else { self.clear(); return }
                self.busy = false; self.isUserInteractionEnabled = true
                switch result {
                case .success(let value): self.setStatus(nil); completion(value)
                case .failure: self.setStatus(self.text(errorKey)); self.confirmDelete.isHidden = true
                }
            }
        }
    }
    /// Called only by the owning account's Inbox. The store checks that the
    /// same saved customer still owns the reviewed peer before opening.
    func openReviewedCustomer(id: UUID, peerID: Int64) {
        perform({ try $0.customerForReviewedLink(id: id, peerID: peerID) }, errorKey: "ReviewedLinkUnavailable") { [weak self] customer in
            guard let self else { return }
            self.beginEdit(customer)
        }
    }

    /// The owning native chat has already verified the private peer identity.
    /// Reading an existing profile or preparing a new form does not write.
    func openNativeCustomer(peerID: Int64, displayName: String) {
        perform({ try $0.customerForPeer(peerID) }, errorKey: "ReviewedLinkUnavailable") { [weak self] customer in
            guard let self else { return }
            self.beginEdit(customer)
            if customer == nil {
                self.pendingNativePeerID = peerID
                self.name.text = displayName
                self.setStatus(self.text("NativePeerReview"))
            }
        }
    }

    func reload() {
        let search = query.text ?? ""
        perform({ try $0.customers(query: search) }) { [weak self] value in
            guard let self else { return }; self.records = value; self.page = 0; self.render()
        }
    }
    private func render() {
        for view in results.arrangedSubviews { results.removeArrangedSubview(view); view.removeFromSuperview() }
        let projection = CRMListProjection.page(records: records, stage: stageFilter, sort: sortOrder, requestedPage: page)
        page = projection.index
        let count = UILabel(); count.textColor = primaryColor; count.numberOfLines = 0
        count.font = .preferredFont(forTextStyle: .subheadline)
        count.adjustsFontForContentSizeCategory = true
        count.text = text("Results") + ": " + String(projection.total); results.addArrangedSubview(count)
        if projection.rows.isEmpty {
            let empty = UILabel()
            empty.font = .preferredFont(forTextStyle: .body)
            empty.adjustsFontForContentSizeCategory = true
            empty.numberOfLines = 0
            empty.textColor = primaryColor
            empty.text = text("EmptyCustomers")
            results.addArrangedSubview(empty)
        }
        for record in projection.rows {
            let button = makeButton("Name") { [weak self] in guard let self, self.allowed(), !self.busy else { return }; self.beginEdit(record) }
            button.setTitle(record.name + " · " + text(record.stage.rawValue), for: .normal)
            button.contentHorizontalAlignment = .leading; results.addArrangedSubview(button)
        }
        if projection.hasPrevious { results.addArrangedSubview(makeButton("Previous") { [weak self] in guard let self else { return }; self.page -= 1; self.render() }) }
        if projection.hasNext { results.addArrangedSubview(makeButton("Next") { [weak self] in guard let self else { return }; self.page += 1; self.render() }) }
        updateMergeMenu()
    }
    private func save() {
        guard allowed(), !busy else { return }
        let existing = selection
        var customer = existing ?? CRMCustomer(accountID: accountID, name: "")
        customer.name = name.text ?? ""; customer.username = username.text ?? ""; customer.phone = phone.text ?? ""
        customer.labels = (labels.text ?? "").components(separatedBy: ","); customer.notes = notes.text ?? ""; customer.stage = selectedStage
        let enteredSource = (source.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        customer.source = enteredSource.isEmpty ? (existing?.source ?? "manual") : enteredSource
        if existing == nil, let peer = pendingNativePeerID {
            customer.peerID = peer
        }
        let candidate = customer
        let nativePeer = pendingNativePeerID
        perform({ store in
            if existing == nil {
                // The current private chat was explicitly selected. Duplicate
                // peer validation in insert rejects concurrent bindings.
                try store.insert([candidate])
                return try nativePeer.flatMap { try store.customerForPeer($0) }
            } else {
                _ = try store.update(candidate)
                return nil
            }
        }) { [weak self] saved in
            guard let self else { return }
            if let saved { self.beginEdit(saved) }
            else { self.showList(); self.reload() }
        }
    }
    private func renderDetail() {
        guard let customer = selection else { detail.text = nil; return }
        var lines: [String] = []
        if let peer = customer.peerID { lines.append(text("LinkedPeer") + ": " + String(peer)) }
        if let followUp = customer.followUp {
            lines.append(text("FollowUp") + ": " + DateFormatter.localizedString(from: followUp, dateStyle: .medium, timeStyle: .short))
        }
        for (purpose, consent) in customer.consent.sorted(by: { $0.key < $1.key }) {
            lines.append(purpose + ": " + consent.status.rawValue)
        }
        for entry in customer.history.suffix(10) {
            lines.append("• " + entry.kind + ": " + entry.text)
        }
        detail.text = lines.joined(separator: "\n")
        detail.isHidden = lines.isEmpty
    }
    private func updateMergeMenu() {
        guard let selection else { mergeButton.isHidden = true; return }
        mergeButton.isHidden = false
        let others = records.filter { $0.id != selection.id }
        mergeButton.menu = UIMenu(children: others.prefix(30).map { other in
            UIAction(title: other.name) { [weak self] _ in
                guard let self else { return }
                self.mergeCandidate = other
                if let preview = try? CRMStore.mergePreview(primary: selection, duplicate: other) {
                    self.detail.text = self.text("MergePreview") + ": " + preview.name + " · " + preview.labels.joined(separator: ", ")
                    self.detail.isHidden = false
                }
            }
        })
        mergeButton.showsMenuAsPrimaryAction = mergeCandidate == nil
    }
    private func mergeSelected() {
        guard allowed(), !busy, let selection, let candidate = mergeCandidate else {
            setStatus(text("MergePick"))
            return
        }
        perform({ store in
            return try store.merge(primaryID: selection.id, duplicateID: candidate.id,
                                   primaryRevision: selection.revision, duplicateRevision: candidate.revision)
        }) { [weak self] merged in self?.edit(merged); self?.reload() }
    }
    private func previewPeerLink() {
        guard allowed(), !busy, let selected = selection, let resolve = resolveLink else { setStatus(text("SelectCustomer")); return }
        reviewedLink = nil; confirmLink.isHidden = true
        let savedUsername = selected.username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !savedUsername.isEmpty, (username.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines) == savedUsername else {
            setStatus(text("LinkSaveUsername")); return
        }
        let token = generation
        resolve(savedUsername) { [weak self] peerID, displayName in
            guard let self, self.allowed(), self.generation == token, !self.busy,
                  self.selection == selected, (self.username.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines) == savedUsername else { return }
            guard let peerID, let displayName else { self.setStatus(self.text("LinkInvalid")); return }
            self.reviewedLink = (selected, peerID)
            self.confirmLink.isHidden = false
            self.setStatus(self.text("LinkReview") + ": " + displayName + " · " + String(peerID)
                + "\n" + self.text("LinkSafety"))
        }
    }

    private func confirmPeerLink() {
        guard allowed(), !busy, let reviewed = reviewedLink, selection == reviewed.customer,
              (username.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines) == reviewed.customer.username.trimmingCharacters(in: .whitespacesAndNewlines) else {
            reviewedLink = nil; confirmLink.isHidden = true; setStatus(text("LinkInvalid")); return
        }
        reviewedLink = nil; confirmLink.isHidden = true
        perform({ try $0.linkReviewedPeer(id: reviewed.customer.id, revision: reviewed.customer.revision, peerID: reviewed.peerID) }) { [weak self] updated in
            self?.edit(updated)
            self?.setStatus(self?.text("LinkDone"))
        }
    }

    private func setConsent(granted: Bool) {
        guard allowed(), !busy, let selection else { setStatus(text("SelectCustomer")); return }
        let purpose = (self.purpose.text ?? "campaign").trimmingCharacters(in: .whitespaces)
        guard !purpose.isEmpty else { return }
        let evidence = (self.consentEvidence.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if granted && (selection.peerID == nil || evidence.isEmpty) { setStatus(text("ConsentEvidenceRequired")); return }
        let consent = CRMConsent(status: granted ? .granted : .revoked,
                                 evidence: evidence.isEmpty ? "manual-revoke" : evidence)
        perform({ try $0.setConsent(id: selection.id, revision: selection.revision, purpose: purpose, consent: consent) }) { [weak self] updated in
            self?.edit(updated); self?.setStatus(self?.text(granted ? "ConsentGranted" : "ConsentRevoked"))
        }
    }
    private func setFollowUp(days: Int?) {
        if let days {
            guard let date = Calendar.current.date(byAdding: .day, value: days, to: Date()) else {
                setStatus(text("FollowUpFuture")); return
            }
            saveFollowUp(date)
        } else {
            saveFollowUp(nil)
        }
    }
    private func saveFollowUp(_ date: Date?) {
        guard allowed(), !busy, var selection else { setStatus(text("SelectCustomer")); return }
        selection.followUp = date
        let candidate = selection
        perform({ try $0.update(candidate) }) { [weak self] updated in
            self?.edit(updated)
            self?.setStatus(self?.text("FollowUpSaved"))
        }
    }
    private func addHistory() {
        guard allowed(), !busy, let selection else { setStatus(text("SelectCustomer")); return }
        let note = (historyInput.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !note.isEmpty else { return }
        perform({ try $0.appendHistory(id: selection.id, revision: selection.revision,
                                       entry: CRMHistoryEntry(kind: "note", text: note)) }) { [weak self] updated in
            self?.historyInput.text = nil; self?.edit(updated)
        }
    }
    private func removeSelected() {
        guard allowed(), !busy, let selected = selection else { return }
        perform({ try $0.delete(id: selected.id, revision: selected.revision) }) { [weak self] _ in self?.showList(); self?.reload() }
    }
}
