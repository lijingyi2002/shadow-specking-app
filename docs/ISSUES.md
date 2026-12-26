# Issue 记录

## I-024：播放页台本宽度可拖动与顶栏精简（已实现，待真机验收）

- 需求：右侧台本固定 380pt 偏宽；顶栏按钮过多，移除播放页“词汇”，学习按钮改小并简称为“学习”。
- 实现：视频与台本间的分隔区域延续台本暖色底，使用低对比细线和居中 `<->` 小圆角拖动柄，避免透明占位露出播放页黑底形成两条黑边；拖动过程中只移动拖动手柄和分隔预览线，松手后才提交宽度，避免台本文字在拖动时反复折行跳动；宽度 `240–500pt`，默认 `340pt`，双击恢复默认，持久化到本地；首页“词汇”独立页不受影响。播放页移除“词汇”按钮和对应 sheet；学习按钮保留图标并显示 `学习 / 关键词 / 隐藏`；顶部所有工具按钮统一增加浅色底和细边框。
- 自动测试：`TranscriptLayoutPolicy` 边界、范围值与非法值断言加入 PlaybackInteractionPolicy；全量 599 项通过；签名 iPadOS 构建通过。
- 待真机验收：左右拖动是否顺手、240/500pt 极值、双击恢复、重启后宽度保留，以及台本宽度变化时视频区域和按钮点击是否正常。
- 追加修正：分隔区域改用与台本相同的 `.background` 安全区延伸方式，底部不再露出黑底。
- 空间优化：布局分隔带缩至 8pt（手势感应区仍为 28pt），可见拖动柄缩为 16×30pt；台本时间列 40pt → 30pt；已录音句子只显示一个可点击的实心麦克风，点击回放，再点停止。

## I-022：自动录音反馈——漏词、多词、粗略语速与明显停顿（第一版已验收）

- 背景：用户确认不做与收藏重叠的弱句队列，先做录音反馈看效果；第一版目标为内容检查 + 粗略语速 + 明显停顿，不宣称完整节奏评分。
- 触发：新录音完成后的首次自动回放成功启动时，由 `RecorderController` 的一次性事件直接启动反馈检查，结果卡片随回放显示；不再依赖 SwiftUI 在多个 `@Published` 同时变化时的 `.onChange` 判断（真机日志确认该触发曾漏掉）。录音条不再提供手动“检查跟读”按钮，检查中显示“识别中…”并支持取消；每次新录音只发一次事件，同路径重录后可再次触发。切换句、重录、删除录音、退出页面时清空旧反馈。
- 内容检查：目标句与识别文本做小写、标点、弯引号、缩写展开、连字符拆分、填充词过滤；相邻两词/合成词精确等价（如 `piggy back` 与 `piggyback`）；用 LCS 对齐：
  - 内容词缺失显示“可能漏了”，最多 4 个；
  - 仅功能小词缺失显示“有几个小词可能没读清楚”，`not/no/never` 仍作为内容词；
  - 明显多出的内容词显示“可能多说了”；`uh/um/er/ah` 等填充词过滤，`aw/wow` 等语气词按小词处理。
- 粗略语速/停顿：`RecordingAudioTimingExtractor` 用 `AVAssetReader` 解码 AAC m4a 到 44.1kHz 单声道 Float32，按 20ms RMS 帧；`SpeechTimingAnalyzer` 用自适应 high/low 阈值与滞回检测语音起止，忽略开头和尾部自动停止前静音；内部 gap ≥0.35s 计明显停顿、≥0.50s 计长停顿；两个长停顿/最长≥0.80s/停顿比例≥0.28 判“中间有明显停顿”；目标时长按当前倍速换算，ratio <0.80 偏快、>1.25 偏慢，其余接近示范。
- 可靠性：iPadOS 26+ 端侧 SpeechTranscriber；空识别/有效词不足 35%/时间分析不可靠/平均置信度 <0.55 时只显示“识别不够清楚，请靠近麦克风重试”，不输出误导性的漏词和节奏结论。
- UI：结果放在 RecordingBar 下方紧凑卡片；不增加播放页页头按钮；卡片明确注明 Apple 本地识别、儿童发音/环境噪音可能误判，仅供参考，不评价重音、连读和语调；原始转写和结果不持久化。
- 历史录音验证：从 iPad 拉取 S01E03 的 10 条历史 m4a；10/10 可解码并得到可靠 timing；结合真实 SRT 目标句、SpeechAnalyzer 转写与置信度，3 条低置信度转写判 unclear，其余 7 条输出漏词/多词/语速/停顿；`piggy back/piggyback` 不再误报，`aw/wow` 不进入内容漏词。
- 自动测试：`SpeakingFeedback` 91 项通过；全量测试 593 项通过；无签名 iPadOS 构建通过。
- 用户真机验收：已确认首次自动回放时反馈正常显示；重音/连读/语调不在第一版评价范围。

