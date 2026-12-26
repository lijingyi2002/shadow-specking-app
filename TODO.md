# 小影跟读 · 功能路线图 / TODO

最后更新：2026-12-26

本文件记录已经确认的产品方向和逐项实施计划。每完成一项功能，必须同步更新：

1. 本文件的 `Status` 与 `Implementation Notes`；
2. 对应代码与自动化测试；
3. `README.md` 和必要的 `docs/ISSUES.md` 说明；
4. 真机验证结果与证据位置。

实施仍采用分角色流程：Planner → Developer → Test Engineer → QA → 只读 Reviewer → 真机验收。

## 已确认的产品原则

- 当前主要使用者不到 9 岁。默认以「看懂 + 逐句复述 repeat-after」为主，不把同步影子跟读当默认要求。
- 进阶影子跟读按阶段解锁：听读 → 短片段复述 → 整句复述 → 字幕渐隐 → 延迟跟读 → 同步影子。
- 台本只合并原始字幕，不拆分任何原始字幕；单条原始长句超过 12 或 15 词也原样保留。
- 合并条件：无句末标点、非音乐/音效、间隔 `<0.9s`、合并后英文词数 `<=12`；保留最多 4 cue、12 秒、200 字符保护。
- ASR 不处理 Bluey 这类互动对白/音效密集的内容；优先面向 Love Monster 这类可跟读、但硬字幕烧录在 MP4 画面内的视频。
- ASR 只能听音频生成独立外挂字幕，不能抹掉画面里已经烧录的硬字幕；隐藏字幕时必须联动现有硬字幕遮挡条。
- 词典以本地优先：本地查不到时才回退在线服务。

## 已完成：ASR 生成硬字幕 MP4 的外挂字幕

**Status:** 第一版已实现、完成 iPad 真机生成验证并推送至 `origin/dev/vlc4-session`（`e624d74`）。

### 目标

当 MP4/MOV 没有同名 `.srt`、也没有可提取的文本字幕轨时，从视频音轨在端侧生成一份带时间戳的英文外挂字幕，使字幕可以开关、翻译、逐句跳转、自动暂停和词汇学习。

### 拟采用的实现路线

- NAS MP4/MOV（第一版范围）：使用现有 `SMBClient` 分块下载 MP4 到临时文件，然后用 `AVAudioFile` 直接读取其中的音频轨，交给 Apple `SpeechAnalyzer` / `SpeechTranscriber`。验证发现 `AVAudioFile` 可以直接打开带视频的 MP4，不需要额外生成 PCM 文件。
- 本地 MP4/MOV：后续复用同一生成链路；第一版先完成 NAS 路径。
- iPadOS 26+：使用 Apple `SpeechAnalyzer`，端侧运行并输出带时间范围的结果；iPadOS 18–25 明确提示暂不支持，第一版不接 WhisperKit/云 API。
- ASR 原始结果先按停顿和自然边界整理成适合跟读的短段，再接入现有 `SubtitleLine` / `SubtitleSegmenter` 流程；ASR 新生成阶段上限为 15 词（原始台本仍保持 12 词合并规则），优先在标点、连接词和 `to` 等自然边界切分，不能事后拆原始字幕。
- ASR 字幕只持久化到 NAS 源目录 `视频名.asr.srt`；App 本地不保存 `.asr.srt` 缓存。启动时清理旧版本遗留的本地 `*.asr.srt` 缓存，普通 MKV `.srt` 缓存不受影响。

### 已确认的产品边界

1. NAS 路径 `/Volumes/Videos/Eason/LoveMonster/S1/` 已验证：S01E01–E04 有同名 `.srt`；S01E05–E27 没有 `.srt`；27 个 MP4 都没有文本字幕轨，抽查画面确认字幕烧录在视频画面中。
2. NAS MP4 是第一优先级；本地文件以后再做。
3. ASR 必须由用户手动点击开始，不自动运行。
4. 第一版使用 Apple 原生 SpeechAnalyzer（iPadOS 26+），不接 WhisperKit/云 API。
5. 源目录可写时生成 `视频名.asr.srt`，已有同名字幕永不覆盖；不在 App 本地持久化 ASR 字幕。
6. 第一版不做复杂纠错编辑器，但标记 ASR 来源，并支持重新生成/删除；ASR 对歌曲、人名、连读可能出错。

### 已完成的 POC

