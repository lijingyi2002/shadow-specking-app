# 小影跟读 · K2 iPad App

> 面向青少年的英语影子跟读 App：iPad 原生 SwiftUI + KMP 共享核心；直连 NAS（SMB）或本地视频，支持 MKV/HEVC/Opus、自动暂停、双语字幕、录音跟读、句子收藏与词汇学习。

当前分支：**dev/vlc4-session**（后续主要开发分支），版本 **0.11.4 (build 63)**；`main` 仍是 v0.9.6。

功能路线图与待办见 [`TODO.md`](TODO.md)。
开发、版本号、验收和推送规则见 [`AGENTS.md`](AGENTS.md)。

![首页](docs/evidence/home-favorites-v095b.png)
![收藏句子](docs/evidence/favorites-list-v095b.png)
![播放页](docs/evidence/player-light-v091b.png)
![离线页](docs/evidence/offline-state-v093.png)

## 当前功能

### 首页 / 节目页
- 「小影跟读」暖色故事屋 UI，面向青少年（非低龄卡通）；支持 iPad 横/竖屏；
- 首页：继续上次、我的节目（点卡片进入节目页选季/集）、收藏句子、最近练习、本周练习/今日目标、连续天数；
- 顶栏：首页 / 节目（独立节目列表页 → 选节目 → 节目页选季/集）/ 本地 / 词汇（独立页面）/ 搜索 / 家长；
- 节目页：封面/简介、继续上次 / 收藏 / 从第 1 集开始、季切换、4 列剧集网格；
- 真实 NAS 缩略图（`-thumb.jpg`）优先，失败时暖色渐变 fallback；同一集 `.mkv` 与 `.html5.mp4` 合并，优先 MKV；
- 文件路径不上首页；不可识别的目录走「全部节目 / 家长 → 原始文件浏览」兜底；
- 搜索、家长入口、称呼设置（默认 Eason）；
- 剧集标题：文件名自带标题才显示（如 LoveMonster `S01E01. Sharing_With_Others_Day`）；Bluey 仅 `Bluey-01x01.mkv`，显示「第 1 集 / S1E01」，不伪造标题。

