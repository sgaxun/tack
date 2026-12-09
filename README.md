# Tack

**Pin one input method. Navigate with mouse gestures & window switcher. Everywhere on macOS.**

一款轻量级 macOS 菜单栏工具：锁定常用输入法、提供全局右键/滚轮手势、接管外接鼠标按键与独立滚轮方向/速度，并内置高效的应用与窗口切换面板。

基于 Go 与 Swift（[MyGo](https://mygo.run) `v1.0.0-beta.9`）构建 —— 无 cgo、无 WebView、无 Electron，菜单栏仅保留一枚图钉图标。

[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![macOS 14+](https://img.shields.io/badge/macOS-14%2B-black.svg)](#系统要求)
[![Apple Silicon](https://img.shields.io/badge/Apple%20Silicon-arm64-orange.svg)](#系统要求)

---

| | |
| --- | --- |
| <img src="resources/icon.png" alt="Tack icon" width="72" /> | **Tack** 意为“图钉”—— 把输入法稳稳钉在原地，同时让鼠标手势与窗口切换顺手直达。 |

---

## 核心特性

### 1. 输入法锁定
- **零侵入锁定**：通过 `purego` 直接调用 Carbon TIS API（`TISCreateInputSourceList` / `TISGetInputSourceProperty` / `TISSelectInputSource`）在主线程轮询与恢复，**不修改 `com.apple.HIToolbox` 等系统偏好**，退出或卸载后系统恢复原样。
- **智能退避机制**：面对少数会在切换后立即抢回自身输入法的应用，自动触发指数退避（300 ms 起步，最高 4.8 s），避免高频对抗。
- **菜单栏快速控制**：支持一键暂停/恢复锁定、直接切换目标输入法、自动同步新安装的输入法列表；暂停时菜单栏图标显示为带斜线的图钉。

### 2. 全局右键与滚轮手势
- **8 方向轨迹 + 滚轮组合**：支持绘制 1–4 段的 8 方向轨迹（`↑ ↓ ← → ↖ ↗ ↙ ↘`），以及按住右键滚动滚轮（`⇅↑` / `⇅↓`）；未达到拖拽阈值时，系统原生右键菜单不受任何影响。
- **透明轨迹与屏幕底部 HUD**：支持跨显示器与全屏应用实时绘制半透明手势轨迹，并在屏幕底部展示动作预览 HUD；设置页内附带动态方向预览与轨迹录制画板。
- **随时取消**：手势过程中按 `Esc` 或停顿超时即可取消，避免误触发。
- **丰富的动作类型**：
  - **键盘快捷键**：内置快捷键录制器自定义任意组合键。
  - **原生系统动作**：支持退出当前应用（绕过“按住 ⌘Q 退出”确认）、隐藏应用、隐藏其他应用、最小化窗口、最大化/填充屏幕、切换全屏、切换到上一个应用、调度中心（Mission Control）、锁定屏幕、桌面左/右切换、媒体播放/暂停、静音等。
  - **打开应用 / 网址 / 命令**：启动指定 App、打开 URL 或执行 Shell 命令。
- **分应用规则与黑名单**：支持针对特定应用覆盖全局手势，或在菜单栏与设置页中一键禁用指定应用的手势，并支持配置 JSON 导入/导出。

### 3. 鼠标按键自定义与罗技 HID++ 2.0 接管
- **通用鼠标按键映射**：支持自定义滚轮中键、前侧键、后侧键，均可绑定为快捷键、系统动作或应用/命令。
- **罗技 HID++ 2.0 接管**：自动识别并接管支持的罗技鼠标（如 MX Anywhere 3S 等）顶部的**模式切换键**，将其同样纳入自定义动作体系，无需安装庞大的官方驱动套件。

### 4. 独立鼠标滚轮反转与调速
- **鼠板分离**：仅对外接鼠标滚轮生效，**完全不影响触控板的“自然滚动”方向与手势**。
- **多档滚轮速度**：提供 `0.5×`、`1.0×`、`1.5×`、`2.0×`、`3.0×` 滚轮倍率调节，适配不同外接鼠标手感。

### 5. 应用与窗口切换面板
- **高效平铺切换**：展示置顶固定应用与当前运行中应用，支持直接点击切换。
- **固定置顶与排序**：右键点击应用卡片即可固定/取消固定，并支持拖拽排序；未运行的固定应用点击即可快速启动。
- **键盘直达与快捷退出**：置顶应用自动分配 `1–9` 数字快捷键直达，`Esc` 关闭面板，悬停卡片提供一键退出应用按钮。
- **多窗口悬停缩略图预览**：当同一应用存在多个窗口时，卡片显示窗口数量角标，鼠标悬停可展开各窗口的实时缩略图并点击直达目标窗口。

### 6. 在线自动更新
- 内置基于 **GitHub Releases** 的在线检查与自动更新机制，下载更新包后自动校验开发者签名与 Apple 公证状态，安全可靠。

---

## 界面预览

### 应用与窗口切换面板
![应用与窗口切换面板](docs/screenshots/window-switcher.png)

### 手势设置（轨迹录制与分应用规则）
![手势设置](docs/screenshots/settings-gestures.png)

### 鼠标与滚轮设置（独立滚轮与罗技 HID++ 接管）
![鼠标与滚轮设置](docs/screenshots/settings-mouse.png)

---

## 安装

1. 前往 [GitHub Releases](https://github.com/sgaxun/tack/releases) 下载最新版本的 `tack-<version>-arm64.dmg`。
2. 打开 `.dmg` 镜像，将 **Tack** 拖入 **应用程序（Applications）** 文件夹。
3. 直接启动应用：安装包已使用 **Developer ID** 证书签名并通过 **Apple 公证（Notarized）**，可无 Gatekeeper 警告直接打开。
4. 点击菜单栏图钉图标，即可勾选 **锁定输入法** 或进入 **手势设置…**。

### 系统要求
- **macOS 14.0（Sonoma）及以上**
- **Apple Silicon（arm64）**（Intel 机型需自行通过 `mygo build -platform darwin/amd64` 编译）

---

## 权限说明

Tack 按功能按需申请系统权限，不启用对应功能则无需授予：

| 权限 | 触发场景与用途 | 是否必需 |
| --- | --- | --- |
| **辅助功能（Accessibility）** | 用于全局鼠标手势识别、按键自定义、滚轮反转/调速，以及向系统或应用发送快捷键与系统动作。**仅使用输入法锁定时无需此权限。** | 使用手势/鼠标/窗口切换时必需 |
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
main.go                         应用入口、菜单栏状态、TIS 轮询与事件分发
settings.go                     MyGo 原生设置窗口
internal/tis/                   Carbon TIS API 的 purego 封装
internal/gesture/               8 方向手势识别器、规则匹配与类型定义
modules/gesture/                MyGo Swift 原生模块（CGEventTap、HUD、HID++、窗口切换面板）
cmd/icon/                       图标生成工具
cmd/tisctl/                     输入法列表与切换调试 CLI
resources/                      应用图标与菜单栏图标资源
scripts/                        签名、公证与发布脚本
docs/screenshots/               README 展示截图
```

配置文件默认保存于 `~/Library/Application Support/Tack/config.json`，采用原子写入（先写临时文件再重命名），避免异常退出导致配置损坏。

---

## 致谢

- 输入法锁定思路受 [InputLock](https://www.inputlock.app/) 启发。
- 退避策略与焦点切换分析参考了 [InputSourcePro](https://github.com/runjuu/inputsourcepro) 的实现思路。

## 开源协议

[MIT](LICENSE) © 2026 Gong Xun Hu
