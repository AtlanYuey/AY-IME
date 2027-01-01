"""Devices with a common cloud storage and in one group, against the installed input method
(docs/CLOUD.md, docs/SYNC.md). Needs `cryptography`, and cloud.py next to it or in ios/UITests;
AYIMEPipeTest.exe next to it to type.

    python together.py

The storage holds what another computer wrote: words, settings, an AI service, a tablet of its group
and the address of a second storage.
"""
import base64, hashlib, hmac, json, os, re, socket, struct, subprocess, sys, time, urllib.parse, urllib.request
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from cryptography.hazmat.primitives.kdf.hkdf import HKDF

sys.stdout.reconfigure(encoding="utf-8", line_buffering=True)
HERE = os.path.dirname(os.path.abspath(__file__))
CLOUD = next(p for p in (os.path.join(HERE, "cloud.py"), os.path.join(HERE, "../../ios/UITests/cloud.py")) if os.path.exists(p))
DATA = os.path.join(os.environ["APPDATA"], "AY-IME")
SETTINGS = os.path.join(DATA, "settings.json")
PORT = 47998
failed = []
b64 = lambda b: base64.b64encode(b).decode()
now = lambda: int(time.time() * 1000)


def check(what, ok, more=""):
    print(("ok     " if ok else "FAILED ") + what, "" if ok else str(more)[:1500])
    if not ok:
        failed.append(what)


def until(what, find, seconds=40):
    end, found = time.time() + seconds, None
    while time.time() < end:
        try:
            found = find()
        except (OSError, ValueError, KeyError, IndexError, StopIteration) as e:
            found = None
            last = repr(e)
        else:
            last = found
        if found:
            check(what, True)
            return found
        time.sleep(0.5)
    check(what, False, last)
    return None


# ---------------------------------------------------------------- the engine

sid = re.search(r"S-1-[\d-]+", subprocess.run(["whoami", "/user"], capture_output=True, text=True).stdout).group()


def ask(cmd, **more):
    for _ in range(40):
        try:
            with open(rf"\\.\pipe\AYIME.{sid}.control", "r+b", buffering=0) as pipe:
                pipe.write(json.dumps({"cmd": cmd, **more}).encode())
                return json.loads(pipe.read(4 << 20))
        except OSError:
            time.sleep(0.25)
    raise OSError("the engine does not answer")


def settings():
    with open(SETTINGS, encoding="utf-8-sig") as f:
        return json.load(f)


def change(**sections):   # as the settings window does it
    tree = settings() if os.path.exists(SETTINGS) else {}
    for section, values in sections.items():
        tree.setdefault(section, {}).update(values)
    with open(SETTINGS + ".new", "w", encoding="utf-8") as f:
        json.dump(tree, f)
    os.replace(SETTINGS + ".new", SETTINGS)


def typed(letters):
    out = subprocess.run([os.path.join(HERE, "AYIMEPipeTest.exe"), "--type", letters], capture_output=True, text=True, encoding="utf-8", timeout=60).stdout
    print("      ", letters, "->", out.strip())
    return out.strip().removeprefix("typed: ")


def cloud(path):
    return urllib.request.urlopen(f"http://127.0.0.1:{PORT}/{path}", timeout=10).read().decode()


# ---------------------------------------------------------------- a phone

def hkdf(ikm, salt, info, n):
    return HKDF(algorithm=hashes.SHA256(), length=n, salt=salt, info=info).derive(ikm)