### 播放与学习
- 默认统一播放页 `PlayerScreen`（**VLCKit 4.0 2026-12-17 构建** / libvlc 4.0.0-dev）：MP4/MOV/MKV/WebM/HEVC/Opus 一套引擎与 `PlaybackSession`；**AVPlayer 后续不再使用，播放统一走 VLC**——`SMR_PLAYBACK_ENGINE=avplayer` 只作为历史回退开关保留代码，不再维护，Phase 4 会连同 `LegacyAVPlayerScreen` 一起删除；
- 锁屏/后台恢复：回前台时若播放器仍活跃，保留现有 `LocalRangeServer` 端口与 Source，避免 VLC 的本地 MRL 失效；空闲状态才重建监听。SMB 连接在后台标记 stale，下次 Range 读取自动重连；VLCKit 4 构建包含 display layer flush 修复（vlc!11022）；
- 架构、风险与阶段进度见 [`docs/PLAYBACK-ARCHITECTURE.md`](docs/PLAYBACK-ARCHITECTURE.md)；
- 播放器内通过 App 本地 HTTP Range 服务读取 SMB（2MB 分块 + Range 缓存）；
- 逐句台本（共用 `TranscriptPane`）：点句跳转、上下句、当前句高亮、中英显示切换（默认只显示英文，中文按需打开）、一键关字幕；视频与台本之间是延续台本暖色底的分栏区域和低对比 `<->` 小圆角拖动柄，拖动时只移动分隔预览线、松手后一次提交台本宽度，避免文字反复折行跳动；宽度范围 240–500pt，默认 340pt，双击恢复默认并持久化；
- 字幕显示开关：关闭英文时若中文开启会一并关闭；中文开关只控制中文，不影响英文；
- **学习字幕模式**：播放页带图标的紧凑「学习」按钮按 `关键词 → 隐藏 → 完整` 循环；顶部工具按钮均有浅色底和细边框，便于区分按钮与状态；关键词阶段使用本地离线词典的词性/词频选 2–4 个语义锚点，候选不足时允许 1 个保底；功能词完全隐藏；中文仍由原开关独立控制；
- 台本合并（跟读分段）：只合并不拆分原始字幕；相邻片段无句末标点、非音乐/音效、间隔 `<0.9s` 且合并后 ≤12 个英文单词才合并，单条原始长句原样保留；
- 自动暂停：句尾暂停 + 空格/点击重播；支持自动暂停 / 连续播放 / 单句循环；
- 倍速六档（0.6× / 0.75× / 0.9× / 1.0× / 1.2× / 1.5×，历史旧档位自动归一到最近档）、字幕偏移 ±0.2s、硬字幕挡条（拖动/缩放/透明度/持久化）、断点续播、播放历史；
- 键盘快捷键可配置，默认对齐 DashPlayer：空格/↑/w 播放暂停、←/a 上一句、→/d 下一句、↓/s 重播、u 自动暂停、e 英文、c 中文、b 中英、p 倍速、z/x 字幕偏移、l 学习/切换字幕渐隐；
- Apple 本地翻译（默认；`c` 开中文且缺翻译时自动触发）+ 可选 OpenAI 兼容 AI 翻译；
- **字幕点词与离线词典**：大字幕英文按单词可点，点中后弹出词语释义卡；先查 App 内置的 38,400 词只读离线词典，立即显示中文/英文释义、音标、Collins 星级、Oxford 3000、考试标签、BNC/现代语料排名、词形变化与中英例句；支持 `went → go`、`children → child` 等词形反查；本地未命中时才回退 `dictionaryapi.dev` 和 Apple 本地翻译，词卡标题旁有美音/英音两个朗读按钮（系统 TTS，两套音色统一女声）；
- **AI 整句学习**：播放页「AI 精读」，针对当前句生成整句翻译、一句话理解、语法/句型、重点词组、关键词汇、使用场景，并支持围绕当前句自由提问；复用现有 AI Base URL/模型/Key；
- 双语字幕缓存、MKV 内嵌 SRT 提取（首次写回源目录 `.embedded.srt` 或本地缓存）；
- **ASR 外挂字幕（iPadOS 26+）**：NAS 上的 MP4/MOV 没有源 `.srt`/`.asr.srt` 时，可手动点“生成字幕”；使用 Apple `SpeechAnalyzer` 端侧听写，按 ≤15 词自然分段；只把结果写回 NAS 源目录 `视频名.asr.srt`，不保存本地 `.asr.srt` 缓存，绝不覆盖已有字幕；ASR 字幕启用时自动联动硬字幕挡条；
- 自动暂停使用 VLC 10Hz 轮询 + 边界迟滞/grace 锁定，并有导航压力测试脚本（见下）。

### 句子收藏（v0.9.5）
- 播放页右侧台本每句旁有星标；点击收藏/取消收藏；
- 首页不展开具体收藏句子，只保留「收藏句子」卡片（封面用最近收藏剧集图，显示句数）；点卡片进入完整收藏列表；
- 收藏列表每句显示**对应剧集缩略图** + 英文/中文 + 剧集编号；支持删除；
- 点收藏句子 → 打开对应视频并**跳到该句开头播放**；
- 收藏跳转首次播完目标句后，自动暂停并**回到该句句首**（而不是停在句尾），连续两句收藏会分别停在各自句首（MP4 / MKV 均支持）；
- 收藏保存在 `Documents/favorites.json`；
- 台本分段规则升级后，旧收藏会在对应视频再次打开时按时间范围展开到多条新台本行，全部保留为收藏，之后可在收藏页手工整理；
- 原「收藏文件夹」仍在「家长 → 原始文件浏览」里。

### 录音跟读
- 绑定当前视频；右侧台本显示录音状态：已录为可点击的橙色实心麦克风（点击回放/再点停止），未录为灰色空心麦克风；
- 每句独立文件：`Documents/Recordings/<视频ID>/line-<句号>.m4a`；同句重录覆盖，不覆盖其他句；
- 旧版 `<视频ID>-L<句号>.m4a` 自动迁移；
- 说话后停顿 1.5 秒自动停；开头没说话不会停；手动停止；120 秒安全上限；
- 顶部按钮「回放本句」（当前高亮句）或「回放上次」；台本每行也可单独回放；
- 外接键盘按住 `Q` 录音、松开停止（尚未用实体键盘验收）；
- 录音目标句以当前高亮句为准，拖动/点句/下一句/自动暂停都会同步。
- **跟读反馈（自动）**：新录音完成后的首次自动回放会同步开始本地 SpeechAnalyzer 检查，提示可能漏词/多词，并根据 RMS 音频能量给出粗略语速（偏快/接近示范/偏慢）与明显停顿（较连贯/中间有明显停顿）；不显示分数，不评价重音、连读和语调，原始转写不保存；低置信度或无有效语音时只提示“识别不够清楚”。
- 台本分段规则升级后的首次启动会一次性清空旧录音目录（行号已变化），之后按新分段重新录音；