## I-023：播放页顶部菜单偶发点不动（已解决并经用户确认）

- 现象：播放过程中，顶部带二级菜单的控件（尤其倍速 `1×`）偶发点击无反应，多次点击也像未选中。
- 原因：顶部一行控件过多，窄宽度下会挤压且倍速标签点击区域很小；播放时 `VLCPlayerViewModel` 每约 0.1 秒及 VLC 时间通知发布 `currentTime`，导致 `PlayerScreen.body` 高频重算同一批 SwiftUI `Menu`，可能打断菜单呈现。
- 修复：顶部工具栏抽成 `View + Equatable` 的低频快照子视图，不再随 `currentTime` 重算；所有工具按钮设置至少 38pt 高的明确点击区，倍速最小宽度 44pt；空间不足时工具栏改为横向滚动。
- 用户真机验收：已确认播放页顶部二级菜单点击问题解决。

## I-021：学习字幕模式与关键词提示（已实现，用户初步验证 OK）

- 背景：用户否定了“把 to/the 等功能词替换成点、整句仍基本保留”的伪渐隐，也否定了需要进入额外练习面板的交互。确认方案为播放页独立「开始学习」循环和少量语义锚点。
- 交互：
  - 播放页新增独立按钮：`.full` 显示“开始学习”，点击进入关键词；再按进入隐藏；再按回到完整并退出学习模式；新视频默认完整，不自动进入；
  - 原眼睛“一键隐藏”和英文/中文开关语义保留；手动 `toggleEnglish` / `toggleBoth` 退出学习模式，中文开关不影响学习档位；
  - 学习隐藏阶段对 ASR 字幕自动联动硬字幕挡条；
  - 新增 `ShortcutAction.cycleLearningSubtitle`，默认键 `l`，设置页可编辑并接入播放器快捷键处理。
- 关键词规则：
  - 功能词完全过滤，不输出占位点；
  - 目标数按全句英文 token 数：0–9 → 2，10–13 → 3，14+ → 4；可用候选不足时自然少于 2，全功能词时保底 1 个；
  - 使用本地离线词典的词性/词频：名词/动词为主，形容词/副词次之，词频只作小幅区分；优先保证至少一个名词和一个动词；按原句顺序输出；
  - 相邻选中词仅在两段 token 之间只有空白时合并为自然词组，标点两侧不误合并；重复词只保留首次；全功能词或词典缺失时有确定性保底；
  - `LearningSubtitleKeywordService` 在后台串行查询并缓存整句结果，不把 SQLite 查询放进 SwiftUI body。
- 倍速：`PlaybackRateOptions` 固定 `[0.6, 0.75, 0.9, 1.0, 1.2, 1.5]`；历史 0.5→0.6、1.25→1.2、1.75/2.0→1.5；主 VLC 与 Legacy 共用同一份列表。
- 验证：`LearningSubtitle` 82 项通过；全量本机测试 502 项通过；无签名 iPadOS 构建通过；离线词典 DB 前后 SHA 不变。
- 真机复测：用户已初步验证通过，确认可以提交；后续若出现关键词质量或快捷键边界问题，再单独补记录。

## I-019：播放中回前台被误重置 Range 服务，重播/跳句后 localhost 拒绝连接黑屏（已修复，用户初步验证 OK）

- 报告：用户 2026-12-24 约 21:00 使用更新前一版，在播放中跳转时突然黑屏、视频不能播放；退出首页再进入同一集即恢复。
- 日志证据（`diagnostics.log`，UTC）：
  - `13:02:07Z` 回到前台时记录 `range server reset for foreground`、`range listener state=cancelled`；当时全屏 `PlayerScreen`/VLC 仍然存活；
  - 之后两分钟没有新的 `range listener state=ready`；
  - `13:04:56Z` 重播第 36 句时，VLC 报 `cannot seek`、`Failed to read ... sample`；随后连续出现 `HTTP connection failure`、`connection error: Connection refused`、`cannot connect to localhost:50122`、`Your media can't be opened`、`VLC state=4`；
  - 退出首页重进后，`13:05:19Z` 新建 Range listener 恢复 `ready`，立即重新起播。
