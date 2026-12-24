#!/usr/bin/env python3
"""Shows a program's window from the container on a web page, with mouse and keyboard, for trying the client by hand. See try.sh.

try.py PORT PROGRAM ARGUMENTS...   The program runs on an X server without a real screen (Xvfb) and is started again when it is closed.
"""
import ctypes, json, os, struct, subprocess, sys, threading, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

port, command = int(sys.argv[1]), sys.argv[2:]
width, height = 1280, 860
folder = f"/tmp/try-{os.getpid()}"
os.makedirs(folder)
ready, told = os.pipe()
subprocess.Popen(["Xvfb", "-displayfd", str(told), "-screen", "0", f"{width}x{height}x24", "-fbdir", folder], stderr=subprocess.DEVNULL, pass_fds=[told])
os.close(told)
number = int(os.read(ready, 16))
os.environ.update(DISPLAY=f":{number}", GDK_BACKEND="x11", LIBGL_ALWAYS_SOFTWARE="1")

x, xt = ctypes.CDLL("libX11.so.6"), ctypes.CDLL("libXtst.so.6")
P, U = ctypes.c_void_p, ctypes.c_ulong
x.XOpenDisplay.restype = P
x.XStringToKeysym.restype = U
x.XKeysymToKeycode.argtypes, x.XKeysymToKeycode.restype = [P, U], ctypes.c_ubyte
x.XKeycodeToKeysym.argtypes, x.XKeycodeToKeysym.restype = [P, ctypes.c_ubyte, ctypes.c_int], U
x.XChangeKeyboardMapping.argtypes = [P, ctypes.c_int, ctypes.c_int, ctypes.POINTER(U), ctypes.c_int]
display = P(x.XOpenDisplay(None))


def keysym(character):
    code = ord(character)
    return code if 0x20 <= code < 0x100 else 0x01000000 + code


# Letters that the X server's US keyboard lacks get free keys: Russian ones now, others when they are typed.
free = [c for c in range(9, 255) if not any(x.XKeycodeToKeysym(display, c, i) for i in range(4))]
extra = {}


def give(low, high):
    code = free.pop(0)
    free.append(code)  # when all are used, the oldest is taken again
    for old in [k for k, v in extra.items() if v[0] == code]:
        del extra[old]
    x.XChangeKeyboardMapping(display, code, 2, (U * 2)(keysym(low), keysym(high)), 1)
    extra[low] = (code, False)
    if high != low:
        extra[high] = (code, True)


for letter in "абвгдеёжзийклмнопрстуфхцчшщъыьэюя":
    give(letter, letter.upper())
x.XSync(display, 0)
SHIFT, CTRL, ALT = (x.XKeysymToKeycode(display, x.XStringToKeysym(n)) for n in (b"Shift_L", b"Control_L", b"Alt_L"))
NAMES = {"Enter": "Return", "Backspace": "BackSpace", "Escape": "Escape", "Tab": "Tab", "Delete": "Delete", "ArrowLeft": "Left", "ArrowRight": "Right",
         "ArrowUp": "Up", "ArrowDown": "Down", "Home": "Home", "End": "End", "PageUp": "Prior", "PageDown": "Next", **{f"F{i}": f"F{i}" for i in range(1, 13)}}


def press(key, shift, ctrl, alt):
    if key in NAMES:
        code = x.XKeysymToKeycode(display, x.XStringToKeysym(NAMES[key].encode()))
    elif len(key) == 1:
        code = x.XKeysymToKeycode(display, keysym(key)) if ord(key) < 0x100 else 0
        if code and x.XKeycodeToKeysym(display, code, 0) == keysym(key):
            shift = shift and ctrl
        elif code:
            shift = True
        else:
            if key not in extra:
                give(key, key)
                x.XSync(display, 0)
                time.sleep(0.1)  # the program has to read the new keyboard first
            code, shift = extra[key]
    else:
        return
    codes = [c for c, held in ((CTRL, ctrl), (ALT, alt), (SHIFT, shift)) if held] + [code]
    for c in codes:
        xt.XTestFakeKeyEvent(display, c, 1, 0)
    for c in reversed(codes):
        xt.XTestFakeKeyEvent(display, c, 0, 0)


lock = threading.Lock()


def act(events):
    with lock:
        for what, *v in events:
            if what == "m":
                xt.XTestFakeMotionEvent(display, -1, int(v[0]), int(v[1]), 0)
            elif what == "b" and v[0] in (1, 2, 3, 4, 5, 6, 7):
                xt.XTestFakeButtonEvent(display, v[0], int(bool(v[1])), 0)
            elif what == "k":
                press(str(v[0]), *map(bool, v[1:4]))
            x.XSync(display, 0)


def picture():
    with open(f"{folder}/Xvfb_screen0", "rb") as f:
        data = f.read()
    header = struct.unpack(">25I", data[:100])
    start, line = header[0] + header[19] * 12, header[12]
    return data[start:start + line * height], line


seen = {}


