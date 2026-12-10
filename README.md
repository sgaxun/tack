# Tack

**中文** | [English](README_EN.md)

**轻量级多功能 macOS 菜单栏效率工具箱** —— 集**控制中心浮窗、蓝牙靠近自动锁屏与解锁、输入法锁定、全局鼠标手势、外接鼠标按键与独立滚轮调节、应用与窗口切换面板**于一体。

基于 Go 与 Swift（[MyGo](https://mygo.run) `v1.0.0-beta.9`）构建 —— 无 cgo、无 WebView、无 Electron，菜单栏仅保留一枚图钉图标。

[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![macOS 14+](https://img.shields.io/badge/macOS-14%2B-black.svg)](#系统要求)
[![Apple Silicon](https://img.shields.io/badge/Apple%20Silicon-arm64-orange.svg)](#系统要求)

---

| | |
| --- | --- |
| <img src="resources/icon.png" alt="Tack icon" width="72" /> | **Tack** 意为“图钉”—— 一枚图标收纳 macOS 高频桌面效率能力：离开自动锁屏、回来极速解锁、输入法稳稳钉在原地，鼠标手势、滚轮与窗口切换顺手直达。 |

---

## 核心特性

### 1. 控制中心风格菜单栏浮窗
- **左键单击弹出毛玻璃浮窗**：采用 macOS 控制中心视觉风格，集中展示**蓝牙自动解锁**状态（设备名称、实时 RSSI、快捷开关）、**锁定输入法**快捷磁贴（点击切换锁定，右侧 `▾` 下拉直接切换输入法）、**右键手势**开关，以及设置、检查更新与退出入口。
- **右键点击经典菜单**：保留完整原生菜单作为备用快捷入口。

### 2. 蓝牙靠近自动锁屏与解锁（BLE Unlock）
- **基于 CoreBluetooth**：参考 `ts1/BLEUnlock` 设计，支持绑定手机或手表（如 iPhone、Apple Watch）作为随身信标，仅在开启或扫描时才初始化蓝牙权限。
- **Active + Passive 双模式**：优先通过主动连接周期性读取 `readRSSI()`，并自动获取设备厂商/型号信息；连接失败或开启省电模式时自动回退到被动扫描。
- **离开锁屏 & 回来极速解锁**：
  - 支持自定义锁定/解锁 RSSI 阈值、最小有效 RSSI、延迟锁屏时间与无信号超时时间。
  - 锁屏时支持自动暂停正在播放的媒体（`MediaRemote`）、使用屏保锁定或关闭显示器。
  - 靠近时自动唤醒屏幕，待登录框就绪后从系统钥匙串读取密码，通过 20 字符批量 `CGEvent` 极速输入并回车解锁。

### 3. 输入法锁定
- **零侵入锁定**：通过 `purego` 直接调用 Carbon TIS API（`TISCreateInputSourceList` / `TISGetInputSourceProperty` / `TISSelectInputSource`）在主线程轮询与恢复，**不修改 `com.apple.HIToolbox` 等系统偏好**，退出或卸载后系统恢复原样。
- **智能退避与自动同步**：面对少数会在切换后立即抢回自身输入法的应用，自动触发指数退避（300 ms 起步，最高 4.8 s）；系统新增输入法时自动同步刷新，并提供独立设置面板。

### 4. 全局右键与滚轮手势
- **8 方向轨迹 + 滚轮组合**：支持绘制 1–4 段的 8 方向轨迹（`↑ ↓ ← → ↖ ↗ ↙ ↘`），以及按住右键滚动滚轮（`⇅↑` / `⇅↓`）；未达到拖拽阈值时，系统原生右键菜单不受任何影响。
- **透明轨迹与屏幕底部 HUD**：支持跨显示器与全屏应用实时绘制半透明手势轨迹，并在屏幕底部展示动作预览 HUD；设置页内附带动态方向预览与轨迹录制画板。
- **丰富的动作类型**：
  - **键盘快捷键**：内置快捷键录制器自定义任意组合键。
  - **原生系统动作**：退出当前应用（可绕过“按住 ⌘Q 退出”确认）、隐藏应用/隐藏其他、最小化/最大化/全屏切换、上一个应用、调度中心、锁定屏幕、桌面左/右切换、媒体播放/暂停、静音、呼出窗口切换面板等。
  - **打开应用 / 网址 / 命令**：启动指定 App、打开 URL 或执行 Shell 命令。
- **分应用规则与黑名单**：支持针对特定应用覆盖全局手势，或在菜单栏与设置页中一键禁用指定应用的手势。

### 5. 鼠标按键自定义与罗技 HID++ 2.0 接管
- **通用鼠标按键映射**：支持自定义滚轮中键、前侧键、后侧键，均可绑定为快捷键、系统动作或应用/命令。
- **罗技 HID++ 2.0 接管**：自动识别并接管支持的罗技鼠标（如 MX Anywhere 3S 等）顶部的**模式切换键**，无需安装庞大的官方驱动套件。
- **独立鼠标滚轮反转与调速**：仅对外接鼠标滚轮生效，**完全不影响触控板的“自然滚动”方向与手势**；提供 `0.5×`、`1.0×`、`1.5×`、`2.0×`、`3.0×` 多档滚轮倍率。

### 6. 应用与窗口切换面板
- **多种呼出方式**：支持通过鼠标按键、手势动作或全局快捷键随时呼出与关闭。
- **固定置顶与拖拽排序**：支持固定常用应用并直接拖拽调整顺序，未运行的固定应用点击即可快速启动；前 9 个固定应用支持 `1–9` 键盘直达。
- **多窗口缩略图与单窗口关闭**：多窗口应用悬停可展开实时缩略图（通过 ScreenCaptureKit 渲染），支持直接点击切换或点击单窗口右上角 `×` 关闭指定窗口，并自动过滤隐形辅助覆盖层窗口。

### 7. 统一设置中心与在线自动更新
- **左侧边栏多模块设置**：集中管理「输入法」「右键手势」「鼠标与滚轮」「窗口切换」「蓝牙解锁」「通用」，并在「通用」中支持全量配置 JSON 导出与导入。
- **在线自动更新**：内置基于 **GitHub Releases** 的检查与自动更新机制，下载后自动校验开发者签名与 Apple 公证状态。

---

## 界面预览

### 控制中心风格菜单栏浮窗
点击菜单栏图钉即可快速开关蓝牙解锁、锁定/切换输入法、启停右键手势：

<img src="docs/screenshots/control-center.png" alt="控制中心菜单栏浮窗" width="360" />

### 应用与窗口切换面板
固定常用应用、拖拽排序、数字键直达，多窗口支持悬停实时缩略图预览与关闭单窗口：

![应用与窗口切换面板](docs/screenshots/window-switcher.png)

### 手势设置（轨迹录制与分应用规则）
左侧边栏统一管理各功能模块，内置动态手势预览与轨迹录制画板：

![手势设置](docs/screenshots/settings-gestures.png)

### 鼠标与滚轮设置（独立滚轮与罗技 HID++ 接管）
支持外接鼠标独立滚轮反转、调速，以及中键/侧键/罗技模式键自定义：

![鼠标与滚轮设置](docs/screenshots/settings-mouse.png)

### 蓝牙解锁设置（靠近自动唤醒与解锁）
支持绑定手机/手表等 BLE 设备、配置 RSSI 锁屏/解锁阈值、无信号超时与钥匙串登录密码：

![蓝牙解锁设置](docs/screenshots/settings-ble.png)

---

## 安装

1. 前往 [GitHub Releases](https://github.com/sgaxun/tack/releases) 下载最新版本的 `tack-<version>-arm64.dmg`。
2. 打开 `.dmg` 镜像，将 **Tack** 拖入 **应用程序（Applications）** 文件夹。
3. 直接启动应用：安装包已使用 **Developer ID** 证书签名并通过 **Apple 公证（Notarized）**，可无 Gatekeeper 警告直接打开。
4. 点击菜单栏图钉图标打开控制中心浮窗，或进入 **设置…** 配置蓝牙解锁、手势与鼠标按键。

### 系统要求
- **macOS 14.0（Sonoma）及以上**
- **Apple Silicon（arm64）**（Intel 机型需自行通过 `mygo build -platform darwin/amd64` 编译）

---

## 权限说明

Tack 按功能按需申请系统权限，不启用对应功能则无需授予：

| 权限 | 触发场景与用途 | 是否必需 |
| --- | --- | --- |
| **辅助功能（Accessibility）** | 用于全局鼠标手势识别、按键自定义、滚轮反转/调速、窗口切换控制，以及蓝牙解锁时模拟输入登录密码。**仅使用输入法锁定时无需此权限。** | 使用手势/鼠标/窗口切换/蓝牙解锁时必需 |
| **蓝牙（Bluetooth）** | 用于扫描附近 BLE 设备并监测绑定设备的信号强度（RSSI），实现离开自动锁屏与靠近自动解锁。 | 仅使用蓝牙解锁时需要 |
| **输入监控（Input Monitoring）** | 用于通过罗技 HID++ 2.0 协议监听并接管罗技鼠标的**模式切换键**。 | 仅使用罗技模式切换键自定义时需要 |
| **屏幕录制（Screen Recording）** | 用于在应用与窗口切换面板中，悬停多窗口卡片时通过 ScreenCaptureKit 渲染窗口实时缩略图预览。 | 可选（未授权时仍可正常切换应用与窗口） |

---

## 开发与构建

构建环境仅需 **Go 1.27+**（MyGo 会自动处理 Swift 原生模块编译与打包，无需额外配置 Xcode 工程或 Node/Bun）。

### 常用开发命令

```sh
go tool mygo dev      # 启动热重载开发模式
go test ./...         # 运行单元测试
go build ./...        # 编译全部 Go 包与辅助工具
go tool mygo build    # 打包 Tack.app 与 dmg 至 build/darwin-arm64/
```

### 辅助调试工具

```sh
go run ./cmd/icon                               # 重新生成应用图标与菜单栏图标
go run ./cmd/tisctl                             # 列出当前所有输入法并标记当前激活项
go run ./cmd/tisctl com.apple.keylayout.ABC     # 切换到指定输入法（用于调试）
```

运行时环境变量：`TACK_CONFIG` 可指定自定义配置文件路径；`TACK_DEBUG=1` 可开启轮询调试日志。

### 发布与签名构建

```sh
./scripts/release.sh --check   # 检查本机签名证书与公证凭据是否完备
./scripts/release.sh           # 执行构建 → Developer ID 签名 → 公证 → 装订 → 校验
```

### 目录结构

```text
main.go                         应用入口、菜单栏控制、TIS 轮询、更新检查与事件分发
settings.go                     MyGo 原生设置窗口（输入法/手势/鼠标/窗口切换/蓝牙/通用）
internal/tis/                   Carbon TIS API 的 purego 封装
internal/gesture/               8 方向手势识别器、规则匹配与类型定义
internal/ble/                   蓝牙自动锁屏/解锁配置与阈值校验
internal/updater/               GitHub Releases 在线更新检查与安装校验
modules/gesture/                MyGo Swift 原生模块（CGEventTap、HUD、HID++、窗口切换、BLEUnlock、ControlCenter）
cmd/icon/                       图标生成工具
cmd/tisctl/                     输入法列表与切换调试 CLI
resources/                      应用图标与菜单栏图标资源
scripts/                        签名、公证与发布脚本
docs/screenshots/               README 展示截图
```

配置文件默认保存于 `~/Library/Application Support/Tack/config.json`，采用原子写入（先写临时文件再重命名），避免异常退出导致配置损坏；蓝牙解锁密码仅加密保存于 macOS 系统钥匙串中。

---

## 致谢

- 蓝牙靠近锁屏与解锁设计参考了 [BLEUnlock](https://github.com/ts1/BLEUnlock)。
- 输入法锁定思路受 [InputLock](https://www.inputlock.app/) 启发。
- 退避策略与焦点切换分析参考了 [InputSourcePro](https://github.com/runjuu/inputsourcepro) 的实现思路。

## 开源协议

[MIT](LICENSE) © 2026 Gong Xun Hu