- 根因：`HomeView` 收到 `.smrResumedFromBackground` 后无条件调用 `PlaybackLauncher.resetRangeServer()`；`resetRangeServer()` 会 `stop()` 并取消仍被 VLC 使用的 `LocalRangeServer`、清空已注册 Source。日志显示播放器当时已暂停在 line 36，但 VLC 实例保持存活且暂时不需要新的 Range 请求；直到 `13:04:56Z` 重播/随后跳句要再次走 localhost Range 时，才发现端口已不可用。
- 责任判断：不是 VLC 解码器先卡死，而是 **App 的 Range 服务生命周期 bug**；`VLC state=4` 和 MRL 打不开是 App 主动取消监听后的下游结果。日志中的 `reading while paused (buggy demux?)` 是 VLC 暂停态噪声，与本次黑屏无直接因果。
- 修复：
  - 新增 `PlaybackRangeResumePolicy`：只有无活跃播放器时回前台才重建 Range 服务；播放器活跃时保留同一端口和 Source；
  - `PlaybackLauncher.hasActivePlayback` 同时检查 `selected` 与 `registeredURL`，覆盖播放器打开/切集窗口；
  - `HomeView` 回前台改调 `resetRangeServerForForeground()`，活跃时记录 `range server retained for active player port=... sources=...`；
  - 空闲回前台仍按原逻辑重建监听；`SMR_DEBUG_STOP_RANGE_ON_BACKGROUND` 显式调试入口保留；
  - 后台仍把 SMB client 标记 stale，Range 读取进入 `SMBClient.read` 后自动重连。
- 字幕开关同步调整：关闭英文时若中文开启，会一并关闭中文；重新打开英文不改变中文状态；中文开关始终只控制中文，不影响英文。VLC 与 Legacy 播放器共用 `SubtitleVisibilityPolicy`。
- 测试：新增 `PlaybackInteractionPolicy` 22 项，覆盖活跃/空闲 Range 恢复策略、英文关闭联动中文、中文独立开关及 `toggleBoth` 回归；全量测试 420 项通过。
- 真机复测：用户已按“播放中切后台再回前台并继续跳转/重播”和新的字幕开关规则做初步验证，确认 OK。若后续再次出现，优先拉取 `diagnostics.log` 检查是否缺少 `range server retained for active player`，或是否出现 `listener state=cancelled` / `Connection refused`。

## I-018：词卡释义依赖在线服务，缺少本地词频、词形与例句（已实现，待真机验收）

- 背景：用户原以为词卡已经是离线词典；实际旧版只查询 `dictionaryapi.dev`，断网时英文释义为空，且没有本地词频、考试标签、词形反查和多例句。
- 目标：在 App 内置一个小型只读词典，本地优先、查不到才在线回退；不修改用户 `Documents/vocabulary.sqlite3` 的词汇和 SRS 复习数据。
- 数据实现：
  - 基于 MIT 许可的 ECDICT 筛选 38,400 个常用/考试/Oxford/Collins 词条，保留中文释义、英文释义、音标、考试标签、BNC/现代语料词频和 `exchange` 词形数据；
  - 额外合并 Tatoeba 中英双语例句与 Open English WordNet 英文例句，按词条裁剪、去重、相关性过滤和儿童不宜内容过滤；Tatoeba 逐句 attribution 保存在数据库并在词卡显示；
  - 最终资源 `ios/ShadowReading/Resources/offline_dictionary.sqlite` 为 13,574,144 字节（约 13MB），38,400 词、28,802 条词形映射、28,735 条例句（覆盖 16,314 词）；
  - `scripts/build-offline-dictionary.py` 可重复构建，原始大体积源数据不进入仓库。
- 运行时实现：
  - 新增 `OfflineDictionaryService`，只读打开 Bundle 内 SQLite，带串行队列和小型缓存，不生成 WAL/SHM、不写 Documents；
  - 支持查询归一化与 `went → go`、`children → child`、`happier → happy`、`gave → give` 等词形反查；
  - `DictionaryService` 本地命中后立即返回，不请求网络；只有本地未命中才回退在线 `dictionaryapi.dev`；
  - 词卡新增音标、原形提示、Collins/Oxford/考试标签、BNC/现代语料排名、英文释义/词性、词形变化、“更多例句”和离线来源标识；
  - 复习页揭晓答案优先显示本地中文释义，本地未命中才走翻译缓存/Apple Translation。
- 许可与署名：ECDICT（MIT，Copyright (c) 2025 Linwei）、Open English WordNet 2026 base 3.1.0（CC BY 4.0）、Tatoeba via ManyThings `cmn-eng`（CC BY 2.0 FR）；详见 `docs/THIRD-PARTY-NOTICES.md`。
- 验证：
  - 精确收录的独立词条始终保留自身释义和例句（已回归 `number`、`building`、`meeting`、`ground`、`later`、`better`、`evening`、`left`、`saw`），并拒绝原形缺少英文释义的错误关系（`panicked`、`revered`、`spiraling`、`expedited`）；
  - `OfflineDictionaryTests` 117 项通过；全量本机测试 398 项通过；
  - 测试前后数据库 SHA-256 一致（`61ea9c046898e17b141290617f5a9d24edcdae87e788ec74e33aae6268e3da44`），无 `-wal/-shm/-journal` 残留；
  - KMP 构建通过；无签名 iPadOS 构建通过；构建产物 `.app/offline_dictionary.sqlite` 与仓库资源哈希一致。
