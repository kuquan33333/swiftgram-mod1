import Foundation
import UIKit
import SGToolsCore

/// Local-only CRM panel. The host owns the feature/account gate.
final class SGCRMPanel: UIStackView {
    private let accountID: Int64
    private let accountGate: AccountGate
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
    private let notes = UITextView()
    private let stage = UIButton(type: .system)
    private let status = UILabel()
    private let results = UIStackView()
    private var selection: CRMCustomer?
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
    private var primaryColor: UIColor = .label
    private var accentColor: UIColor = .systemBlue

    init(accountID: Int64, accountGate: AccountGate, allowed: @escaping () -> Bool, text: @escaping (String) -> String) {
        self.accountID = accountID; self.accountGate = accountGate; self.allowed = allowed; self.text = text
        super.init(frame: .zero)
        self.axis = .vertical; self.spacing = 12; self.alignment = .fill
        for (field, key) in [(query, "Search"), (name, "Name"), (username, "Username"), (phone, "Phone"), (labels, "Labels")] {
            field.borderStyle = .roundedRect; field.font = .preferredFont(forTextStyle: .body)
            field.adjustsFontForContentSizeCategory = true; field.placeholder = text(key)
            field.accessibilityLabel = text(key)
            self.addArrangedSubview(field)
            if field === query {
                self.addArrangedSubview(makeButton("Search", action: { [weak self] in self?.reload() }))
                results.axis = .vertical; results.spacing = 8
                self.addArrangedSubview(results)
                self.addArrangedSubview(makeButton("New", action: { [weak self] in self?.edit(nil) }))
            }
        }
        let noteTitle = UILabel(); noteTitle.text = text("Notes"); noteTitle.font = .preferredFont(forTextStyle: .body)
        noteTitle.adjustsFontForContentSizeCategory = true; self.addArrangedSubview(noteTitle)
        notes.font = .preferredFont(forTextStyle: .body); notes.adjustsFontForContentSizeCategory = true
        notes.accessibilityLabel = text("Notes"); notes.layer.borderWidth = 1; notes.layer.cornerRadius = 8
        notes.heightAnchor.constraint(greaterThanOrEqualToConstant: 96).isActive = true
        self.addArrangedSubview(notes); self.addArrangedSubview(stage)
        configure(saveButton, key: "Save", action: { [weak self] in self?.save() })
        configure(deleteButton, key: "Delete", action: { [weak self] in self?.confirmDelete.isHidden = false })
        configure(confirmDelete, key: "ConfirmDelete", action: { [weak self] in self?.removeSelected() })
        self.addArrangedSubview(saveButton)
        for (field, key) in [(purpose, "ConsentPurpose"), (consentEvidence, "ConsentEvidence"), (historyInput, "HistoryNote")] {
            field.borderStyle = .roundedRect; field.font = .preferredFont(forTextStyle: .body)
            field.adjustsFontForContentSizeCategory = true; field.placeholder = text(key)
            field.accessibilityLabel = text(key)
            self.addArrangedSubview(field)
        }
        purpose.text = "campaign"
        self.addArrangedSubview(makeButton("ConsentGrant", action: { [weak self] in self?.setConsent(granted: true) }))
        self.addArrangedSubview(makeButton("ConsentRevoke", action: { [weak self] in self?.setConsent(granted: false) }))
        self.addArrangedSubview(makeButton("FollowUpTomorrow", action: { [weak self] in self?.setFollowUp(days: 1) }))
        self.addArrangedSubview(makeButton("FollowUpWeek", action: { [weak self] in self?.setFollowUp(days: 7) }))
        self.addArrangedSubview(makeButton("FollowUpClear", action: { [weak self] in self?.setFollowUp(days: nil) }))
        self.addArrangedSubview(makeButton("HistoryAdd", action: { [weak self] in self?.addHistory() }))
        self.addArrangedSubview(makeButton("OpenChat", action: { [weak self] in
            guard let self, let selection = self.selection else { self?.status.text = self?.text("SelectCustomer"); return }
            self.openChat?(selection)
        }))
        self.addArrangedSubview(makeButton("LinkPreview", action: { [weak self] in self?.previewPeerLink() }))
        configure(confirmLink, key: "LinkConfirm", action: { [weak self] in self?.confirmPeerLink() })
        self.addArrangedSubview(confirmLink)
        configure(mergeButton, key: "Merge", action: { [weak self] in self?.mergeSelected() })
        self.addArrangedSubview(mergeButton)
        detail.numberOfLines = 0; detail.font = .preferredFont(forTextStyle: .footnote)
        detail.adjustsFontForContentSizeCategory = true
        self.addArrangedSubview(detail)
        self.addArrangedSubview(deleteButton); self.addArrangedSubview(confirmDelete)
        status.numberOfLines = 0; status.font = .preferredFont(forTextStyle: .footnote)
        status.adjustsFontForContentSizeCategory = true; self.addArrangedSubview(status)
        self.edit(nil)
    }
    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func applyColors(primary: UIColor, accent: UIColor) {
        primaryColor = primary; accentColor = accent
        for field in [query, name, username, phone, labels, purpose, consentEvidence, historyInput] { field.textColor = primary }
        notes.textColor = primary; notes.layer.borderColor = primary.withAlphaComponent(0.3).cgColor
        status.textColor = primary
        for view in arrangedSubviews { (view as? UIButton)?.tintColor = accent; (view as? UILabel)?.textColor = primary }
        render()
    }
    private func configure(_ button: UIButton, key: String, action: @escaping () -> Void) {
        button.setTitle(text(key), for: .normal); button.tintColor = accentColor
        button.titleLabel?.font = .preferredFont(forTextStyle: .body)
        button.titleLabel?.adjustsFontForContentSizeCategory = true; button.titleLabel?.numberOfLines = 0
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
    }
    private func makeButton(_ key: String, action: @escaping () -> Void) -> UIButton {
        let button = UIButton(type: .system); configure(button, key: key, action: action); return button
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
        reviewedLink = nil; confirmLink.isHidden = true; consentEvidence.text = nil
        selection = customer; name.text = customer?.name; username.text = customer?.username
        phone.text = customer?.phone; labels.text = customer?.labels.joined(separator: ", "); notes.text = customer?.notes ?? ""
        selectedStage = customer?.stage ?? .new; updateStage()
        deleteButton.isHidden = customer == nil; confirmDelete.isHidden = true
        mergeCandidate = nil
        renderDetail()
        updateMergeMenu()
    }
    func clear() {
        generation += 1; busy = false; isUserInteractionEnabled = true
        endEditing(true); query.text = nil; records = []; page = 0; edit(nil); status.text = nil; render()
    }
    private func perform<T>(_ work: @escaping (CRMStore) throws -> T, completion: @escaping (T) -> Void) {
        guard allowed(), !busy else { return }
        endEditing(true); busy = true; isUserInteractionEnabled = false; status.text = text("Loading")
        let token = generation, account = accountID, gate = accountGate
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let result = Result { () throws -> T in
                try gate.withLocalAccess(accountID: account) {
                    let directory = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true).appendingPathComponent("SGCRM-v1", isDirectory: true)
                    return try work(CRMStore(directory: directory, accountID: account))
                }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == token else { return }
                guard self.allowed() else { self.clear(); return }
                self.busy = false; self.isUserInteractionEnabled = true
                switch result {
                case .success(let value): self.status.text = nil; completion(value)
                case .failure: self.status.text = self.text("Error"); self.confirmDelete.isHidden = true
                }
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
        let count = UILabel(); count.textColor = primaryColor; count.numberOfLines = 0
        count.text = text("Results") + ": " + String(records.count); results.addArrangedSubview(count)
        let start = min(page * 30, records.count), end = min(start + 30, records.count)
        for record in records[start..<end] {
            let button = makeButton("Name") { [weak self] in guard let self, self.allowed(), !self.busy else { return }; self.edit(record) }
            button.setTitle(record.name + " · " + text(record.stage.rawValue), for: .normal)
            button.contentHorizontalAlignment = .leading; results.addArrangedSubview(button)
        }
        if page > 0 { results.addArrangedSubview(makeButton("Previous") { [weak self] in guard let self else { return }; self.page -= 1; self.render() }) }
        if end < records.count { results.addArrangedSubview(makeButton("Next") { [weak self] in guard let self else { return }; self.page += 1; self.render() }) }
        updateMergeMenu()
    }
    private func save() {
        guard allowed(), !busy else { return }
        let existing = selection
        var customer = existing ?? CRMCustomer(accountID: accountID, name: "")
        customer.name = name.text ?? ""; customer.username = username.text ?? ""; customer.phone = phone.text ?? ""
        customer.labels = (labels.text ?? "").components(separatedBy: ","); customer.notes = notes.text ?? ""; customer.stage = selectedStage
        let candidate = customer
        perform({ store in
            if existing == nil { try store.insert([candidate]) } else { _ = try store.update(candidate) }
        }) { [weak self] _ in self?.edit(nil); self?.reload() }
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
            status.text = text("MergePick")
            return
        }
        perform({ store in
            return try store.merge(primaryID: selection.id, duplicateID: candidate.id,
                                   primaryRevision: selection.revision, duplicateRevision: candidate.revision)
        }) { [weak self] merged in self?.edit(merged); self?.reload() }
    }
    private func previewPeerLink() {
        guard allowed(), !busy, let selected = selection, let resolve = resolveLink else { status.text = text("SelectCustomer"); return }
        reviewedLink = nil; confirmLink.isHidden = true
        let savedUsername = selected.username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !savedUsername.isEmpty, (username.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines) == savedUsername else {
            status.text = text("LinkSaveUsername"); return
        }
        let token = generation
        resolve(savedUsername) { [weak self] peerID, displayName in
            guard let self, self.allowed(), self.generation == token, !self.busy,
                  self.selection == selected, (self.username.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines) == savedUsername else { return }
            guard let peerID, let displayName else { self.status.text = self.text("LinkInvalid"); return }
            self.reviewedLink = (selected, peerID)
            self.confirmLink.isHidden = false
            self.status.text = self.text("LinkReview") + ": " + displayName + " · " + String(peerID)
                + "\n" + self.text("LinkSafety")
        }
    }

    private func confirmPeerLink() {
        guard allowed(), !busy, let reviewed = reviewedLink, selection == reviewed.customer,
              (username.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines) == reviewed.customer.username.trimmingCharacters(in: .whitespacesAndNewlines) else {
            reviewedLink = nil; confirmLink.isHidden = true; status.text = text("LinkInvalid"); return
        }
        reviewedLink = nil; confirmLink.isHidden = true
        perform({ try $0.linkReviewedPeer(id: reviewed.customer.id, revision: reviewed.customer.revision, peerID: reviewed.peerID) }) { [weak self] updated in
            self?.edit(updated)
            self?.status.text = self?.text("LinkDone")
        }
    }

    private func setConsent(granted: Bool) {
        guard allowed(), !busy, let selection else { status.text = text("SelectCustomer"); return }
        let purpose = (self.purpose.text ?? "campaign").trimmingCharacters(in: .whitespaces)
        guard !purpose.isEmpty else { return }
        let evidence = (self.consentEvidence.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if granted && (selection.peerID == nil || evidence.isEmpty) { status.text = text("ConsentEvidenceRequired"); return }
        let consent = CRMConsent(status: granted ? .granted : .revoked,
                                 evidence: evidence.isEmpty ? "manual-revoke" : evidence)
        perform({ try $0.setConsent(id: selection.id, revision: selection.revision, purpose: purpose, consent: consent) }) { [weak self] updated in
            self?.edit(updated); self?.status.text = self?.text(granted ? "ConsentGranted" : "ConsentRevoked")
        }
    }
    private func setFollowUp(days: Int?) {
        guard allowed(), !busy, var selection else { status.text = text("SelectCustomer"); return }
        selection.followUp = days.map { Date().addingTimeInterval(TimeInterval($0 * 86400)) }
        let candidate = selection
        perform({ try $0.update(candidate) }) { [weak self] updated in self?.edit(updated) }
    }
    private func addHistory() {
        guard allowed(), !busy, let selection else { status.text = text("SelectCustomer"); return }
        let note = (historyInput.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !note.isEmpty else { return }
        perform({ try $0.appendHistory(id: selection.id, revision: selection.revision,
                                       entry: CRMHistoryEntry(kind: "note", text: note)) }) { [weak self] updated in
            self?.historyInput.text = nil; self?.edit(updated)
        }
    }
    private func removeSelected() {
        guard allowed(), !busy, let selected = selection else { return }
        perform({ try $0.delete(id: selected.id, revision: selected.revision) }) { [weak self] _ in self?.edit(nil); self?.reload() }
    }
}
