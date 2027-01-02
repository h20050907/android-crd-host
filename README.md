# android-crd-host

[繁體中文](#繁體中文) | [English](#english)

## 繁體中文

在已取得 Root 權限的 `arm64` Android 手機上執行 Google 官方的 `chrome-remote-desktop` Linux 主機（`amd64`），並附帶精簡的啟動／控制用 APK（`local.mix4.crd`）。

已在小米 MIX 4（`odin`，Android 14 / HyperOS、Magisk、核心版本 `5.4.259` 且啟用 `CONFIG_BINFMT_MISC=y`）上測試通過。

### 系統架構

Google 官方僅提供 `x86_64` 架構的 `chrome-remote-desktop` 主機執行檔。

```text
Android host (root)
├── scrcpy-server v5.0.1 (video=false, control=true)  ── @scrcpy
├── root_fb_server (/system/bin/screencap -> 360x800 BGR0) ── @mix4_fb
└── Debian Bookworm amd64 chroot (/data/local/crd-rootfs, qemu-x86_64-static + binfmt_misc)
    ├── Xvfb :20 (360x800x24 + xrandr --setmonitor)
    ├── x11_android_bridge.py (@mix4_fb -> XPutImage, X11 events -> @scrcpy)
    └── chrome-remote-desktop-host (157.x, single-process, runs as uid 1000 crd + gid 3003/3004)
```

`root_fb_server` 會略過 H.264 編解碼，避免在 QEMU 下執行 `ffmpeg`；操作控制則維持交由 `scrcpy-server` 處理，以達成低延遲的觸控、捲動與按鍵注入。

### 檔案說明

- `device/root_fb_server.c`：原生 arm64 C 語言常駐程式，封裝 `/system/bin/screencap`，將 `1080x2400` 3 倍降採樣為 `360x800` BGR0 畫面，並使用 `memcmp` 進行影格去重。
- `device/x11_android_bridge.py`：透過 ctypes 呼叫 `libX11` 繪製視窗畫面，並將 X11 輸入事件轉發至 scrcpy。
- `device/crd-ctl.sh`：負責 chroot 掛載、`binfmt_misc` 註冊，以及 `register` / `start` / `stop` / `status` / `enable-boot` 等控制指令。
- `src/local/mix4/crd/MainActivity.java`：深色模式控制 App（內建連至 `remotedesktop.google.com/access` 的 Custom Tab，以及 Root 主機狀態／註冊介面）。
- `build.ps1`：獨立的 `aapt2` + `ecj` + `d8` + `apksig` 建置腳本（執行前請先更新檔案頂端的本機工具路徑）。

### 安裝與設定

裝置端前置需求：
- Root 權限（Magisk）；核心有 `CONFIG_BINFMT_MISC=y` 時使用 `binfmt_misc`，**沒有的話**會自動改用 `proot` 模式：需安裝 `proot` 與 ARM64 版 `qemu-x86_64-static`（Termux 可用 `pkg install proot qemu-user-x86-64`，或用環境變數 `PROOT_BIN` / `QEMU_BIN` 指定路徑）
- 在 `/data/local/crd-rootfs` 中建置好 Debian Bookworm `amd64`，並安裝 `qemu-x86_64-static`、`chrome-remote-desktop_*.deb`、`xvfb`、`dbus-x11`、`x11-xserver-utils`、`python3`
- `/data/local/crd/scrcpy-server.jar`（v5.0.1）
- Termux `clang`（僅在首次編譯 `root_fb_server` 時需要）

編譯並設定執行權限：

```sh
# 以 root 身分在裝置上執行（PATH 需包含 Termux clang）
clang -O3 -Wall /data/local/crd/root_fb_server.c -o /data/local/crd/root_fb_server
chmod 755 /data/local/crd/root_fb_server /data/local/crd/crd-ctl.sh /data/local/crd/x11_android_bridge.py
```

使用 `https://remotedesktop.google.com/headless` 產生的 **Debian Linux** 指令進行主機註冊：

```sh
/data/local/crd/crd-ctl.sh register 'DISPLAY= /opt/google/chrome-remote-desktop/start-host --code="..." --redirect-url="https://remotedesktop.google.com/_/oauthredirect" --name=$(hostname)' '<6 位數以上 PIN 碼>'
/data/local/crd/crd-ctl.sh start
/data/local/crd/crd-ctl.sh status
```

選用開機自動啟動（會寫入 `/data/adb/service.d/crd_host.sh`，僅在已有主機設定檔時才會啟動）：

```sh
/data/local/crd/crd-ctl.sh enable-boot
```

### 操作對照表

| 輸入操作 | Android 對應動作 |
| :--- | :--- |
| 左鍵點擊／拖曳 | 觸控／滑動（拖曳時 `ACTION_MOVE` 節流為 30ms） |
| 右鍵點擊 | `KEYCODE_BACK`（返回） |
| 中鍵點擊 | `KEYCODE_HOME`（主畫面） |
| 滑鼠滾輪 | 捲動 |
| 鍵盤輸入 | 文字／Enter／Backspace／方向鍵／Ctrl+A–Z |
| `F11` | `KEYCODE_WAKEUP`（喚醒螢幕） |
| `F12` | `KEYCODE_POWER`（關閉螢幕／鎖定） |

移動滑鼠（冷卻時間 3 秒）與點擊／按鍵（冷卻時間 1.5 秒）也會送出 `KEYCODE_WAKEUP`，將裝置從 Doze 休眠狀態喚醒。

### 已知問題與注意事項

- **PIN 驗證時出現 PAM `error 7`**：Android 掛載 `/data` 時帶有 `nosuid` 旗標，導致非 root 的 `crd` 使用者無法透過 `pam_unix.so`/`unix_chkpwd` 驗證。`crd-ctl.sh` 會以 `pam_permit.so` 覆寫 `/etc/pam.d/chrome-remote-desktop`（Google OAuth 與 SPAKE2 PIN 驗證仍維持啟用）。
- **`Cursor position ... is not within any display`**：`Xvfb` 預設在 XRandR 中回報 `Monitors: 0`。`crd-ctl.sh` 會呼叫 `xrandr --setmonitor MIX4 360/91x800/203+0+0 screen` 來修正。
- **Android 環境變數外洩進 chroot**：`TMPDIR=/data/local/tmp` 會導致 `dpkg`/`mktemp` 失敗。進入 chroot 時請務必加上 `env -i ... TMPDIR=/tmp`。
- **無 IPv4 介面時的 glibc `AI_ADDRCONFIG` 問題**：若關閉 Wi-Fi，`getaddrinfo("127.0.0.1")` 會回傳 `EAI_ADDRFAMILY` 錯誤。執行 `apt` 期間可在 `dummy0` 暫時加上一個 IPv4 位址來繞過。
- **QEMU 下的 AV1 軟體編碼效能問題**：桌面版 Chrome 預設會協商使用 AV1，在 `qemu-x86_64-static` 下負載極高。若用戶端側邊欄提供選項，請將視訊編碼器切換為 `VP8`。
- **HyperOS 鎖定畫面 PIN 碼輸入黑畫面**：Android 14 / HyperOS 即使對 root 的 `/system/bin/screencap` 也會遮蔽 `keyguard_pin_view`。需要停用 `FLAG_SECURE`（例如透過 LSPosed + HyperCeiler，並將設定檔同步至 `/data/misc/<uuid>/prefs/com.sevtinge.hyperceiler/`）。
- **解析度調整**：`root_fb_server.c` 針對 `1080x2400 -> 360x800` 提供快速路徑，其他解析度或旋轉方向則會退回維持長寬比的通用路徑。`crd-ctl.sh` 會從 `wm size` 自動偵測裝置解析度（`DEV_W`/`DEV_H`，可手動覆寫）並傳給 bridge 對應觸控座標；顯示名稱預設取 `ro.product.model`（可用 `CRD_DISPLAY_NAME` 覆寫）。若要修改輸出解析度，請同步調整 `OUT_W`/`OUT_H`、`TARGET_W`/`TARGET_H` 與 `Xvfb` 模式。
- **核心沒有 `CONFIG_BINFMT_MISC`（proot 模式）**：`crd-ctl.sh` 會偵測 `/proc/filesystems`，無法使用 `binfmt_misc` 時改以 `proot -q <ARM64 qemu-x86_64> -r <rootfs> -b /dev -b /proc -b /sys` 執行；CRD 主機以 `proot -i 1000:1000` 模擬 `crd` 使用者（proot 內 `setpriv` 無法設定 uid）。此模式較慢，已在 realme 5i RMX2030（crDroid 12.14 / Android 16、kernel 4.14 無 `BINFMT_MISC`、Magisk 31.1、Termux arm64 `proot` + `qemu-user-x86-64`）驗證過 x86_64 執行路徑。
- **App Root 權限**：`local.mix4.crd` 會呼叫 `su`。若 Magisk 設為自動拒絕，請至 Magisk → Superuser 手動授權。

### 授權條款

MIT

---

## English

Run Google's official `chrome-remote-desktop` Linux host (`amd64`) on a rooted `arm64` Android phone, plus a minimal launcher/controller APK (`local.mix4.crd`).

Tested on Xiaomi MIX 4 (`odin`, Android 14 / HyperOS, Magisk, kernel `5.4.259` with `CONFIG_BINFMT_MISC=y`).

### Architecture

Google only ships `chrome-remote-desktop` host binaries for `x86_64`.

```text
Android host (root)
├── scrcpy-server v5.0.1 (video=false, control=true)  ── @scrcpy
├── root_fb_server (/system/bin/screencap -> 360x800 BGR0) ── @mix4_fb
└── Debian Bookworm amd64 chroot (/data/local/crd-rootfs, qemu-x86_64-static + binfmt_misc)
    ├── Xvfb :20 (360x800x24 + xrandr --setmonitor)
    ├── x11_android_bridge.py (@mix4_fb -> XPutImage, X11 events -> @scrcpy)
    └── chrome-remote-desktop-host (157.x, single-process, runs as uid 1000 crd + gid 3003/3004)
```

`root_fb_server` skips H.264 encode/decode so `ffmpeg` doesn't run under QEMU. Control stays on `scrcpy-server` for low-latency touch, scroll, and key injection.

### Files

- `device/root_fb_server.c` — native arm64 C daemon wrapping `/system/bin/screencap`, 3x downsampling `1080x2400 -> 360x800` BGR0 with `memcmp` frame dedup.
- `device/x11_android_bridge.py` — ctypes `libX11` window blitter + X11-to-scrcpy input forwarder.
- `device/crd-ctl.sh` — chroot mount, `binfmt_misc` registration, `register` / `start` / `stop` / `status` / `enable-boot`.
- `src/local/mix4/crd/MainActivity.java` — dark-mode control app (Custom Tab client to `remotedesktop.google.com/access` + root host status/registration UI).
- `build.ps1` — standalone `aapt2` + `ecj` + `d8` + `apksig` build script (update the local tool paths at the top before running).

### Setup

Prerequisites on device:
- Root (Magisk). When the kernel has `CONFIG_BINFMT_MISC=y`, `binfmt_misc` is used. **If not**, `crd-ctl.sh` falls back to `proot` automatically: install `proot` and an ARM64 `qemu-x86_64-static` (Termux: `pkg install proot qemu-user-x86-64`, or set `PROOT_BIN` / `QEMU_BIN`)
- `/data/local/crd-rootfs` populated with Debian Bookworm `amd64` + `qemu-x86_64-static` + `chrome-remote-desktop_*.deb` + `xvfb`, `dbus-x11`, `x11-xserver-utils`, `python3`
- `/data/local/crd/scrcpy-server.jar` (v5.0.1)
- Termux `clang` (only needed once to compile `root_fb_server`)

Compile and push:

```sh
# on device as root (with Termux clang in PATH)
clang -O3 -Wall /data/local/crd/root_fb_server.c -o /data/local/crd/root_fb_server
chmod 755 /data/local/crd/root_fb_server /data/local/crd/crd-ctl.sh /data/local/crd/x11_android_bridge.py
```

Register using the **Debian Linux** command from `https://remotedesktop.google.com/headless`:

```sh
/data/local/crd/crd-ctl.sh register 'DISPLAY= /opt/google/chrome-remote-desktop/start-host --code="..." --redirect-url="https://remotedesktop.google.com/_/oauthredirect" --name=$(hostname)' '<6+ digit PIN>'
/data/local/crd/crd-ctl.sh start
/data/local/crd/crd-ctl.sh status
```

Optional boot autostart (writes `/data/adb/service.d/crd_host.sh`, only starts if a host config exists):

```sh
/data/local/crd/crd-ctl.sh enable-boot
```

### Controls

| Input | Android Action |
| :--- | :--- |
| Left click / drag | Touch / swipe (drag `ACTION_MOVE` throttled to 30ms) |
| Right click | `KEYCODE_BACK` |
| Middle click | `KEYCODE_HOME` |
| Wheel | Scroll |
| Keyboard | Text / Enter / Backspace / Arrows / Ctrl+A-Z |
| `F11` | `KEYCODE_WAKEUP` |
| `F12` | `KEYCODE_POWER` (screen off / lock) |

Mouse movement (3s cooldown) and clicks/keys (1.5s cooldown) also send `KEYCODE_WAKEUP` to wake from Dozing.

### Known gotchas

- **PAM `error 7` on PIN auth**: Android mounts `/data` with `nosuid`, so `pam_unix.so`/`unix_chkpwd` fails for non-root `crd`. `crd-ctl.sh` overrides `/etc/pam.d/chrome-remote-desktop` with `pam_permit.so` (Google OAuth + SPAKE2 PIN remain active).
- **`Cursor position ... is not within any display`**: `Xvfb` reports `Monitors: 0` in XRandR by default. `crd-ctl.sh` calls `xrandr --setmonitor MIX4 360/91x800/203+0+0 screen`.
- **Android env leaking into chroot**: `TMPDIR=/data/local/tmp` breaks `dpkg`/`mktemp`. Always enter chroot with `env -i ... TMPDIR=/tmp`.
- **glibc `AI_ADDRCONFIG` with no IPv4 interface**: if Wi-Fi is off, `getaddrinfo("127.0.0.1")` fails with `EAI_ADDRFAMILY`. Adding a temporary IPv4 on `dummy0` works around it during `apt`.
- **AV1 software encode under QEMU**: desktop Chrome negotiates AV1 by default, which is heavy under `qemu-x86_64-static`. Switch video codec to `VP8` in the client sidebar if available.
- **HyperOS lockscreen PIN black screen**: Android 14/HyperOS blanks `keyguard_pin_view` even for root `/system/bin/screencap`. Requires disabling `FLAG_SECURE` (e.g. via LSPosed + HyperCeiler with prefs synced to `/data/misc/<uuid>/prefs/com.sevtinge.hyperceiler/`).
- **Resolution**: `root_fb_server.c` has a fast path for `1080x2400 -> 360x800` and a generic aspect-preserving fallback for other resolutions/rotations. `crd-ctl.sh` auto-detects the device resolution from `wm size` (`DEV_W`/`DEV_H`, manually overridable) and passes it to the bridge for touch coordinate mapping; the display/window name defaults to `ro.product.model` (`CRD_DISPLAY_NAME` overrides it). Adjust `OUT_W`/`OUT_H`, `TARGET_W`/`TARGET_H`, and `Xvfb` mode together if you change the output size.
- **No `CONFIG_BINFMT_MISC` (proot fallback)**: `crd-ctl.sh` checks `/proc/filesystems`; when `binfmt_misc` is unavailable it runs the rootfs through `proot -q <ARM64 qemu-x86_64> -r <rootfs> -b /dev -b /proc -b /sys`. The CRD host runs with `proot -i 1000:1000` instead of `setpriv` (`setresuid` is not permitted inside proot). This is slower than `binfmt_misc`. The x86_64 execution path was verified on realme 5i RMX2030 (crDroid 12.14 / Android 16, kernel 4.14 without `BINFMT_MISC`, Magisk 31.1, Termux arm64 `proot` + `qemu-user-x86-64`).
- **App root access**: `local.mix4.crd` calls `su`. If Magisk is set to auto-deny, grant it manually in Magisk -> Superuser.

### License

MIT