- 已知限制：约 58% 词条没有本地句库例句；Tatoeba 中文保留原始简/繁体；ECDICT 未做儿童敏感义项过滤；`bluey` 等专名不在常用词表中，仍走在线回退。
- 待验收：iPad 真机打开词卡，确认离线中文/英文释义、音标、词频/考试标签、词形提示、双语/英文例句与来源显示正常；断网时本地词条仍可查，未收录词才显示在线回退提示；旧 `vocabulary.sqlite3` 复习数据不受影响。

## I-016：台本合并导致跟读句子过长（dev/vlc4-session 已实现，待真机验收）

- 报告：家长反馈 Love Monster S1E4 约 40 秒处一句过长，不到 9 岁的孩子一次很难跟读完成。
- 根因：`SubtitleSegmenter` 最多合并 4 条原始字幕、12 秒、200 字符，但没有英文单词数限制；Love Monster S01E03 样本中曾合并出 24 词长句。
- 新规则：
  - 只合并原始字幕，**不拆分任何原始字幕**；单条原始长句无论多少词都原样保留；
  - 相邻片段无句末标点（忽略尾部引号/括号）、非音乐/音效、间隔 `<0.9s`，且合并后英文词数 `<=12` 才合并；
  - 保留最多 4 个 cue、总时长 `<=12s`、总字符数 `<=200` 的保护；缩写/连字符词按 1 词，数字按 token；
  - 模拟 S01E03：66 行变 76 行，最长 24 词降为原始句的 16 词，24 词合并长句消失。
- 数据兼容：
  - 分段版本升为 2；首次启动一次性删除并重建 `Documents/Recordings/`（用户已确认旧录音可直接重录）；
  - 旧收藏在对应视频再次打开时按时间范围展开到多条新台本行，保留元数据、去重、幂等；无匹配时保留原收藏，之后由用户手工整理。
- 测试：SubtitleSegmenter 48 项、FavoriteSentenceMigration 22 项；本机全部 Swift/KMP 测试与无签名 iPadOS 构建通过；待真机验证 Love Monster 长句、自动暂停、收藏展开和重新录音。

## I-017：硬字幕 MP4 无外挂字幕，ASR 生成外挂字幕（第一版已实现）

- 背景：Love Monster S01 的 S01E01–E04 有同名 `.srt`；S01E05–S01E27 没有 `.srt`。检查 27 个 MP4 均只有音轨/视频轨，无文本字幕轨；抽查画面确认字幕烧录在画面中，需要 ASR 重新生成。
- 第一版范围：NAS MP4/MOV、iPadOS 26+、用户手动点击；不处理本地文件、MKV/Bluey、云端 API 或 WhisperKit。
- 实现：
  - NAS MP4 以 8MB 分块下载到临时文件，`AVAudioFile` 直接读取 MP4 音轨，Apple `SpeechAnalyzer` 端侧转写；
  - ASR 新生成字幕按 ≤15 词自然分段，优先标点、连接词和 `to` 边界；原始台本仍保持“只合并、不拆原始字幕、合并后 ≤12 词”规则；
  - 只保存 NAS `视频名.asr.srt`，不写本地 `.asr.srt` 缓存；已有 `.srt`/`.asr.srt` 永不覆盖；NAS 写失败仅当前会话可用；
  - 启动时一次性清理旧版本遗留的 `Documents/SubtitleCache/*.asr.srt`，普通 `.srt` 缓存保留；
  - ASR 字幕启用时自动联动硬字幕挡条，关闭/打开 App 字幕时避免烧录字幕重复露出。
- 验证：
  - Mac POC 对 S01E05 MP4 直接分析约 10.7 秒，得到 91 条结果；
  - iPad 真机成功生成 S01E05、S01E06 的 NAS `.asr.srt`；
  - 真机启动日志确认 `asr legacy local cache removed count=2`，本地 `.asr.srt` 不再持久化；
  - ASRSubtitleBuilder 59 项测试通过；全量 Swift 测试 281 项通过；KMP 与无签名 iPadOS 构建通过。
- 已知限制：ASR 对人名、歌曲、连读可能误识别（如 “Pineapple Caton”）；第一版无纠错编辑器；本地文件 ASR 待后续。

## I-001：MP4（AVPlayer）偶尔跳转异常

