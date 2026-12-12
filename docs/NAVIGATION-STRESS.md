# 导航压力测试（MKV/VLCKit）

## 测试入口

环境变量启用（不会影响正常启动）：

```bash
SMR_NAV_STRESS=1
SMR_NAV_STRESS_MODE=next|prev|multi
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
