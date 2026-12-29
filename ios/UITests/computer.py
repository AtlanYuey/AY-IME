"""Stands in for the Windows edition while the app is tested in the simulator (docs/SYNC.md).

    python computer.py <port> <folder for the log>

Prints the pairing link of 书房电脑. It copies a text a few seconds after pairing and another one
whenever it gets one from the phone, and writes down everything it hears. 客厅电脑, on the next port,
belongs to its group but has never heard of the phone: it lets the phone in when 书房电脑 vouches for it.
"""
import base64, hashlib, hmac, json, os, socket, struct, sys, threading, time
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from cryptography.hazmat.primitives.kdf.hkdf import HKDF

PORT, LOG = int(sys.argv[1]), open(os.path.join(sys.argv[2], "computer.txt"), "a", buffering=1, encoding="utf-8")
b64 = lambda b: base64.b64encode(b).decode()
hkdf = lambda ikm, salt, info, n: HKDF(algorithm=hashes.SHA256(), length=n, salt=salt, info=info).derive(ikm)
now = lambda: int(time.time() * 1000)
clip_id = lambda text: hashlib.sha256(text.encode()).hexdigest()[:16]
introduced = lambda m, joined: f"AY-IME intro v1|{m['id']}|{m['key']}|{int(joined)}".encode()


