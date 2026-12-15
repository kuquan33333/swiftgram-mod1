import Foundation

/// AI & Content Studio core (Phase 5). Draft-first: nothing here sends.
/// API keys never live in this core; the UI layer supplies them from Keychain
/// at request time and they are never persisted in drafts or logs.
public enum AIProvider: String, Codable, CaseIterable {
    case openAI, gemini, claude, deepSeek, compatible
    public var defaultBaseURL: String {
        switch self {
        case .openAI: return "https://api.openai.com/v1"
        case .gemini: return "https://generativelanguage.googleapis.com/v1beta"
        case .claude: return "https://api.anthropic.com/v1"
        case .deepSeek: return "https://api.deepseek.com/v1"
        case .compatible: return ""
        }
    }
    public var isOpenAICompatible: Bool { self == .openAI || self == .deepSeek || self == .compatible }
}
public enum AITask: String, Codable, CaseIterable {
    case draft, rewrite, translate, caption, hashtags, bio, customerReply, labelSuggestion, contentPlan, reportSummary
    public var systemPrompt: String {
        switch self {
        case .draft: return "Write a clear, natural draft in the user's language. Return only the draft."
        case .rewrite: return "Rewrite the text keeping its meaning. Return only the rewritten text."
        case .translate: return "Translate the text faithfully. Return only the translation."
        case .caption: return "Write a short engaging caption. Return only the caption."
        case .hashtags: return "Suggest up to 10 relevant hashtags, space separated. Return only hashtags."
        case .bio: return "Write a concise profile bio under 70 characters. Return only the bio."
        case .customerReply: return "Draft a polite customer reply. Do not promise prices, delivery or refunds. Return only the reply draft."
        case .labelSuggestion: return "Suggest up to 5 short CRM labels, comma separated. Return only labels."
        case .contentPlan: return "Create a practical 7-day content plan as a short list."
        case .reportSummary: return "Summarize the report facts without inventing numbers."
        }
    }
}
public struct AIConfig: Codable, Equatable {
    public var provider: AIProvider = .openAI
    public var baseURL: String = AIProvider.openAI.defaultBaseURL
    public var model: String = ""
    public var timeoutSeconds: Int = 60
    public var maxOutputCharacters: Int = 8000
    public var dailyRequestLimit: Int = 100
    public var autoSendEnabled: Bool = false
    public init() {}
    public func validated() throws -> AIConfig {
        guard AIEndpointPolicy.accepts(baseURL: baseURL, requiredBaseURL: provider == .compatible ? nil : provider.defaultBaseURL),
              !model.trimmingCharacters(in: .whitespaces).isEmpty, model.utf8.count <= 128,
              provider != .gemini || AIEndpointPolicy.acceptsModelPath(model),
              (5...300).contains(timeoutSeconds), (100...64000).contains(maxOutputCharacters),
              (1...10000).contains(dailyRequestLimit) else { throw CRMError.invalid }
        return self
    }
}
public struct AIRequestSpec: Equatable {
    public let url: URL
    public let headers: [String: String]
    public let body: Data
    public let timeoutSeconds: Int
}
public enum AIRequestBuilder {
    /// Builds the HTTPS request. `apiKey` is used only in headers of the
    /// returned spec; callers must not log the spec.
    public static func build(config: AIConfig, task: AITask, input: String, apiKey: String) throws -> AIRequestSpec {
        let config = try config.validated()
        guard !apiKey.isEmpty, apiKey.utf8.count <= 8192,
              !apiKey.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              input.utf8.count <= 32768 else { throw CRMError.invalid }
        let base = config.baseURL.hasSuffix("/") ? String(config.baseURL.dropLast()) : config.baseURL
        switch config.provider {
        case .openAI, .deepSeek, .compatible:
            guard let url = URL(string: base + "/chat/completions") else { throw CRMError.invalid }
            let payload: [String: Any] = [
                "model": config.model,
                "messages": [["role": "system", "content": task.systemPrompt], ["role": "user", "content": input]],
                "max_tokens": max(64, config.maxOutputCharacters / 2)
            ]
            return AIRequestSpec(url: url,
                                 headers: ["Content-Type": "application/json", "Authorization": "Bearer \(apiKey)"],
                                 body: try JSONSerialization.data(withJSONObject: payload),
                                 timeoutSeconds: config.timeoutSeconds)
        case .claude:
            guard let url = URL(string: base + "/messages") else { throw CRMError.invalid }
            let payload: [String: Any] = [
                "model": config.model, "max_tokens": max(64, config.maxOutputCharacters / 2),
                "system": task.systemPrompt,
                "messages": [["role": "user", "content": input]]
            ]
            return AIRequestSpec(url: url,
                                 headers: ["Content-Type": "application/json", "x-api-key": apiKey, "anthropic-version": "2023-06-01"],
                                 body: try JSONSerialization.data(withJSONObject: payload),
                                 timeoutSeconds: config.timeoutSeconds)
        case .gemini:
            guard let url = URL(string: base + "/models/\(config.model):generateContent") else { throw CRMError.invalid }
            let payload: [String: Any] = [
                "systemInstruction": ["parts": [["text": task.systemPrompt]]],
                "contents": [["role": "user", "parts": [["text": input]]]],
                "generationConfig": ["maxOutputTokens": max(64, config.maxOutputCharacters / 2)]
            ]
            return AIRequestSpec(url: url,
                                 headers: ["Content-Type": "application/json", "x-goog-api-key": apiKey],
                                 body: try JSONSerialization.data(withJSONObject: payload),
                                 timeoutSeconds: config.timeoutSeconds)
        }
    }
    public static func parseResponse(provider: AIProvider, data: Data, maxCharacters: Int) throws -> String {
        guard data.count <= 2 * 1024 * 1024,
              let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw CRMError.invalid }
        let text: String?
        switch provider {
        case .openAI, .deepSeek, .compatible:
            let choices = root["choices"] as? [[String: Any]]
            text = (choices?.first?["message"] as? [String: Any])?["content"] as? String
        case .claude:
            let blocks = root["content"] as? [[String: Any]]
            text = blocks?.compactMap { $0["text"] as? String }.joined()
        case .gemini:
            let candidates = root["candidates"] as? [[String: Any]]
            let parts = (candidates?.first?["content"] as? [String: Any])?["parts"] as? [[String: Any]]
            text = parts?.compactMap { $0["text"] as? String }.joined()
        }
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw CRMError.invalid }
        return String(text.prefix(maxCharacters))
    }
    /// Redacts anything that looks like a key from an error message.
    public static func redactedError(_ message: String) -> String {
        var result = message
        for pattern in ["sk-[A-Za-z0-9_-]{8,}", "AIza[A-Za-z0-9_-]{8,}", "Bearer\\s+\\S+"] {
            if let regex = try? NSRegularExpression(pattern: pattern) {
                result = regex.stringByReplacingMatches(in: result, range: NSRange(result.startIndex..., in: result), withTemplate: "[redacted]")
            }
        }
        return String(result.prefix(300))
    }
}
/// Daily usage counter, account-scoped; enforces the configured limit.
public final class AIUsageStore {
    private struct Snapshot: Codable { var version = 1; var accountID: Int64; var day: String = ""; var count: Int = 0 }
    private static let lock = NSLock()
    private let file: URL
    public let accountID: Int64
    public init(directory: URL, accountID: Int64) {
        self.accountID = accountID
        self.file = directory.appendingPathComponent("ai-usage-\(accountID).json")
    }
    private static func dayString(_ date: Date) -> String {
        let f = DateFormatter(); f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(secondsFromGMT: 0); f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }
    public func reserve(limit: Int, at date: Date = Date()) throws {
        Self.lock.lock(); defer { Self.lock.unlock() }
        guard (1...10000).contains(limit), date.timeIntervalSinceReferenceDate.isFinite else { throw CRMError.invalid }
        var snapshot = Snapshot(accountID: accountID)
        do {
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            let data = try handle.read(upToCount: 65537) ?? Data()
            guard data.count <= 65536 else { throw CRMError.tooLarge }
            snapshot = try JSONDecoder().decode(Snapshot.self, from: data)
            guard snapshot.version == 1 else { throw CRMError.unsupportedVersion }
            guard snapshot.accountID == accountID else { throw CRMError.wrongAccount }
            guard (0...10000).contains(snapshot.count), !snapshot.day.isEmpty else { throw CRMError.invalid }
        } catch let error as NSError where error.domain == NSCocoaErrorDomain &&
            (error.code == NSFileNoSuchFileError || error.code == NSFileReadNoSuchFileError) {
            // A missing file is the only permitted fresh counter.
        }
        let today = Self.dayString(date)
        guard snapshot.day <= today else { throw CRMError.invalid }
        if snapshot.day != today { snapshot.day = today; snapshot.count = 0 }
        guard snapshot.count < limit else { throw CRMError.tooLarge }
        snapshot.count += 1
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        #if os(iOS)
        try JSONEncoder().encode(snapshot).write(to: file, options: [.atomic, .completeFileProtection])
        #else
        try JSONEncoder().encode(snapshot).write(to: file, options: .atomic)
        #endif
    }
}