### 词汇
- KMP `VocabularyExtractor`：顺序、去重、停用词、轻量词形归一；
- SQLite 跨视频词汇库（`Documents/vocabulary.sqlite3`）；离线优先词卡、原句、出现次数；播放页顶栏不再重复放置“词汇”入口；
- 顶栏「词汇」独立页（不再是家长菜单里的弹窗）：今日待复习 / 全部词汇 / 搜索，默认**按出现频率**排序、可切按字母；每条显示出现次数，右侧播放按钮**跳到对应视频该句开头直接播放**（NAS 不可用时只提示、不跳转）；
- **完整词汇复习**：忘记/模糊/认识/熟练四档评分、间隔到期、忘记本轮重排、每轮最多 20 个（到期旧词优先）、自动朗读/听发音、显示中文含义和字幕语境、完整词卡入口、会话统计与「再来一轮」；

### 其他
- 本地视频导入（mp4/mov + 同名 srt）；本地视频/录音/收藏均保存在 App 沙盒；
- 家长入口：称呼、本地视频、原始文件浏览、SMB/AI/快捷键、版本信息；
- 统一浅色主题：首页、节目页、设置、家长、播放页顶栏/台本；视频画布保持黑色；
- App 图标：珊瑚橙底 + 小影播放/影子标记（Assets.xcassets/AppIcon；已真机桌面确认，截图 `docs/evidence/home-screen-icon-v095c.png`）。

### 稳定性 / 异常处理
- `NWPathMonitor`：LAN 不可用（无 WiFi/有线，仅蜂窝也算离线）时立即显示「现在没有网络」，不尝试 SMB；可看本地视频；网络恢复自动重试；
- 首页加载 12 秒 watchdog：NAS 不可达时显示「NAS 连接超时」，不再久等；
- `SMBClientKeeper`：SMB 客户端保留在内存，旧连接只在后台队列释放；避免无网后台时 AMSMB2 在主线程同步 `disconnect()` 触发 iOS watchdog（0x8BADF00D）；
- 诊断日志 `Documents/diagnostics.log`：启动/场景阶段、网络、加载、VLC、字幕提取、自动暂停、录音、收藏、跳转等。

## 技术与目录

```text
core/                   KMP 共享核心（SRT 解析、词汇抽取；commonTest）
ios/                    SwiftUI iPad App + XcodeGen 工程
  ShadowReading/
    RootView.swift      根视图（浅色主题、首次设置/首页切换）
    UI/                 首页 HomeView、节目页 ShowPage、家长 ParentView、收藏 FavoritesView、
                        主题 BrandTheme、缩略图 ThumbnailStore、NASLibrary、PlaybackLauncher、
                        NetworkMonitor、SMBClientKeeper
    Playback/           PlaybackSession（引擎无关学习状态机，KMP-ready）
    Views/              PlayerScreen（统一 VLC 播放页）、LegacyAVPlayerScreen（回退）、TranscriptPane、
                        BrowserView、LocalMediaView、SettingsView、VocabularyPage、...
    RecorderController.swift  跟读录音（按句存储/回放/迁移）
    FavoriteSentenceStore.swift  句子收藏 JSON 存储
    Player/LocalRangeServer.swift  本地 HTTP Range 服务（Source 有上限 + unregister）
    SMB/SMBClient.swift     AMSMB2 薄封装，所有 manager 调用经 SMBSerialGate 串行
    SMB/SMBSerialGate.swift 跨 await 的串行闸门（AMSMB2 自身不串行化）
tests/                  本机自动测试用例（归档，见下）
    PlaybackSessionTests.swift   学习状态机纯逻辑
    SMBSerialGateTests.swift     串行闸门互斥/抛错释放/等待者唤醒
    LocalRangeServerTests.swift  Range 语义 + Source 淘汰/注销（本机起真实监听）
    SubtitleSegmenterTests.swift 碎片合并规则 + 合并后 id 连续编号
    OfflineDictionaryTests.swift 离线词典查询、词形反查、例句与本地优先路径
    PlaybackInteractionPolicyTests.swift 回前台 Range 策略与字幕开关真值表
    LearningSubtitlePolicyTests.swift 学习字幕循环、关键词选词、六档倍速与快捷键
    LearningSubtitleKeywordServiceTests.swift 离线词典词性/词频适配与缓存
    SpeakingFeedbackPolicyTests.swift 录音词序列对齐、语速/停顿与置信度
    RecordingFeedbackControllerTests.swift 录音反馈状态、取消与超时
    Support/                     新增套件共用的断言工具与测试替身
vendor/AMSMB2           SMB2 依赖（已提交）
vendor/VLCKit.framework       VLCKit 4.0 2026-12-17，不提交；bootstrap-vlckit4.sh 下载
scripts/                bootstrap、build-core、generate-xcode、build-device、bootstrap-vlc、
                        make-test-media、start-test-smb、test-*
docs/                   PHASE1/PHASE2/NAS-TEST/DASHPLAYER-GAP/NAVIGATION-STRESS/ISSUES/TOKEN-LOG、
                        THIRD-PARTY-NOTICES、UI-REDESIGN、design/（mockup + 图标源文件）、evidence/
```

