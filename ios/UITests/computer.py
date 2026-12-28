"""Stands in for the Windows edition while the app is tested in the simulator (docs/SYNC.md).

    python computer.py <port> <folder for the log>

Prints the pairing link. Copies a text a few seconds after pairing and another one whenever it
gets one from the phone, and writes down everything it hears.
"""
import base64, hashlib, json, os, socket, struct, sys, threading, time
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from cryptography.hazmat.primitives.kdf.hkdf import HKDF

PORT, LOG = int(sys.argv[1]), open(os.path.join(sys.argv[2], "computer.txt"), "a", buffering=1)
ME, NAME = "0" * 31 + "1", "书房电脑"
secret, key = os.urandom(32), ec.generate_private_key(ec.SECP256R1())
b64 = lambda b: base64.b64encode(b).decode()
hkdf = lambda ikm, salt, info, n: HKDF(algorithm=hashes.SHA256(), length=n, salt=salt, info=info).derive(ikm)
now = lambda: int(time.time() * 1000)
clip_id = lambda text: hashlib.sha256(text.encode()).hexdigest()[:16]
point = key.public_key().public_bytes(serialization.Encoding.X962, serialization.PublicFormat.UncompressedPoint)

news = threading.Condition()
members = {ME: dict(id=ME, name=NAME, kind="pc", key=b64(point), a=["127.0.0.1"], p=PORT, sn="", joined=0, removed=0, updated=now())}
clips = {}
version = 1


def log(*what):
    print(time.strftime("%H:%M:%S"), *what, file=LOG)


def copy(text, sender=ME, at=None):
    with news:
        clips[clip_id(text)] = dict(text=text, time=at or max([now()] + [c["time"] + 1 for c in clips.values()]), **{"from": sender})
        news.notify_all()


def member_key(peer):
    theirs = ec.EllipticCurvePublicKey.from_encoded_point(ec.SECP256R1(), base64.b64decode(members[peer]["key"]))
    return hkdf(hashlib.sha256(key.exchange(ec.ECDH(), theirs)).digest(), b"AY-IME member v1", "|".join(sorted([ME, peer])).encode(), 32)


def hear(heard):
    global version
    for m in heard:
        if m["id"] != ME and m != members.get(m["id"]):
            m["joined"] = max(m["joined"], members.get(m["id"], m)["joined"])
            members[m["id"]] = m
            version += 1


def answer(r, peer):
    op = r["op"]
    if op == "pair":
        r["member"]["joined"] = now()
        members[ME]["joined"] = members[ME]["joined"] or now()
        hear(r["members"] + [r["member"]])
        threading.Timer(4, copy, ["电脑上刚复制的一句话"]).start()
        return dict(ok=True, name=NAME, members=list(members.values()))
    if op == "ping":
        hear(r.get("members", []))
        return dict(ok=True, name=NAME, clipboard=True, dictionary=False, ai=True, members=list(members.values()), mv=version)
    if op == "ai.sync":
        # This computer keeps its personal words on the server of cloud.py; the phone takes that over.
        cloud = dict(kind="webdav", modified=now() - 1000, url="http://127.0.0.1:47998/dav", user="ayu", **{"pass": "gutes pass"},
                     password="ABCDEFGHJKLMNPQRSTUF")
        log("ai.sync", sorted(r), (r.get("cloud") or {}).get("kind"))
        return dict(ok=True, services=r.get("services"), prefs=r.get("prefs"), cloud=cloud, account=False, av=1)
    if op == "clip.sync":
        for c in r.get("items") or []:
            if clip_id(c["text"]) not in clips:
                log("copied on the phone:", c["text"])
                copy(c["text"], c["from"], c["time"])
        have, known = r["have"], {**r["have"], **(r.get("seen") or {})}
        with news:
            find = lambda: ([c for i, c in clips.items() if c["time"] > known.get(i, 0)], [i for i in have if i not in clips])
            news.wait_for(lambda: any(find()), r.get("wait") or 0)
            items, want = find()
        return dict(ok=True, items=items, want=want, mv=version, av=1)
    return dict(ok=False, error="unknown-op")


def serve(s):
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
        peer = hello["id"]
        link = hkdf(secret, b"AY-IME pair v1", f"{ME}|{peer}".encode(), 32) if hello["pair"] else member_key(peer)
        nonce = os.urandom(16)
        write(json.dumps(dict(v=1, id=ME, nonce=b64(nonce))).encode())
        keys = hkdf(link, base64.b64decode(hello["nonce"]) + nonce, b"AY-IME session v1", 64)
        rx, tx, n = AESGCM(keys[:32]), AESGCM(keys[32:]), 0
        while True:
            count = b"\0" * 4 + struct.pack(">Q", n)
            request = json.loads(rx.decrypt(count, read(), None))
            reply = answer(request, peer)
            log(request["op"], "->", json.dumps(reply, ensure_ascii=False)[:160])
            write(tx.encrypt(count, json.dumps(reply).encode(), None))
            n += 1
    except (EOFError, ConnectionError):
        pass
    except Exception as e:
        log("error", repr(e))


listener = socket.create_server(("127.0.0.1", PORT))
s = base64.urlsafe_b64encode(secret).decode().rstrip("=")
print(f"ayime://pair?v=1&id={ME}&n=%E4%B9%A6%E6%88%BF%E7%94%B5%E8%84%91&sn=&a=127.0.0.1&p={PORT}&s={s}", flush=True)
while True:
    threading.Thread(target=serve, args=[listener.accept()[0]], daemon=True).start()
