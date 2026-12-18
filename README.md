<div align="center">

<img src="docs/icon.png" width="160" alt="LockKeeper icon">

# LockKeeper

**A native macOS menubar app that schedules *when your Mac locks* — by time of day and power source — with a built-in keep-awake toggle.**

[![macOS 13+](https://img.shields.io/badge/macOS-13%2B-black)](#) [![Swift](https://img.shields.io/badge/Swift-native-orange)](#) [![tests](https://github.com/jsvisa/LockKeeper/actions/workflows/test.yml/badge.svg)](https://github.com/jsvisa/LockKeeper/actions/workflows/test.yml) [![License: MIT](https://img.shields.io/badge/License-MIT-blue)](LICENSE)

[中文说明](#中文说明) · [Screenshots](#screenshots) · [Why not KeepingYouAwake?](#why-not-keepingyouawake) · [Install via Homebrew](#install-via-homebrew) · [First launch & signing](#first-launch--signing)

</div>

---

## Screenshots

| Popover (click the menu bar icon) | Settings |
|---|---|
| ![popover en](docs/screenshots/popover-en.png) | ![settings en](docs/screenshots/settings-en.png) |
| ![popover zh](docs/screenshots/popover-zh.png) | ![settings zh](docs/screenshots/settings-zh.png) |

| Temporary override active (amber pill, display-sleep override note, paused badge) |
|---|
| ![popover override en dark](docs/screenshots/popover-override-en.png) |

| Menu bar icon states (off / active / override amber label / open-shackle / paused) |
|---|
| ![menu bar states dark](docs/screenshots/menubar-dark.png) |

## Why not KeepingYouAwake?

[KeepingYouAwake](https://github.com/newmarcel/KeepingYouAwake) (and Caffeine, and plain `caffeinate`) solve a **different problem**: they create an `IOPMAssertion` that prevents your Mac from going to *sleep*. That's all they do.

But the lock screen is **not** caused by sleep. On stock macOS the chain that actually locks your screen is:

```text
idle → screen saver starts → "Require password" policy (immediate) → locked
```

Sleep-prevention assertions never touch the screen saver — with one big caveat: **on macOS 27+**, assertions that prevent *display* sleep (`caffeinate -d`, KeepingYouAwake) suppress the screen saver too, so a running KYA ends with a screen that never locks. That's why LockKeeper's keep-awake holds only the **system**-sleep assertion (`caffeinate -i`): background work and the network keep running, and the display still sleeps and locks on schedule. LockKeeper schedules the **lock itself** — the screen saver idle timer — and layers the keep-awake function on top, so one menubar app does both:

| | KeepingYouAwake | LockKeeper |
|---|---|---|
| Prevent system / display sleep | ✓ | ✓ built-in toggle, with timers |
| Schedule when the screen **locks** by time of day | ✗ | ✓ |
| Different idle time on battery vs. power | ✗ | ✓ |
| Pause auto-lock entirely | ✗ | ✓ (or temporarily override it) |
| Native, no update framework | ✓ | ✓ |

Typical rules people use LockKeeper for:

- **On power during the day**: lock after 20 minutes of inactivity
- **On battery during the day**: lock after 5 minutes (save power, stay safe)
- **At night**: lock after 10 minutes
- **Pause**: never auto-lock (manual `⌃⌘Q` still works)

KeepingYouAwake is great software — LockKeeper simply covers the part it doesn't: *the lock schedule*.

## Features

- 🔒 **Expressive menu bar icon**: a two-axis padlock — the **shackle** is closed while auto-lock is armed and visibly open when locking is off, and the **body** shows the keep-awake state: neutral outline (off), solid cyan with a lightning bolt (`caffeinate` running), or a crisp amber outline with a solid amber bolt (configured on but paused by a guard). An optional live `20m` timer sits next to it (amber while a temporary override is active)
- 🎛 **Control Center-style popover**: one click opens the current lock timer with quick override pills (`2m 5m 15m 30m 1h Off`), a keep-awake toggle with duration chips (`Always 1h 2h 5h 8h`) and countdowns, plus Lock Now (same as macOS's built-in `⌃⌘Q`), Settings and Quit. Option-click or right-click the icon toggles keep awake instantly
- ⏱ **Idle-lock schedule**: separate idle timeouts for day-on-power / day-on-battery / night, with one-click scenario presets (Balanced 20·5·10, Strict 5·2·5, Relaxed 60·15·30) and a 24-hour day/night bar
- ⏸ **Temporary override**: lock in 2 minutes before stepping away — or never lock during a meeting. Overrides auto-revert after 1h / 2h / 4h / at the end of the current day or night period, or stay until resumed; the icon and popover always show what is governing right now
- 🚀 **Keep awake with timers**: the system stays awake (background work + network keep running) while the screen still locks on schedule — backed by `caffeinate -i -w <pid>`, crash-safe, no orphan processes. Optional 1h/2h/5h/8h timers turn it off automatically
- 🪫 **Battery guards**: keep-awake pauses while on battery at or below a threshold (default 10%, adjustable 5–50%), and optionally while the display is off *and* the network is down so the Mac can actually sleep when you are away
- 🖥 **Automatic display-sleep override**: reads `pmset -g custom` and, whenever macOS's `displaysleep` is shorter than your lock timer (or while never-lock is active), holds an idle-gated `PreventUserIdleDisplaySleep` IOKit assertion until your timer elapses, then releases it and locks the screen itself (skipping the lock if video playback or a meeting holds its own display assertion). Falls back to an amber warning + System Settings shortcut only if acquiring the assertion fails
- 🔍 **Names what keeps the screen lit**: every 30 s LockKeeper reads the system's power assertions and, when *another* app holds a display-sleep or idle-sleep assertion for 5+ minutes (a leaked screen capture, a video call, a third-party keep-awake tool, a script's `caffeinate`), it says so. A **display** holder puts a red `!` dot on the menu bar icon and a red strip in the popover — it keeps the screen on even when locked, and on macOS 27+ it can stop the idle auto-lock from firing at all. A **system-sleep** holder gets an amber strip that notes locking is unaffected, plus a small grey dot on the icon. Each row shows how long it has held and a **Quit** button (same-user processes only, confirmed first, graceful quit / SIGTERM — never a force-kill, never root daemons). LockKeeper's own override and `caffeinate` are never reported; Settings → General has a toggle to turn the whole hint off
- 🌙 **Bilingual**: English and 简体中文, follows the system language
- 💻 **Start at Login**: one toggle — installs a per-user launchd agent (login start + crash auto-restart)
- ✅ **In-app updates**: Settings → About shows the running version and checks GitHub Releases (automatically when the window opens, or on demand). An available update downloads the seal-verified zip from the same mirror Homebrew uses, replaces the bundle and relaunches — still no Sparkle, just URLSession + `codesign` verification
- 🪶 **Featherweight**: pure AppKit/SwiftUI — no Sparkle, no third-party dependencies, no admin rights, ~20 MB idle

## Install via Homebrew

```sh
brew install --cask jsvisa/tap/lockkeeper
```

The cask downloads a checksum-verified prebuilt zip (mirrored in [jsvisa/homebrew-tap](https://github.com/jsvisa/homebrew-tap/tree/main/dist)). Homebrew quarantines what it downloads (there is no `--no-quarantine` opt-out any more), so the first launch needs a one-time approval — see [First launch & signing](#first-launch--signing).

To skip that prompt, use the installer script instead: curl + unzip set no quarantine attribute, and it verifies the code seal before installing to `/Applications`:

```sh
curl -fsSL https://raw.githubusercontent.com/jsvisa/LockKeeper/main/scripts/install-release.sh | bash
```

### Updating

Three routes, all downloading the same checksum-verified zip from the [tap mirror](https://github.com/jsvisa/homebrew-tap/tree/main/dist):

| Installed via | Update how |
|---|---|
| anything | **Settings → About → 检查更新 / Check for Updates**, then **立即更新 / Update Now** — the app downloads the new build, verifies the code seal and the version, quits, swaps the bundle and relaunches (the launchd Start-at-Login agent stays intact; a normal quit keeps it from restarting the old copy) |
| Homebrew cask | `brew upgrade --cask jsvisa/tap/lockkeeper` (the About section says when the running copy is Homebrew-managed) |
| installer script | re-run the `install-release.sh` one-liner above |

The in-app updater refuses to run when it cannot write the bundle (e.g. `/Applications` without admin rights) or when the downloaded zip fails `codesign -v --strict` / carries a version different from the release tag — it says so in the About section instead of touching the install.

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

Unit tests cover the scheduling matrix (day/night boundaries, wrapped windows, power-source branches, disabled state), the temporary override (activation, expiry, end-of-period boundaries incl. windows that wrap midnight), keep-awake timers and pause decisions (screens/offline, low battery), the `pmset -g batt` and `pmset -g custom` parsing, the idle-gated display-sleep override decision and controller lifecycle (fail-safe timeout renewal, lock verification/retries, external assertion deferral, failure recovery), duration labels, and the menu bar glyph mapping. Tests and `--render-previews` both run against a process-local in-memory defaults store — they never read or write the real `com.lockkeeper` settings, the debug log, the screensaver idle time, or `caffeinate`. Tests run in CI on every push.

### Menu bar

- **Click** the icon: popover with the live timer, override pills and keep-awake controls
- **Option-click** or **right-click**: toggle keep awake without opening anything
- The label shows the effective timeout (`20m`). **Label amber = temporary override** (an override countdown, e.g. `2m`, is drawn amber until it reverts); **icon amber = keep-awake paused by a guard** (low battery or screens-offline), shown by the amber padlock body — the two signals are independent and can appear together

### Run at login

Enable **Start at Login** in the settings window — LockKeeper installs a per-user launchd agent in `~/Library/LaunchAgents/local.lockkeeper.plist`, which starts it at login *and* auto-restarts it after a crash (a normal quit stays quit; a second copy you launch manually just activates the running one). To manage it by hand instead:

```sh
cp scripts/local.lockkeeper.plist ~/Library/LaunchAgents/   # edit the REPLACE_ME path first
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/local.lockkeeper.plist
```

## How it works

Every 30 seconds the app computes the desired screen-saver idle timeout from the current time window and power source, and writes it with
`defaults -currentHost write com.apple.screensaver idleTime` — only when the value actually changes. While a temporary override is active, the override value is what gets written; when it expires (or you hit Resume), the schedule takes over again. The settings live in the `com.lockkeeper` defaults domain.

Keep awake holds a system-sleep assertion through a child `caffeinate -i -w <pid>` process; a duration timer (or the popover toggle) ends it, and guards pause it without killing the configuration. The power source is re-read every 30 s and also immediately via the persistent `IOPSNotificationCreateRunLoopSource` callback (armed once at launch), so switching to battery re-locks immediately, not on the next tick.

When macOS's `displaysleep` is shorter than the effective lock timer (or while never-lock is active), LockKeeper automatically overrides it without admin rights by holding an idle-gated `PreventUserIdleDisplaySleep` IOKit assertion (with a kernel-enforced fail-safe timeout so a hung process can never pin the display on). Once user idle time reaches the configured lock timer, LockKeeper drops the assertion and locks the screen via `SACLockScreenImmediate` — deferring while another app (e.g. video playback or a call) holds its own display-sleep assertion, and dropping immediately on manual lock (`⌃⌘Q` / Lock Now) or lid close so the lock screen dims normally.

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

菜单栏图标是一把两轴小挂锁：**锁环**闭合 = 自动锁屏已布防，锁环打开 = 暂不锁屏；**锁体**反映 keep awake 状态——中空轮廓（未开启）、青色实心带闪电（`caffeinate` 运行中）、琥珀色描边 + 实心琥珀闪电（已配置但因低电量等被暂停）。旁边的实时倒计时（如 `20m`）仅在临时 override 生效时显示为琥珀色，与锁体的琥珀色（guard 暂停）相互独立。

单击图标打开 Control Center 风格的 popover：当前锁屏时间一目了然，一键切换临时 override（`2m 5m 15m 30m 1h 不锁`），keep awake 开关与时长（一直 / 1h / 2h / 5h / 8h）带剩余时间倒计时，底部是立即锁屏（等同系统自带的 `⌃⌘Q`）、设置与退出；Option+点击或右键图标可直接切换 keep awake。

设置窗口里有场景预设（日常办公 20·5·10 / 外勤安全 5·2·5 / 宅家宽松 60·15·30）、24 小时日/夜条，以及 display sleep 自动覆盖——当 macOS 的「关闭显示器」短于这里的锁屏配置时，LockKeeper 会通过按 idle time 门控的 `PreventUserIdleDisplaySleep` IOKit assertion 自动覆盖系统息屏（带内核超时 fail-safe），等闲置到达设定时长后释放 assertion 并主动锁屏（播放视频或会议时不打断）；仅在 assertion 创建失败时才 fallback 为琥珀色提醒并提供打开系统 Lock Screen 设置的按钮。

临时 override：出门前点 `2m`，两分钟后锁屏；开会时点「不锁」，可选 1h / 2h / 4h / 到本时段结束 / 手动几种自动恢复方式，到期自动回到日程，菜单栏图标全程如实反映当前由哪条规则接管。

构建与安装（需要 macOS 13+ 和 Xcode 命令行工具）：

```sh
brew install --cask jsvisa/tap/lockkeeper
```

Homebrew 会给下载的 cask 打 quarantine 属性（已不再有 `--no-quarantine` 选项），所以首次启动需要按下面的「签名说明」确认一次。想跳过这一步，可以用安装脚本一行安装（curl + unzip 不打 quarantine，脚本还会先校验签名完整性再安装）：

```sh
curl -fsSL https://raw.githubusercontent.com/jsvisa/LockKeeper/main/scripts/install-release.sh | bash
```

### 更新

三条更新路径，下载的都是同一个经校验的发布包（[tap 镜像](https://github.com/jsvisa/homebrew-tap/tree/main/dist)）：

- **应用内更新**：设置 → 关于 → 「检查更新」（窗口打开时也会自动检查一次），发现新版本后点「立即更新」——应用会下载新包、校验签名与版本号、退出后替换 bundle 并自动重启（「登录时启动」的 launchd agent 不受影响，正常退出不会触发旧副本重启）；
- **Homebrew 安装**：`brew upgrade --cask jsvisa/tap/lockkeeper`（当运行中的副本由 Homebrew 管理时，关于区域会给出提示）；
- **安装脚本**：重新执行上面的 `install-release.sh` 一行命令。

应用内更新在无法写入 bundle 所在目录（如无管理员权限的 `/Applications`）、或下载包签名校验/版本号不符时会直接中止并在「关于」里说明原因，不会动现有安装。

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

低电量保护：只用电池且电量 ≤ 阈值（默认 10%，可在设置里调到 5–50%）时自动暂停「保持唤醒」，接通电源或电量回升后自动恢复；也可选「息屏且断网时暂停」，长时间离开时让 Mac 正常睡眠。keep awake 还支持时长计时（一直 / 1h / 2h / 5h / 8h），到时自动关闭。

手动锁屏 `Ctrl+Cmd+Q` 任何时候都可用；设置改动立即生效。界面中文 / English 跟随系统语言。

## License

[MIT](LICENSE)