def changes(viewer, fresh):
    old = None if fresh else seen.get(viewer)
    end = time.time() + 10
    while True:
        new, line = picture()
        if new != old:
            break
        if time.time() > end:
            return struct.pack("<III", 0, 0, line)
        time.sleep(0.03)
    top, bottom = 0, height
    if old:
        while new[top * line:(top + 1) * line] == old[top * line:(top + 1) * line]:
            top += 1
        while new[(bottom - 1) * line:bottom * line] == old[(bottom - 1) * line:bottom * line]:
            bottom -= 1
    if len(seen) > 8:
        seen.clear()
    seen[viewer] = new
    return struct.pack("<III", top, bottom, line) + new[top * line:bottom * line]


PAGE = """<!doctype html><meta charset=utf-8><title>AlkuGram для Linux</title>
<style>html,body{margin:0;height:100%;background:#222;overflow:hidden}canvas{display:block;margin:auto;max-width:100vw;max-height:100vh;outline:0}</style>
<canvas id=c width=W height=H tabindex=0></canvas><script>
const c=document.getElementById('c'),g=c.getContext('2d'),me=Math.random().toString(36).slice(2),H0={'X-Try':'1'};let q=[],busy=false,fresh=1
c.focus()
async function send(){if(busy)return;busy=true;while(q.length){const b=JSON.stringify(q);q=[];try{await fetch('/do',{method:'POST',headers:H0,body:b})}catch(e){}}busy=false}
function put(...e){if(e[0]=='m'&&q.length&&q[q.length-1][0]=='m')q.pop();q.push(e);send()}
function at(e){const r=c.getBoundingClientRect();put('m',(e.clientX-r.left)*c.width/r.width,(e.clientY-r.top)*c.height/r.height)}
const B=[1,2,3]
c.onpointermove=at
c.onpointerdown=e=>{c.focus();c.setPointerCapture(e.pointerId);at(e);put('b',B[e.button]||1,1);e.preventDefault()}
c.onpointerup=e=>{at(e);put('b',B[e.button]||1,0)}
c.oncontextmenu=e=>e.preventDefault()
let wx=0,wy=0
c.addEventListener('wheel',e=>{e.preventDefault();wx+=e.deltaX;wy+=e.deltaY;const s=40;while(Math.abs(wy)>=s){const n=wy>0?5:4;put('b',n,1);put('b',n,0);wy-=Math.sign(wy)*s}while(Math.abs(wx)>=s){const n=wx>0?7:6;put('b',n,1);put('b',n,0);wx-=Math.sign(wx)*s}},{passive:false})
addEventListener('keydown',e=>{if(e.metaKey&&'rRwWtTqQ'.includes(e.key))return;let k=e.key;if((e.ctrlKey||e.metaKey)&&/^Key/.test(e.code))k=e.code[3].toLowerCase();put('k',k,e.shiftKey,e.ctrlKey||e.metaKey,e.altKey&&e.key.length>1);e.preventDefault()})
async function watch(){for(;;){try{const a=await(await fetch('/screen?'+me+(fresh?'&fresh':''),{headers:H0})).arrayBuffer(),[t,b,l]=new Uint32Array(a,0,3)
if(b>t){const s=new Uint32Array(a,12),im=g.createImageData(c.width,b-t),d=new Uint32Array(im.data.buffer);const w=l/4;for(let y=0;y<b-t;y++)for(let i=0;i<c.width;i++){const p=s[y*w+i];d[y*c.width+i]=0xff000000|(p&0xff)<<16|p&0xff00|(p>>16)&0xff}g.putImageData(im,0,t)}fresh=0}catch(e){fresh=1;await new Promise(r=>setTimeout(r,1000))}}}
watch()</script>""".replace("width=W", f"width={width}").replace("height=H ", f"height={height} ")


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *a):
        pass

    def reply(self, body, kind="application/octet-stream", status=200):
        self.send_response(status)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    # Other web pages must not reach the window: only this address, and only requests with our own header (which a foreign page cannot add).
    def allowed(self, page=False):
        host = (self.headers.get("Host") or "").rsplit(":", 1)[0]
        if host in ("127.0.0.1", "localhost") and (page or self.headers.get("X-Try") == "1"):
            return True
        self.reply(b"", status=403)

    def do_GET(self):
        if self.path == "/":
            if self.allowed(page=True):
                self.reply(PAGE.encode(), "text/html; charset=utf-8")
        elif self.path.startswith("/screen?"):
            if self.allowed():
                viewer, _, fresh = self.path[8:].partition("&")
                self.reply(changes(viewer, bool(fresh)))
        else:
            self.reply(b"", status=404)

    def do_POST(self):
        body = self.rfile.read(int(self.headers.get("Content-Length") or 0))
        if self.allowed():
            act(json.loads(body))
            self.reply(b"")


def run():
    while not os.path.exists("/tmp/stop"):  # try.sh stop
        began = time.time()
        print("ended:", subprocess.run([*command, "--width", str(width), "--height", str(height)]).returncode, flush=True)
        time.sleep(1 if time.time() - began > 5 else 5)


threading.Thread(target=run, daemon=True).start()
ThreadingHTTPServer(("", port), Handler).serve_forever()
