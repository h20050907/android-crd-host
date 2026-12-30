# android-crd-host

Run Google's official `chrome-remote-desktop` Linux host (`amd64`) on a rooted `arm64` Android phone, plus a minimal launcher/controller APK (`local.mix4.crd`).

Tested on Xiaomi MIX 4 (`odin`, Android 14 / HyperOS, Magisk, kernel `5.4.259` with `CONFIG_BINFMT_MISC=y`).

## Architecture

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

## Files

- `device/root_fb_server.c` — native arm64 C daemon wrapping `/system/bin/screencap`, 3x downsampling `1080x2400 -> 360x800` BGR0 with `memcmp` frame dedup.
- `device/x11_android_bridge.py` — ctypes `libX11` window blitter + X11-to-scrcpy input forwarder.
- `device/crd-ctl.sh` — chroot mount, `binfmt_misc` registration, `register` / `start` / `stop` / `status` / `enable-boot`.
- `src/local/mix4/crd/MainActivity.java` — dark-mode control app (Custom Tab client to `remotedesktop.google.com/access` + root host status/registration UI).
- `build.ps1` — standalone `aapt2` + `ecj` + `d8` + `apksig` build script (update the local tool paths at the top before running).

## Setup

Prerequisites on device:
- Root (Magisk), `CONFIG_BINFMT_MISC=y`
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

## Controls

| Input | Android Action |
|---|---|
| Left click / drag | Touch / swipe (drag `ACTION_MOVE` throttled to 30ms) |
| Right click | `KEYCODE_BACK` |
| Middle click | `KEYCODE_HOME` |
| Wheel | Scroll |
| Keyboard | Text / Enter / Backspace / Arrows / Ctrl+A-Z |
| `F11` | `KEYCODE_WAKEUP` |
| `F12` | `KEYCODE_POWER` (screen off / lock) |

Mouse movement (3s cooldown) and clicks/keys (1.5s cooldown) also send `KEYCODE_WAKEUP` to wake from Dozing.

## Known gotchas

- **PAM `error 7` on PIN auth**: Android mounts `/data` with `nosuid`, so `pam_unix.so`/`unix_chkpwd` fails for non-root `crd`. `crd-ctl.sh` overrides `/etc/pam.d/chrome-remote-desktop` with `pam_permit.so` (Google OAuth + SPAKE2 PIN remain active).
- **`Cursor position ... is not within any display`**: `Xvfb` reports `Monitors: 0` in XRandR by default. `crd-ctl.sh` calls `xrandr --setmonitor MIX4 360/91x800/203+0+0 screen`.
- **Android env leaking into chroot**: `TMPDIR=/data/local/tmp` breaks `dpkg`/`mktemp`. Always enter chroot with `env -i ... TMPDIR=/tmp`.
- **glibc `AI_ADDRCONFIG` with no IPv4 interface**: if Wi-Fi is off, `getaddrinfo("127.0.0.1")` fails with `EAI_ADDRFAMILY`. Adding a temporary IPv4 on `dummy0` works around it during `apt`.
- **AV1 software encode under QEMU**: desktop Chrome negotiates AV1 by default, which is heavy under `qemu-x86_64-static`. Switch video codec to `VP8` in the client sidebar if available.
- **HyperOS lockscreen PIN black screen**: Android 14/HyperOS blanks `keyguard_pin_view` even for root `/system/bin/screencap`. Requires disabling `FLAG_SECURE` (e.g. via LSPosed + HyperCeiler with prefs synced to `/data/misc/<uuid>/prefs/com.sevtinge.hyperceiler/`).
- **Resolution**: `root_fb_server.c` has a fast path for `1080x2400 -> 360x800` and a generic aspect-preserving fallback for other resolutions/rotations. Adjust `OUT_W`/`OUT_H`, `TARGET_W`/`TARGET_H`, and `Xvfb` mode together if you change it.
- **App root access**: `local.mix4.crd` calls `su`. If Magisk is set to auto-deny, grant it manually in Magisk -> Superuser.

## License

MIT
