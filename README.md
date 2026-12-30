# TrollRemote (遥控助手)

专为 **iOS 15–16（TrollStore 巨魔商店）** 打造的 **Chromecast / Google TV 蓝牙遥控器** 控制工具，躺床上单手刷抖音 & 看小说免模式切换。

## 原理
- 通过 TrollStore 私有权限（`com.apple.bluetooth.system`）+ `CoreBluetooth` 直连已配对的 `Chromecast Remote`，订阅 `1812 / 2A4D` GATT 按键通道实时解析原始按键码；
- 通过 iOS 底层无障碍交互框架 `AXPIEventSender` + `AXEventRepresentation`（归一化坐标 `0~1`）注入跨应用真实手势与点击；
- 后台采用 `mixWithOthers` 静音保活，不打断抖音或音乐播放。

## 默认键位（免切换模式）
| 遥控器按键 | 蓝牙码 | 功能 |
| :--- | :---: | :--- |
| **方向 ↑ / ↓** | `0x03` / `0x04` | 刷抖音 上一条 / 下一条视频 |
| **方向 ← / →** | `0x05` / `0x06` | 看小说 上一页 / 下一页 |
| **中间确认 OK** | `0x07` | 点屏幕中央（暂停 / 呼出阅读菜单） |
| **返回 / YouTube** | `0x0B` / `0x0E` | 双击屏幕中央（抖音点赞） |
| **侧边 音量 + / -** | `0x0C` / `0x0D` | 调节系统媒体音量（每次 ±5%） |
| **静音键** | `0x08` | 一键静音 / 恢复原音量 |

## 使用方法
1. 在 GitHub Actions 下载最新产物 `TrollRemote-tipa` 解压，使用 **TrollStore** 安装 `TrollRemote.tipa`。
2. 在 iPhone 系统蓝牙里连接 `Chromecast Remote`。
3. 打开「遥控助手」→ 开启 **「开启后台遥控」** → 直接切去抖音或小说 App 使用（不要划掉后台）；用完关掉开关省电。