## 自动测试（本机，不依赖 NAS / 设备）

```bash
./scripts/test-all.sh               # 一次跑完下面十套（593 项）
./scripts/test-playback-session.sh  # PlaybackSession 纯逻辑（93 项）
./scripts/test-playback-interaction-policy.sh # 后台恢复策略与字幕开关（22 项）
./scripts/test-learning-subtitle.sh # 学习字幕、关键词与六档倍速（82 项）
./scripts/test-speaking-feedback.sh # 录音反馈词序列、语速/停顿与控制器（91 项）
./scripts/test-smb-gate.sh          # SMBSerialGate 互斥与唤醒（14 项）
./scripts/test-range-server.sh      # LocalRangeServer Range/Source 生命周期（45 项）
./scripts/test-subtitle-segmenter.sh # SubtitleSegmenter 合并、计词与迁移（48 项）
./scripts/test-asr-builder.sh       # ASR 15 词分段、SRT 与旧缓存清理（59 项）
./scripts/test-offline-dictionary.sh # 离线词典、词形反查、例句与只读性（117 项）
./scripts/test-favorite-migration.sh # 旧收藏按新台本行展开（22 项）
```

用例归档在 `tests/`：`PlaybackSessionTests`（状态机）、`SMBSerialGateTests`（闸门）、
`LocalRangeServerTests`（真实 NWListener + 本机 HTTP，替身在 `tests/Support/RangeServerStubs.swift`）、
`OfflineDictionaryTests`（离线词典、词形与本地优先路径）、`PlaybackInteractionPolicyTests`（后台恢复与字幕开关）、
`LearningSubtitlePolicyTests` / `LearningSubtitleKeywordServiceTests`（学习字幕循环、离线词典驱动的关键词与六档倍速）、
`SpeakingFeedbackPolicyTests` / `RecordingFeedbackControllerTests`（录音反馈、语速/停顿、置信度、取消/超时）。
新增套件都带 60s 看门狗，套件挂死会以非零码退出。

## 构建

环境：macOS + Xcode（部署目标 iPadOS 18+）、XcodeGen、JDK 21 + Gradle、Python impacket、iPad 真机签名。

```bash
./scripts/bootstrap.sh          # XcodeGen + JDK 21 + Gradle + impacket
./scripts/bootstrap-vlckit4.sh # VLCKit 4.0 2026-12-17（约 874MB zip，仓库不提交）
./scripts/build-core.sh         # 编译 KMP SRT/Vocab framework
./scripts/generate-xcode.sh     # 生成 Xcode 工程（新增 Swift 文件后必须重跑）
xcodebuild -project ios/ShadowReading.xcodeproj -scheme ShadowReading \
  -configuration Debug -destination 'platform=iOS,id=<UDID>' \
  -derivedDataPath ios/DerivedData -allowProvisioningUpdates build
xcrun devicectl device install app --device <UDID> \
  ios/DerivedData/Build/Products/Debug-iphoneos/ShadowReading.app
```

不签名编译验证（CI / 无证书时）：