- 状态：待修（用户 2026-12-14 报告）
- 现象：MKV 加载 pending/边界保护后基本稳定，但 MP4 仍偶尔出现跳转异常（跳下一句回弹/连跳异常）。
- 已知：MP4 使用 AVPlayer，和 VLCKit 的 Seek/时间回调语义不同；目前 MP4 也加了 pendingNavigation，但还没有像 MKV 那样做自动压力测试。
- 计划：
  1. 给 AVPlayer 加独立压力测试模式（next/prev/multi）；
  2. 采集 AVPlayer seek 后时间、当前句、pending 状态；
  3. 与 VLC 共用边界迟滞/向前跨句尾逻辑，或进一步抽 PlaybackCoordinator；
  4. 压力测试通过后再关闭此 issue。
- 暂不阻塞录音/AI 功能开发。

## I-006：MKV 部分短句漏自动暂停，停在下一句

- 状态：v0.8.5 本地修复，待用户真机验收（2026-12-14 报告）
- 现象：Bluey MKV 播放/跳转时，部分短句没有在本句句尾停，而是跑到下一句才停。
- 复现：最短句自动暂停压力测试 12 条中 2 条失败：
  - target=5（11.86–12.62）停在 index=6（14.5 秒）
  - target=102（272.36–273.04）停在 index=103（274.84 秒）
- 根因（两个叠加）：
  1. 4K MKV Seek 约 2 秒才回报目标时间；清 pending 时已经接近短句句尾（如 272.61），随后 0.7 秒 grace 把剩余 0.4 秒跳过。
  2. 之前为修 10ms 抖动加的 0.25s 句边界迟滞过大：目标句 262.47–263.40、下一句 263.47 开始，轮询到 263.23 时索引已提前切到下一句，而自动暂停要求到 263.34 才触发，句尾被跳过。
- 修复：
  - grace 期间锁定目标句，不前进/不回退；目标句句尾已到就直接在本句暂停；
  - 句边界迟滞从 0.25s 降到 0.06s（仍覆盖 10ms 抖动，但不会在句尾前抢跑）。
- 验证（v0.8.5 本地）：
  - Bluey S1E01（外挂 SRT）：12/12 停在本句；修复前 4/12 漏停。
  - Bluey S1E01（MKV 内嵌字幕提取）：12/12。
  - Bluey S1E02（内嵌字幕提取）：12/12。
  - Bluey S1E03（内嵌字幕提取）：12/12。
  - S3E01（4K）：首次 12 条里 9 条通过，3 条是 VLC 4K Seek 卡住、5 秒内时间不走（不是停到下一句）；重新起播复测 12/12 通过，属于快速连续 Seek 下的偶发卡顿，单独观察。
  - next 20（从片头开始）：0 MISMATCH。

## I-008：无 WLAN 时重新打开 App 闪退/卡死（v0.9.4 待验证）

- 报告：2026-12-16 / 12-17 用户把 iPad 拿出 WLAN 范围，App 最小化后再打开，会直接关闭。
- 根因（2026-12-17 崩溃日志 `ShadowReading-2026-12-16-202430.ips`）：
  - 终止类型：`0x8BADF00D`（watchdog），`Failed to terminate gracefully after 5.0s`，`WatchdogVisibility: Background`；
  - 主线程栈：
    ```
    SMB2Client.poll_for_reply → wait_for_reply → disconnect()
    → SMB2Client.deinit → SMB2Manager.__ivar_destroyer
    → SMBClient.deinit → ThumbnailStore.deinit
    ```
  - 解释：无 WiFi 时 App 进入后台/被系统回收，SwiftUI 释放 `ThumbnailStore`/`PlaybackLauncher`，`SMBClient` 被 deinit；AMSMB2 在 deinit 里同步 `disconnect()` 等 NAS 回复，无网络卡住主线程 >5s，iOS watchdog 杀进程。用户再点开时看到 App 直接关掉。
  - 另一个问题：`NWPathMonitor` 在无 WiFi 但存在其他网络路径（如蜂窝）时仍报 `satisfied`（`wifi=false`），旧离线判断用 `satisfied` 导致仍尝试连 NAS。
- 修复（v0.9.4）：
  - 新增 `SMBClientKeeper`：保留最近 SMB 客户端；旧连接只在后台队列释放，绝不在主线程跑 AMSMB2 的同步析构；App 前后台切换/系统回收时不会卡主线程；
  - `NetworkMonitor` 改成“LAN 可用”（`wifi || wiredEthernet`）才算在线；无 WiFi/仅蜂窝显示离线首页，不发 SMB 请求；
  - 保留 v0.9.3 的 12 秒加载 watchdog、离线页、网络恢复自动重试、`network/smb retained/scene/home load` 日志。
