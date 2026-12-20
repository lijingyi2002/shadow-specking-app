# VLCKit 4 + PlaybackSession 回归记录

- 日期：2026-12-20
- 分支：`dev/vlc4-session`
- 设备版本：0.9.8 (build 40)
- 引擎：VLCKit 4.0 实验构建（2026-12-09，libvlc 4.0.0-dev Otto Chriek）
- 设备：iPad Pro 11-inch 3rd gen，iPadOS 27.0.1
- 主线：`main` 保持 v0.9.6，未合并、未推送
- 开发签名有效期：2026-12-26 20:37（北京时间）；过期后覆盖重装即可刷新

## 结论

VLCKit 4 + Session 架构整合后，核心回归通过：MKV/MP4 跳句压力无 MISMATCH，自动暂停压力通过，历史/收藏续播、本地视频、4K、AVPlayer 回退正常。回归中发现的收藏回句首回归已修复并补单测，单测 93/93。

## 测试结果

| 项目 | 操作/目标 | 结果 |
|---|---|---|
| PlaybackSession 单测 | `./scripts/test-playback-session.sh` | **93/93 通过** |
| MKV 跳句压力 | Bluey S01E01，`mixed` × 8 | **8/8，0 MISMATCH**（`navigation-stress.log` BEGIN 02:46:43 / END 02:47:10） |
| MKV 自动暂停压力 | Bluey S01E01，最短句 × 3 | **3/3 ok=true**（target=146/109/128，均 `awaiting=true`） |
| MKV 历史续播 | Bluey S01E01（历史 233.51s） | `initial seek applied target=233.51 pending=83` → 正常落到目标句并自动暂停 |
| MKV 收藏跳转 | 收藏 index=1（Bluey 60.80s） | `initial seek applied target=60.80 pending=13 favorite=13` → `autopause favorite line=13 rewind=60.82` → `favorite rewind applied time=60.82` |
| MP4 跳句压力 | S01E03，`mixed` × 6 | **6/6，0 MISMATCH**（BEGIN 02:49:10 / END 02:49:31） |
| MP4 收藏跳转 | 收藏 index=0（S01E03 361.24s） | `initial seek applied target=361.24 pending=56 favorite=56` → `autopause favorite line=56 rewind=361.26` → `favorite rewind applied time=361.26` |
| 本地 MP4 | `demo.mp4` 全新起播 | `VLC delayed start (local fresh)` → `autopause line=0 end=6.00` |
| 4K MKV | `YP-4KU`，历史 62.16s | `rawSeek 62.16` → `initial seek applied pending=22` → `autopause line=22 end=65.92` |
| AVPlayer 回退 | `SMR_PLAYBACK_ENGINE=avplayer`，S01E03 | `engine AVPlayer` → 历史续播/自动暂停正常 |
| VPN/网络 | 首页加载（wifi + utun 虚拟局域网） | `network satisfied=true lan=true wifi=true vlan=true`，首页加载正常 |
| 词汇输入/快捷键 | 词汇弹层搜索、按 Q | 用户真机验证正常（build 37） |
| 录音自动回放 | 停止/松开 Q 后自动回放 | 用户真机验证正常（build 37） |
| MKV 双重字幕 | VLCKit 4 内嵌字幕轨 | 已取消 native 轨道，截图只剩浮层字幕（build 36） |
| 暂停台本锁 | 自动暂停后间隔 6 秒截两张图 | 两张截图完全一致（230.4s、当前句不变），无滚动 |
| 自动暂停句尾过冲 | 自然 SMB line0 / 最短句压力 | 自然 `end=5.20` → 暂停 5.189/5.317；压力过冲约 **0.13–0.16s**（修复前 0.5–2s）；本地文件精确 |

## 回归中发现并修复

### 收藏跳转回句首丢失（已修复，build 38）

- 现象：MKV 收藏跳转目标 60.80s，但自动暂停后停在本句句尾，没有回到句首。
- 原因：VLCKit 4 初始 Seek 较慢，播放时间已越过目标 >0.75s；Session 的 initial-pending 越界分支清掉了 `favoriteJumpLineIndex`，后续自动暂停按普通句尾处理。
- 修复：initial pending 越界时，如果 `favoriteJumpLineIndex == pending`，保留目标句和收藏标记，交给 grace/句尾暂停执行 rewind。
- 验证：新增单测 `testOvershootFallback` 覆盖 history 越界（跟随实际时间）与 favorite 越界（保留回句首）；MKV/MP4 收藏跳转均复测通过。

### 自动暂停每句多播一点（已修复，build 40）

- 现象：MKV（SMB）自动暂停时，每句句尾会多播进下一句一点；本地视频正常。
- 根因：Session 使用 VLCKit 4 的 `player.time` 判断句尾，而该属性读的是通知/插值缓存，可能落后于实际播放，导致句尾触发本身晚了 0.5–2 秒；同时 VLC4 在 input 缓冲时 `pause()` 会延后生效。
- 修复：
  - 新增 `VLCNativeClock.h/.m`，通过 libvlc 原生 `libvlc_media_player_get_time` 读取原生时钟（毫秒）驱动 Session 轮询；不可用时回退到 `player.time`；
  - 自动暂停的句尾 Seek 延后到 `pause()` 稳定后再执行（保留收藏回句首的延迟 Seek）；
  - 期间验证过 network-caching 100/500/0 和 RangeCache 512KB 均非主因，已还原默认 1500ms / 2MB，避免无谓改动。
- 验证：自然 SMB `end=5.20` 暂停 5.189/5.317；最短句自动暂停压力过冲约 0.13–0.16 秒（修复前 1.8–2 秒）；本地文件保持精确。

## 仍需手动确认

- 原生字幕开关（无自定义台词时）；
- 挡条拖动/缩放/透明度设置；
- Apple/AI 翻译、词汇详情；
- 长时间播放/后台切换/音频会话中断；
- 4K 长时间播放与更慢网络下的 Seek 稳定性。

## 备注

- VLCKit 4.0 仍是 experimental/unstable 构建，本分支仅作为评估/回归分支，不直接替代主线。
- 主线的稳定路径保持 v0.9.6（MP4=AVPlayer、MKV=VLCKit 3.7.2）。
