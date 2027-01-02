#!/usr/bin/env python3
"""
Bridge between Android scrcpy-server (abstract socket @scrcpy) and Xvfb DISPLAY=:20.
Decodes H.264 stream via ffmpeg and blits to a fullscreen borderless X11 window via XPutImage,
while forwarding X11 mouse/scroll/keyboard events back to Android via scrcpy control socket.
"""
import ctypes
import ctypes.util
import os
import select
import signal
import socket
import struct
import subprocess
import sys
import threading
import time

LOG_PATH = os.environ.get("BRIDGE_LOG", "/var/log/x11_android_bridge.log")
TARGET_W = 360
TARGET_H = 800
WINDOW_TITLE = os.environ.get("WINDOW_TITLE", "Android")


def _env_int(name, default):
    try:
        value = int(os.environ.get(name, default))
        return value if value > 0 else default
    except (TypeError, ValueError):
        return default

# X11 constants
ZPixmap = 2
ButtonPress = 4
ButtonRelease = 5
MotionNotify = 6
KeyPress = 2
KeyRelease = 3
Expose = 12

KeyPressMask = 1 << 0
KeyReleaseMask = 1 << 1
ButtonPressMask = 1 << 2
ButtonReleaseMask = 1 << 3
PointerMotionMask = 1 << 6
ExposureMask = 1 << 15
CWOverrideRedirect = 1 << 9

# scrcpy control message types
TYPE_INJECT_KEYCODE = 0
TYPE_INJECT_TEXT = 1
TYPE_INJECT_TOUCH_EVENT = 2
TYPE_INJECT_SCROLL_EVENT = 3

ACTION_DOWN = 0
ACTION_UP = 1
ACTION_MOVE = 2

SPECIAL_KEYSYMS = {
    0xFF0D: 66,   # Return -> KEYCODE_ENTER
    0xFF8D: 66,   # KP_Enter -> KEYCODE_ENTER
    0xFF08: 67,   # BackSpace -> KEYCODE_DEL
    0xFF09: 61,   # Tab -> KEYCODE_TAB
    0xFF1B: 111,  # Escape -> KEYCODE_ESCAPE
    0xFF51: 21,   # Left -> KEYCODE_DPAD_LEFT
    0xFF52: 19,   # Up -> KEYCODE_DPAD_UP
    0xFF53: 22,   # Right -> KEYCODE_DPAD_RIGHT
    0xFF54: 20,   # Down -> KEYCODE_DPAD_DOWN
    0xFFFF: 112,  # Delete -> KEYCODE_FORWARD_DEL
    0xFF50: 122,  # Home -> KEYCODE_MOVE_HOME
    0xFF57: 123,  # End -> KEYCODE_MOVE_END
    0xFF55: 92,   # Page_Up -> KEYCODE_PAGE_UP
    0xFF56: 93,   # Page_Down -> KEYCODE_PAGE_DOWN
    0xFF20: 62,   # space fallback
    0xFFC8: 224,  # F11 -> KEYCODE_WAKEUP
    0xFFC9: 26,   # F12 -> KEYCODE_POWER (screen off / lock)
}


class XSetWindowAttributes(ctypes.Structure):
    _fields_ = [
        ("background_pixmap", ctypes.c_ulong),
        ("background_pixel", ctypes.c_ulong),
        ("border_pixmap", ctypes.c_ulong),
        ("border_pixel", ctypes.c_ulong),
        ("bit_gravity", ctypes.c_int),
        ("win_gravity", ctypes.c_int),
        ("backing_store", ctypes.c_int),
        ("backing_planes", ctypes.c_ulong),
        ("backing_pixel", ctypes.c_ulong),
        ("save_under", ctypes.c_int),
        ("event_mask", ctypes.c_long),
        ("do_not_propagate_mask", ctypes.c_long),
        ("override_redirect", ctypes.c_int),
        ("colormap", ctypes.c_ulong),
        ("cursor", ctypes.c_ulong),
    ]