/// Content Studio: drafts, templates, calendar.
public struct ContentDraft: Codable, Equatable, Identifiable {
    public var id = UUID()
    public let accountID: Int64
    public var title: String
    public var text: String
    public var mediaRefs: [String] = []
    public var link: String?
    public var pollQuestion: String?
    public var pollOptions: [String] = []
    public var buttons: [String] = []
    public var plannedAt: Date?
    public var updatedAt = Date()
    public init(accountID: Int64, title: String, text: String) {
        self.accountID = accountID; self.title = title; self.text = text
    }
    public func validated() throws -> ContentDraft {
        guard title.utf8.count <= 256, text.utf8.count <= 65536, mediaRefs.count <= 10,
              mediaRefs.allSatisfy({ $0.utf8.count <= 1024 }),
              pollOptions.count <= 10, buttons.count <= 8,
              link.map({ URL(string: $0)?.scheme == "https" }) ?? true else { throw CRMError.invalid }
        if pollQuestion != nil { guard pollOptions.count >= 2 else { throw CRMError.invalid } }
        return self
    }
    public var preview: String {
        var lines = [title, text]
        if let link { lines.append(link) }
        if let pollQuestion { lines.append("📊 " + pollQuestion + " (" + pollOptions.joined(separator: " / ") + ")") }
        if !buttons.isEmpty { lines.append("[" + buttons.joined(separator: "] [") + "]") }
        return lines.filter { !$0.isEmpty }.joined(separator: "\n")
    }
}
public struct ContentTemplate: Codable, Equatable, Identifiable {
    public var id = UUID()
    public var name: String
    public var text: String
    public init(name: String, text: String) { self.name = name; self.text = text }
    public func rendered(values: [String: String]) -> String {
        var result = text
        for (key, value) in values { result = result.replacingOccurrences(of: "{\(key)}", with: value) }
        return result
    }
    public var placeholders: [String] {
        var found: [String] = []
        var rest = text[...]
        while let open = rest.firstIndex(of: "{"), let close = rest[open...].firstIndex(of: "}") {
            let name = String(rest[rest.index(after: open)..<close])
            if !name.isEmpty, !found.contains(name) { found.append(name) }
            rest = rest[rest.index(after: close)...]
        }
        return found
    }
}
public final class ContentStore {
    private struct Snapshot: Codable {
        var version = 1; var accountID: Int64
        var drafts: [ContentDraft] = []; var templates: [ContentTemplate] = []
    }
    private static let lock = NSLock()
    public static let maximumBytes = 8 * 1024 * 1024
    private let file: URL
    public let accountID: Int64
    public init(directory: URL, accountID: Int64) {
        self.accountID = accountID
        self.file = directory.appendingPathComponent("content-\(accountID).json")
    }
    private func locked<T>(_ body: () throws -> T) rethrows -> T { Self.lock.lock(); defer { Self.lock.unlock() }; return try body() }
    private func load() throws -> Snapshot {
        let handle: FileHandle
        do { handle = try FileHandle(forReadingFrom: file) }
        catch let e as NSError where e.domain == NSCocoaErrorDomain && (e.code == NSFileReadNoSuchFileError || e.code == NSFileNoSuchFileError) {
            return Snapshot(accountID: accountID)
        }
        defer { try? handle.close() }
        let data = try handle.read(upToCount: Self.maximumBytes + 1) ?? Data()
        guard data.count <= Self.maximumBytes else { throw CRMError.tooLarge }
        let snapshot = try JSONDecoder().decode(Snapshot.self, from: data)
        guard snapshot.version == 1 else { throw CRMError.unsupportedVersion }
        guard snapshot.accountID == accountID,
              snapshot.drafts.allSatisfy({ $0.accountID == accountID }) else { throw CRMError.wrongAccount }
        guard snapshot.drafts.count <= 1000, snapshot.templates.count <= 200,
              Set(snapshot.drafts.map(\.id)).count == snapshot.drafts.count,
              Set(snapshot.templates.map(\.id)).count == snapshot.templates.count else { throw CRMError.invalid }
        return snapshot
    }
    private func save(_ snapshot: Snapshot) throws {
        let data = try JSONEncoder().encode(snapshot)
        guard data.count <= Self.maximumBytes else { throw CRMError.tooLarge }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        #if os(iOS)
        try data.write(to: file, options: [.atomic, .completeFileProtection])
        #else
        try data.write(to: file, options: .atomic)
        #endif
    }
    /// One consistent read of the local workspace, with deterministic ordering.
    public func workspaceSnapshot() throws -> (drafts: [ContentDraft], templates: [ContentTemplate]) {
        try locked {
            let snapshot = try load()
            let drafts = snapshot.drafts.sorted {
                if $0.updatedAt != $1.updatedAt { return $0.updatedAt > $1.updatedAt }
                return $0.id.uuidString < $1.id.uuidString
            }
            return (drafts, snapshot.templates)
        }
    }

