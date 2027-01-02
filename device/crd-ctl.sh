#!/system/bin/sh
# Master controller for Chrome Remote Desktop Host + Android Xvfb bridge.
# Supports both the original binfmt_misc/qemu-user path and a proot fallback for
# kernels built without CONFIG_BINFMT_MISC.
set -u

CRD_DIR="${CRD_DIR:-/data/local/crd}"
ROOTFS="${ROOTFS:-/data/local/crd-rootfs}"
BOOT_SCRIPT="/data/adb/service.d/crd_host.sh"
HOST_LOG="$CRD_DIR/host.log"
XVFB_LOG="$CRD_DIR/xvfb.log"
SCRCPY_LOG="$CRD_DIR/scrcpy.log"
BRIDGE_LOG="$CRD_DIR/bridge.log"
PROOT_TMP_DIR="${PROOT_TMP_DIR:-$CRD_DIR/proot-tmp}"
CLEAN_PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

PROOT_BIN="${PROOT_BIN:-}"
QEMU_BIN="${QEMU_BIN:-}"
EXEC_MODE="binfmt"
DEVICE_MODEL="${DEVICE_MODEL:-}"
CRD_DISPLAY_NAME="${CRD_DISPLAY_NAME:-}"
DEV_W="${DEV_W:-}"
DEV_H="${DEV_H:-}"

mkdir -p "$CRD_DIR"

find_proot() {
    if [ -n "$PROOT_BIN" ] && [ -x "$PROOT_BIN" ]; then
        return 0
    fi
    for p in \
        "$CRD_DIR/proot" \
        /data/data/com.termux/files/usr/bin/proot \
        /usr/bin/proot \
        /system/bin/proot; do
        if [ -x "$p" ]; then
            PROOT_BIN="$p"
            return 0
        fi
    done
    PROOT_BIN=$(command -v proot 2>/dev/null || true)
    [ -n "$PROOT_BIN" ] && [ -x "$PROOT_BIN" ]
}

find_qemu() {
    if [ -n "$QEMU_BIN" ] && [ -x "$QEMU_BIN" ]; then
        return 0
    fi
    for p in \
        "$CRD_DIR/qemu-x86_64-static" \
        /usr/bin/qemu-x86_64-static \
        /usr/bin/qemu-x86_64 \
        /data/data/com.termux/files/usr/bin/qemu-x86_64 \
        "$ROOTFS/usr/bin/qemu-x86_64-static"; do
        if [ -x "$p" ]; then
            QEMU_BIN="$p"
            return 0
        fi
    done
    return 1
}

detect_device() {
    if [ -z "$DEVICE_MODEL" ]; then
        DEVICE_MODEL=$(getprop ro.product.model 2>/dev/null)
        [ -z "$DEVICE_MODEL" ] && DEVICE_MODEL=$(getprop ro.product.device 2>/dev/null)
        [ -z "$DEVICE_MODEL" ] && DEVICE_MODEL="Android"
    fi
    if [ -z "$CRD_DISPLAY_NAME" ]; then
        CRD_DISPLAY_NAME="$DEVICE_MODEL"
    fi
    if [ -z "$DEV_W" ] || [ -z "$DEV_H" ]; then
        size=$(wm size 2>/dev/null | awk '/Physical size:/{print $3; exit}')
        [ -z "$size" ] && size=$(wm size 2>/dev/null | awk '/Override size:/{print $3; exit}')
        case "$size" in
            *x*)
                [ -z "$DEV_W" ] && DEV_W=${size%%x*}
                [ -z "$DEV_H" ] && DEV_H=${size##*x}
                ;;
        esac
    fi
    [ -z "$DEV_W" ] && DEV_W=1080
    [ -z "$DEV_H" ] && DEV_H=2400
}

chroot_run() {
    if [ "$EXEC_MODE" = "proot" ]; then
        env -i PATH="$CLEAN_PATH" TMPDIR=/tmp HOME=/root TERM=xterm \
            PROOT_TMP_DIR="$PROOT_TMP_DIR" \
            "$PROOT_BIN" -q "$QEMU_BIN" -r "$ROOTFS" \
            -b /dev -b /proc -b /sys -w / "$@"
    else
        env -i PATH="$CLEAN_PATH" TMPDIR=/tmp HOME=/root TERM=xterm chroot "$ROOTFS" "$@"
    fi
}

find_host_config() {
    ls "$ROOTFS"/home/crd/.config/chrome-remote-desktop/host#*.json 2>/dev/null | head -n 1
}