class Computer:
    def __init__(self, me, name, port):
        self.me, self.name, self.port = me, name, port
        self.secret, self.key = os.urandom(32), ec.generate_private_key(ec.SECP256R1())
        point = self.key.public_key().public_bytes(serialization.Encoding.X962, serialization.PublicFormat.UncompressedPoint)
        self.members = {me: dict(id=me, name=name, kind="pc", key=b64(point), a=["127.0.0.1"], p=port, sn="", joined=1000, removed=0, updated=now())}
        self.news, self.clips, self.version = threading.Condition(), {}, 1

    def log(self, *what):
        print(time.strftime("%H:%M:%S"), self.name, *what, file=LOG)

    def copy(self, text, sender=None, at=None):
        with self.news:
            newest = max([now()] + [c["time"] + 1 for c in self.clips.values()])
            self.clips[clip_id(text)] = dict(text=text, time=at or newest, **{"from": sender or self.me})
            self.news.notify_all()

    def member_key(self, peer):
        theirs = ec.EllipticCurvePublicKey.from_encoded_point(ec.SECP256R1(), base64.b64decode(self.members[peer]["key"]))
        shared = hashlib.sha256(self.key.exchange(ec.ECDH(), theirs)).digest()
        return hkdf(shared, b"AY-IME member v1", "|".join(sorted([self.me, peer])).encode(), 32)

    def hear(self, heard):
        for m in heard:
            if m["id"] != self.me and m != self.members.get(m["id"]):
                m["joined"] = max(m["joined"], self.members.get(m["id"], m)["joined"])
                self.members[m["id"]] = m
                self.version += 1

    def answer(self, r, peer):
        op = r["op"]
        if op == "pair":
            r["member"]["joined"] = joined = now()
            self.hear(r["members"] + [r["member"]])
            threading.Timer(4, self.copy, ["电脑上刚复制的一句话"]).start()
            macs = {m: b64(hmac.new(self.member_key(m), introduced(r["member"], joined), "sha256").digest())
                    for m in self.members if m not in (self.me, peer)}
            return dict(ok=True, name=self.name, members=list(self.members.values()), intro=dict(joined=joined, macs=macs))
        if op == "ping":
            self.hear(r.get("members", []))
            return dict(ok=True, name=self.name, clipboard=True, dictionary=False, ai=True, sharesSettings=True,
                        members=list(self.members.values()), mv=self.version)
        if op == "ai.sync":
            # This computer keeps its personal words on the server of cloud.py; the phone takes that over.
            cloud = dict(kind="webdav", modified=now() - 1000, url="http://127.0.0.1:47998/dav", user="ayu", **{"pass": "gutes pass"},
                         password="ABCDEFGHJKLMNPQRSTUF")
            self.log("ai.sync", sorted(r), [c["kind"] for c in r.get("clouds") or []], sorted(r.get("settings") or {}))
            settings = {"keyboard.toolbarAlignment": dict(v="leading", t=now() - 1000)}
            return dict(ok=True, services=r.get("services"), prefs=r.get("prefs"), clouds=[cloud], settings=settings, account=False, av=1)
        if op == "clip.sync":
            for c in r.get("items") or []:
                if clip_id(c["text"]) not in self.clips:
                    self.log("copied on the phone:", c["text"])
                    self.copy(c["text"], c["from"], c["time"])
            have, known = r["have"], {**r["have"], **(r.get("seen") or {})}
            with self.news:
                find = lambda: ([c for i, c in self.clips.items() if c["time"] > known.get(i, 0)], [i for i in have if i not in self.clips])
                self.news.wait_for(lambda: any(find()), r.get("wait") or 0)
                items, want = find()
            return dict(ok=True, items=items, want=want, mv=self.version, av=1)
        return dict(ok=False, error="unknown-op")

    def key_for(self, hello):
        peer, ticket = hello["id"], hello.get("intro")
        if hello["pair"]:
            return hkdf(self.secret, b"AY-IME pair v1", f"{self.me}|{peer}".encode(), 32)
        if peer not in self.members and ticket:
            proof = hmac.new(self.member_key(ticket["by"]), introduced(hello["member"], ticket["joined"]), "sha256").digest()
            if hmac.compare_digest(proof, base64.b64decode(ticket["mac"])):
                self.log("introduced by", self.members[ticket["by"]]["name"])
                self.hear([hello["member"]])
        return self.member_key(peer) if peer in self.members else None

    def serve(self, s):
        def need(n):
            data = b""
            while len(data) < n:
                part = s.recv(n - len(data))
                if not part:
                    raise EOFError
                data += part
            return data
        read = lambda: need(struct.unpack(">I", need(4))[0])
        write = lambda b: s.sendall(struct.pack(">I", len(b)) + b)
        try:
            hello = json.loads(read())
            link = self.key_for(hello)
            if not link:
                self.log("a stranger")
                return write(json.dumps(dict(v=1, error="unpaired")).encode())
            nonce = os.urandom(16)
            write(json.dumps(dict(v=1, id=self.me, nonce=b64(nonce))).encode())
            keys = hkdf(link, base64.b64decode(hello["nonce"]) + nonce, b"AY-IME session v1", 64)
            rx, tx, n = AESGCM(keys[:32]), AESGCM(keys[32:]), 0
            while True:
                count = b"\0" * 4 + struct.pack(">Q", n)
                request = json.loads(rx.decrypt(count, read(), None))
                reply = self.answer(request, hello["id"])
                self.log(request["op"], "->", json.dumps(reply, ensure_ascii=False)[:160])
                write(tx.encrypt(count, json.dumps(reply).encode(), None))
                n += 1
        except (EOFError, ConnectionError):
            pass
        except Exception as e:
            self.log("error", repr(e))

    def listen(self):
        listener = socket.create_server(("127.0.0.1", self.port))

        def accept():
            while True:
                threading.Thread(target=self.serve, args=[listener.accept()[0]], daemon=True).start()
        threading.Thread(target=accept).start()


study, living = Computer("0" * 31 + "1", "书房电脑", PORT), Computer("0" * 31 + "2", "客厅电脑", PORT + 1)
study.members[living.me], living.members[study.me] = dict(living.members[living.me]), dict(study.members[study.me])
study.listen()
living.listen()
s = base64.urlsafe_b64encode(study.secret).decode().rstrip("=")
print(f"ayime://pair?v=1&id={study.me}&n=%E4%B9%A6%E6%88%BF%E7%94%B5%E8%84%91&sn=&a=127.0.0.1&p={PORT}&s={s}", flush=True)
