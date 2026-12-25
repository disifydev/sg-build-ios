# Файлы с Range, как /api/files на сервере. Считает запросы без Range: плеер через RelayMedia обязан просить кусками.
import http.server, os, re
MIME = {"ogg": "audio/ogg", "m4a": "audio/mp4", "mp4": "video/mp4"}
class H(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def do_GET(s):
        p = os.path.join(os.path.dirname(os.path.abspath(__file__)), os.path.basename(s.path.rstrip("/")))
        d = open(p, "rb").read(); m = re.match(r"bytes=(\d+)-(\d*)", s.headers.get("Range") or "")
        a, b = (int(m[1]), min(len(d) - 1, int(m[2] or len(d) - 1))) if m else (0, len(d) - 1)
        s.send_response(206 if m else 200); s.send_header("Content-Type", MIME[p.rsplit(".", 1)[1]])
        if m: s.send_header("Content-Range", f"bytes {a}-{b}/{len(d)}")
        s.send_header("Content-Length", str(b - a + 1)); s.end_headers(); s.wfile.write(d[a:b + 1])
    def log_message(s, *a): pass
http.server.ThreadingHTTPServer(("127.0.0.1", 9555), H).serve_forever()