do_mount() {
    binfmt=0
    if grep -qw binfmt_misc /proc/filesystems 2>/dev/null; then
        if ! mountpoint -q /proc/sys/fs/binfmt_misc 2>/dev/null; then
            mount -t binfmt_misc binfmt_misc /proc/sys/fs/binfmt_misc 2>/dev/null || true
        fi
        if [ -d /proc/sys/fs/binfmt_misc ]; then
            if [ ! -e /proc/sys/fs/binfmt_misc/qemu-x86_64 ]; then
                printf '%s' ':qemu-x86_64:M::\x7fELF\x02\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\x3e\x00:\xff\xff\xff\xff\xff\xfe\xfe\x00\xff\xff\xff\xff\xff\xff\xff\xff\xfe\xff\xff\xff:/usr/bin/qemu-x86_64-static:OC' > /proc/sys/fs/binfmt_misc/register 2>/dev/null || true
            fi
            [ -e /proc/sys/fs/binfmt_misc/qemu-x86_64 ] && binfmt=1
        fi
    fi

    if [ "$binfmt" = "1" ]; then
        EXEC_MODE="binfmt"
        mkdir -p "$ROOTFS/proc" "$ROOTFS/sys" "$ROOTFS/dev" "$ROOTFS/run" "$ROOTFS/tmp"
        mountpoint -q "$ROOTFS/proc" || mount -t proc proc "$ROOTFS/proc"
        mountpoint -q "$ROOTFS/sys" || mount -t sysfs sysfs "$ROOTFS/sys"
        mountpoint -q "$ROOTFS/dev" || mount -o bind /dev "$ROOTFS/dev"
        mkdir -p "$ROOTFS/dev/pts" "$ROOTFS/dev/shm"
        mountpoint -q "$ROOTFS/dev/pts" || mount -t devpts devpts "$ROOTFS/dev/pts" -o gid=5,mode=620
        mountpoint -q "$ROOTFS/dev/shm" || mount -t tmpfs tmpfs "$ROOTFS/dev/shm" -o mode=1777
        mountpoint -q "$ROOTFS/run" || mount -t tmpfs tmpfs "$ROOTFS/run" -o mode=755
        chmod 1777 "$ROOTFS/dev/shm" "$ROOTFS/tmp"
    else
        if ! find_proot; then
            echo "ERROR: binfmt_misc is unavailable and proot was not found." >&2
            echo "Install proot (e.g. Termux: pkg install proot) or set PROOT_BIN." >&2
            return 1
        fi
        if ! find_qemu; then
            echo "ERROR: binfmt_misc is unavailable and qemu-x86_64 (ARM64 build) was not found." >&2
            echo "Install Termux qemu-user-x86-64 or put a static ARM64 qemu at $CRD_DIR/qemu-x86_64-static (or set QEMU_BIN)." >&2
            return 1
        fi
        EXEC_MODE="proot"
        mkdir -p "$ROOTFS/tmp" "$PROOT_TMP_DIR"
        chmod 1777 "$ROOTFS/tmp" "$PROOT_TMP_DIR" 2>/dev/null || true
    fi

    # Sync DNS resolvers with Android + fallbacks
    {
        for p in net.dns1 net.dns2 net.dns3; do
            d=$(getprop "$p" 2>/dev/null)
            [ -n "$d" ] && echo "nameserver $d"
        done
        echo "nameserver 8.8.8.8"
        echo "nameserver 1.1.1.1"
    } > "$ROOTFS/etc/resolv.conf"

    if [ ! -f "$ROOTFS/etc/hosts" ]; then
        printf '127.0.0.1 localhost\n::1 localhost ip6-localhost ip6-loopback\n' > "$ROOTFS/etc/hosts"
    fi

    # Android mounts /data nosuid, which breaks pam_unix/unix_chkpwd for non-root crd
    cat << 'EOF' > "$ROOTFS/etc/pam.d/chrome-remote-desktop"
auth       required   pam_permit.so
account    required   pam_permit.so
password   required   pam_permit.so
session    required   pam_permit.so
EOF

    if [ -f "$CRD_DIR/x11_android_bridge.py" ]; then
        cp "$CRD_DIR/x11_android_bridge.py" "$ROOTFS/usr/local/bin/x11_android_bridge.py"
        chmod 755 "$ROOTFS/usr/local/bin/x11_android_bridge.py"
    fi
}

