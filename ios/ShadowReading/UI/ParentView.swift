import SwiftUI

/// 家长入口：孩子首页不出现 NAS/技术设置；这里保留全部原有能力。
struct ParentView: View {
    @ObservedObject var settings: SettingsStore
    @AppStorage("home.displayName") private var displayName = "Eason"
    @Environment(\.dismiss) private var dismiss

    @State private var showLocal = false
    @State private var showVocabulary = false
    @State private var showRawBrowser = false

    var body: some View {
        NavigationStack {
            ZStack {
                SoftBackground()
                List {
                    Section {
                        HStack(spacing: 10) {
                            Image(systemName: "person.fill")
                                .foregroundStyle(Palette.teal)
                            TextField("问候称呼（默认 Eason）", text: $displayName)
                                .textInputAutocapitalization(.words)
                                .autocorrectionDisabled()
                        }
                    } header: {
                        Text("首页")
                    } footer: {
                        Text("首页会显示「晚上好，\(displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Eason" : displayName)」。")
                    }

                    Section("内容") {
                        Button {
                            showLocal = true
                        } label: {
                            Label("本地视频", systemImage: "play.rectangle.on.rectangle")
                        }
                        Button {
                            showVocabulary = true
                        } label: {
                            Label("词汇工坊", systemImage: "text.book.closed")
                        }
                        Button {
                            showRawBrowser = true
                        } label: {
                            Label("原始文件浏览（NAS 目录）", systemImage: "folder")
                        }
                    }

                    Section("设置") {
                        NavigationLink {
                            SettingsView(settings: settings)
                        } label: {
                            Label("SMB / AI 翻译 / 快捷键", systemImage: "gearshape")
                        }
                    }

                    Section {
                        LabeledContent("当前 NAS", value: "\(settings.host):\(settings.port)/\(settings.shareName)")
                        LabeledContent("起始目录", value: settings.initialPath)
                        LabeledContent("版本", value: versionText)
                        LabeledContent("VLC 库", value: "VLCKit 3.7.2 / libvlc 3.0.23")
                    } header: {
                        Text("信息")
                    }
                }
                .scrollContentBackground(.hidden)
            }
            .navigationTitle("家长")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .sheet(isPresented: $showLocal) {
                LocalMediaView(settings: settings)
            }
            .sheet(isPresented: $showVocabulary) {
                VocabularyLibraryView()
            }
            .sheet(isPresented: $showRawBrowser) {
                NavigationStack {
                    BrowserView(settings: settings)
                        .toolbar {
                            ToolbarItem(placement: .topBarLeading) {
                                Button("关闭") { showRawBrowser = false }
                            }
                        }
                }
            }
        }
    }

    private var versionText: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "v\(version) (\(build))"
    }
}