- S01E05 音频（7 分钟）在 Mac 上用 `AVAudioFile` 直接读取 MP4，`SpeechAnalyzer` 首次安装资源后转写约 5.4 秒，得到 92 条带时间范围的结果。
- 已确认 API：`SpeechTranscriber.isAvailable`、`AssetInventory.assetInstallationRequest`、`SpeechAnalyzer.analyzeSequence(from: AVAudioFile)`、`result.range`。
- 质量样例：能正确识别大部分对白；存在少量误识别（如 “Pineapple Caton”），因此第一版需要保留“自动生成”标记和重新生成能力。

### Implementation Notes

- `ASRSubtitleGenerator.swift`：NAS MP4 以 8MB 分块下载到临时文件，`AVAudioFile` 直接读取 MP4 音轨，iPadOS 26+ `SpeechAnalyzer` 端侧转写；完成后删除临时文件。
- `ASRSubtitleBuilder.swift`：过滤空句/纯标点，ASR 结果按 ≤15 词切分，优先句末标点、逗号、分号和自然连接词；S01E05 的 27 词样本切成 13+14，切点在 `it's time / to follow`。
- `PlayerScreen.swift`：NAS `mp4/m4v/mov` 无字幕时显示手动“生成字幕”，生成前暂停 VLC；显示阶段/进度/取消；成功/失败提示；ASR 字幕自动启用硬字幕挡条；隐藏字幕不露出烧录字幕。
- 文件规则：只写 NAS 的 `视频名.asr.srt`；已有 `.srt`/`.asr.srt` 永不覆盖；NAS 写失败时字幕仅在当前会话内存中使用并明确提示。
- 本地缓存清理：App 启动时删除 `Documents/SubtitleCache/*.asr.srt`；真机日志确认 `asr legacy local cache removed count=2`，普通 `.srt` 缓存保留。
- 验证：Mac POC 对 S01E05 约 10 秒得到 91 条结果；iPad 真机已成功生成 S01E05、S01E06 的 NAS `.asr.srt`；全量测试 281 项通过，KMP/无签名 Xcode 构建通过。
- 已知限制：人名、歌曲、连读可能误识别；第一版无纠错编辑器；本地文件 ASR 后续再做。

### 验收草案

- 已有 `.srt` 的文件不触发 ASR，原字幕不被覆盖。
- 硬字幕 MP4 能生成独立 SRT，显示为可开关字幕；关闭时硬字幕遮挡条生效。
- 字幕与音频时间同步，后台/锁屏/退出后可恢复或重新生成。
- 生成字幕后可以正常翻译、自动暂停、点句、收藏、词汇抽取和录音。
- 失败时有明确原因，不阻塞原视频播放。

## 已完成：离线词典、词频标签和更多例句

**Status:** 已实现并完成本机测试与 iPadOS 构建验证；改动在 `dev/vlc4-session`，待 iPad 真机验收后提交。

旧版英文释义依赖在线 `dictionaryapi.dev`，离线时没有词典释义。新版已将裁剪后的只读词典随 App 打包，本地优先查询。

### 计划

- 评估 ECDICT 数据与许可证，裁剪 3–5 万常用词的只读 SQLite。
- 本地优先字段：中文释义、英文释义、词性、词形变化、柯林斯星级、BNC/COCA 词频、考试标签、更多例句。
- 先查本地，查不到再回退当前离线 API；查询结果缓存。
- 词形变化支持 `went → go`、`children → child` 等；词卡 UI 增加词频、考试标签和更多例句。
- 控制 App 包体积，数据表版本化，不破坏已有 `vocabulary.sqlite3` 的复习记录。

### Implementation Notes

- 新增 `OfflineDictionaryService.swift`：以只读方式打开 App Bundle 内的 `offline_dictionary.sqlite`，带串行访问与内存缓存；不写 Documents，不创建 WAL/SHM，不改变用户词汇/复习库。
- 数据包：`ios/ShadowReading/Resources/offline_dictionary.sqlite`，13MB，38,400 词、28,802 条词形映射、28,735 条例句（覆盖 16,314 词）。
- 字段：中文释义、英文释义/词性、音标、Collins 星级、Oxford 3000、中考/高考/四六级/考研/托福/雅思/GRE 标签、BNC/现代语料排名、基础词形与屈折变化。
- 词形关系：`went → go`、`children → child`、`happier → happy`、`gave → give` 已验证；精确收录的独立词条（如 `number`、`building`、`ground`、`saw`）始终保留自身释义和例句，不会被误重定向。
- 例句：优先展示 Tatoeba 中英双语例句（保留中文和逐句 attribution），不足时补充 Open English WordNet 英文例句；过滤与目标词无关、过短过长和儿童不宜的内容。
- `DictionaryService` 先查本地，命中即返回且不联网；未命中才回退 `dictionaryapi.dev`。
- 词卡显示本地中文含义、音标、来源、考试/词频标签、英文释义、词形变化和更多例句；原句仍可按需使用 Apple Translation，且不影响已命中的本地释义。
- 复习页揭晓答案时优先显示本地中文含义，本地未命中才走翻译缓存与 Apple Translation 回退。
- 许可证与逐句署名见 `docs/THIRD-PARTY-NOTICES.md`；原始 63MB ECDICT CSV、60MB OEWN 压缩包和 Tatoeba 源文件不进入仓库。
- 验证：OfflineDictionary 117 项；全量 Swift 测试 398 项；KMP 构建、无签名 iPadOS 构建和 App Bundle 资源哈希检查通过。

