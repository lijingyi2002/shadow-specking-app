# Shadow Reading 开发规则

本文件是仓库级开发约定。每次开始新会话、新任务或恢复开发前，必须先读取本文件，再检查当前分支、`git status`、`TODO.md`、`docs/ISSUES.md` 和相关代码。

## 分支与工作区

- 主要开发分支是 `dev/vlc4-session`。除非用户明确要求，不新建分支，也不新建 worktree。
- 不覆盖、回滚或整理与当前任务无关的未提交改动。
- 不 force push，不重写已经推送到远端的历史。
- 临时验证文件放在被 `.gitignore` 忽略的 `.tmp/`，提交前运行 `git status --short` 和 `git diff --check`。

## 沟通与方案

- 使用中文沟通。先给结论，再说明依据、风险和下一步。
- 新功能、交互调整或存在明显取舍的需求，先读代码并给出可执行方案，得到用户确认后再实施。
- 明确的缺陷修复可以直接定位和修复，但要先说明日志或代码证据，不能靠猜测宣称根因。
- 区分事实与推断。真机日志能证明的现象，不写成已经复现的因果结论。

## 多 Agent 分工

复杂功能或用户明确要求多 Agent 协作时，采用以下流程：

1. Planner / Architect：核对需求、冻结范围和验收标准；
2. Developer：按职责拆分实现，避免多人同时修改同一文件；
3. Test Engineer：补充必要测试并运行专项测试；
4. QA：由主协调者整合结果，运行全量测试、必要构建和真机验证；
5. 只读 Reviewer：检查范围、并发、生命周期、回归风险和文档一致性，返回 `APPROVE` 或明确阻断项；
6. 真机验收：安装到 iPad，由用户确认效果。

简单文档或机械版本修改可不启动完整多 Agent 流程，但不能跳过必要验证。

## 验证与文档

- 功能完成后运行对应专项测试、`./scripts/test-all.sh`；涉及 KMP 时运行 `./scripts/build-core.sh`；安装到 iPad 前完成签名构建。
- 必须安装到 iPad 做真机验收，不能只凭模拟测试宣称完成。
- 每完成一项功能，同步更新 `TODO.md`、`README.md` 和必要的 `docs/ISSUES.md`，记录实际测试数、构建结果和已知限制。
- 记录问题必须基于真实日志、测试或用户反馈。测试数量写实际输出，不估算。

## App 版本号

每次把新构建安装到 iPad 或交给用户验收前，必须更新版本号，禁止复用上一个安装包的版本：

- Build number 每次加 1：同时更新 `ios/project.yml` 中的 `CURRENT_PROJECT_VERSION` 和 `CFBundleVersion`；
- 用户可见版本号同时更新：同时更新 `ios/project.yml` 中的 `MARKETING_VERSION` 和 `CFBundleShortVersionString`；
- 版本策略：新功能升 minor（如 `0.9.8 -> 0.10.0`），bug 修复升 patch，重大不兼容调整升 major；
- 修改 `ios/project.yml` 后运行 `./scripts/generate-xcode.sh`，确认 `ios/ShadowReading/Info.plist` 和 `ios/ShadowReading.xcodeproj/project.pbxproj` 已同步；
- 同步更新 `README.md` 顶部显示的当前版本。

## Git 提交与推送

- 自动化测试、构建和复审通过后，先把版本安装到 iPad，等待用户真机验收。
- **只有用户明确确认验收通过并要求提交/推送后，才能 commit 和 push。** 不得因为测试通过或构建成功擅自推送。
- 默认只推送到 `origin/dev/vlc4-session`，不擅自合并或推送到 `main`。
- 推送前检查远端状态；若远端有新提交，先安全整合，禁止 force push。
- 提交说明应概括最终用户可见变化，并在版本发布提交中包含 build number。