- 验证：
  - 崩溃栈确认根因；
  - 背景切换测试：Safari 切后台 8 秒，ShadowReading 进程存活，回来正常；
  - 不可达 NAS + 后台 8 秒：进程存活，日志显示 `home load watchdog timeout`，无 watchdog 崩溃；
  - 正常联网启动：`smb client retained count=1`、`home load ok`。
- 待用户真机验证：拿离 WLAN → 打开 App（应显示离线页）→ 最小化一段时间 → 重新打开；再开回 WLAN 确认自动恢复。

## I-013：从靠后句子往回跳被旧时间清 pending / 误判收藏回句首（dev/vlc-only 已修）

- 现象（2026-12-18 用户）：播放 S01E03 停在 5:55（line54）后，往回跳到其他句（如 2:39），马上又自动暂停回 5:55。
- 根因：
  1. Session 的“越界回退”在跳句 Seek 落地前看到旧时间 355s，远大于目标 159s，误判越界清掉 pending 并恢复 line54；
  2. 随后正常句尾暂停被适配层用“目标时间 < 当前时间 - 0.2s”误判成收藏回句首（日志 `favorite rewind applied time=165.80`）。
- 修复：
  - 越界回退仅用于启动初始定位（`pendingIsInitial`）；跳句（含往回跳）只等待目标到达或超时；
  - 收藏回句首改为 Session 显式 `.rewind(time)` 动作，不再靠时间推断；VLC 适配层只对 `.rewind` 做延迟 Seek；
  - 用户手动跳句/拖动/重播时清掉 `resumedFrom`，避免残留“已从 5:55 继续”横幅；
  - 新增往回跳单测（旧时间 338.8 → 跳 line0，pending 不被清）。
- 验证：S01E03 从 5:55 line54 调 `seekToLine(19)` → 正常落到 2:39 line19，自动暂停在 2:45（`autopause line=19 end=165.80`），不再出现 line54 回弹；纯逻辑测试 87/87；证据 `docs/evidence/backjump-debug2.png`。

## I-014：VLC 默认播放 MP4 时句子中段偶发无声（待用户复测）

- 报告：2026-12-18 用户反馈 MP4 句子中间几秒没有声音、前后有声音；Phase 3 将 MP4 默认从 AVPlayer 切到 VLC 后出现。
- 已做：
  - VLC 模型补 `AVAudioSession` 配置（`.playback`/`.moviePlayback` + active），与旧 AVPlayer 路径一致；
  - 监听 `AVAudioSession.interruptionNotification`：中断时暂停视频，`shouldResume` 时恢复；记录 `audio interruption began/ended`、`audio route changed`；
  - VLC 状态变化日志 `VLC state=...`；`LocalRangeServer` 慢块日志 `range slow ...`（SMB 读取 ≥0.4s 或单次 Range ≥1s）；
  - 本地连续播放 24s 未出现慢块/缓冲/中断日志（尚不能复现中段无声）。
- 待用户复测：若仍有中段无声，请确认视频是否同时停住、是否发生在通知/系统音之后、本地视频是否也有、`SMR_PLAYBACK_ENGINE=avplayer` 回退是否正常；用新日志定位。

## I-015：片尾最后一句反复 next 时时间回跳触发自动暂停/高亮跳句（既有边界问题，待排期）

- 发现：2026-12-22 回归（build 57，`dev/vlc4-session` `c72b2d4`），不是本次改动引入；`04:40` 的旧构建也出现过同类 MISMATCH。
- 现象：从历史续播位置接近片尾时跑导航压力（`SMR_NAV_STRESS_MODE=mixed`），`next` 被 clamp 到最后一句（如 Bluey S01E01 line 153 / 408.93s）后，继续 `next` 会出现 1 个 MISMATCH：
  - `navigation-stress.log`：`MISMATCH i=2 target=153 finalIndex=145 finalTime=372.077`；另一次 `MISMATCH i=5 target=153 finalIndex=146 finalTime=374.780`；隐藏台本对照仍复现（`finalIndex=131 finalTime=327.560`）。
  - `diagnostics.log` 同一秒内 `autopause line=152 end=406.20` 刷屏 4 次、`autopause line=151 end=401.20` 5 次，随后 `VLC state=3 playing=false time=410.244`。
- 对照：从视频中段起跑标准 `mixed ×8`（Bluey S01E02，`lines=210`）**0 MISMATCH**；`autopause ×3` **3/3 ok**；收藏跳转回句首正常。只在「最后一句 + 反复 next」这个片尾边界触发。
- 初步定位：
  1. 连续 seek 到片尾附近（408.9s，视频总长 421.98s）后，VLC 原生时钟会回跳（410 → 406 → 401 区间，`player.time` 甚至读到 359/327），并且 `state=3`（暂停）；
  2. `PlaybackSession.tick` 的 branch 4 在 `awaitingReplay == true` 且 `isPlaying == true`（pause 异步生效中）时，只要 `index != currentIndex` 就会把 `awaitingReplay` 清回 false 并改 `currentIndex`，于是时间回跳 → 重新触发 `autoPauseActions` → 反复暂停/回跳；
  3. 压力脚本的 `rawTime()` 读的是 VLCKit `player.time`（暂停/状态切换时可能滞后或回跳），与 App 内部使用的原生时钟不一致，放大了误判。