```bash
xcodebuild -project ios/ShadowReading.xcodeproj -scheme ShadowReading \
  -configuration Debug -destination 'generic/platform=iOS' \
  -derivedDataPath ios/DerivedData \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build
```

首次运行：在设置页填写 NAS 地址/端口/共享名（如 `videos/eason`）/账号/密码并保存；未保存配置时根视图显示设置页。

### 测试 SMB / 自动化入口

```bash
./scripts/start-test-smb.sh     # 本机临时 SMB；账号/密码用 SMB_TEST_USER/SMB_TEST_PASS 覆盖
xcrun devicectl device process launch --device <UDID> \
  --environment-variables '{"SMR_USE_ENV_CONFIG":"1","SMR_SMB_HOST":"<Mac局域网IP>","SMR_SMB_PORT":"1446","SMR_SMB_SHARE":"media","SMR_SMB_USER":"<test-user>","SMR_SMB_PASSWORD":"<test-password>","SMR_AUTOPLAY":"1"}' \
  com.lizhenbang.shadowreading
```

常用环境变量：

| 变量 | 用途 |
| --- | --- |
| `SMR_USE_ENV_CONFIG=1` | 使用测试 SMB 配置，不污染用户保存的 NAS 设置 |
| `SMR_AUTOPLAY=1` + `SMR_AUTOPLAY_NAME=...` | 启动后自动打开匹配视频 |
| `SMR_AUTOSHOW_NAME=Bluey` | 自动进入匹配的节目页 |
| `SMR_NAV_STRESS=1` + `SMR_NAV_STRESS_MODE=next\|prev\|multi\|autopause` + `SMR_NAV_STRESS_COUNT` | 导航/自动暂停压力测试，写 `Documents/navigation-stress.log` |
| `SMR_AUTOOPEN_FAVORITE=1` + `SMR_AUTOOPEN_FAVORITE_INDEX` | 自动打开指定收藏句子（测试跳转） |
| `SMR_PLAYBACK_ENGINE=avplayer` | 已废弃：仅回退到旧 AVPlayer 页做对照，默认走统一 VLC `PlayerScreen` |
| `SMR_DEBUG_LOCAL=1` + `SMR_AUTOOPEN_LOCAL=1` | 打开本地视频页并自动播放第一个本地视频（无需 NAS，配合 `SMR_PLAYBACK_ENGINE` 做 A/B） |
| `SMR_DEBUG_OFFLINE=1` | 强制离线首页（测试离线 UI） |
| `SMR_DEBUG_SETTINGS=1` / `SMR_DEBUG_PARENT=1` / `SMR_DEBUG_FAVORITES=1` | 直接打开设置/家长/收藏页调试截图 |
| `SMR_AUTOTRANSLATE=1` | 自动触发 Apple 翻译 |

### 测试结果（真机）

- **VLCKit 4 + Session 回归**（build 50）：Session 单测 **93/93**；MKV mixed ×8 / MP4 mixed ×6 **0 MISMATCH**；MKV autopause ×3 **3/3 ok**；MKV/MP4 收藏回句首、本地 demo、4K 起播、AVPlayer 回退均通过；详见 `docs/REGRESSION-VLC4-SESSION.md`；
- 锁屏/后台：build 50 修复回前台重建 Range 监听；用户锁屏解锁后新开视频已复测通过；
- 新功能验证（build 56/57）：字幕点词翻译、AI 整句学习（本地 mock 接口）、完整词汇复习界面及认识评分均已真机验证；
- MKV 自动暂停：Bluey S1E01（外挂/内嵌）12/12、S1E02 12/12、S1E03 12/12；S3E01 4K 重测 12/12；`next` 20 次 0 MISMATCH；
- 录音：四句分别存为 `line-42/45/48/50.m4a`，回放日志逐句匹配；串句问题修复见 `docs/ISSUES.md` I-007；
- 收藏句子：连续两句（5:33 / 5:36）分别跳到各自句首并回到句首暂停（`MP4 autopause favorite line=51 rewind=333.10`、`line=52 rewind=336.30`）；VLC `initial pending idx=2 target=7.47` → `autopause favorite line=2 rewind=7.49`，时间显示 7.5s；
- 历史回归（v0.9.6 main）：VLCKit 3.7.5；`PlaybackSession` 接入 VLC、78/78 纯逻辑测试通过；统一 VLC `PlayerScreen`（浅色页头 + 挡条），AVPlayer 降级为回退；SMB MP4 全新/历史/收藏、SMB MKV 自动暂停 3/3 与跳句 6/6、本地全新起播 + 挡条、4K MKV 出画面、VPN 网络与 AVPlayer 回退均回归通过；详见 `docs/PLAYBACK-ARCHITECTURE.md`；
- 离线/看门狗：强制离线立即降级；不可达 12 秒超时；后台切换进程存活；崩溃根因见 `docs/ISSUES.md` I-008（0x8BADF00D，AMSMB2 同步析构）。

