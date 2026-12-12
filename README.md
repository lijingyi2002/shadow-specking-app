# 影子跟读 · K2 iPad App（Phase 0）

> 从 `shadow-reading`（Web/PWA 原型）迁移到 **KMP 共享核心 + iPad SwiftUI 原生 App** 的第一阶段。
> 本阶段不是完整产品，只验证架构与最危险的链路：**iPad 直连 SMB → 本地 HTTP Range → AVPlayer 播放 → KMP 解析 SRT 叠字**。

![Phase 0 真机截图](docs/evidence/phase0-ipad.jpg)

## 已跑通（Phase 0）

- iPad Pro 2021（iPadOS 27.0.1）真机安装、启动；
- 直连本机临时 SMB2：登录、列目录、读 MP4；
- App 内 localhost HTTP Range 服务把 SMB 文件喂给 AVPlayer，视频可播放、可拖动；
- KMP（Kotlin 2.5.0）共享 `SRTParser` 编译成 iOS 静态 framework，SwiftUI 实际调用；
- 双语 SRT 解析、当前句高亮、逐句台本、点句跳转、单句循环；
- 自动暂停 + 空格/按钮重播、一键关字幕、可拖动/缩放/调透明度的硬字幕挡条；
- Apple 本地字幕翻译（缓存）+ 可选 OpenAI 兼容 AI 翻译；
- KMP 词汇抽取 + 播放页词汇列表 + 单词 Apple 本地中文释义；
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
./scripts/start-test-smb.sh     # 1446 端口，账号 testuser/testpass，共享 media
xcrun devicectl device process launch --device <UDID> \
  --environment-variables '{"SMR_SMB_HOST":"<Mac局域网IP>","SMR_SMB_PORT":"1446","SMR_SMB_SHARE":"media","SMR_SMB_USER":"testuser","SMR_SMB_PASSWORD":"testpass","SMR_AUTOPLAY":"1"}' \
  com.lizhenbang.shadowreading
```

首次启动 iPad 会询问「允许查找本地网络中的设备」，必须点允许（重装 App 后会被重置）。

## Phase 0 已知问题（进入 Phase 1 处理）

1. **音频**：测试视频是 440Hz 正弦音，尚未配置 `AVAudioSession`；需用真实语音视频验证，并加 `.playback` 音频会话。
2. **跟读交互**：目前是「单句循环」；你的反馈是更常用「播完自动暂停，按空格重播当前句」。Phase 1 改为默认自动暂停 + 空格/按钮重播。
3. **Keychain**：代码已写，但 Phase 0 用启动环境变量注入凭据，未走真实保存流程。
4. **本地网络权限**：免费签名重装会重置，需要重新点允许。
5. **性能**：只测了 60s / 21MB 文件；1GB、长时间内存、Seek 延迟未测。
6. **格式**：Phase 0 只有 MP4；MKV/H.265 在 Phase 2 引入 VLCKit/转封装。
7. **临时 SMB**：1446 非标准端口、测试账号仅供本机验证；真实 NAS 用 445 + 正式账号。

## 下一步（Phase 1）

- 自动暂停 / 空格重播 / 上一句下一句；
- AVAudioSession + 真实语音视频；
- Keychain 真实保存、设置页连通性测试；
- 1GB 文件的起播/Seek/内存验收；
- 词表从字幕导入（KMP 核心）与本地 SQLite；
- 之后再进入 MKV/H.265（VLCKit）和 Android。

## 许可

App 代码待定（预计与 v1 一致 AGPL-3.0）。AMSMB2 为 MIT，libsmb2 为 LGPL-2.1，见 `vendor/AMSMB2` 内许可证。Phase 0 测试凭据与脚本不得用于生产。