class XKeyEvent(ctypes.Structure):
    _fields_ = [
        ("type", ctypes.c_int),
        ("serial", ctypes.c_ulong),
        ("send_event", ctypes.c_int),
        ("display", ctypes.c_void_p),
        ("window", ctypes.c_ulong),
        ("root", ctypes.c_ulong),
        ("subwindow", ctypes.c_ulong),
        ("time", ctypes.c_ulong),
        ("x", ctypes.c_int),
        ("y", ctypes.c_int),
        ("x_root", ctypes.c_int),
        ("y_root", ctypes.c_int),
        ("state", ctypes.c_uint),
        ("keycode", ctypes.c_uint),
        ("same_screen", ctypes.c_int),
    ]


class XButtonEvent(ctypes.Structure):
    _fields_ = [
        ("type", ctypes.c_int),
        ("serial", ctypes.c_ulong),
        ("send_event", ctypes.c_int),
        ("display", ctypes.c_void_p),
        ("window", ctypes.c_ulong),
        ("root", ctypes.c_ulong),
        ("subwindow", ctypes.c_ulong),
        ("time", ctypes.c_ulong),
        ("x", ctypes.c_int),
        ("y", ctypes.c_int),
        ("x_root", ctypes.c_int),
        ("y_root", ctypes.c_int),
        ("state", ctypes.c_uint),
        ("button", ctypes.c_uint),
        ("same_screen", ctypes.c_int),
    ]


class XMotionEvent(ctypes.Structure):
    _fields_ = [
        ("type", ctypes.c_int),
        ("serial", ctypes.c_ulong),
        ("send_event", ctypes.c_int),
        ("display", ctypes.c_void_p),
        ("window", ctypes.c_ulong),
        ("root", ctypes.c_ulong),
        ("subwindow", ctypes.c_ulong),
        ("time", ctypes.c_ulong),
        ("x", ctypes.c_int),
        ("y", ctypes.c_int),
        ("x_root", ctypes.c_int),
        ("y_root", ctypes.c_int),
        ("state", ctypes.c_uint),
        ("is_hint", ctypes.c_char),
        ("same_screen", ctypes.c_int),
    ]


class XEvent(ctypes.Union):
    _fields_ = [
        ("type", ctypes.c_int),
        ("xkey", XKeyEvent),
        ("xbutton", XButtonEvent),
        ("xmotion", XMotionEvent),
        ("pad", ctypes.c_long * 24),
    ]


def log(msg):
    ts = time.strftime("%H:%M:%S")
    line = f"[{ts}] {msg}\n"
    sys.stderr.write(line)
    sys.stderr.flush()
    try:
        with open(LOG_PATH, "a", encoding="utf-8") as f:
            f.write(line)
    except Exception:
        pass


