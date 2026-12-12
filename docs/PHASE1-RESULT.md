# K2 Phase 1 验收结果（2026-12-12）

设备：iPad Pro 11-inch 3rd gen（iPad13,6），iPadOS 27.0.1；真实 7 分钟 MP4（H.264 1080p/AAC + 外挂英文 SRT）通过 SMB2 播放。

## 验收矩阵

| # | Phase 1 目标 | 结果 | 验证方式 |
| --- | --- | --- | --- |
| 1 | 自动暂停：每句播完暂停 | ✅ | 真机 8.1s 自动暂停；截图 `phase1-autopause.jpg` |
| 2 | 空格重播当前句 | ✅ | 自绘播放器 + UIKeyCommand；你确认空格正确重播 |
| 3 | 上一句 / 下一句 | ✅ | 左右方向键切句；已无原生控件抢键 |
| 4 | 一键关字幕 | ✅ | 眼睛菜单；你确认关闭叠字、右侧台本行为可独立控制 |
| 5 | 右侧台本独立显示 | ✅ | 关字幕默认保留窗口；可选只隐藏台本文字；你验收「正常」 |
| 6 | 硬字幕挡条 | ✅ | 可拖动/右下角缩放/透明度/持久化；真机黑色挡条你确认正常 |
| 7 | AVAudioSession 音频 | ✅ | 设置 `.playback`/moviePlayback；真实 MP4 你确认有声音 |
| 8 | 真实 MP4 播放 | ✅ | 7:01/154MB MP4；SMB 流式 Range；截图 `phase1-final.jpg` |
| 9 | Apple 本地翻译 | ✅ | 78 句英文→中文；标题栏「本地翻译完成」；缓存；截图 `phase1-translation.jpg` |
| 10 | 可选 OpenAI 兼容 AI | ✅ 代码/接口 | 设置页 + Keychain + `/chat/completions`；本地 mock API 实测返回 `["中文:Hello world", "中文:Love Monster"]`；未用真实 Key 上真机 |
| 11 | 词汇卡中文含义 | ✅ | KMP 抽取 133 词；词卡显示出现次数/原句/中文句/单词 Apple 释义；你验收「正常」 |
| 12 | 跳句速度 | ✅ | 2MB 对齐 Range 读缓存；你复测「明显变快」 |

补充：KMP commonTest 7/7 通过（SRT 3 + 词汇 4）；真机安装/启动、SMB 连接、翻译、词汇入口均有截图。

## 证据

- [phase1-final.jpg](evidence/phase1-final.jpg)：1:34 自动暂停 + 中文叠字 + 词汇入口
- [phase1-autopause.jpg](evidence/phase1-autopause.jpg)：8.1s 自动暂停提示
- [phase1-translation.jpg](evidence/phase1-translation.jpg)：78 句 Apple 本地翻译完成 + 挡条
- [phase1-vocab.jpg](evidence/phase1-vocab.jpg)：词汇 133 入口
- 代码提交：`93cced8`（后续验收文档提交）

## 仍存在/后置

- AI 翻译未用真实 API Key 在真机验证（基础设施/接口已用 mock 验证）；你之后在设置里填 Key 即可。
- 免费签名重装会重置 iPad「本地网络」权限；重装后需重新允许。
- 测试 SMB 是 Mac 上的 Python 服务；真实 NAS、1GB 大文件、弱网还没测。
- MKV/4K HEVC 10-bit/Opus/内嵌字幕：Phase 2（VLCKit/转封装/字幕提取）。
- 跨视频词汇库、SQLite 持久化、复习流程：Phase 1 之后的产品化工作，不属于本次 Phase 1 目标。
- Android：后置。

## 结论

Phase 1 的目标已全部完成：交互（自动暂停/空格/上下句）、一键关字幕、硬字幕挡条、音频、真实 MP4、Apple 本地翻译与缓存、可选 AI 翻译接入、词汇卡中文含义均已落地并有真机/接口证据。可以标记 Phase 1 完成，进入下一阶段规划。
