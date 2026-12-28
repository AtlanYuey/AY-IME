"""A WebDAV server with the files of another device, while the app is tested in the simulator (docs/CLOUD.md).

    python cloud.py <port> <folder for the log>

Prints its address and the sync password. GET /words tells what the phone has written; GET /say makes
the other device learn one more word.
"""
import base64, hashlib, http.server, json, os, struct, sys, time, urllib.parse, zlib
from cryptography.hazmat.primitives import hashes
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from cryptography.hazmat.primitives.kdf.hkdf import HKDF

PORT, LOG = int(sys.argv[1]), open(os.path.join(sys.argv[2], "cloud.txt"), "a", buffering=1)
PASSWORD, ME = "ABCDEFGHJKLMNPQRSTUF", "0123456789abcdef"
LOGIN = "Basic " + base64.b64encode("ayu:gutes pass".encode()).decode()
key = lambda info, n: HKDF(hashes.SHA256(), n, b"AY-IME cloud v1", info.encode()).derive(PASSWORD.encode())
folders, files, mine = {"/dav"}, {}, [("yuè yǐng dié yī ", "月影蝶衣", 6)]


def write(kind, rows):
    name = f"{ME}.{kind}.ayw"
    text = json.dumps({"v": 1, "tick": 50, "time": int(time.time() * 1000), "name": "书房电脑"}, ensure_ascii=False) + "\n"
    raw, nonce = (text + "".join("\t".join(map(str, r)) + "\n" for r in rows)).encode(), os.urandom(12)
    small = zlib.compressobj(9, zlib.DEFLATED, -15)
    payload = b"\1" + struct.pack("<I", len(raw)) + small.compress(raw) + small.flush()
    files["/dav/AY-IME/" + name] = b"AYW1" + key("check", 4) + nonce + AESGCM(key(name, 32)).encrypt(nonce, payload, None)


def read(name, data):
    assert data[:8] == b"AYW1" + key("check", 4), "another password"
    payload = AESGCM(key(name, 32)).decrypt(data[8:20], data[20:], None)
    text = zlib.decompress(payload[5:], -15) if payload[0] else payload[5:]
    assert struct.unpack("<I", payload[1:5])[0] == len(text)
    return text.decode()


class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, form, *args): print(time.strftime("%H:%M:%S"), self.command, self.path[:120], *args[1:2], file=LOG)

    def reply(self, code, body=b""):
        self.send_response(code)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def answer(self):
        body, url = self.rfile.read(int(self.headers.get("Content-Length") or 0)), urllib.parse.urlparse(self.path)
        path = urllib.parse.unquote(url.path).rstrip("/")
        if path == "/words":
            told = "".join(read(p.rsplit("/", 1)[1], d) for p, d in sorted(files.items()) if ME not in p)
            return self.reply(200, told.encode())
        if path == "/say":
            q = dict(urllib.parse.parse_qsl(url.query))
            write("new", [(q["code"], q["word"], 4)])
            return self.reply(200)
        if self.headers.get("Authorization") != LOGIN: return self.reply(401)
        parent = path.rsplit("/", 1)[0]
        if self.command == "PROPFIND":
            if path not in folders: return self.reply(404)
            out = f'<?xml version="1.0"?><D:multistatus xmlns:D="DAV:"><D:response><D:href>{path}/</D:href></D:response>'
            for p, d in files.items():
                out += (f'<D:response><D:href>{p}</D:href><D:propstat><D:prop><D:getetag>"{hashlib.md5(d).hexdigest()}"</D:getetag>'
                        f"<D:getcontentlength>{len(d)}</D:getcontentlength></D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>")
            return self.reply(207, (out + "</D:multistatus>").encode())
        if self.command == "MKCOL":
            if parent not in folders: return self.reply(409)
            folders.add(path)
            return self.reply(201)
        if self.command == "PUT":
            if parent not in folders: return self.reply(409)
            files[path] = body
            print(path, repr(read(path.rsplit("/", 1)[1], body)[:2000]), file=LOG)
            return self.reply(201)
        if path not in files: return self.reply(404)
        if self.command == "DELETE":
            del files[path]
            return self.reply(204)
        self.reply(200, files[path])

    do_GET = do_PUT = do_DELETE = do_PROPFIND = do_MKCOL = answer


folders.add("/dav/AY-IME")
write("all", mine)
server = http.server.ThreadingHTTPServer(("127.0.0.1", PORT), Handler)
print(f"http://127.0.0.1:{PORT}/dav {PASSWORD}", flush=True)
sys.stdout.close()
server.serve_forever()
