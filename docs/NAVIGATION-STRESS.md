# 导航压力测试（MKV/VLCKit）

## 测试入口

环境变量启用（不会影响正常启动）：

```bash
SMR_NAV_STRESS=1
SMR_NAV_STRESS_MODE=next|prev|multi|autopause
SMR_NAV_STRESS_COUNT=20
```

日志：App 容器 `Documents/navigation-stress.log`。

## 修复前发现

```text
targetStart=6.220 finalTime=6.210 finalIndex=1
```

目标句从 6.220s 开始，VLC Seek 后报告 6.210s（差 10ms）。旧逻辑把当前句退回上一句，随后自动暂停保护把位置锁在上一句，形成回弹循环。

## 修复策略

- 当前句边界加 0.25s 迟滞；
- Seek 后 0.7s grace 窗口内不允许回退/触发自动暂停；
- 自动暂停只在“向前跨过句尾”时触发；
- pending Seek 超时不再按旧时间回退，保持目标句。

## 修复后结果（v0.7.9）

| 模式 | 次数 | MISMATCH |
| --- | --- | --- |
| next | 20 | 0 |
| prev | 12 | 0 |
| multi（±3 句） | 8 | 0 |

next 测试中采样到多次自动暂停（`awaiting=true`），说明句尾暂停也在生效。

## 短句自动暂停专项（autopause 模式）

`SMR_NAV_STRESS_MODE=autopause`：按句时长从短到长，跳到目标句后等待它在本句句尾自动暂停。

- 修复前 12 条：2 条失败（target=5、102），停到下一句。
- 修复后 12 条：12/12 通过（含 target=5、102）。
- 修复后 next 20 回归（从片头开始）：0 MISMATCH。
- 注：若从续播位置（片尾附近）直接跑 next，20 次会被 clamp 到最后一句，且 VLC 对片尾重复 Seek 有过一次跳到 393s 的异常；压力脚本已改为先回到开头再测。
