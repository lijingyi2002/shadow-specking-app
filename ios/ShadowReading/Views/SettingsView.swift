import SwiftUI

/// SMB 设置页。Phase 0 只需要地址/共享/账号/密码和一次连接测试。
struct SettingsView: View {
    @ObservedObject var settings: SettingsStore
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
                Text("iPad 上不能填 127.0.0.1；请填运行 SMB 服务的电脑/ NAS 的局域网 IP。Phase 0 用 Mac 上的临时 SMB 服务：192.168.1.20:1446，共享 media。")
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
                Button("保存") {
                    settings.save()
                }
                .disabled(!settings.isConfigured)
                if let message = settings.message {
                    Text(message).font(.footnote).foregroundStyle(.secondary)
                }
            } footer: {
                Text("密码保存在 Keychain，不写入 UserDefaults。")
            }
        }
        .navigationTitle("影子跟读 · Phase 0")
    }

    private func testConnection() async {
        testing = true
        testResult = nil
        do {
            let client = try settings.makeClient()
            try await client.connect()
            let items = try await client.list(path: "/")
            testOK = true
            testResult = "连接成功，发现 \(items.count) 个条目"
            client.disconnect()
        } catch {
            testOK = false
            testResult = "连接失败：\(error.localizedDescription)"
        }
        testing = false
    }
}
