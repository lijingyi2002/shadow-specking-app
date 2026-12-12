import Foundation

/// SMB 连接设置。密码只进 Keychain，其他字段进 UserDefaults。
@MainActor
final class SettingsStore: ObservableObject {
    @Published var host: String
    @Published var port: String
    @Published var share: String
    @Published var username: String
    @Published var domain: String
    @Published var password: String
    @Published var message: String?

    // 可选 AI 翻译（OpenAI 兼容接口）
    @Published var aiTranslationEnabled: Bool
    @Published var aiBaseURL: String
    @Published var aiModel: String
    @Published var aiAPIKey: String

    private let defaults = UserDefaults.standard
    private let hostKey = "smb.host"
    private let portKey = "smb.port"
    private let shareKey = "smb.share"
    private let userKey = "smb.username"
    private let domainKey = "smb.domain"
    private let aiEnabledKey = "translate.ai.enabled"
    private let aiBaseURLKey = "translate.ai.baseURL"
    private let aiModelKey = "translate.ai.model"

    init() {
        let environment = ProcessInfo.processInfo.environment
        let savedHost = environment["SMR_SMB_HOST"] ?? defaults.string(forKey: hostKey) ?? ""
        let savedShare = defaults.string(forKey: shareKey) ?? "media"
        let savedUser = defaults.string(forKey: userKey) ?? ""
        let savedDomain = environment["SMR_SMB_DOMAIN"] ?? defaults.string(forKey: domainKey) ?? ""
        host = savedHost
        port = environment["SMR_SMB_PORT"] ?? defaults.string(forKey: portKey) ?? "445"
        share = environment["SMR_SMB_SHARE"] ?? savedShare
        username = environment["SMR_SMB_USER"] ?? savedUser
        domain = savedDomain
        if let injectedPassword = environment["SMR_SMB_PASSWORD"] {
            password = injectedPassword
        } else {
            password = KeychainStore.load(account: "\(savedHost)|\(savedUser)") ?? ""
        }
        aiTranslationEnabled = defaults.bool(forKey: aiEnabledKey)
        let loadedBaseURL = defaults.string(forKey: aiBaseURLKey) ?? "https://api.deepseek.com/v1"
        let loadedModel = defaults.string(forKey: aiModelKey) ?? "deepseek-chat"
        aiBaseURL = loadedBaseURL
        aiModel = loadedModel
        aiAPIKey = KeychainStore.load(account: "ai|\(loadedBaseURL)|\(loadedModel)") ?? ""
    }

    var isConfigured: Bool {
        !host.trimmingCharacters(in: .whitespaces).isEmpty
            && !share.trimmingCharacters(in: .whitespaces).isEmpty
            && !username.trimmingCharacters(in: .whitespaces).isEmpty
    }

    func save() {
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedShare = share.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        host = trimmedHost
        share = trimmedShare
        username = trimmedUser
        defaults.set(trimmedHost, forKey: hostKey)
        defaults.set(port, forKey: portKey)
        defaults.set(trimmedShare, forKey: shareKey)
        defaults.set(trimmedUser, forKey: userKey)
        defaults.set(domain, forKey: domainKey)
        KeychainStore.save(password, account: "\(trimmedHost)|\(trimmedUser)")
        defaults.set(aiTranslationEnabled, forKey: aiEnabledKey)
        defaults.set(aiBaseURL, forKey: aiBaseURLKey)
        defaults.set(aiModel, forKey: aiModelKey)
        if !aiAPIKey.isEmpty {
            KeychainStore.save(aiAPIKey, account: "ai|\(aiBaseURL)|\(aiModel)")
        }
        message = "已保存"
    }

    func makeClient() throws -> SMBClient {
        try SMBClient(
            host: host.trimmingCharacters(in: .whitespacesAndNewlines),
            share: share.trimmingCharacters(in: .whitespacesAndNewlines),
            username: username.trimmingCharacters(in: .whitespacesAndNewlines),
            password: password,
            domain: domain.trimmingCharacters(in: .whitespacesAndNewlines),
            port: UInt16(port) ?? 445
        )
    }
}