### 已知限制

- 38,400 词中约 16,314 词有本地句库例句；其余词仍可看中文/英文释义和字幕原句，暂无本地例句。
- Tatoeba 中文沿用上游原文，可能同时出现简体和繁体。
- ECDICT 原词条保留完整语义，包含少量不面向儿童的释义；如需严格儿童版，后续可做义项过滤。
- `bluey` 这类不在常用词/考试词表中的专名未离线收录，会走在线回退。

## 进行中：适合当前孩子的跟读增强

**Status:** 学习字幕模式、六档倍速和录音反馈第一版均已通过用户真机验收；句内 A-B 循环、独立速度阶梯和弱句队列已取消；延迟跟读待后续澄清。

- 已取消：句内短语 A-B 循环和独立速度阶梯（用户确认不需要）。
- [x] 学习字幕模式：播放页独立紧凑「学习」按钮按 `关键词 → 隐藏 → 完整` 循环；默认完整、新视频重置；中文仍由原开关独立控制。
- [x] 关键词提示：使用本地离线词典的词性/词频选 2–4 个语义锚点（候选不足时允许 1 个保底），功能词完全隐藏；相邻选中词仅在只隔空白时合并；同一句结果固定。
- [x] 可编辑快捷键：新增“开始学习 / 切换字幕渐隐”，默认 `l`，设置页可修改。
- [x] 倍速选项整理：固定 `[0.6, 0.75, 0.9, 1.0, 1.2, 1.5]`，历史旧档位读入时自动归一到最近档。
- 已取消：弱句队列（用户确认与收藏重叠，收藏继续承担重点句标记）。
- [x] 录音反馈第一版：新录音首次自动回放时自动开始本地 Apple SpeechAnalyzer 检查；提示可能漏词、多词、粗略语速和明显停顿，不显示分数，不评价重音/连读/语调，不保存原始转写。
- [ ] 延迟跟读只作为熟悉短句的进阶模式，可配置 0.5/1/1.5 秒，不作为默认要求。

### 学习字幕 / 倍速 Implementation Notes

- 新增 `LearningSubtitlePolicy.swift`：三档纯状态机、可注入 metadata 的 `LearningKeywordExtractor`。
- 新增 `LearningSubtitleKeywordService.swift`：后台串行查询 `OfflineDictionaryService`，解析词性、BNC/现代语料排名并缓存整句结果；词典缺失时使用确定性纯规则 fallback。
- 关键词目标数：全句英文 token 0–9 → 2，10–13 → 3，14+ → 4；可用候选不足时自然少于 2，全功能词时保底 1 个。名词/动词为主，形容词/副词次之，词频只作小幅区分；优先保证名词与动词各一，按原句顺序输出；仅空白相邻的选中 token 合并为词组。
- 播放页保留原眼睛隐藏按钮并新增独立学习按钮；关键词模式不可点词，完整模式保持点词查词典；学习隐藏阶段联动 ASR 硬字幕挡条；手动英文/中英开关会退出学习模式，中文开关不影响学习档位。
- `PlaybackRateOptions` 由主 VLC 与 Legacy 播放器共用；历史旧倍速读取/设置时归一到最近档。
- 验证：`LearningSubtitle` 82 项通过；全量测试 502 项通过；无签名 iPadOS 构建通过；离线词典 DB 前后 SHA 不变。
- 用户已初步验收通过：三档循环按钮、`l` 快捷键、关键词提示、隐藏档 ASR 挡条、中文独立开关、六档倍速与旧档位迁移。

### 播放页布局收紧 Implementation Notes

