import Foundation

/// SMB 连接设置。密码只进 Keychain，其他字段进 UserDefaults。
@MainActor
final class SettingsStore: ObservableObject {
    @Published var host: String
    @Published var port: String
    @Published var share: String
    @Published var rootPath: String
    @Published var username: String
    @Published var domain: String
    @Published var password: String
    @Published var message: String?
    /// 只在用户显式保存后为 true；避免输入过程中 RootView 反复切换页面/自动连接。
    @Published private(set) var hasSavedConfiguration: Bool

    // 可选 AI 翻译（OpenAI 兼容接口）
    @Published var aiTranslationEnabled: Bool
    @Published var aiBaseURL: String
    @Published var aiModel: String
    @Published var aiAPIKey: String

    private let defaults = UserDefaults.standard
    private let hostKey = "smb.host"
    private let savedConfigKey = "smb.hasSavedConfiguration"
    private let portKey = "smb.port"
    private let shareKey = "smb.share"
    private let rootPathKey = "smb.rootPath"
    private let userKey = "smb.username"
    private let domainKey = "smb.domain"
    private let aiEnabledKey = "translate.ai.enabled"
    private let aiBaseURLKey = "translate.ai.baseURL"
    private let aiModelKey = "translate.ai.model"

    init() {
        let environment = ProcessInfo.processInfo.environment
        // 只有显式打开 SMR_USE_ENV_CONFIG=1 才读取测试环境变量，避免自动化测试配置污染用户 NAS 设置。
        let useEnvConfig = environment["SMR_USE_ENV_CONFIG"] == "1"
        let savedHost = (useEnvConfig ? environment["SMR_SMB_HOST"] : nil)
            ?? defaults.string(forKey: hostKey)
            ?? ""
        let savedShare = (useEnvConfig ? environment["SMR_SMB_SHARE"] : nil)
            ?? defaults.string(forKey: shareKey)
            ?? "media"
        let savedUser = (useEnvConfig ? environment["SMR_SMB_USER"] : nil)
            ?? defaults.string(forKey: userKey)
            ?? ""
        let savedDomain = (useEnvConfig ? environment["SMR_SMB_DOMAIN"] : nil)
            ?? defaults.string(forKey: domainKey)
            ?? ""
        host = savedHost
        port = (useEnvConfig ? environment["SMR_SMB_PORT"] : nil)
            ?? defaults.string(forKey: portKey)
            ?? "445"
        share = savedShare
        rootPath = defaults.string(forKey: rootPathKey) ?? ""
        username = savedUser
        domain = savedDomain
        if useEnvConfig, let injectedPassword = environment["SMR_SMB_PASSWORD"] {
            password = injectedPassword
        } else {
            password = KeychainStore.load(account: "\(savedHost)|\(savedUser)") ?? ""
        }
        hasSavedConfiguration = defaults.bool(forKey: savedConfigKey)
            || (useEnvConfig && !savedHost.isEmpty)
        aiTranslationEnabled = defaults.bool(forKey: aiEnabledKey)
        let loadedBaseURL = defaults.string(forKey: aiBaseURLKey) ?? "https://api.deepseek.com/v1"
        let loadedModel = defaults.string(forKey: aiModelKey) ?? "deepseek-chat"
        let aiBaseOverride = environment["SMR_AI_BASE_URL"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let aiModelOverride = environment["SMR_AI_MODEL"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        aiBaseURL = aiBaseOverride.isEmpty ? loadedBaseURL : aiBaseOverride
        aiModel = aiModelOverride.isEmpty ? loadedModel : aiModelOverride
        aiAPIKey = environment["SMR_AI_API_KEY"] ?? KeychainStore.load(account: "ai|\(loadedBaseURL)|\(loadedModel)") ?? ""
    }

    var isConfigured: Bool {
        !host.trimmingCharacters(in: .whitespaces).isEmpty
            && !share.trimmingCharacters(in: .whitespaces).isEmpty
            && !username.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// SMB 的 share 名不能包含 `/`；`videos/eason` 表示 share=videos，起始目录=/eason。
    var shareName: String {
        splitShareAndPath(share).share
    }

    var initialPath: String {
        splitShareAndPath(share).path
    }

    private func splitShareAndPath(_ raw: String) -> (share: String, path: String) {
        let normalized = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\", with: "/")
        let parts = normalized
            .split(separator: "/", omittingEmptySubsequences: true)
            .map(String.init)
        guard let first = parts.first else { return ("", "/") }
        let rest = parts.dropFirst().joined(separator: "/")
        if !rest.isEmpty { return (first, "/" + rest) }
        let extra = rootPath
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\", with: "/")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return (first, extra.isEmpty ? "/" : "/" + extra)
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
        defaults.set(rootPath.trimmingCharacters(in: .whitespacesAndNewlines), forKey: rootPathKey)
        defaults.set(trimmedUser, forKey: userKey)
        defaults.set(domain, forKey: domainKey)
        KeychainStore.save(password, account: "\(trimmedHost)|\(trimmedUser)")
        defaults.set(aiTranslationEnabled, forKey: aiEnabledKey)
        defaults.set(aiBaseURL, forKey: aiBaseURLKey)
        defaults.set(aiModel, forKey: aiModelKey)
        if !aiAPIKey.isEmpty {
            KeychainStore.save(aiAPIKey, account: "ai|\(aiBaseURL)|\(aiModel)")
        }
        hasSavedConfiguration = true
        defaults.set(true, forKey: savedConfigKey)
        message = "已保存"
    }

    func makeClient() throws -> SMBClient {
        try SMBClient(
            host: host.trimmingCharacters(in: .whitespacesAndNewlines),
            share: shareName,
            username: username.trimmingCharacters(in: .whitespacesAndNewlines),
            password: password,
            domain: domain.trimmingCharacters(in: .whitespacesAndNewlines),
            port: UInt16(port) ?? 445
        )
    }
}
