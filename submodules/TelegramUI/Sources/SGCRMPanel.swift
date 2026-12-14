import Foundation
import UIKit
import SGToolsCore

/// Local-only CRM panel. The host owns the feature/account gate.
final class SGCRMPanel: UIStackView {
    private let accountID: Int64
    private let allowed: () -> Bool
    private let text: (String) -> String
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
    private var primaryColor: UIColor = .label
    private var accentColor: UIColor = .systemBlue

    init(accountID: Int64, allowed: @escaping () -> Bool, text: @escaping (String) -> String) {
        self.accountID = accountID; self.allowed = allowed; self.text = text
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
        self.addArrangedSubview(saveButton); self.addArrangedSubview(deleteButton); self.addArrangedSubview(confirmDelete)
        status.numberOfLines = 0; status.font = .preferredFont(forTextStyle: .footnote)
        status.adjustsFontForContentSizeCategory = true; self.addArrangedSubview(status)
        self.edit(nil)
    }
    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func applyColors(primary: UIColor, accent: UIColor) {
        primaryColor = primary; accentColor = accent
        for field in [query, name, username, phone, labels] { field.textColor = primary }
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
        selection = customer; name.text = customer?.name; username.text = customer?.username
        phone.text = customer?.phone; labels.text = customer?.labels.joined(separator: ", "); notes.text = customer?.notes ?? ""
        selectedStage = customer?.stage ?? .new; updateStage()
        deleteButton.isHidden = customer == nil; confirmDelete.isHidden = true
    }
    func clear() {
        generation += 1; busy = false; isUserInteractionEnabled = true
        endEditing(true); query.text = nil; records = []; page = 0; edit(nil); status.text = nil; render()
    }
    private func perform<T>(_ work: @escaping (CRMStore) throws -> T, completion: @escaping (T) -> Void) {
        guard allowed(), !busy else { return }
        endEditing(true); busy = true; isUserInteractionEnabled = false; status.text = text("Loading")
        let token = generation, account = accountID
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let result = Result { () throws -> T in
                let directory = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true).appendingPathComponent("SGCRM-v1", isDirectory: true)
                return try work(CRMStore(directory: directory, accountID: account))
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
    private func removeSelected() {
        guard allowed(), !busy, let selected = selection else { return }
        perform({ try $0.delete(id: selected.id, revision: selected.revision) }) { [weak self] _ in self?.edit(nil); self?.reload() }
    }
}
