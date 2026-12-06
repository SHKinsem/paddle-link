"""Serve the 桨板曲线 web build on http://localhost:8010 and open it in Edge.

Web Bluetooth only works on https or on localhost, so the page is served locally. Keep this window
open while using the page; close it to stop. Recordings are kept by the browser for this address
(http://localhost:8010), so always use the same port. Standard library only.
"""
import http.server
import os
import socket
import subprocess
import sys
import threading
import webbrowser

PORT = int(sys.argv[1]) if len(sys.argv) > 1 else 8010
URL = f"http://localhost:{PORT}/"
ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "web")

# Windows may map .js / .wasm to odd types in the registry; set them explicitly.
TYPES = {
    ".html": "text/html; charset=utf-8",
    ".js": "text/javascript; charset=utf-8",
    ".mjs": "text/javascript; charset=utf-8",
    ".json": "application/json",
    ".wasm": "application/wasm",
    ".png": "image/png",
    ".otf": "font/otf",
    ".ttf": "font/ttf",
    ".bin": "application/octet-stream",
    ".symbols": "text/plain",
}


class Handler(http.server.SimpleHTTPRequestHandler):
    def __init__(self, *a, **kw):
        super().__init__(*a, directory=ROOT, **kw)

    def guess_type(self, path):
        return TYPES.get(os.path.splitext(path)[1].lower()) or super().guess_type(path)

    def end_headers(self):
        self.send_header("Cache-Control", "no-cache")  # a new version shows up on reload
        super().end_headers()

    def log_message(self, fmt, *args):
        pass


def open_browser():
    if os.name == "nt":
        try:
            subprocess.Popen(["cmd", "/c", "start", "", "msedge", URL])
            return
        except OSError:
            pass
    webbrowser.open(URL)


def port_busy():
    with socket.socket() as s:
        return s.connect_ex(("127.0.0.1", PORT)) == 0


if __name__ == "__main__":
    if not os.path.isfile(os.path.join(ROOT, "index.html")):
        sys.exit(f"没有找到网页文件：{ROOT}\\index.html")
    if port_busy():
        print(f"{URL} 已经在运行（多半是之前开的窗口），直接打开浏览器。")
        open_browser()
        sys.exit(0)
    server = http.server.ThreadingHTTPServer(("127.0.0.1", PORT), Handler)
    print(f"桨板曲线网页版：{URL}")
    print("用 Edge 或 Chrome 打开；这个窗口开着网页才能用，关掉窗口就停止。")
    threading.Timer(0.5, open_browser).start()
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