## 已知问题 / 待验证

- **I-001**：AVPlayer 回退路径的旧问题不影响本分支默认 VLC 播放路径；AVPlayer 后续不再使用，该项随 Phase 4 删除 `LegacyAVPlayerScreen` 一并关闭；
- **I-015**：片尾最后一句反复「下一句」时 VLC 原生时间回跳，触发自动暂停/高亮跳句（既有边界问题，`docs/ISSUES.md` I-015，暂不修）；
- SMB 并发：`SMBClient` 的所有 AMSMB2 调用经 `SMBSerialGate` 串行（缩略图、目录浏览、Range 读取共用一个 client）；代价是这些调用不再并行——若首页缩略图变慢，可给 `ThumbnailStore` 单独一个 client；
- 网络：VPN/虚拟局域网（utun/ipsec/ppp 等）已识别为可用；纯蜂窝无隧道仍走离线页；离线页「再试一次」可强制尝试 SMB（v0.9.6）；
- **I-008**：无 WLAN 后台看门狗崩溃已按崩溃栈修复（v0.9.4+），待用户真机“拿出 WLAN → 最小化 → 再打开”验证；
- `Q` 按住录音尚未用外接键盘验收；
- MKV 字幕仅支持 `S_TEXT/UTF8`；ASS/PGS/图像字幕、字幕轨选择未做；
- 首次 MKV 字幕提取仍需扫描整份文件（约 1~2 分钟，取决于 NAS 速度）；后续可优化流式解析；
- 片段收藏、延迟跟读与 Android 尚在后续计划；
- 锁屏前已经暂停的旧播放器，后台回来自动重播仍会遇到 VLC input seek EOF（新开视频正常）；后续可单独处理；
- VLCKit 4.0 仍是实验构建；本分支使用 2026-12-17 构建，包含 display layer flush 修复（vlc!11022），正式上架前继续复测；
- 网络：VPN/虚拟局域网（utun/ipsec/ppp 等）已识别为可用；纯蜂窝无隧道仍走离线页；离线页「再试一次」可强制尝试 SMB；
- 正式上架前需审查 LGPL（VLCKit/libsmb2）合规。

## 数据位置与卸载

App 沙盒 `Documents/`：

- `favorites.json`：句子收藏；
- `Recordings/<视频ID>/line-<句号>.m4a`：跟读录音；
- `translation-cache.json`：翻译缓存；
- `vocabulary.sqlite3`、`playback-history.sqlite3`：词汇/播放历史；
- `SubtitleCache/`：提取的字幕缓存；
- `diagnostics.log`、`navigation-stress.log`：诊断/压力测试日志。

App Bundle 内置只读 `offline_dictionary.sqlite`（约 13MB，38,400 词）；它不是用户数据，不写入 `Documents/`。原始 ECDICT/OEWN/Tatoeba 数据不进入仓库；裁剪后的数据库由 `scripts/build-offline-dictionary.py` 生成，许可和署名见 [`docs/THIRD-PARTY-NOTICES.md`](docs/THIRD-PARTY-NOTICES.md)。

卸载 App 会删除整个沙盒；NAS 源目录的 `<视频名>.embedded.srt` 不会被删（但只含英文字幕，不含翻译/收藏/录音）。Keychain 中的 SMB 密码/AI Key 卸载后可能保留，需在设置里删除。

## 归档

- GitHub：https://github.com/lijingyi2002/shadow-specking-app
- 分支：`dev/vlc4-session`（当前主要开发分支，已推送到 GitHub）；`main` 保持 v0.9.6；版本 tag 见仓库 Releases/Tags。
- 设计源文件：`docs/design/`（首页/节目页 mockup、App 图标 CoreGraphics 生成脚本 `make-app-icon.swift`）
- Issue 记录：`docs/ISSUES.md`