class Phone:
    def __init__(self, name):
        self.id, self.name = os.urandom(16).hex(), name
        self.private = ec.generate_private_key(ec.SECP256R1())
        point = self.private.public_key().public_bytes(serialization.Encoding.X962, serialization.PublicFormat.UncompressedPoint)
        self.member = dict(id=self.id, name=name, kind="phone", key=b64(point), a=[], p=0, sn="", joined=0, removed=0, updated=now())

    def key(self, other):
        theirs = ec.EllipticCurvePublicKey.from_encoded_point(ec.SECP256R1(), base64.b64decode(other["key"]))
        secret = hashlib.sha256(self.private.exchange(ec.ECDH(), theirs)).digest()
        return hkdf(secret, b"AY-IME member v1", "|".join(sorted([self.id, other["id"]])).encode(), 32)

    def vouch(self, newcomer, joined, to):
        text = f"AY-IME intro v1|{newcomer['id']}|{newcomer['key']}|{joined}".encode()
        return dict(by=self.id, joined=joined, mac=b64(hmac.new(self.key(to), text, "sha256").digest()))

    def connect(self, key, pair=False, **more):
        """None, or what the computer says instead."""
        self.socket = socket.create_connection(("127.0.0.1", self.port), 10)
        nonce = os.urandom(16)
        self.write(json.dumps(dict(v=1, op="hello", id=self.id, nonce=b64(nonce), pair=pair, m=1, **more)).encode())
        answer = json.loads(self.read())
        if "error" in answer:
            self.socket.close()
            return answer
        keys = hkdf(key, nonce + base64.b64decode(answer["nonce"]), b"AY-IME session v1", 64)
        self.tx, self.rx, self.n = AESGCM(keys[:32]), AESGCM(keys[32:]), 0
        return None

    def write(self, data):
        self.socket.sendall(struct.pack(">I", len(data)) + data)

    def read(self):
        def need(n):
            data = b""
            while len(data) < n:
                part = self.socket.recv(n - len(data))
                if not part:
                    raise EOFError
                data += part
            return data
        return need(struct.unpack(">I", need(4))[0])

    def ask(self, op, **more):
        count = b"\0" * 4 + struct.pack(">Q", self.n)
        self.n += 1
        self.write(self.tx.encrypt(count, json.dumps(dict(op=op, **more)).encode(), None))
        return json.loads(self.rx.decrypt(count, self.read(), None))

    def pair(self, url):
        q = dict(urllib.parse.parse_qsl(urllib.parse.urlparse(url).query))
        self.port = int(q["p"])
        secret = base64.urlsafe_b64decode(q["s"] + "=" * (-len(q["s"]) % 4))
        refused = self.connect(hkdf(secret, b"AY-IME pair v1", f"{q['id']}|{self.id}".encode(), 32), pair=True)
        return refused or self.ask("pair", name=self.name, member=self.member, members=[self.member])


# ----------------------------------------------------------------