- 暂不修（用户 2026-12-22 决定先记录，后面统一看）。待修方向：`awaitingReplay` 期间（含 pause 生效前）不因时间回跳重置状态 / 锁定当前句；片尾时间回跳时按 `min(time, lastLine.end)` 截断或忽略回跳；压力脚本改用原生时钟。

## I-012：VLC 接入 PlaybackSession 后暂停态高亮滚动（dev/vlc-only 已修）

- 现象：自动暂停压力测试失败（2/3）：暂停后下一帧 `isPlaying=false`，Session 仍按 60ms 边界容差计算索引，把高亮从目标句滚到下一句并清掉 `awaitingReplay`。
- 修复：`PlaybackSession.tick` 在 `awaitingReplay && !isPlaying` 时只更新时间，锁定目标句与等待重播状态；新增对应单测。
- 验证：自动暂停压力 3/3 通过；`next` 跳句 6/6、0 MISMATCH（`navigation-stress.log`）。

## I-011：VLC 在 SMB MP4 上的初始 Seek / 内嵌字幕提取问题（dev/vlc-only 已修）

- 现象：
  1. 无外挂 SRT 的 SMB MP4 走 VLC 时被当成 MKV 扫描内嵌字幕（`提取内嵌字幕 5%`），卡黑；
  2. 有历史/收藏初始 Seek 的 SMB MP4 走 VLC 时停在 0.0s（VLC 固定 1s 后 `player.time = target`，SMB 起播未就绪，Seek 被吞）。
- 修复：
  - `extractEmbeddedSubtitles` 仅对 `mkv/webm` 执行；MP4/MOV 无外挂字幕时直接无字幕播放；
  - VLC 初始 Seek 改为等首次时间回调 >80ms 再应用（`applyInitialSeek`）；有外挂字幕时最多等 lines 2s；历史续播也设 pending 锁定目标句；
- 验证：SMB MP4 全新起播/历史续播/收藏跳转与 SMB MKV 收藏跳转均正常，见 `docs/PLAYBACK-ARCHITECTURE.md` Phase 2。

## I-010：虚拟局域网（VPN）下 NAS 恢复但首页显示「没有网络」（v0.9.6 已修）

- 报告：2026-12-18 用户 NAS 恢复，通过虚拟局域网（VPN，非 WLAN）访问正常，但首页显示「现在没有网络」。
- 证据：`diagnostics.log`：`network satisfied=true lan=false wifi=false wired=false`；VPN 下 NWPath 为 `ifaces=[pdp_ip0:cellular, pdp_ip0:cellular, utun6:other]`，`usesInterfaceType(.other)=false`。
- 根因：v0.9.4 为防“仅蜂窝时白等 SMB”把在线条件写成 `satisfied && (wifi || wiredEthernet)`，漏掉了 VPN/虚拟局域网隧道（utun/ipsec/ppp 等）。
- 修复（v0.9.6）：
  - `NetworkMonitor` 识别虚拟局域网：`availableInterfaces` 中 type 为 `.other` 或接口名以 `utun/ipsec/ppp/tun/tap` 开头；有隧道即视为可用；纯蜂窝无隧道仍判离线；
  - 离线页「再试一次」改为**强制尝试**（绕过网络门禁，走 12s 加载 watchdog）；提示 VPN 用户可直接重试；
  - 日志增加 `other/vlan/ifaces` 便于排查。
- 验证：同一 VPN 环境 `vlan=true`，`home load ok duration=1.80`，首页 Bluey/LoveMonster 缩略图与最近练习正常加载（`docs/evidence/vpn-home.png`）。

## I-009：连续两句收藏跳到同一位置 / 首页收藏展示过重（v0.9.5 已修，待用户验收）

- 报告：用户收藏连续两句（S01E03 5:33 与 5:36）后，两条都跳到 5:36；且首页直接铺开收藏列表太重，应在点「收藏」后显示，并带剧集图片。
- 根因：
  1. 收藏跳转播放完目标句后自动暂停在**句尾**；连续两句时第一句句尾 == 第二句句首（336.12 vs 336.28），所以两条看起来都停在 5:36；
  2. AVPlayer 初始 Seek 会落在目标前 0.01~0.3s，pending 提前清除后下一帧被算回上一句，触发无日志的尾部自动暂停（第二句收藏尤其明显）；
  3. VLC 在 `pause()` 后立即设置 `player.time` 会被暂停事件覆盖，且暂停状态下 `player.time` 回传旧值。
