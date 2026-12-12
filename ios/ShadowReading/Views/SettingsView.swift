import SwiftUI

/// SMB 设置页。Phase 0 只需要地址/共享/账号/密码和一次连接测试。
struct SettingsView: View {
    @ObservedObject var settings: SettingsStore
    @ObservedObject private var shortcutSettings = ShortcutSettings.shared
    @AppStorage("subtitles.hideTranscriptToo") private var hideTranscriptToo = false
    @State private var testing = false
    @State private var testResult: String?
    @State private var testOK = false

    var body: some View {
        Form {
            Section {
                TextField("NAS 地址（局域网 IP）", text: $settings.host)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                TextField("端口", text: $settings.port)
                    .keyboardType(.numberPad)
                TextField("共享名", text: $settings.share)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("用户名", text: $settings.username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField("密码", text: $settings.password)
                TextField("域（可选）", text: $settings.domain)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            } header: {
                Text("SMB 连接")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("当前目标：smb://\(settings.host.isEmpty ? "未填" : settings.host):\(settings.port)/\(settings.shareName.isEmpty ? "未填" : settings.shareName)  起始目录：\(settings.initialPath)  用户：\(settings.username.isEmpty ? "未填" : settings.username)")
                    Text("共享名直接写完整路径即可，例如 `videos/eason` 或 `videos\\eason`：第一段是 SMB 共享，后面是共享内目录，App 会自动进入该目录。NAS 用 445 端口和你的 NAS 账号。")
                }
            }

            Section {
                Button {
                    Task { await testConnection() }
                } label: {
                    HStack {
                        if testing { ProgressView().padding(.trailing, 4) }
                        Text(testing ? "正在连接…" : "测试连接")
                    }
                }
                .disabled(testing || settings.host.isEmpty)

                if let testResult {
                    Label(testResult, systemImage: testOK ? "checkmark.circle.fill" : "xmark.octagon.fill")
                        .foregroundStyle(testOK ? .green : .red)
                        .font(.footnote)
                }
            }

            Section {
                Toggle("启用 AI 翻译", isOn: $settings.aiTranslationEnabled)
                TextField("Base URL", text: $settings.aiBaseURL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                TextField("模型", text: $settings.aiModel)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField("API Key", text: $settings.aiAPIKey)
                Text("默认用 Apple 本地翻译；配置 AI 后可在播放页选择 AI 翻译。Key 只存 Keychain。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } header: {
                Text("AI 翻译（可选）")
            } footer: {
                Text("兼容 DeepSeek / OpenAI / 自建 /v1/chat/completions 接口。")
            }

            Section {
                Button("填入 Phase 0 演示配置") {
                    settings.host = "192.168.1.20"
                    settings.port = "1446"
                    settings.share = "media"
                    settings.username = "testuser"
                    settings.password = "testpass"
                    settings.domain = ""
                    testResult = nil
                }
            } footer: {
                Text("仅用于 Phase 0 本机临时 SMB 测试；正式版删除。")
            }

            Section {
                Toggle("一键关字幕时同时隐藏右侧字幕文本", isOn: $hideTranscriptToo)
            } header: {
                Text("播放与字幕")
            } footer: {
                Text("右侧台本窗口不会关闭；只是把台本里的英文/中文文本隐藏，方便纯听力练习。")
            }

            Section {
                ForEach(ShortcutAction.allCases) { action in
                    HStack {
                        Text(action.title)
                        Spacer()
                        TextField(action.defaultKeys, text: Binding(
                            get: { shortcutSettings.bindings[action] ?? action.defaultKeys },
                            set: { shortcutSettings.bindings[action] = $0 }
                        ))
                        .multilineTextAlignment(.trailing)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .frame(maxWidth: 150)
                    }
                }
                Button("恢复 DashPlayer 默认快捷键") {
                    shortcutSettings.resetToDashPlayerDefaults()
                }
            } header: {
                Text("快捷键")
            } footer: {
                Text("多个键用英文逗号分隔；支持字母、space、left/right/up/down、return、tab。默认：e 英文、c 中文、u 自动暂停、空格播放/暂停。")
            }

            Section {
                Button("保存") {
                    settings.save()
                }
                .disabled(!settings.isConfigured)
                if let message = settings.message {
                    Text(message).font(.footnote).foregroundStyle(.secondary)
                }
            } footer: {
                Text("密码保存在 Keychain，不写入 UserDefaults。")
                Text(versionText).font(.caption2).foregroundStyle(.tertiary)
            }
        }
        .navigationTitle("影子跟读 · v\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?")")
    }

    private var versionText: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "影子跟读 v\(version) (build \(build))"
    }

    private func testConnection() async {
        testing = true
        testResult = nil
        do {
            let client = try settings.makeClient()
            try await client.connect()
            let items = try await client.list(path: "/")
            testOK = true
            testResult = "连接成功（\(settings.host):\(settings.port)/\(settings.shareName)，起始目录 \(settings.initialPath)），发现 \(items.count) 个条目"
            client.disconnect()
        } catch {
            testOK = false
            testResult = "连接失败（\(settings.host):\(settings.port)/\(settings.shareName)）：\(error.localizedDescription)"
        }
        testing = false
    }
}