server = subprocess.Popen([sys.executable, CLOUD, str(PORT), os.environ.get("RUNNER_TEMP", HERE)], stdout=subprocess.PIPE, text=True, encoding="utf-8")
address, password = server.stdout.readline().split()
change(sync=dict(enabled=True), input=dict(fixTypos=False))
try:
    until("sharing is on", lambda: ask("sync.status")["listening"])

    print("--- the storage")
    answer = ask("cloud.connect", kind="webdav", url=address, user="ayu", **{"pass": "gutes pass"})
    check("asks for the password of the others", answer.get("error") == "need-password", answer)
    answer = ask("cloud.connect", password=password)
    check("connected", answer.get("ok"), answer)
    until("the second storage came with the configuration", lambda: len(ask("cloud.get")["accounts"]) == 2)
    until("the settings too", lambda: settings()["input"]["faces"] is False and settings()["appearance"]["fontFamily"] == "os")
    until("the AI service", lambda: any(s["name"] == "书房的服务" for s in ask("ai.get")["services"]))
    until("the group", lambda: any(d["name"] == "客厅 iPad" for d in ask("sync.status")["devices"]))
    until("the own configuration in both", lambda: all(
        json.loads(cloud("config" + at))["settings"]["input.fixTypos"]["v"] is False for at in ("", "?in=/dav2")))
    until("both are read and written", lambda: all(a["lastSync"] and not a["error"] for a in ask("cloud.get")["accounts"]), 150)
    until("a word of the first storage is in the second", lambda: "月颖蝶漪" in cloud("words?in=/dav2"), 90)
    until("and is typed", lambda: typed("yueyingdieyi") == "月颖蝶漪")

    print("--- a change here")
    change(windows=dict(cornerRadius=9))
    until("is told to both", lambda: all(
        json.loads(cloud("config" + at))["settings"]["windows.cornerRadius"]["v"] == 9 for at in ("", "?in=/dav2")), 30)
    mine = json.loads(cloud("config"))
    check("nothing else is", "sync.enabled" not in mine["settings"] and "account" not in mine, mine)

    print("--- the group")
    first, second, third = Phone("第一台"), Phone("第二台"), Phone("第三台")
    status = ask("sync.pair")
    url = status["pairing"]["url"]
    answer = first.pair(url)
    check("a phone joins", answer.get("ok"), answer)
    pairing = ask("sync.status")["pairing"]
    check("the next code is ready", pairing["active"] and pairing["url"] != url and pairing["joined"] == ["第一台"], pairing)
    try:
        again = third.pair(url)
    except (EOFError, OSError):
        again = None   # it does not understand a word of what was sent with the old code
    check("the old one is used up", not (again and again.get("ok")), again)
    pc = next(m for m in answer["members"] if m["kind"] == "pc" and m["id"] == urllib.parse.parse_qs(urllib.parse.urlparse(url).query)["id"][0])
    ping = first.ask("ping", members=[first.member], strange=True)
    check("it shares its settings", ping.get("sharesSettings") is True, ping)
    check("it vouches for the phone to the tablet", "1" * 32 in ping.get("intro", {}).get("macs", {}), ping)
    shared = first.ask("ai.sync", settings={"windows.transparency": dict(v=33, t=now())}, clouds=[])
    check("settings on the wire", shared["settings"]["windows.cornerRadius"]["v"] == 9 and len(shared["clouds"]) == 2, shared)
    until("a setting from the phone", lambda: settings()["windows"]["transparency"] == 33)

    second.port = third.port = first.port
    check("a stranger is not let in", second.connect(second.key(pc)) == dict(v=1, error="unpaired"))
    joined = now()
    ticket = first.vouch(second.member, joined, pc)
    check("nor with the word of nobody", second.connect(second.key(pc), member=second.member, intro=dict(ticket, by=third.id)) is not None)
    check("nor with another key", third.connect(third.key(pc), member=dict(third.member, id=third.id), intro=ticket) is not None)
    check("somebody the group vouches for is", second.connect(second.key(pc), member=second.member, intro=ticket) is None)
    check("and talks to it", second.ask("ping", members=[]).get("ok"))
    ask("sync.remove", id=second.id)
    check("removed, it stays out", second.connect(second.key(pc), member=second.member, intro=ticket) == dict(v=1, error="unpaired", removed=True))

    print("--- leaving")
    account = next(a for a in ask("cloud.get")["accounts"] if a["url"].endswith("/dav"))
    check("off on this computer", not next(a for a in ask("cloud.on", id=account["id"], on=False)["accounts"] if a["id"] == account["id"])["on"])
    ask("cloud.on", id=account["id"], on=True)
    check("disconnected", ask("cloud.disconnect", id=account["id"]).get("ok"))
    check("the other one stays", [a["url"][-5:] for a in ask("cloud.get")["accounts"]] == ["/dav2"])
    until("the others hear of it", lambda: any(c.get("deleted") for c in json.loads(cloud("config"))["clouds"]))
    until("in the other storage, too", lambda: any(c.get("deleted") for c in json.loads(cloud("config?in=/dav2"))["clouds"]))
    until("its notes are gone", lambda: not os.path.exists(os.path.join(DATA, "cloud", account["id"])))
finally:
    server.kill()
    for a in ask("cloud.get").get("accounts", []):
        ask("cloud.disconnect", id=a["id"])
    change(sync=dict(enabled=False), input=dict(faces=True, fixTypos=True), appearance=dict(fontFamily="system"), windows=dict(cornerRadius=14, transparency=60))
print("FAILED: " + ", ".join(failed) if failed else "OK: together")
sys.exit(1 if failed else 0)