def load_x11():
    lib_path = ctypes.util.find_library("X11") or "libX11.so.6"
    x11 = ctypes.CDLL(lib_path)

    x11.XInitThreads.argtypes = []
    x11.XInitThreads.restype = ctypes.c_int

    x11.XOpenDisplay.argtypes = [ctypes.c_char_p]
    x11.XOpenDisplay.restype = ctypes.c_void_p

    x11.XDefaultScreen.argtypes = [ctypes.c_void_p]
    x11.XDefaultScreen.restype = ctypes.c_int

    x11.XRootWindow.argtypes = [ctypes.c_void_p, ctypes.c_int]
    x11.XRootWindow.restype = ctypes.c_ulong

    x11.XBlackPixel.argtypes = [ctypes.c_void_p, ctypes.c_int]
    x11.XBlackPixel.restype = ctypes.c_ulong

    x11.XCreateWindow.argtypes = [
        ctypes.c_void_p, ctypes.c_ulong, ctypes.c_int, ctypes.c_int,
        ctypes.c_uint, ctypes.c_uint, ctypes.c_uint, ctypes.c_int,
        ctypes.c_uint, ctypes.c_void_p, ctypes.c_ulong, ctypes.POINTER(XSetWindowAttributes)
    ]
    x11.XCreateWindow.restype = ctypes.c_ulong

    x11.XStoreName.argtypes = [ctypes.c_void_p, ctypes.c_ulong, ctypes.c_char_p]
    x11.XStoreName.restype = ctypes.c_int

    x11.XSelectInput.argtypes = [ctypes.c_void_p, ctypes.c_ulong, ctypes.c_long]
    x11.XSelectInput.restype = ctypes.c_int

    x11.XMapRaised.argtypes = [ctypes.c_void_p, ctypes.c_ulong]
    x11.XMapRaised.restype = ctypes.c_int

    x11.XDefaultGC.argtypes = [ctypes.c_void_p, ctypes.c_int]
    x11.XDefaultGC.restype = ctypes.c_void_p

    x11.XDefaultVisual.argtypes = [ctypes.c_void_p, ctypes.c_int]
    x11.XDefaultVisual.restype = ctypes.c_void_p

    x11.XDefaultDepth.argtypes = [ctypes.c_void_p, ctypes.c_int]
    x11.XDefaultDepth.restype = ctypes.c_int

    x11.XCreateImage.argtypes = [
        ctypes.c_void_p, ctypes.c_void_p, ctypes.c_uint, ctypes.c_int,
        ctypes.c_int, ctypes.c_void_p, ctypes.c_uint, ctypes.c_uint,
        ctypes.c_int, ctypes.c_int
    ]
    x11.XCreateImage.restype = ctypes.c_void_p

    x11.XPutImage.argtypes = [
        ctypes.c_void_p, ctypes.c_ulong, ctypes.c_void_p, ctypes.c_void_p,
        ctypes.c_int, ctypes.c_int, ctypes.c_int, ctypes.c_int,
        ctypes.c_uint, ctypes.c_uint
    ]
    x11.XPutImage.restype = ctypes.c_int

    x11.XFlush.argtypes = [ctypes.c_void_p]
    x11.XFlush.restype = ctypes.c_int

    x11.XConnectionNumber.argtypes = [ctypes.c_void_p]
    x11.XConnectionNumber.restype = ctypes.c_int

    x11.XPending.argtypes = [ctypes.c_void_p]
    x11.XPending.restype = ctypes.c_int

    x11.XNextEvent.argtypes = [ctypes.c_void_p, ctypes.POINTER(XEvent)]
    x11.XNextEvent.restype = ctypes.c_int

    x11.XLookupString.argtypes = [
        ctypes.POINTER(XKeyEvent), ctypes.c_char_p, ctypes.c_int,
        ctypes.POINTER(ctypes.c_ulong), ctypes.c_void_p
    ]
    x11.XLookupString.restype = ctypes.c_int

    return x11


def recv_exact(sock, n):
    buf = bytearray()
    while len(buf) < n:
        chunk = sock.recv(n - len(buf))
        if not chunk:
            raise EOFError(f"Socket closed after {len(buf)}/{n} bytes")
        buf.extend(chunk)
    return bytes(buf)


def connect_sockets():
    for attempt in range(40):
        s_ctl = None
        s_fb = None
        try:
            s_ctl = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            s_ctl.settimeout(10)
            s_ctl.connect("\x00scrcpy")

            s_fb = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            s_fb.settimeout(10)
            s_fb.connect("\x00mix4_fb")
            return s_fb, s_ctl
        except Exception:
            for s in (s_ctl, s_fb):
                if s:
                    try:
                        s.close()
                    except Exception:
                        pass
            if attempt == 39:
                raise
            time.sleep(0.25)
    raise RuntimeError("Could not connect to @scrcpy / @mix4_fb")