kill_match() {
    pat="$1"
    for p in $(ps -ef | awk -v pat="$pat" '$0 ~ pat && $0 !~ /awk|crd-ctl\.sh/ {print $2}'); do
        [ "$p" != "$$" ] && kill "$p" 2>/dev/null || true
    done
}

do_stop() {
    kill_match "chrome-remote-desktop-host"
    kill_match "/usr/local/bin/x11_android_bridge.py"
    kill_match "root_fb_server"
    kill_match "pix_fmt bgr0"
    kill_match "x11grab"
    kill_match "com.genymobile.scrcpy.Server"
    kill_match "Xvfb :20"
    kill_match "$ROOTFS"
    sleep 0.5
    rm -f "$ROOTFS/tmp/.X20-lock" "$ROOTFS/tmp/.X11-unix/X20" 2>/dev/null || true
}

get_crd_gid() {
    awk -F: '$1=="chrome-remote-desktop"{print $3}' "$ROOTFS/etc/group" 2>/dev/null | head -n 1
}

do_register() {
    raw_input="${1:-}"
    pin="${2:-}"
    if [ -z "$raw_input" ]; then
        echo "ERROR: missing authorization code or command"
        return 1
    fi

    do_mount || return 1
    detect_device

    # Extract --code=... and --redirect-url=... if full command was pasted
    code=""
    redirect="https://remotedesktop.google.com/_/oauthredirect"
    parsed=$(chroot_run /usr/bin/python3 - "$raw_input" << 'PYEOF'
import sys, re
s = sys.argv[1].strip()
m_code = re.search(r'--code=(?:"([^"]+)"|\x27([^\x27]+)\x27|(\S+))', s)
code = next((g for g in m_code.groups() if g), "") if m_code else s
m_redir = re.search(r'--redirect-url=(?:"([^"]+)"|\x27([^\x27]+)\x27|(\S+))', s)
redir = next((g for g in m_redir.groups() if g), "") if m_redir else "https://remotedesktop.google.com/_/oauthredirect"
print(code)
print(redir)
PYEOF
    )
    code=$(printf '%s\n' "$parsed" | sed -n '1p')
    redirect=$(printf '%s\n' "$parsed" | sed -n '2p')

    if [ -z "$code" ]; then
        echo "ERROR: could not parse auth code"
        return 1
    fi

    if [ -z "$pin" ]; then
        pin="123456"
    fi

    crd_gid=$(get_crd_gid)
    groups_arg="1000,3003,3004"
    [ -n "$crd_gid" ] && groups_arg="$groups_arg,$crd_gid"

    mkdir -p "$ROOTFS/home/crd/.config/chrome-remote-desktop"
    chroot_run /bin/chown -R 1000:1000 /home/crd

    if [ "$EXEC_MODE" = "proot" ]; then
        out=$(env -i PATH="$CLEAN_PATH" TMPDIR=/tmp HOME=/home/crd USER=crd LOGNAME=crd \
            PROOT_TMP_DIR="$PROOT_TMP_DIR" \
            "$PROOT_BIN" -q "$QEMU_BIN" -r "$ROOTFS" -b /dev -b /proc -b /sys -w / -i 1000:1000 \
            /opt/google/chrome-remote-desktop/start-host \
            --code="$code" \
            --redirect-url="$redirect" \
            --display-name="$CRD_DISPLAY_NAME" \
            --pin="$pin" \
            --disable-crash-reporting \
            --host-type=single-process 2>&1 || true)
    else
        out=$(env -i PATH="$CLEAN_PATH" TMPDIR=/tmp HOME=/home/crd USER=crd LOGNAME=crd \
            chroot "$ROOTFS" /usr/bin/setpriv --reuid=1000 --regid=1000 --groups="$groups_arg" \
            /opt/google/chrome-remote-desktop/start-host \
            --code="$code" \
            --redirect-url="$redirect" \
            --display-name="$CRD_DISPLAY_NAME" \
            --pin="$pin" \
            --disable-crash-reporting \
            --host-type=single-process 2>&1 || true)
    fi
    echo "$out"

    cfg=$(find_host_config)
    if [ -n "$cfg" ] && [ -s "$cfg" ]; then
        echo "REGISTER_OK: $cfg"
        return 0
    else
        echo "REGISTER_FAILED"
        return 1
    fi
}