    /// Modify a selected template without silently replacing a newer edit.
    @discardableResult public func saveReviewedTemplate(_ template: ContentTemplate, replacing baseline: ContentTemplate) throws -> ContentTemplate {
        guard template.id == baseline.id, !template.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !template.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              template.name.utf8.count <= 128, template.text.utf8.count <= 65536 else { throw CRMError.invalid }
        return try locked {
            var snapshot = try load()
            guard let index = snapshot.templates.firstIndex(where: { $0.id == baseline.id }),
                  snapshot.templates[index] == baseline else { throw CRMError.stale }
            snapshot.templates[index] = template
            try save(snapshot)
            return template
        }
    }

    public func drafts() throws -> [ContentDraft] { try locked { try load().drafts.sorted { $0.updatedAt > $1.updatedAt } } }
    public func calendar(from: Date, to: Date) throws -> [ContentDraft] {
        try drafts().filter { draft in draft.plannedAt.map { $0 >= from && $0 <= to } ?? false }
            .sorted { ($0.plannedAt ?? .distantPast) < ($1.plannedAt ?? .distantPast) }
    }
    public func saveDraft(_ draft: ContentDraft) throws {
        guard draft.accountID == accountID else { throw CRMError.wrongAccount }
        try locked {
            var snapshot = try load()
            var draft = try draft.validated()
            draft.updatedAt = Date()
            if let index = snapshot.drafts.firstIndex(where: { $0.id == draft.id }) {
                snapshot.drafts[index] = draft
            } else {
                guard snapshot.drafts.count < 1000 else { throw CRMError.tooLarge }
                snapshot.drafts.append(draft)
            }
            try save(snapshot)
        }
    }
    /// Save an explicitly selected draft without silently overwriting a
    /// newer editor's changes. A nil baseline means create only.
    @discardableResult public func saveReviewedDraft(_ draft: ContentDraft, replacing baseline: ContentDraft?) throws -> ContentDraft {
        guard draft.accountID == accountID, baseline.map({ $0.accountID == accountID && $0.id == draft.id }) ?? true else { throw CRMError.wrongAccount }
        return try locked {
            var snapshot = try load()
            let index = snapshot.drafts.firstIndex(where: { $0.id == draft.id })
            if let baseline {
                guard let index, snapshot.drafts[index] == baseline else { throw CRMError.stale }
            } else {
                guard index == nil else { throw CRMError.duplicate }
                guard snapshot.drafts.count < 1000 else { throw CRMError.tooLarge }
            }
            var saved = try draft.validated()
            saved.updatedAt = Date()
            if let index { snapshot.drafts[index] = saved }
            else { snapshot.drafts.append(saved) }
            try save(snapshot)
            return saved
        }
    }