- 视频与右侧台本之间新增延续台本暖色底的分栏区域和低对比 `<->` 小圆角拖动柄，台本宽度限制在 `240–500pt`，默认 `340pt`；拖动时只更新手柄与预览线，松手后一次性提交宽度，避免台本文字反复折行；宽度持久化，双击恢复默认；`TranscriptLayoutPolicy` 覆盖边界和非法值测试。
- 分隔区域使用与台本相同的背景铺法，一起延伸到底部安全区，避免底部露出播放页黑底形成错位。
- 分隔区域布局宽度压到 8pt，可见拖动柄缩为 16×30pt，同时保留 28pt 手势感应区；台本时间列由 40pt 缩到 30pt，已录音句子只显示一个可点击橙色实心麦克风，不再额外占位显示播放图标。
- 移除播放页顶栏“词汇”按钮，首页独立“词汇”页继续保留全部功能与入口；学习按钮保留图标并显示 `学习 / 关键词 / 隐藏`，顶栏所有工具按钮统一增加浅色底、细边框和明确点击区。
- 验证：PlaybackInteractionPolicy 新增宽度边界断言；全量测试 599 项通过；签名 iPadOS 构建通过；待真机验收拖动、双击恢复与横竖屏布局。

### 录音反馈 Implementation Notes

- 新增 `SpeakingFeedbackPolicy.swift`：词归一（缩写、弯引号、连字符）、相邻两词/合成词等价、填充词过滤、LCS 漏词/多词、功能小词与内容词分类、低置信度保护。
- 新增 `SpeechTimingAnalyzer.swift` 与 `RecordingAudioTimingExtractor.swift`：通过 AVAssetReader 解码 AAC m4a 为 44.1kHz 单声道 Float32 PCM，20ms RMS、滞回检测语音起止、尾部静音排除、明显停顿、停顿比例和播放倍速换算后的粗略语速。
- 新增 `RecordingSpeechTranscriber.swift`：仅 iPadOS 26+，端侧 SpeechTranscriber/SpeechAnalyzer；按 AttributedString run 置信度加权平均；低于 0.55 或有效词不足时只显示“识别不够清楚”。
- 新增 `RecordingFeedbackController.swift` 与 `RecordingFeedbackCard.swift`：首次自动回放触发、取消、60 秒超时、旧请求丢弃；反馈显示在 RecordingBar 下方，不增加手动检查按钮；换句/重录/删除/退出时清理，不持久化转写或反馈。
- 与录音条/`RecorderController` 联动：新录音自动回放成功启动时通过一次性 `PassthroughSubject` 事件直接启动反馈，不再依赖 SwiftUI 合并多个 `@Published` 状态后的 `.onChange`；每次新录音只发送一次，同路径重录也可再次触发，反馈分析与回放并行。
- 历史录音验证（10 条 S01E03 m4a）：10/10 可解码；3 条低置信度（0.46–0.50）判“识别不够清楚”，7 条可靠；包含漏词、多词、语速与明显停顿样例；`piggy back/piggyback` 等价和 `aw/wow` 语气词处理验证通过。
- 验证：`SpeakingFeedback` 91 项通过；全量本机测试 593 项通过；无签名/签名 iPadOS 构建通过；KMP 构建通过。
- 第一版限制：停顿/语速为能量启发式；ASR 对儿童发音、环境噪音和近音词仍可能误识别，文案使用“可能”；不评价重音、连读、语调。

## 后续候选

- MKV 多字幕轨、ASS/PGS 和字幕轨选择。
- 首次 MKV 字幕提取性能重新设计；此前 SMB 稀疏 Range 方案已真机否决。
- 片段收藏与语境视频片段。
- 录音多 take、导出/分享、波形与发音对比。
- 离线下载整集视频、字幕和词汇。
- 深色主题/字体大小/界面尺寸设置。
- PiP/AirPlay、手势控制。
- Android 客户端与 `PlaybackSession` KMP 化。
- 后续架构重构阶段统一删除 LegacyAVPlayerScreen/AVPlayer 废弃路径；当前暂保留，不单独处理。
- 正式发布前的 LGPL 合规和 VLCKit 4 长期稳定性验证。

## 当前已知问题 / 技术债

- I-003：首次 MKV 字幕提取仍需全量扫描；SMB 稀疏尝试失败，需另设计。
- I-015：片尾最后一句反复 next 时 VLC 时间回跳的边界问题。
- 锁屏前已暂停的旧播放器，回前台自动重播可能出现 VLC seek EOF。
- I-008、I-014 和物理键盘 `Q` 按住录音仍待真机复验。
- `docs/DASHPLAYER-GAP.md`、`docs/ISSUES.md` 中部分旧状态已经过期，后续整理。