do_start() {
    do_mount || return 1
    detect_device
    do_stop

    : > "$XVFB_LOG"
    : > "$SCRCPY_LOG"
    : > "$BRIDGE_LOG"
    : > "$HOST_LOG"

    # 1. Start Xvfb :20 inside chroot (360x800 keeps double-QEMU decode+encode responsive)
    if [ "$EXEC_MODE" = "proot" ]; then
        nohup env -i PATH="$CLEAN_PATH" TMPDIR=/tmp HOME=/root TERM=xterm \
            PROOT_TMP_DIR="$PROOT_TMP_DIR" \
            "$PROOT_BIN" -q "$QEMU_BIN" -r "$ROOTFS" -b /dev -b /proc -b /sys -w / \
            /usr/bin/Xvfb :20 -screen 0 360x800x24 -extension MIT-SHM -ac -nolisten tcp -noreset \
            </dev/null > "$XVFB_LOG" 2>&1 &
        sleep 2
        env -i PATH="$CLEAN_PATH" TMPDIR=/tmp HOME=/root DISPLAY=:20 \
            PROOT_TMP_DIR="$PROOT_TMP_DIR" \
            "$PROOT_BIN" -q "$QEMU_BIN" -r "$ROOTFS" -b /dev -b /proc -b /sys -w / \
            /usr/bin/xrandr --setmonitor MIX4 360/91x800/203+0+0 screen >/dev/null 2>&1 || true
    else
        nohup env -i PATH="$CLEAN_PATH" TMPDIR=/tmp HOME=/root TERM=xterm \
            chroot "$ROOTFS" /usr/bin/Xvfb :20 -screen 0 360x800x24 -extension MIT-SHM -ac -nolisten tcp -noreset \
            </dev/null > "$XVFB_LOG" 2>&1 &
        sleep 2
        env -i PATH="$CLEAN_PATH" TMPDIR=/tmp HOME=/root DISPLAY=:20 \
            chroot "$ROOTFS" /usr/bin/xrandr --setmonitor MIX4 360/91x800/203+0+0 screen >/dev/null 2>&1 || true
    fi

    # 2. Start scrcpy-server in control-only mode (no DisplayManager virtual display)
    nohup env CLASSPATH="$CRD_DIR/scrcpy-server.jar" /system/bin/app_process / com.genymobile.scrcpy.Server 5.0.1 \
        tunnel_forward=true video=false audio=false control=true send_dummy_byte=false \
        </dev/null > "$SCRCPY_LOG" 2>&1 &
    sleep 1.5

    # 2b. Start root native SurfaceFlinger screencap server (captures PIN / FLAG_SECURE screens)
    nohup "$CRD_DIR/root_fb_server" </dev/null > "$CRD_DIR/fb.log" 2>&1 &
    sleep 0.5

    # 3. Start X11 <-> Android bridge inside chroot
    if [ "$EXEC_MODE" = "proot" ]; then
        nohup env -i PATH="$CLEAN_PATH" TMPDIR=/tmp HOME=/root DISPLAY=:20 BRIDGE_LOG=/dev/null \
            DEV_W="$DEV_W" DEV_H="$DEV_H" WINDOW_TITLE="$CRD_DISPLAY_NAME" \
            PROOT_TMP_DIR="$PROOT_TMP_DIR" \
            "$PROOT_BIN" -q "$QEMU_BIN" -r "$ROOTFS" -b /dev -b /proc -b /sys -w / \
            /usr/bin/python3 -u /usr/local/bin/x11_android_bridge.py \
            </dev/null > "$BRIDGE_LOG" 2>&1 &
    else
        nohup env -i PATH="$CLEAN_PATH" TMPDIR=/tmp HOME=/root DISPLAY=:20 BRIDGE_LOG=/dev/null \
            DEV_W="$DEV_W" DEV_H="$DEV_H" WINDOW_TITLE="$CRD_DISPLAY_NAME" \
            chroot "$ROOTFS" /usr/bin/python3 -u /usr/local/bin/x11_android_bridge.py \
            </dev/null > "$BRIDGE_LOG" 2>&1 &
    fi
    sleep 1

    # 4. If registered, start official Google chrome-remote-desktop-host as user crd
    cfg_host=$(find_host_config)
    if [ -n "$cfg_host" ]; then
        cfg_in_chroot="/home/crd/.config/chrome-remote-desktop/$(basename "$cfg_host")"
        crd_gid=$(get_crd_gid)
        groups_arg="1000,3003,3004"
        [ -n "$crd_gid" ] && groups_arg="$groups_arg,$crd_gid"
        if [ "$EXEC_MODE" = "proot" ]; then
            nohup env -i PATH="$CLEAN_PATH" TMPDIR=/tmp HOME=/home/crd USER=crd LOGNAME=crd DISPLAY=:20 \
                PROOT_TMP_DIR="$PROOT_TMP_DIR" \
                "$PROOT_BIN" -q "$QEMU_BIN" -r "$ROOTFS" -b /dev -b /proc -b /sys -w / -i 1000:1000 \
                /usr/bin/dbus-run-session -- \
                /opt/google/chrome-remote-desktop/chrome-remote-desktop-host \
                --host-config="$cfg_in_chroot" --console \
                </dev/null > "$HOST_LOG" 2>&1 &
        else
            nohup env -i PATH="$CLEAN_PATH" TMPDIR=/tmp HOME=/home/crd USER=crd LOGNAME=crd DISPLAY=:20 \
                chroot "$ROOTFS" /usr/bin/setpriv --reuid=1000 --regid=1000 --groups="$groups_arg" \
                /usr/bin/dbus-run-session -- \
                /opt/google/chrome-remote-desktop/chrome-remote-desktop-host \
                --host-config="$cfg_in_chroot" --console \
                </dev/null > "$HOST_LOG" 2>&1 &
        fi
    else
        echo "Not registered yet; Xvfb + bridge started without CRD daemon." >> "$HOST_LOG"
    fi
    sleep 1
    do_status
}

