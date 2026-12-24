#!/usr/bin/env python3
"""Drives a live AlkuGram window with real X11 pointer and key events, and takes pictures of the whole screen. In the build container:

live.py OUT_DIR PROGRAM ARGUMENTS... < STEPS

Steps, one a line: click X Y | double X Y | right X Y | move X Y | wheel X Y N (N < 0: up) | drag X Y X2 Y2 | hold X Y SECONDS | stall X Y SECONDS (a quick press while the
program stands still from just after its start) | key NAME (Return,
Escape, ctrl+f) | type TEXT | wait SECONDS | ready (the window has drawn) | shot NAME. Prints the program's memory and processor time at each shot.
"""
import ctypes, os, signal, struct, subprocess, sys, time, zlib

out, command = sys.argv[1], sys.argv[2:]
os.makedirs(out, exist_ok=True)
screen = f"/tmp/live-{os.getpid()}"
os.makedirs(screen)
width, height = 1500, 1000
ready, told = os.pipe() # Xvfb picks a free display itself: several of these may run at once
xvfb = subprocess.Popen(["Xvfb", "-displayfd", str(told), "-screen", "0", f"{width}x{height}x24", "-fbdir", screen], stderr=subprocess.DEVNULL, pass_fds=[told])
os.close(told)
number = int(os.read(ready, 16))
os.environ.update(DISPLAY=f":{number}", GDK_BACKEND="x11", LIBGL_ALWAYS_SOFTWARE="1")
log = open(os.path.join(out, "log.txt"), "w")
app = subprocess.Popen(command, stdout=log, stderr=subprocess.STDOUT)
x, xt = ctypes.CDLL("libX11.so.6"), ctypes.CDLL("libXtst.so.6")
x.XOpenDisplay.restype = ctypes.c_void_p
x.XStringToKeysym.restype = ctypes.c_ulong
x.XKeysymToKeycode.argtypes = [ctypes.c_void_p, ctypes.c_ulong]
x.XKeysymToKeycode.restype = ctypes.c_ubyte
x.XKeycodeToKeysym.argtypes = [ctypes.c_void_p, ctypes.c_ubyte, ctypes.c_int]
x.XKeycodeToKeysym.restype = ctypes.c_ulong
display = ctypes.c_void_p(x.XOpenDisplay(None))
at = [0, 0]


def flush():
    x.XSync(display, 0)


def move(px, py):
    start = list(at)
    for i in range(1, 9):
        xt.XTestFakeMotionEvent(display, -1, int(start[0] + (px - start[0]) * i / 8), int(start[1] + (py - start[1]) * i / 8), 0)
        flush()
        time.sleep(0.012)
    at[:] = [px, py]


def button(n, down):
    xt.XTestFakeButtonEvent(display, n, int(down), 0)
    flush()
    time.sleep(0.03)


def click(n=1):
    button(n, True)
    button(n, False)


def press(keysym, held=()):
    code = x.XKeysymToKeycode(display, keysym)
    if not code:
        raise SystemExit(f"no key for {keysym}")
    held = list(held)
    if x.XKeycodeToKeysym(display, code, 0) != keysym and x.XKeycodeToKeysym(display, code, 1) == keysym:
        held.append(x.XStringToKeysym(b"Shift_L"))
    codes = [x.XKeysymToKeycode(display, k) for k in held] + [code]
    for c in codes:
        xt.XTestFakeKeyEvent(display, c, 1, 0)
    for c in reversed(codes):
        xt.XTestFakeKeyEvent(display, c, 0, 0)
    flush()
    time.sleep(0.03)


MODIFIERS = {"ctrl": b"Control_L", "shift": b"Shift_L", "alt": b"Alt_L"}


def shot(name):
    with open(f"{screen}/Xvfb_screen0", "rb") as f:
        data = f.read()
    header = struct.unpack(">25I", data[:100])
    size, line, colours = header[0], header[12], header[19]
    start, rows = size + colours * 12, []
    for row in range(height):
        bgrx = data[start + row * line:start + row * line + width * 4]
        rgb = bytearray(width * 3)
        rgb[0::3], rgb[1::3], rgb[2::3] = bgrx[2::4], bgrx[1::4], bgrx[0::4]
        rows.append(b"\0" + bytes(rgb))
    chunk = lambda kind, body: struct.pack(">I", len(body)) + kind + body + struct.pack(">I", zlib.crc32(kind + body))
    with open(f"{out}/{name}.png", "wb") as f:
        f.write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(b"".join(rows), 6)) + chunk(b"IEND", b""))
    with open(f"/proc/{app.pid}/status") as f:
        memory = next(int(l.split()[1]) // 1024 for l in f if l.startswith("VmRSS"))
    with open(f"/proc/{app.pid}/stat") as f:
        fields = f.read().rsplit(")", 1)[1].split()
    print(f"{name}: {memory} MB, {(int(fields[11]) + int(fields[12])) / os.sysconf('SC_CLK_TCK'):.1f} s of processor", flush=True)


code = 0
try:
    for line in sys.stdin:
        line = line.rstrip("\n")
        if not line or line.startswith("#"):
            continue
        if app.poll() is not None:
            print(f"DIED before '{line}': exit {app.returncode}")
            code = 1
            break
        what, _, rest = line.partition(" ")
        n = [float(v) for v in rest.split()] if what in ("click", "double", "right", "move", "wheel", "drag", "hold", "stall", "wait") else []
        if what == "wait":
            time.sleep(n[0])
        elif what == "ready": # the first frame, which a busy machine takes its time over; then two seconds to settle
            for _ in range(180):
                with open(f"{screen}/Xvfb_screen0", "rb") as f:
                    f.seek(-width * height * 2, 2)
                    row = f.read(width * 4)
                    if any(any(row[c::4]) for c in range(3)):
                        break
                time.sleep(0.5)
            time.sleep(2)
        elif what in ("click", "double", "right", "move"):
            move(n[0], n[1])
            time.sleep(0.08)
            for _ in range({"double": 2, "move": 0}.get(what, 1)):
                click(3 if what == "right" else 1)
        elif what == "wheel":
            move(n[0], n[1])
            for _ in range(int(abs(n[2]))):
                click(5 if n[2] > 0 else 4)
        elif what == "drag":
            move(n[0], n[1])
            button(1, True)
            for i in range(1, 11):
                time.sleep(0.05)
                move(n[0] + (n[2] - n[0]) * i / 10, n[1] + (n[3] - n[1]) * i / 10)
            time.sleep(0.2)
            button(1, False)
        elif what == "hold":
            move(n[0], n[1])
            button(1, True)
            time.sleep(n[2])
            button(1, False)
        elif what == "stall":
            move(n[0], n[1])
            time.sleep(0.08)
            button(1, True)
            time.sleep(0.12)
            os.kill(app.pid, signal.SIGSTOP)
            time.sleep(0.05)
            button(1, False)
            time.sleep(n[2])
            os.kill(app.pid, signal.SIGCONT)
        elif what == "key":
            *held, name = rest.split("+")
            press(x.XStringToKeysym(name.encode()), [x.XStringToKeysym(MODIFIERS[h]) for h in held])
        elif what == "type":
            for c in rest:
                press(ord(c))
        elif what == "shot":
            shot(rest)
        else:
            raise SystemExit(f"unknown step: {line}")
finally:
    if app.poll() is None:
        app.terminate()
        try:
            app.wait(5)
        except subprocess.TimeoutExpired:
            app.kill()
            print("did not end by itself within 5 s")
    xvfb.terminate()
    log.close()
sys.exit(code)