def main():
    x11 = load_x11()
    x11.XInitThreads()

    display_name = os.environ.get("DISPLAY", ":20").encode("utf-8")
    dpy = None
    for _ in range(20):
        dpy = x11.XOpenDisplay(display_name)
        if dpy:
            break
        time.sleep(0.25)
    if not dpy:
        raise RuntimeError(f"Cannot open X11 display {display_name!r}")

    screen = x11.XDefaultScreen(dpy)
    root = x11.XRootWindow(dpy, screen)
    visual = x11.XDefaultVisual(dpy, screen)
    depth = x11.XDefaultDepth(dpy, screen)
    gc = x11.XDefaultGC(dpy, screen)
    black = x11.XBlackPixel(dpy, screen)

    attrs = XSetWindowAttributes()
    attrs.background_pixel = black
    attrs.override_redirect = 1
    attrs.event_mask = (
        KeyPressMask | KeyReleaseMask |
        ButtonPressMask | ButtonReleaseMask |
        PointerMotionMask | ExposureMask
    )

    win = x11.XCreateWindow(
        dpy, root, 0, 0, TARGET_W, TARGET_H, 0,
        depth, 1, visual, CWOverrideRedirect | (1 << 1) | (1 << 11),
        ctypes.byref(attrs)
    )
    x11.XStoreName(dpy, win, WINDOW_TITLE.encode("utf-8")[:255])
    x11.XMapRaised(dpy, win)
    x11.XFlush(dpy)
    log(f"X11 window created on {display_name.decode()} ({TARGET_W}x{TARGET_H}, depth={depth})")

    frame_bytes = TARGET_W * TARGET_H * 4
    frame_buf = ctypes.create_string_buffer(frame_bytes)
    ximage = x11.XCreateImage(
        dpy, visual, depth, ZPixmap, 0,
        ctypes.cast(frame_buf, ctypes.c_void_p),
        TARGET_W, TARGET_H, 32, TARGET_W * 4
    )
    if not ximage:
        raise RuntimeError("XCreateImage failed")

    s_fb, s_ctl = connect_sockets()
    s_fb.settimeout(None)
    s_ctl.settimeout(None)
    dev_w = _env_int("DEV_W", 1080)
    dev_h = _env_int("DEV_H", 2400)
    log(f"Connected to @scrcpy (control) and @mix4_fb (root raw {TARGET_W}x{TARGET_H}); device {dev_w}x{dev_h}")

    stop_event = threading.Event()
    x11_lock = threading.Lock()
    ctl_lock = threading.Lock()
    state = {"dev_w": dev_w, "dev_h": dev_h, "touch_down": False, "frames": 0, "inputs": 0, "last_wake": 0.0, "last_move": 0.0}

    def send_ctl(payload):
        with ctl_lock:
            s_ctl.sendall(payload)

    def map_xy(x, y):
        x = max(0, min(TARGET_W - 1, x))
        y = max(0, min(TARGET_H - 1, y))
        sx = int(x * state["dev_w"] / TARGET_W)
        sy = int(y * state["dev_h"] / TARGET_H)
        return max(0, min(state["dev_w"] - 1, sx)), max(0, min(state["dev_h"] - 1, sy))

    def send_touch(action, x, y, pressure=0xFFFF):
        sx, sy = map_xy(x, y)
        pkt = struct.pack(
            ">BBqiiHHHII",
            TYPE_INJECT_TOUCH_EVENT, action, 0,
            sx, sy, state["dev_w"], state["dev_h"],
            pressure, 0, 0
        )
        send_ctl(pkt)

    def send_key(keycode, repeat=0, metastate=0):
        p0 = struct.pack(">BBiii", TYPE_INJECT_KEYCODE, ACTION_DOWN, keycode, repeat, metastate)
        p1 = struct.pack(">BBiii", TYPE_INJECT_KEYCODE, ACTION_UP, keycode, 0, metastate)
        send_ctl(p0 + p1)

    def send_scroll(x, y, vscroll):
        sx, sy = map_xy(x, y)
        pkt = struct.pack(
            ">BiiHHhhI",
            TYPE_INJECT_SCROLL_EVENT, sx, sy, state["dev_w"], state["dev_h"],
            0, vscroll, 0
        )
        send_ctl(pkt)

    def send_text(txt):
        raw = txt.encode("utf-8")
        if not raw:
            return
        pkt = struct.pack(">BI", TYPE_INJECT_TEXT, len(raw)) + raw
        send_ctl(pkt)

    def raw_blitter():
        try:
            while not stop_event.is_set():
                raw = recv_exact(s_fb, frame_bytes)
                ctypes.memmove(frame_buf, raw, frame_bytes)
                with x11_lock:
                    x11.XPutImage(dpy, win, gc, ximage, 0, 0, 0, 0, TARGET_W, TARGET_H)
                    x11.XFlush(dpy)
                state["frames"] += 1
                if state["frames"] == 1 or state["frames"] % 200 == 0:
                    log(f"Rendered frame #{state['frames']}")
        except Exception as e:
            if not stop_event.is_set():
                log(f"raw_blitter stopped: {e}")
            stop_event.set()

    t_blit = threading.Thread(target=raw_blitter, daemon=True)
    t_blit.start()

    # Wake screen once at startup so initial frame is captured immediately
    state["last_wake"] = time.monotonic()
    send_key(224)

    def handle_sig(signum, frame):
        stop_event.set()

    signal.signal(signal.SIGTERM, handle_sig)
    signal.signal(signal.SIGINT, handle_sig)

    x11_fd = x11.XConnectionNumber(dpy)
    ev = XEvent()
    key_buf = ctypes.create_string_buffer(32)
    keysym = ctypes.c_ulong()

    while not stop_event.is_set():
        rlist, _, _ = select.select([x11_fd], [], [], 0.1)
        if not rlist:
            continue
        while True:
            with x11_lock:
                pending = x11.XPending(dpy)
                if pending <= 0:
                    break
                x11.XNextEvent(dpy, ctypes.byref(ev))

            etype = ev.type
            if etype == Expose:
                with x11_lock:
                    x11.XPutImage(dpy, win, gc, ximage, 0, 0, 0, 0, TARGET_W, TARGET_H)
                    x11.XFlush(dpy)
            elif etype == ButtonPress:
                now = time.monotonic()
                if now - state["last_wake"] > 1.5:
                    state["last_wake"] = now
                    send_key(224)  # KEYCODE_WAKEUP (no-op if already awake)
                b = ev.xbutton
                state["inputs"] += 1
                if b.button == 1:
                    state["touch_down"] = True
                    send_touch(ACTION_DOWN, b.x, b.y, 0xFFFF)
                    log(f"Touch DOWN ({b.x},{b.y})")
                elif b.button == 3:
                    send_key(4)  # BACK
                    log("Right click -> KEYCODE_BACK")
                elif b.button == 2:
                    send_key(3)  # HOME
                    log("Middle click -> KEYCODE_HOME")
                elif b.button == 4:
                    send_scroll(b.x, b.y, 16384)
                elif b.button == 5:
                    send_scroll(b.x, b.y, -16384)
            elif etype == ButtonRelease:
                b = ev.xbutton
                if b.button == 1 and state["touch_down"]:
                    state["touch_down"] = False
                    state["inputs"] += 1
                    send_touch(ACTION_UP, b.x, b.y, 0)
                    log(f"Touch UP ({b.x},{b.y})")
            elif etype == MotionNotify:
                now = time.monotonic()
                if now - state["last_wake"] > 3.0:
                    state["last_wake"] = now
                    send_key(224)  # Wake screen on remote mouse movement
                m = ev.xmotion
                if state["touch_down"] and (now - state["last_move"] >= 0.03):
                    state["last_move"] = now
                    send_touch(ACTION_MOVE, m.x, m.y, 0xFFFF)
            elif etype == KeyPress:
                now = time.monotonic()
                if now - state["last_wake"] > 1.5:
                    state["last_wake"] = now
                    send_key(224)
                keysym.value = 0
                with x11_lock:
                    n = x11.XLookupString(ctypes.byref(ev.xkey), key_buf, 32, ctypes.byref(keysym), None)
                ks = keysym.value
                state["inputs"] += 1
                if ks in SPECIAL_KEYSYMS:
                    send_key(SPECIAL_KEYSYMS[ks])
                    log(f"Special key keysym={hex(ks)} -> android={SPECIAL_KEYSYMS[ks]}")
                elif n > 0:
                    raw_s = key_buf.raw[:n]
                    try:
                        txt = raw_s.decode("utf-8")
                    except Exception:
                        txt = ""
                    if txt and all(ord(c) >= 32 for c in txt):
                        send_text(txt)
                        log(f"Text input len={len(txt)}")
                    elif len(raw_s) == 1 and 1 <= raw_s[0] <= 26 and (ev.xkey.state & 4):
                        # Ctrl+A..Z
                        akc = 29 + raw_s[0] - 1
                        send_key(akc, 0, 0x3000)
                        log(f"Ctrl+key -> android={akc}")

    stop_event.set()
    for s in (s_fb, s_ctl):
        try:
            s.close()
        except Exception:
            pass
    log("Bridge exiting cleanly")


if __name__ == "__main__":
    main()
