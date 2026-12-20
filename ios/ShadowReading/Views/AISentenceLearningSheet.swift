import SwiftUI

struct AISentenceLearningTarget: Identifiable {
    let id = UUID()
    let sentence: String
    let sentenceCN: String?
    let videoPath: String
    let lineIndex: Int
}

@MainActor
final class AISentenceLearningViewModel: ObservableObject {
    @Published var analysis: AISentenceAnalysis?
    @Published var loading = false
    @Published var errorMessage: String?
    @Published var question = ""
    @Published var messages: [AISentenceChatMessage] = []
    @Published var asking = false
    private var cacheKey: String?

    func load(target: AISentenceLearningTarget, config: AITranslationConfig) async {
        guard config.isUsable else {
            errorMessage = AISentenceLearningError.invalidConfig.localizedDescription
            return
        }
        let key = AISentenceLearningCache.shared.key(videoPath: target.videoPath, sentence: target.sentence, config: config)
        cacheKey = key
        if let cached = AISentenceLearningCache.shared.get(key) {
            analysis = cached
            Diagnostics.log("ai learning cache hit line=\(target.lineIndex)")
            return
        }
        await reload(target: target, config: config)
    }

    func reload(target: AISentenceLearningTarget, config: AITranslationConfig) async {
        guard config.isUsable else {
            errorMessage = AISentenceLearningError.invalidConfig.localizedDescription
            return
        }
        loading = true
        errorMessage = nil
        Diagnostics.log("ai learning start line=\(target.lineIndex)")
        defer { loading = false }
        do {
            let result = try await AISentenceCoach(config: config).analyze(
                sentence: target.sentence,
                currentTranslation: target.sentenceCN,
                config: config
            )
            analysis = result
            if let cacheKey = cacheKey ?? Optional(AISentenceLearningCache.shared.key(videoPath: target.videoPath, sentence: target.sentence, config: config)) {
                AISentenceLearningCache.shared.set(cacheKey, result)
            }
            Diagnostics.log("ai learning ok line=\(target.lineIndex)")
        } catch {
            errorMessage = error.localizedDescription
            Diagnostics.log("ai learning failed line=\(target.lineIndex) error=\(error.localizedDescription)")
        }
    }

    func ask(target: AISentenceLearningTarget, config: AITranslationConfig) async {
        let text = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !asking, let analysis else { return }
        question = ""
        messages.append(AISentenceChatMessage(text: text, isUser: true))
        asking = true
        Diagnostics.log("ai learning ask line=\(target.lineIndex)")
        defer { asking = false }
        do {
            let answer = try await AISentenceCoach(config: config).ask(
                question: text,
                sentence: target.sentence,
                currentTranslation: target.sentenceCN,
                analysis: analysis,
                history: Array(messages.dropLast()),
                config: config
            )
            messages.append(AISentenceChatMessage(text: answer, isUser: false))
            Diagnostics.log("ai learning answer ok line=\(target.lineIndex)")
        } catch {
            messages.append(AISentenceChatMessage(text: "回答失败：\(error.localizedDescription)", isUser: false))
            Diagnostics.log("ai learning ask failed line=\(target.lineIndex) error=\(error.localizedDescription)")
        }
    }
}

struct AISentenceLearningSheet: View {
    let target: AISentenceLearningTarget
    @ObservedObject var settings: SettingsStore
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = AISentenceLearningViewModel()

