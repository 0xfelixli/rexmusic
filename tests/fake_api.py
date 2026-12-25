#!/usr/bin/env python3
"""测试用的假音乐服务：只在本机监听，回答 api.lua 用到的那几个接口，播放地址指向一段本地生成的静音。
用法：fake_api.py 目录   端口写到 目录/port，收到的请求记到 目录/requests.log
目录里放一个 down 文件，所有请求就回 500（模拟服务挂了）；放一个 slow 文件，取播放地址就慢 1.5 秒。"""
import json, math, os, struct, sys, time, wave
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

DIR = sys.argv[1]
TONE = os.path.join(DIR, "tone.wav")
SECONDS = float(os.environ.get("TONE_SECONDS", "3"))

with wave.open(TONE, "wb") as w:
    w.setnchannels(1); w.setsampwidth(2); w.setframerate(8000)
    w.writeframes(b"".join(struct.pack("<h", int(200 * math.sin(2 * math.pi * 440 * i / 8000))) for i in range(int(8000 * SECONDS))))

def song(i, name, artist, fee=0):
    return {"id": i, "name": name, "ar": [{"name": artist}], "al": {"name": "Test Album"}, "dt": int(SECONDS * 1000), "fee": fee}

SONGS = [song(101, "First Song", "Alpha"), song(102, "Second Song", "Beta"), song(103, "Members Only", "Gamma", 1),
         song(104, "Third Song", "Delta"), song(105, "Broken Song", "Epsilon"),
         song(2163210456789, "Big Id Song", "Zeta"), song(107, "晴天 \x1b[31mred", "周杰伦")]
MANY = [song(1000 + i, "Number %d" % i, "Counter") for i in range(1, 61)]
PLAYLISTS = {1: ("Test Chart", SONGS), 2: ("Long List", MANY), 3: ("Empty List", []), 4: ("Just Members", [SONGS[2]])}
LYRIC = "[00:00.00]line zero\n[00:01.00]line one\n[00:02.00]line two\n"
TRANSLATED = "[00:01.00]translated one\n"

class Handler(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_GET(self):
        u = urlparse(self.path)
        q = {k: v[0] for k, v in parse_qs(u.query).items()}
        with open(os.path.join(DIR, "requests.log"), "a") as f:
            f.write(u.path + " " + json.dumps(q, ensure_ascii=False) + "\n")
        if os.path.exists(os.path.join(DIR, "down")):
            self.send_response(500); self.end_headers(); return
        self.cookies = []
        self.signed_in = "MUSIC_U=fake-session" in (self.headers.get("Cookie") or "") and not os.path.exists(os.path.join(DIR, "session_expired"))
        body = self.answer(u.path, q)
        data = json.dumps(body).encode()
        self.send_response(200)
        for c in self.cookies: self.send_header("Set-Cookie", c)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)
    def answer(self, path, q):
        # 扫码登录：目录里放 qr_scanned / qr_confirmed / qr_expired 文件来假装手机上的动作
        if path == "/api/login/qrcode/unikey":
            n = len([l for l in open(os.path.join(DIR, "requests.log")) if l.startswith("/api/login/qrcode/unikey")])
            return {"code": 200, "unikey": "test-key-%d" % n}
        if path == "/api/login/qrcode/client/login":
            def has(name): return os.path.exists(os.path.join(DIR, name))
            if has("qr_expired"):
                os.remove(os.path.join(DIR, "qr_expired"))
                return {"code": 800, "message": "expired"}
            if has("qr_confirmed"):
                self.cookies.append("MUSIC_U=fake-session; Path=/; HttpOnly")
                return {"code": 803, "message": "ok"}
            return {"code": 802 if has("qr_scanned") else 801}
        if path == "/api/nuser/account/get":
            return {"code": 200, "profile": {"userId": 42, "nickname": "Tester"} if self.signed_in else None}
        if path == "/api/logout":
            self.cookies.append("MUSIC_U=; Path=/; Max-Age=0")
            return {"code": 200}
        if path == "/api/user/playlist":
            if not self.signed_in: return {"code": 301}
            return {"code": 200, "playlist": [{"id": 1, "name": "My Favourites", "trackCount": 7}, {"id": 2, "name": "Long List", "trackCount": 60}]}
        if path == "/api/v3/discovery/recommend/songs":
            if not self.signed_in: return {"code": 301}
            return {"code": 200, "data": {"dailySongs": SONGS[:2]}}
        if path == "/api/toplist":
            return {"code": 200, "list": [{"id": i, "name": n, "updateFrequency": "daily", "trackCount": len(s)} for i, (n, s) in PLAYLISTS.items()]}
        if path in ("/api/personalized/playlist",):
            return {"code": 200, "result": [{"id": 2, "name": "Long List", "trackCount": 60}]}
        if path == "/api/playlist/list":
            return {"code": 200, "playlists": [{"id": 1, "name": "Test Chart", "trackCount": len(SONGS)}]}
        if path == "/api/v6/playlist/detail":
            name, songs = PLAYLISTS.get(int(q.get("id", 0)), (None, None))
            if name is None: return {"code": 404}
            # 像真的一样：只给前 50 首的完整信息，其余只有 id
            return {"code": 200, "playlist": {"name": name, "tracks": songs[:50], "trackIds": [{"id": s["id"]} for s in songs]}}
        if path == "/api/v3/song/detail":
            ids = {x["id"] for x in json.loads(q.get("c", "[]"))}
            return {"code": 200, "songs": [s for s in SONGS + MANY if s["id"] in ids]}
        if path == "/api/cloudsearch/pc":
            text, kind = q.get("s", "").lower(), q.get("type", "1")
            if kind == "1000": return {"code": 200, "result": {"playlists": [{"id": 1, "name": "Test Chart", "trackCount": len(SONGS)}]}}
            if kind == "10": return {"code": 200, "result": {"albums": [{"id": 9, "name": "Test Album", "artist": {"name": "Alpha"}}]}}
            if kind == "100": return {"code": 200, "result": {"artists": [{"id": 8, "name": "Alpha"}]}}
            return {"code": 200, "result": {"songs": [s for s in SONGS if text in s["name"].lower()]}}
        if path == "/api/artist/top/song": return {"code": 200, "songs": SONGS[:1]}
        if path.startswith("/api/v1/album/"): return {"code": 200, "songs": SONGS[:2], "album": {"name": "Test Album"}}
        if path == "/api/song/enhance/player/url":
            if os.path.exists(os.path.join(DIR, "slow")): time.sleep(1.5)
            i = int(json.loads(q.get("ids", "[0]"))[0])
            url = "file://" + TONE
            if i == 103 and not self.signed_in: url = None  # 会员歌曲：登录了才给地址
            if i == 105: url = "file:///nonexistent/broken.mp3"
            return {"code": 200, "data": [{"id": i, "url": url, "br": 320000, "type": "mp3"}]}
        if path == "/api/song/lyric":
            if q.get("id") == "102": return {"code": 200, "lrc": {"lyric": ""}}
            return {"code": 200, "lrc": {"lyric": LYRIC}, "tlyric": {"lyric": TRANSLATED}}
        return {"code": 404}

server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
with open(os.path.join(DIR, "port.tmp"), "w") as f: f.write(str(server.server_address[1]))
os.rename(os.path.join(DIR, "port.tmp"), os.path.join(DIR, "port"))
server.serve_forever()