    /// Delete only the version the user reviewed.
    public func deleteReviewedDraft(_ baseline: ContentDraft) throws {
        guard baseline.accountID == accountID else { throw CRMError.wrongAccount }
        try locked {
            var snapshot = try load()
            guard let index = snapshot.drafts.firstIndex(where: { $0.id == baseline.id }),
                  snapshot.drafts[index] == baseline else { throw CRMError.stale }
            snapshot.drafts.remove(at: index)
            try save(snapshot)
        }
    }

    public func deleteReviewedTemplate(_ baseline: ContentTemplate) throws {
        try locked {
            var snapshot = try load()
            guard let index = snapshot.templates.firstIndex(where: { $0.id == baseline.id }),
                  snapshot.templates[index] == baseline else { throw CRMError.stale }
            snapshot.templates.remove(at: index)
            try save(snapshot)
        }
    }

    public func deleteDraft(id: UUID) throws {
        try locked { var s = try load(); s.drafts.removeAll { $0.id == id }; try save(s) }
    }
    public func templates() throws -> [ContentTemplate] { try locked { try load().templates } }
    public func saveTemplate(_ template: ContentTemplate) throws {
        guard template.name.utf8.count <= 128, template.text.utf8.count <= 65536 else { throw CRMError.invalid }
        try locked {
            var snapshot = try load()
            if let index = snapshot.templates.firstIndex(where: { $0.id == template.id }) {
                snapshot.templates[index] = template
            } else {
                guard snapshot.templates.count < 200 else { throw CRMError.tooLarge }
                snapshot.templates.append(template)
            }
            try save(snapshot)
        }
    }
    public func purgeAccount() throws {
        try locked { if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) } }
    }
}
public enum HashtagHelper {
    public static func normalize(_ raw: [String]) -> [String] {
        var seen = Set<String>(); var result: [String] = []
        for tag in raw {
            let cleaned = tag.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "#"))
                .replacingOccurrences(of: " ", with: "")
            guard !cleaned.isEmpty, cleaned.utf8.count <= 64 else { continue }
            let value = "#" + cleaned
            if seen.insert(value.lowercased()).inserted { result.append(value) }
            if result.count == 30 { break }
        }
        return result
    }
}
