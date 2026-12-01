# Tack — 用 Go + MyGo 做的输入法锁定小工具

一个 macOS 菜单栏 App：选定一个输入法后**钉住**它，切换到任何 App 都自动切回来，
不再被每个 App 各自记住的输入法打乱。

参照 [InputLock](https://www.inputlock.app/)（$4.99 一次性买断）做的免费实现，
全部是 Go 代码，菜单栏里只有一个图标，没有文字、没有窗口、没有 Dock 图标。

## 名字和图标

**Tack** 就是英文的「图钉」：把输入法钉在一个地方，别让人动。选它有三个原因：

- 一眼能画出图形（图钉），图形在 18pt 的菜单栏里还认得出；
- 短，一个音节，和菜单里的中文不冲突；
- 动词 tack 本身就有「（用图钉）固定」的意思。

最早叫 `IMLock`，是 IME + Lock 的缩写——直白但很糙：缩写念不出声，
而且「IM」在大多数人脑子里是「即时通讯」，不查代码根本猜不到这是输入法工具。

图标就是那枚图钉：App 图标是靛紫渐变圆角方块上的白色图钉；
菜单栏图标是同一枚图钉的黑色剪影（template image），macOS 会按菜单栏明暗自动反色。
两者由同一个 `cmd/icon` 生成器画出来，所以永远是同一个形状：

```sh
go run ./cmd/icon    # 重新生成 resources/icon.png 与 resources/tray.png
```

## 功能

- **只有图标**：菜单栏里不显示任何文字，鼠标悬停才出现提示（当前/锁定的输入法）。
- **锁定输入法**：勾选后每 120ms 检查一次，不是锁定的那个就切回去。
- **菜单里换输入法**：菜单直接列出所有可选的键盘布局与输入法，点一下即切换并设为锁定目标。
- **开机自动启动**：菜单里勾选，走系统登录项。
- **不写系统偏好**：不改 `com.apple.HIToolbox` 之类的全局设置，退出即恢复原生行为。
- **极轻**：无窗口、无 webview、无 cgo；空闲 CPU ≈0.1%，实际内存 ≈22MB（`phys_footprint`）。

菜单长这样：

```
当前：微信输入法
────────────
✓ 锁定输入法
────────────
锁定到
  ✓ 微信输入法
    ABC
    豆包输入法
────────────
  开机自动启动
  关于 Tack
  退出
```

## 原理

macOS 会**按 App 记住输入法**，所以「锁定」不能只设置一次，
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
- `kTISProperty…` 是「存放 CFStringRef 的全局变量」，必须 `dlsym` 读出指针本身
  （现造一个 CFString 去查部分属性会返回 NULL），`internal/tis` 里处理了这点。
- TIS 属于主线程：后台 goroutine 里检测到不一致后，用 `mygo.RunOnMain` 回主线程再切，
  否则会 SIGABRT。轮询本身也在主线程读，避免读到旧的上下文。
- 顽固的 App 会在切完后立刻把自己的输入法写回去，所以「切完没生效」时按 600ms → 1.2s →
  2.4s → 4.8s 退避重试，而不是每个 tick 硬刚。

## 实测

用一个小探针 App（每 250ms 打印自己看到的输入法）在本机（macOS 27.2.1，Apple Silicon）验证：

| 场景 | 结果 |
| --- | --- |
| 锁定 ABC，前台 App 为微信输入法 | <200ms 切成 ABC 并保持 |
| 锁定微信输入法，前台 App 为 ABC | 切成微信输入法并保持 |
| 外部（命令行）强行切走 | 被切回锁定值 |
| 关闭锁定后强行切换 | 不干预 |
| 空闲 CPU / 内存 | ≈0.1% / ≈22MB（phys_footprint） |

## 已知限制

- **锁定期间快捷键切输入法会被立刻切回**——这是「锁」的本意。想切语言请先在菜单里换锁定目标，
  或先取消勾选「锁定输入法」。
- 极少数会**强制**自己输入法的 App 可能在我们切换后又写回去，表现为偶尔闪一下；
  退避机制会把重试间隔拉长到 4.8s，不会高频抖动。
- 锁的是「当前输入法」，不区分 App；没有做 InputSourcePro 那种「按 App / 按网站」的规则。
- macOS 的「安全键盘输入」（secure event input，如密码框）期间系统会拦输入法切换，属于系统行为。

## 开发与构建

需要 Go 1.27+（MyGo 0.10 的要求），不需要 Bun，也不需要 Xcode。

```sh
go tool mygo dev     # 开发，改 .go 自动重启
go test ./...        # 单元测试（图标、配置读写）
go tool mygo build   # 打包，产物在 build/darwin-arm64/
```

产物：

- `build/darwin-arm64/Tack.app`（约 6.6MB，ad-hoc 签名，可直接双击运行）
- `build/darwin-arm64/tack-0.1.0-arm64.dmg`

当前没有 Developer ID 证书，所以是 ad-hoc 签名：本机运行没问题，发给别人会被 Gatekeeper 拦，
需要 `xattr -dr com.apple.quarantine Tack.app`，或者自己签名 / 公证。

## 签名与分发

想直接把 App 发给别人装，签名程度决定对方要费多大劲：

| 方式 | 别人安装时 |
| --- | --- |
| ad-hoc 签名（当前默认） | Gatekeeper 拦截，要右键 →「打开」，或 `xattr -dr com.apple.quarantine Tack.app` |
| **Developer ID + 公证**（推荐） | 双击打开、拖进「应用程序」，没有任何警告 |
| App Store | 要开沙盒、建 App Store Connect 记录、过审核；这个工具没必要 |

0.1.0 的 `Tack.app` 和 `tack-0.1.0-arm64.dmg` 已经用 Developer ID 签名、公证并 staple：
`spctl` 判为 `source=Notarized Developer ID`，对方下载后双击即可安装，没有警告。

`mygo build` 在用真实身份签名时会自动加 `--options runtime`（hardened runtime）和 `--timestamp`，
已实测这种签名下 App 仍能正常切换输入法（purego 调 Carbon 不受影响）。

公证需要两样东西：一张 **Developer ID Application** 证书，和一份 notarytool 凭据。

```sh
./scripts/release.sh --check   # 检查缺什么，并打印补齐步骤
./scripts/release.sh           # 构建 → 签名 → 公证 → staple → 验证
```

默认用本机账户里的团队 `578A2MW824`；换团队或证书名：

```sh
IDENTITY="Developer ID Application: 你的名字 (TEAMID)" \
NOTARY_PROFILE=你的凭据名 ./scripts/release.sh
```

一次性准备（CSR 和导入都由脚本代劳）：

```sh
./scripts/signing-setup.sh csr          # 生成私钥 + CSR，打印要上传的文件
# 到 developer.apple.com 上传 CSR，下载 .cer
./scripts/signing-setup.sh import ~/Downloads/developerID_application.cer
xcrun notarytool store-credentials tack-notary \
  --apple-id <AppleID> --team-id 578A2MW824 --password <App 专用密码>
```

`signing-setup.sh status` 随时显示钥匙串里有没有 Developer ID 身份。


## 代码结构

```
main.go                 应用状态、菜单、轮询与退避
internal/tis/tis.go     Carbon TIS 的 purego 封装：列出 / 读取 / 切换输入法
cmd/icon/main.go        画 App 图标和菜单栏图标
main_test.go            图标、配置的测试
mygo.json               名称、标识、版本、LSUIElement
```

配置写在 `~/Library/Application Support/Tack/config.json`：

```json
{ "locked": true, "lockedID": "com.tencent.inputmethod.wetype.pinyin" }
```

（旧版 IMLock 的配置会自动沿用。）`TACK_CONFIG` 可以指向别的文件；`TACK_DEBUG=1` 会打印每个
tick 的当前输入法。

## License

MIT
