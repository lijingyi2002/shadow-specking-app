# 小影跟读 · K2 iPad App（Phase 1）

> 从 `shadow-reading`（Web/PWA 原型）迁移到 **KMP 共享核心 + iPad SwiftUI 原生 App** 的第一阶段。
> Phase 1 已从架构验证走到可用跟读：**iPad 直连 SMB → 本地 Range → 自绘播放器 → 自动暂停/空格重播 → Apple 本地翻译 → KMP 词汇卡**。

![Phase 1 真机截图](docs/evidence/phase1-final.jpg)

## 已跑通（Phase 1）

- iPad Pro 2021（iPadOS 27.0.1）真机安装、启动；
- 直连本机临时 SMB2：登录、列目录、读 MP4；
- App 内 localhost HTTP Range 服务把 SMB 文件喂给 AVPlayer，视频可播放、可拖动；
- KMP（Kotlin 2.5.0）共享 `SRTParser` 编译成 iOS 静态 framework，SwiftUI 实际调用；
- 双语 SRT 解析、当前句高亮、逐句台本、点句跳转、单句循环；
- 自动暂停 + 空格/按钮重播、一键关字幕、可拖动/缩放/调透明度的硬字幕挡条；
- 自定义快捷键（默认对齐 DashPlayer：e 英文、c 中文、u 自动暂停；空格播放/暂停）；
- Apple 本地字幕翻译（缓存）+ 可选 OpenAI 兼容 AI 翻译；
- KMP 词汇抽取 + 播放页词汇列表 + 单词 Apple 本地中文释义；
- SQLite 跨视频词汇工坊（按播放顺序聚合）、英文释义/词性、简单复习流程；
- 播放历史/断点续播、倍速（0.5×~2×）、字幕时间轴 ±0.2s 调整；
- 首页 + 节目页（v0.9.x，故事屋暖色 UI）：继续上次、我的节目、最近练习、本周/今日目标、搜索、家长入口、称呼设置；真实 NAS 缩略图与剧集解析；4 列剧集网格；
- 离线/异常处理（v0.9.4）：无网络/LAN 不可用立即降级到离线首页（可看本地视频、网络恢复自动重试）；NAS 不可达 12 秒超时兜底；SMB 客户端后台释放避免 AMSMB2 同步析构卡主线程触发 watchdog；网络/前后台/加载日志；
- MKV 导航压力测试脚本（`SMR_NAV_STRESS=1`，见 `docs/NAVIGATION-STRESS.md`）；
- 跟读录音：绑定当前视频；右侧台本直接显示已录（橙色麦克风/回放）与未录（灰色麦克风）；同句重录覆盖；说话后停顿 1.5s 自动停；外接键盘按住 Q 录音、松开停止；
- MKV/HEVC 10-bit/Opus：VLCKit 引擎；iPad 端提取内嵌 SRT，接入叠字/台本/自动暂停/词汇/翻译；字幕优先写回源目录；
- Kotlin commonTest 覆盖 SRT 解析；macOS arm64 测试通过。

## 目录

```text
core/                KMP 共享核心（Phase 0 只有 SRT 解析）
ios/                 SwiftUI iPad App + XcodeGen 工程描述
vendor/AMSMB2/       AMSMB2 4.0.3 + libsmb2（本地静态化，见 PATCH-NOTES）
scripts/             工具链、构建、测试媒体、临时 SMB
docs/                Phase 0 计划、验收、token 记录
```

## 构建（Phase 0）

前置：macOS + Xcode 27+、系统 Python 3.9（仅测试 SMB 用）、网络。

```bash
./scripts/bootstrap.sh          # XcodeGen + JDK 21 + Gradle + impacket
./scripts/bootstrap-vlc.sh      # MobileVLCKit（约 94MB，仓库不提交二进制）
./scripts/make-test-media.sh    # 生成 60s MP4 + 双语 SRT
./scripts/build-core.sh         # KMP framework + common tests
./scripts/generate-xcode.sh     # 生成 ios/ShadowReading.xcodeproj
# 用 Xcode 打开，或用脚本签名构建（需要已登录 Apple ID 的 Xcode）
./scripts/build-device.sh <iPad-UDID>
```

真机安装（开发期）：

```bash
xcrun devicectl device install app --device <UDID> \
  ios/DerivedData/Build/Products/Debug-iphoneos/ShadowReading.app
```

### 测试 SMB + 自动播放

```bash
./scripts/start-test-smb.sh     # 临时 SMB 测试服务；账号/密码用 SMB_TEST_USER / SMB_TEST_PASS 覆盖
xcrun devicectl device process launch --device <UDID> \
  --environment-variables '{"SMR_USE_ENV_CONFIG":"1","SMR_SMB_HOST":"<Mac局域网IP>","SMR_SMB_PORT":"1446","SMR_SMB_SHARE":"media","SMR_SMB_USER":"<test-user>","SMR_SMB_PASSWORD":"<test-password>","SMR_AUTOPLAY":"1"}' \
  com.lizhenbang.shadowreading
```

首次启动 iPad 会询问「允许查找本地网络中的设备」，必须点允许（重装 App 后会被重置）。

> `SMR_USE_ENV_CONFIG=1` 只用于自动化测试；不加这个开关时 App 只读设置页里保存的 NAS 配置，避免测试环境变量污染正式设置。

## 本地视频

媒体库右上角「文件夹+」→ 本地视频：从「文件」导入 mp4/mov 和同名 .srt（可选），直接 AVPlayer 播放，不走 SMB。MKV 仍不支持（Phase 2）。

## 已知问题

1. AI 翻译需要你在设置里填 Base URL/模型/API Key；代码与 mock 接口已验证，尚未用真实 Key 在真机跑。
2. 免费签名重装会重置 iPad「本地网络」权限，需要重新点允许。
3. 测试 SMB 是 Mac 上的 Python 服务；真实 NAS 的起播/Seek 速度还要再测。
4. MKV/4K HEVC 10-bit/Opus/内嵌字幕不在本阶段；Phase 2 用 VLCKit/转封装/字幕提取。
5. 跨视频词汇库、SQLite 持久化、复习流程是下一阶段产品化工作。
## 下一步

- 跨视频词汇库：按视频播放顺序聚合、去重、出现顺序排序；
- SQLite 持久化（词汇/翻译/播放记录）；
- 词卡英文释义、词性、复习流程；
- 真实 NAS 与 1GB 文件测试；
- Phase 2：MKV/H.265（VLCKit）+ 内嵌字幕提取；
- Android（KMP 复用）。

## 许可

App 代码待定（预计与 v1 一致 AGPL-3.0）。AMSMB2 为 MIT，libsmb2 为 LGPL-2.1，见 `vendor/AMSMB2` 内许可证。Phase 0 测试凭据与脚本不得用于生产。
