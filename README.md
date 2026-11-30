# IMLock — 用 Go + MyGo 复刻 InputLock

一个 macOS 菜单栏小工具：**锁定输入法**。选定一个输入法后，切换到任何 App 都会自动切回来，
不再被每个 App 各自记住的输入法打乱。

参照 [InputLock](https://www.inputlock.app/)（$4.99 一次性买断）做的免费实现，
整个 App 只有 Go 代码，界面就是菜单栏里的那个图标和它的菜单，没有独立窗口。

菜单栏图标是一个锁的轮廓（模板 PNG，浅色/深色菜单栏自动反色），旁边显示当前输入法，例如「微信」；
锁定时显示「锁 微信」。

## 功能

- **菜单栏常驻**：`LSUIElement`，没有 Dock 图标，也没有窗口。
- **锁定输入法**：勾选「锁定输入法」后，每 120ms 检查一次当前输入法，不是锁定的那个就切回去。
- **菜单里换输入法**：菜单直接列出所有可选的键盘布局与输入法（ABC、微信输入法、豆包输入法……），
  点一下即切换并设为锁定目标。
- **菜单栏显示状态**：图标旁显示当前输入法（如「微信」），锁定时显示「锁 微信」，鼠标悬停看完整状态。
- **开机自动启动**：菜单里勾选即可，走系统的登录项。
- **不写系统偏好**：不改 `com.apple.HIToolbox` 之类的全局设置，退出 App 即恢复系统原生行为，
  不会留下「卸载后输入法坏了」的坑。
- **极轻**：无窗口、无 webview、无 cgo，空闲 CPU ≈0.1%，实际内存 ≈22MB（`phys_footprint`）。

## 原理

macOS 会**按 App 记住输入法**（Ventura 之后更明显）。所以「锁定」不能只靠设置一次，
必须在每次前台 App 变化后把当前输入法拉回来。

```
每 120ms:
    current = TISCopyCurrentKeyboardInputSource()
    if 锁定 && current != 锁定目标:
        TISSelectInputSource(目标)
```

- 用 [`purego`](https://github.com/ebitengine/purego) 直接 `dlopen` Carbon 框架，调用
  `TISCreateInputSourceList` / `TISGetInputSourceProperty` / `TISSelectInputSource`，
  所以 **不需要 cgo，也不需要辅助功能（Accessibility）权限**。
- `kTISProperty…` 这些符号是「存放 CFStringRef 的全局变量」，必须 `dlsym` 读出指针本身
  （用字符串现造一个 CFString 去查部分属性会返回 NULL），`internal/tis` 里处理了这点。
- 轮询放在后台 goroutine，TIS 调用统一 `mygo.RunOnMain` 回主线程（Carbon 的 TIS 属于主线程，
  从别的线程调用会 SIGABRT）。
- 顽固的 App 会在我们切完后立刻把自己的输入法写回去，所以「切完没生效」时按 600ms → 1.2s →
  2.4s → 4.8s 退避重试，而不是每个 tick 硬刚。

## 性能与实测

在本机（macOS 27.2.1，Apple Silicon）用一个小探针 App（每 250ms 打印自己看到的输入法）验证：

| 场景 | 结果 |
| --- | --- |
| 锁定 ABC，前台 App 为「微信输入法」 | 约 1 个 tick（<200ms）切成 ABC 并保持 |
| 锁定微信输入法，前台 App 为 ABC | 切成微信输入法并保持 |
| 外部（命令行）强行切成别的输入法 | 被切回锁定值 |
| 关闭锁定后强行切换 | 保持不动，App 不干预 |
| 空闲 CPU / 内存 | ≈0.1% / ≈22MB（phys_footprint） |

## 与 InputLock 的对比

| | InputLock | IMLock |
| --- | --- | --- |
| 价格 | $4.99 / $9.99（3 台） | 免费，MIT |
| 实现 | Swift + SwiftUI，AX + CGEvent | Go + MyGo，purego 调 Carbon |
| 形态 | 菜单栏 + 设置窗口 | 只有菜单栏菜单（按你的要求） |
| 换输入法 | 菜单栏面板 | 菜单里单选 |
| 开机启动 | ✅ | ✅ |
| 按 App 规则 | ❌（它是全局锁） | ❌（同样是全局锁） |

## 已知限制

- **锁定期间快捷键切输入法会被立刻切回**——这是「锁」的本意。想切语言请先在菜单里换锁定目标，
  或先取消勾选「锁定输入法」。
- 极少数会**强制**自己输入法的 App（例如某些 Electron 应用、带独立输入上下文的窗口）
  可能在我们切换后又写回去，表现为偶尔闪一下；退避机制会把重试间隔拉长到 4.8s，
  不会变成高频抖动。
- 锁的是「当前输入法」，不区分 App；没有做 InputSourcePro 那种「按 App / 按网站」的规则。
- macOS 的「安全键盘输入」（secure event input，如密码框）期间系统会拦输入法切换，属于系统行为。

## 开发与构建

需要 Go 1.27+（MyGo 0.10 的要求），不需要 Bun、不需要 Xcode。

```sh
go tool mygo dev     # 开发，改 .go 自动重启
go test ./...        # 单元测试（图标、配置读写、短名）
go tool mygo build   # 打包，产物在 build/darwin-arm64/
```

产物：

- `build/darwin-arm64/IMLock.app`（6.6MB，ad-hoc 签名，可直接双击运行）
- `build/darwin-arm64/imlock-0.1.0-arm64.dmg`（2.1MB）

当前没有 Developer ID 证书，所以是 ad-hoc 签名：本机运行没问题，发给别人会被 Gatekeeper 拦，
需要 `xattr -dr com.apple.quarantine IMLock.app` 或自己签名 / 公证。

## 代码结构

```
main.go                 应用状态、菜单、轮询与退避、托盘图标绘制
internal/tis/tis.go     Carbon TIS 的 purego 封装：列出 / 读取 / 切换输入法
main_test.go            图标、配置、短名的测试
mygo.json               名称、标识、版本、LSUIElement
```

配置写在 `~/Library/Application Support/IMLock/config.json`：

```json
{ "locked": true, "lockedID": "com.tencent.inputmethod.wetype.pinyin" }
```

`IMLOCK_CONFIG` 环境变量可以指向别的文件；`IMLOCK_DEBUG=1` 会打印每个 tick 的当前输入法。

## License

MIT