do_status() {
    binfmt=0
    [ -e /proc/sys/fs/binfmt_misc/qemu-x86_64 ] && binfmt=1
    if [ "$binfmt" = "1" ]; then
        exec_mode="binfmt"
    elif find_proot >/dev/null 2>&1 && find_qemu >/dev/null 2>&1; then
        exec_mode="proot"
    else
        exec_mode="none"
    fi
    xvfb=0
    pgrep -f "Xvfb :20" >/dev/null 2>&1 && xvfb=1
    scrcpy=0
    pgrep -f "com.genymobile.scrcpy.Server" >/dev/null 2>&1 && scrcpy=1
    bridge=0
    pgrep -f "x11_android_bridge.py" >/dev/null 2>&1 && bridge=1
    host=0
    pgrep -f "chrome-remote-desktop-host" >/dev/null 2>&1 && host=1
    registered=0
    cfg=$(find_host_config)
    [ -n "$cfg" ] && registered=1
    boot=0
    [ -f "$BOOT_SCRIPT" ] && boot=1
    adb_en=$(settings get global adb_enabled 2>/dev/null || echo "?")
    adb_wifi=$(settings get global adb_wifi_enabled 2>/dev/null || echo "?")
    wifi_ip=$(ip -4 addr show wlan0 2>/dev/null | awk '/inet /{print $2}' | head -n 1)
    [ -z "$wifi_ip" ] && wifi_ip="offline"

    echo "binfmt=$binfmt"
    echo "exec_mode=$exec_mode"
    echo "xvfb=$xvfb"
    echo "scrcpy=$scrcpy"
    echo "bridge=$bridge"
    echo "host=$host"
    echo "registered=$registered"
    echo "boot=$boot"
    echo "adb_enabled=$adb_en"
    echo "adb_wifi=$adb_wifi"
    echo "wifi_ip=$wifi_ip"
}

do_enable_boot() {
    cat << 'EOF' > "$BOOT_SCRIPT"
#!/system/bin/sh
until [ "$(getprop sys.boot_completed)" = "1" ]; do
    sleep 2
done
sleep 5
if ls /data/local/crd-rootfs/home/crd/.config/chrome-remote-desktop/host#*.json >/dev/null 2>&1; then
    /data/local/crd/crd-ctl.sh start >/data/local/crd/boot.log 2>&1
fi
EOF
    chmod 755 "$BOOT_SCRIPT"
    echo "boot_enabled=1"
}

do_disable_boot() {
    rm -f "$BOOT_SCRIPT"
    echo "boot_enabled=0"
}

case "${1:-status}" in
    mount)
        do_mount
        ;;
    register)
        do_register "${2:-}" "${3:-}"
        ;;
    start)
        do_start
        ;;
    stop)
        do_stop
        do_status
        ;;
    restart)
        do_start
        ;;
    status)
        do_status
        ;;
    enable-boot)
        do_enable_boot
        ;;
    disable-boot)
        do_disable_boot
        ;;
    *)
        echo "Usage: $0 {mount|register <code> <pin>|start|stop|restart|status|enable-boot|disable-boot}"
        exit 1
        ;;
esac
