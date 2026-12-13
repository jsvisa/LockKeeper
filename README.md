<div align="center">

<img src="docs/icon.png" width="160" alt="LockKeeper icon">

# LockKeeper

**A native macOS menubar app that schedules *when your Mac locks* — by time of day and power source — with a built-in keep-awake toggle.**

[![macOS 13+](https://img.shields.io/badge/macOS-13%2B-black)](#) [![Swift](https://img.shields.io/badge/Swift-single%20file-orange)](#) [![tests](https://github.com/jsvisa/LockKeeper/actions/workflows/test.yml/badge.svg)](https://github.com/jsvisa/LockKeeper/actions/workflows/test.yml) [![License: MIT](https://img.shields.io/badge/License-MIT-blue)](LICENSE)

[中文说明](#中文说明) · [Screenshots](#screenshots) · [Why not KeepingYouAwake?](#why-not-keepingyouawake) · [Install via Homebrew](#install-via-homebrew) · [First launch & signing](#first-launch--signing)

</div>

---

## Screenshots

| 中文 | English |
|---|---|
| ![settings zh](docs/screenshots/settings-zh.png) | ![settings en](docs/screenshots/settings-en.png) |

## Why not KeepingYouAwake?

[KeepingYouAwake](https://github.com/newmarcel/KeepingYouAwake) (and Caffeine, and plain `caffeinate`) solve a **different problem**: they create an `IOPMAssertion` that prevents your Mac from going to *sleep*. That's all they do.

But the lock screen is **not** caused by sleep. On stock macOS the chain that actually locks your screen is:

```text
idle → screen saver starts → "Require password" policy (immediate) → locked
```

Sleep-prevention assertions never touch the screen saver — with one big caveat: **on macOS 27+**, assertions that prevent *display* sleep (`caffeinate -d`, KeepingYouAwake) suppress the screen saver too, so a running KYA ends with a screen that never locks. That's why LockKeeper's keep-awake holds only the **system**-sleep assertion (`caffeinate -i`): background work and the network keep running, and the display still sleeps and locks on schedule. LockKeeper schedules the **lock itself** — the screen saver idle timer — and layers the keep-awake function on top, so one menubar app does both:

| | KeepingYouAwake | LockKeeper |
|---|---|---|
| Prevent system / display sleep | ✓ | ✓ built-in toggle |
| Schedule when the screen **locks** by time of day | ✗ | ✓ |
| Different idle time on battery vs. power | ✗ | ✓ |
| Pause auto-lock entirely | ✗ | ✓ |
| Native, single-file, no update framework | ✓ | ✓ (~600 lines of Swift) |

Typical rules people use LockKeeper for:

- **On power during the day**: lock after 20 minutes of inactivity
- **On battery during the day**: lock after 5 minutes (save power, stay safe)
- **At night**: lock after 10 minutes
- **Pause**: never auto-lock (manual `⌃⌘Q` still works)

KeepingYouAwake is great software — LockKeeper simply covers the part it doesn't: *the lock schedule*.

## Features

- ☕ **Menubar app** (LSUIElement) — a cup-and-padlock icon that fills when keep-awake is on
- ⏱ **Idle-lock schedule**: separate idle timeouts for day-on-power / day-on-battery / night
- 🔋 **Power-aware**: reads the power source every 30 s; switching to battery re-locks within a minute
- 🌙 **Bilingual**: English and 简体中文, follows the system language
- 🚀 **Keep awake**: system stays awake (background work + network keep running) while the screen still locks on schedule — backed by `caffeinate -i -w <pid>`, crash-safe, no orphan processes
- 🪫 **Low-battery guard**: keep-awake pauses automatically while on battery at or below a threshold (default 10%, adjustable 5–50%) and resumes once plugged in or charged above it
- 💻 **Start at Login**: one toggle — installs a per-user launchd agent (login start + crash auto-restart)
- 🪶 **Featherweight**: one Swift file, no Sparkle, no dependencies, no admin rights, ~20 MB idle

## Install via Homebrew

```sh
brew install --cask jsvisa/tap/lockkeeper
```

The cask downloads a checksum-verified prebuilt zip (mirrored in [jsvisa/homebrew-tap](https://github.com/jsvisa/homebrew-tap/tree/main/dist)). Homebrew quarantines what it downloads (there is no `--no-quarantine` opt-out any more), so the first launch needs a one-time approval — see [First launch & signing](#first-launch--signing).

To skip that prompt, use the installer script instead: curl + unzip set no quarantine attribute, and it verifies the code seal before installing to `/Applications`:

```sh
curl -fsSL https://raw.githubusercontent.com/jsvisa/LockKeeper/main/scripts/install-release.sh | bash
```

## First launch & signing

Release builds are **ad-hoc signed** — there is no Apple Developer ID behind them, so they are not notarized. What that means on first launch:

| How you got the app | First launch |
|---|---|
| `install-release.sh` (curl + unzip) | Opens directly (no quarantine attribute, no Gatekeeper check) |
| `brew install --cask` or a zip downloaded in a browser, macOS 15 Sequoia or later | Blocked once. Open **System Settings → Privacy & Security**, scroll down, click **Open Anyway**, confirm with your password. (Right-click → Open no longer bypasses Gatekeeper on Sequoia.) |
| `brew install --cask` or a browser download, macOS 13–14 | Right-click (Control-click) the app → **Open** → **Open** |
| Any of the above, from Terminal | `xattr -d com.apple.quarantine /Applications/LockKeeper.app` |

> ⚠️ **Move the app to `/Applications` before the first launch.** A quarantined app started from Downloads runs from a randomized read-only path (App Translocation). If you enable **Start at Login** from there, the launchd agent records that temporary path, and it disappears after a restart — then the agent fails to start. Launch from `/Applications` (or `~/Applications`) first, then turn on Start at Login.

### Why ad-hoc?

Gatekeeper only opens a downloaded app without a prompt when it is signed with a **Developer ID** certificate *and* notarized by Apple, which requires the paid Apple Developer Program. Until then the project ships ad-hoc builds. If a Developer ID certificate is ever added, the release steps are:

```sh
# 1. sign with the hardened runtime and a secure timestamp
codesign --force --options runtime --timestamp \
  --sign "Developer ID Application: <Name> (<TEAMID>)" dist/LockKeeper.app
# 2. package (-X keeps AppleDouble ._* files out of the zip) and notarize
(cd dist && zip -qrX LockKeeper.zip LockKeeper.app)
xcrun notarytool submit dist/LockKeeper.zip --keychain-profile <profile> --wait
# 3. staple the ticket to the app, then re-zip it for distribution
xcrun stapler staple dist/LockKeeper.app
```

### Packaging a release

`./scripts/build.sh --zip` builds, ad-hoc signs and writes `dist/LockKeeper-<version>.zip`, then unzips it into a temp dir and requires `codesign -v` to pass before printing the SHA-256. The zip is made with `zip -X`: recent macOS stamps every new file with a protected `com.apple.provenance` attribute, and without `-X` both `zip` and `ditto -c -k` store it as AppleDouble `._*` entries, which a plain `unzip` turns into stray files inside the bundle — breaking the code seal so Gatekeeper reports the app as "damaged".

## Build & install

Requires macOS 13+ and Xcode command line tools (`xcode-select --install`).

```sh
git clone https://github.com/jsvisa/LockKeeper.git
cd LockKeeper
./scripts/build.sh --install
```

That runs `swift build -c release`, ad-hoc signs, installs to `~/Applications`, and launches the app. The icon is reproducible from source (`swift scripts/make_icon.swift`).

### Run tests

```sh
swift test
```

Unit tests cover the scheduling matrix (day/night boundaries, wrapped windows, power-source branches, disabled state), the keep-awake pause decisions (screens/offline, low battery) and `pmset -g batt` parsing, and run in CI on every push.

### Run at login

Enable **Start at Login** in the settings window — LockKeeper installs a per-user launchd agent in `~/Library/LaunchAgents/local.lockkeeper.plist`, which starts it at login *and* auto-restarts it after a crash (a normal quit stays quit; a second copy you launch manually just activates the running one). To manage it by hand instead:

```sh
cp scripts/local.lockkeeper.plist ~/Library/LaunchAgents/   # edit the REPLACE_ME path first
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/local.lockkeeper.plist
```

## How it works

Every 30 seconds the app computes the desired screen-saver idle timeout from the current time window and power source, and writes it with
`defaults -currentHost write com.apple.screensaver idleTime` — only when the value actually changes. The settings live in the `com.lockkeeper` defaults domain.

> ⚠️ macOS note: on recent macOS releases `pmset` moved from `/usr/sbin` to `/usr/bin`; LockKeeper resolves the binary at startup, so both layouts work.

## 中文说明

**LockKeeper** 是一个原生 macOS 菜单栏小工具：**按时间段和电源状态调度「何时锁屏」**，并内置 KYA 式「保持唤醒」开关。

为什么不用 KeepingYouAwake？KYA / Caffeine / `caffeinate` 靠 IOPMAssertion 阻止睡眠，而锁屏的真正触发链路是「闲置 → screensaver 启动 → 立即要求密码」。注意：**macOS 27 起，阻止 display sleep 的 assertion（`caffeinate -d`、KYA）会把 screensaver 一起拦掉**，开着 KYA 屏幕就不再自动锁定——所以 LockKeeper 的「保持唤醒」只持系统睡眠 assertion（`caffeinate -i`）：后台与网络继续跑，屏幕照常按调度锁定。LockKeeper 直接调度 screensaver 的闲置计时器：

| 场景 | 闲置多久锁屏 |
|---|---|
| 白天（可自定义时段）· 接电源 | 20 分钟（默认值，可改） |
| 白天 · 电池 | 5 分钟 |
| 夜间 | 10 分钟 |
| 关闭调度 | 不自动锁屏 |

构建与安装（需要 macOS 13+ 和 Xcode 命令行工具）：

```sh
brew install --cask jsvisa/tap/lockkeeper
```

Homebrew 会给下载的 cask 打 quarantine 属性（已不再有 `--no-quarantine` 选项），所以首次启动需要按下面的「签名说明」确认一次。想跳过这一步，可以用安装脚本一行安装（curl + unzip 不打 quarantine，脚本还会先校验签名完整性再安装）：

```sh
curl -fsSL https://raw.githubusercontent.com/jsvisa/LockKeeper/main/scripts/install-release.sh | bash
```

**签名说明**：发布包是 ad-hoc 签名（没有 Apple Developer ID，未经 notarization）。用 `brew install --cask` 安装、或用浏览器下载 zip 再解压，首次启动会被拦截：

- macOS 15 Sequoia 及以后：打开「系统设置 → 隐私与安全性」，在下方点「仍要打开」，输入密码确认（Sequoia 起右键 → 打开已不能绕过 Gatekeeper）；
- macOS 13–14：右键（Control-点按）app → 打开 → 打开；
- 或者在终端执行 `xattr -d com.apple.quarantine /Applications/LockKeeper.app`。

⚠️ 首次启动前先把 app 移到 `/Applications`：从「下载」目录直接打开的带 quarantine 的 app 会被 App Translocation 放到随机的只读路径运行，此时开启「登录时启动」，launchd agent 记下的是这个临时路径，重启后就失效了。

或从源码构建：

```sh
git clone https://github.com/jsvisa/LockKeeper.git
cd LockKeeper && ./scripts/build.sh --install
```

设置里的「登录时启动」开关会安装 launchd agent：开机自启动、崩溃自动重启，正常退出不重启。单测：`swift test`。

低电量保护：只用电池且电量 ≤ 阈值（默认 10%，可在设置里调到 5–50%）时自动暂停「保持唤醒」，接通电源或电量回升后自动恢复。

手动锁屏 `Ctrl+Cmd+Q` 任何时候都可用；设置改动立即生效。界面中文 / English 跟随系统语言。

## License

[MIT](LICENSE)