- 修复（v0.9.5）：
  - 首页移除收藏句子列表，只保留「收藏句子」卡片（封面取最近收藏剧集缩略图）；点开 `FavoritesView`；
  - `FavoritesView` 每句显示对应剧集缩略图 + 中英句子 + 剧集编号，可删除；
  - 收藏跳转：MP4 pending 需越过目标 30ms，初始/回句首均精确 Seek；VLC 初始 pending 需真正到达目标；收藏首次播完后精确回到句首 +20ms 暂停（MP4 `rewindToFavoriteStart`、VLC 延迟 180ms + 时间锁）；用户重播/跳句后恢复正常句尾暂停；
  - 链接：`FavoritesView` 绑定 `ThumbnailStore` 并补载缩略图。
- 验证（真机）：
  - 5:33 收藏 → 播到 5:36 回到 5:33 暂停，高亮第63句；
  - 5:36 收藏 → 播到 5:38.8 回到 5:36 暂停，高亮第64句；
  - MKV 7.47s 收藏 → 播到 17.87s 回到 7.49s，标题时间显示 7.5s、第3句高亮；
  - 首页不再展开列表；收藏列表显示 LoveMonster 剧集图；图标在桌面居中。
- 待用户验证点星标/取消/点击收藏/连续句。

## I-007：录音串句/覆盖其他句（v0.9.2 已验收）

- 现象：用户 2026-12-15 报告，录某一句后其他句子像被覆盖。
- 先查证据（2026-12-15 21:39 用户重录后拉取）：
  - 文件层没有覆盖：`line-42.m4a`、`line-45.m4a`、`line-48.m4a` 旧文件都在；新录的是 `line-50.m4a`。
  - 日志：`record tap index=50 current=50 time=324.43` → `record start line=50` → `record finish line=50`。
  - 台本图标：4 个录音分别显示在 4:22 / 4:35 / 5:05 / 5:21 对应句中；`已录 4 句`。
- 由此定位到两个真实问题：
  1. 拖动进度条/Seek 后，`currentIndex` 与 `currentTime` 更新不同步；旧逻辑按滞后 `currentTime` 重算目标句，会把新录音写回上一句（看起来覆盖了其他句）。
  2. 播放页顶部「回放录音」按钮永远回放“最后一条录音”；切到别的句子再点它，听到的还是刚录的那句，看起来像其他句被覆盖。
- v0.9.2 修复：
  - 存储：`Recordings/<视频ID>/line-<句号>.m4a`，每句独立；旧扁平文件自动迁移。
  - 录音目标严格以当前高亮句 `currentIndex` 为准；拖动/点句/下一句/自动暂停同步 `currentIndex`。
  - 顶部按钮改为「回放本句」（当前高亮句有录音时）；本句没录音才显示「回放上次」。
  - 日志：`record tap / start / finish / overwrite / play`，可追踪实际目标与回放文件。
- 用户验收：2026-12-15 确认录音/回放正常，v0.9.2 已推送 GitHub（`741...` 之后 main `9d000cb`）。

## I-002：VLC 字幕开关恢复略有延迟

- 状态：已知小问题；关掉再打开内嵌字幕有短延迟，功能可用。

## I-003：MKV 首次字幕提取慢

- 状态：已知；首次读取整份 MKV（313MB 本机 Python SMB 约 2 分钟），之后走 `.embedded.srt` / 本地缓存秒开。
- 计划：按需读取/跳过音视频 payload 的流式解析。

## I-004：MKV 字幕仅支持 S_TEXT/UTF8

- 状态：已知；ASS/PGS/图像字幕、字幕轨选择尚未支持。

## I-005：复习流程需求待澄清

- 状态：占位实现（认识/不认识 + 简单间隔）；用户要求最后单独设计，放在 Android 前。

## 录音跟读（v0.8.4 已验收）

- 录音与视频绑定：`Recordings/<视频ID>-L<句号>.m4a`；切到别的视频不显示旧录音。
- 右侧台本直接显示录音状态：已录为橙色麦克风/回放按钮，未录为灰色麦克风；可回放、右键/长按删除。
- 同句重录默认覆盖上一条（固定文件名）；后续做导出时再考虑多 take。
- 说话后停顿 1.5 秒自动停；开头没说话不会自动停；手动停止；120 秒安全上限。
- 外接键盘 `Q` 按住录音、松开停止（需要外接键盘；待用户实测确认）。
- 文件在 App `Documents/Recordings`，卸载 App 会删除。
- 未做：多 take/导出、波形/评分、自动“播放原句→暂停→录音”流程。