    private var config: AITranslationConfig {
        AITranslationConfig(baseURL: settings.aiBaseURL, model: settings.aiModel, apiKey: settings.aiAPIKey)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    sentenceCard
                    if !config.isUsable {
                        unavailableCard
                    } else if model.loading {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("AI 正在拆解这句…")
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 20)
                    } else if let error = model.errorMessage {
                        GroupBox {
                            VStack(alignment: .leading, spacing: 10) {
                                Text(error).foregroundStyle(.red)
                                Button("重试") {
                                    Task { await model.reload(target: target, config: config) }
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(.orange)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    } else if let analysis = model.analysis {
                        analysisView(analysis)
                        chatView
                    }
                }
                .padding(20)
            }
            .background(Palette.bg.ignoresSafeArea())
            .navigationTitle("AI 整句学习")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if model.analysis != nil, config.isUsable {
                    questionBar
                }
            }
            .task {
                await model.load(target: target, config: config)
                if ProcessInfo.processInfo.environment["SMR_DEBUG_AI_QUESTION"] != nil,
                   model.analysis != nil, model.messages.isEmpty {
                    model.question = ProcessInfo.processInfo.environment["SMR_DEBUG_AI_QUESTION"] ?? ""
                    await model.ask(target: target, config: config)
                }
            }
        }
        .presentationDetents([.large])
    }

    private var sentenceCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("原句 · 第 \(target.lineIndex + 1) 句")
                .font(.caption.bold())
                .foregroundStyle(.secondary)
            Text(target.sentence)
                .font(.system(size: 24, weight: .medium, design: .serif))
                .fixedSize(horizontal: false, vertical: true)
            if let cn = target.sentenceCN, !cn.isEmpty {
                Text(cn).font(.callout).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 16))
    }

    private var unavailableCard: some View {
        GroupBox("还没有配置 AI") {
            VStack(alignment: .leading, spacing: 10) {
                Text("请先在「家长 → AI 设置」里填写 Base URL、模型和 API Key。")
                    .foregroundStyle(.secondary)
                Text("Apple 本地翻译仍可在播放页的「翻译」菜单里使用。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func analysisView(_ analysis: AISentenceAnalysis) -> some View {
        if !analysis.translation.isEmpty {
            GroupBox("AI 翻译") {
                Text(analysis.translation)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        if !analysis.summary.isEmpty {
            GroupBox("一句话理解") {
                Text(analysis.summary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        if !analysis.grammar.isEmpty {
            GroupBox("语法 / 句型") {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(Array(analysis.grammar.enumerated()), id: \.offset) { _, item in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.title).font(.callout.weight(.semibold))
                            Text(item.explanation).font(.callout).foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        if !analysis.phrases.isEmpty {
            GroupBox("重点词组") {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(analysis.phrases.enumerated()), id: \.offset) { _, item in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(item.text).font(.callout.weight(.semibold)).foregroundStyle(.teal)
                            Text(item.meaning).font(.callout)
                            Spacer(minLength: 0)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        if !analysis.vocabulary.isEmpty {
            GroupBox("关键词汇") {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(analysis.vocabulary.enumerated()), id: \.offset) { _, item in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 8) {
                                Text(item.word).font(.callout.weight(.semibold))
                                if !item.partOfSpeech.isEmpty {
                                    Text(item.partOfSpeech).font(.caption2.bold()).foregroundStyle(.orange)
                                }
                            }
                            Text(item.meaning).font(.callout).foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        if !analysis.usage.isEmpty {
            GroupBox("使用场景 / 语气") {
                Text(analysis.usage)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        Button {
            Task { await model.reload(target: target, config: config) }
        } label: {
            Label("重新分析", systemImage: "arrow.clockwise")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private var chatView: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("自由提问").font(.headline)
                Spacer()
                Text("只围绕当前句").font(.caption).foregroundStyle(.secondary)
            }
            if model.messages.isEmpty {
                Text("可以问：为什么用这个时态？某个词组怎么用？这里是什么语气？")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ForEach(model.messages) { message in
                HStack {
                    if message.isUser { Spacer(minLength: 30) }
                    Text(message.text)
                        .font(.callout)
                        .padding(10)
                        .background(message.isUser ? Palette.coralSoft : Palette.card, in: RoundedRectangle(cornerRadius: 12))
                        .textSelection(.enabled)
                    if !message.isUser { Spacer(minLength: 30) }
                }
            }
            if model.asking {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("AI 正在回答…").font(.caption).foregroundStyle(.secondary)
                }
            }
            Text("AI 内容仅供学习参考，可能有误。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private var questionBar: some View {
        HStack(spacing: 8) {
            TextField("问一句关于这句话的问题…", text: $model.question, axis: .vertical)
                .lineLimit(1...3)
                .textFieldStyle(.roundedBorder)
                .submitLabel(.send)
                .onSubmit {
                    Task { await model.ask(target: target, config: config) }
                }
            Button {
                Task { await model.ask(target: target, config: config) }
            } label: {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.title2)
            }
            .disabled(model.question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.asking)
        }
        .padding(12)
        .background(.bar)
    }
}
