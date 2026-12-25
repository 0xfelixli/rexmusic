-- 音乐从哪来：网易云音乐网页版用的那些接口。搜歌、排行榜、歌单、歌词、播放地址都从这里取，登录和账号里的东西也在这里。
-- 每个函数成功返回结果，失败返回 nil 和一句给人看的原因（要登录的接口还多一个 301）。
-- 请求用 curl 发，等它的时间不算在回调的 1 秒限制里。
-- 没登录能听的是免费的歌；会员专享的歌拿不到播放地址，播放器会跳过。

local engine = require("rexmusic.engine")

local settings = rex.settings or {}
local REAL = "https://music.163.com"
local BASE = ((settings.api or REAL):gsub("/+$", ""))
local UA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36"

local A = {}

-- 登录有两种：
--   扫码登录（view.lua 里的 Sign in）：服务发下来的 cookie 存在状态目录的 cookies.txt 里，只有自己能读，之后每个请求带上它。
--   settings.cookie_file：指向一个你自己放的文件，里面是浏览器里登录后的 Cookie（一行）。设了它就只用它，
--   登录、退出都不归这里管（A.fixed_session）。
-- 插件只读这两个文件，不去别处找登录信息。A.user 是登录的人 { id, name }，没登录是 nil
local JAR = engine.dir .. "/cookies.txt"

local function read(path)
  local file = path and io.open(path, "rb")
  if not file then return "" end
  local text = file:read("*a") or ""
  file:close()
  return text
end

-- 52 位十六进制的随机设备号
local function new_device()
  local file = io.open("/dev/urandom", "rb")
  local bytes = file and file:read(26) or ""
  if file then file:close() end
  return (bytes:gsub(".", function(c) return string.format("%02X", c:byte()) end))
end

local cookie = read(settings.cookie_file):gsub("%s+$", "")
if cookie == "" then cookie = nil end
A.fixed_session = cookie ~= nil

-- 手上有没有登录凭据（不等于它还有效：那要问了服务才知道）
function A.has_session()
  return cookie ~= nil or read(JAR):find("\tMUSIC_U\t", 1, true) ~= nil
end

function A.signed_in()
  return A.user ~= nil or cookie ~= nil
end

-- 第一次用之前先把 cookies.txt 备好：只让自己读写，并且带上 sDeviceId（一个随机的设备号，登录用的二维码里也要写它）。
-- 文件是 curl 的 cookie 格式，一行一个，用 tab 分开：域名、含不含子域名、路径、是否只走 https、过期时间、名字、值
local device
local function jar()
  if device then return JAR end
  engine.mkdir(engine.dir)
  local text = read(JAR)
  device = text:match("\tsDeviceId\t(%x+)")
  if not device then
    device = new_device()
    local file = io.open(JAR, "a")
    if file then
      if text == "" then file:write("# Netscape HTTP Cookie File\n") end
      file:write(table.concat({ BASE:match("//([^/:]+)"), "FALSE", "/", "FALSE", "2147483647", "sDeviceId", device }, "\t"), "\n")
      file:close()
    end
  end
  rex.exec({ "/bin/chmod", "600", JAR }, { timeout = 5 })
  return JAR
end

-- 现在手上的 cookie，拼成请求头里的样子（名字=值; 名字=值）
local function cookies()
  if cookie then return cookie end
  local seen, out = {}, {}
  for line in read(jar()):gmatch("[^\n]+") do
    -- 只给服务自己看的 cookie，行首多一个 #HttpOnly_
    local name, value = line:gsub("^#HttpOnly_", ""):match("^[^#\t][^\t]*\t[^\t]*\t[^\t]*\t[^\t]*\t[^\t]*\t([^\t]+)\t(.*)$")
    if name and not seen[name] then
      seen[name] = true
      out[#out + 1] = name .. "=" .. value
    end
  end
  return table.concat(out, "; ")
end

-- 登录后服务发的一个校验值，改账号里的东西时要原样带回去
local function csrf()
  return ("; " .. cookies()):match("; __csrf=([^;%s]+)") or ""
end

local function enc(s)
  return (tostring(s):gsub("[^%w%-_%.~]", function(c) return string.format("%%%02X", c:byte()) end))
end

-- 接口里的 id 是很大的整数，Lua 直接转成字符串会变成科学计数法
local function sid(n)
  if type(n) == "number" then return string.format("%.0f", n) end
  return tostring(n or "")
end
A.sid = sid

-- 发一个请求，返回服务回的 JSON。地址、cookie、数据都写在给 curl 的配置里，从标准输入给它，不出现在命令行上。
--   body：要 POST 的表单；没有就是 GET
--   extra：这一次多带的 cookie（"名字=值; 名字=值"，可以是空的）。给了它就把 cookie 直接写进请求头，这次服务发回来的 cookie 不存
--   any_code：服务回的 code 不是 200 也把内容交回去（扫码登录用 800 到 803 表示进度）
local function fetch(url, body, extra, any_code)
  local function quote(v) return '"' .. tostring(v):gsub("%c", ""):gsub('[\\"]', "\\%0") .. '"' end
  local config = { "url = " .. quote(url), "user-agent = " .. quote(UA), "header = " .. quote("Referer: " .. REAL) }
  if cookie or extra then
    config[#config + 1] = "header = " .. quote("Cookie: " .. cookies() .. (extra and extra ~= "" and "; " .. extra or ""))
  else
    local file = jar()
    config[#config + 1] = "cookie = " .. quote(file)
    config[#config + 1] = "cookie-jar = " .. quote(file)
  end
  if body then config[#config + 1] = "data = " .. quote(body) end
  local r, err = rex.exec({ "/usr/bin/curl", "-s", "-m", "12", "-K", "-" }, { timeout = 15, stdin = table.concat(config, "\n") .. "\n" })
  if not r then return nil, "Could not run curl: " .. tostring(err) end
  if not r.ok then return nil, "No answer from the music service (check the network)" end
  local ok, data = pcall(rex.json.decode, r.stdout or "")
  if not ok or type(data) ~= "table" then return nil, "The music service sent something unreadable" end
  if data.code == 301 then
    return nil, "This needs you to sign in" .. (A.user and " again: the sign-in has expired" or ""), 301
  end
  if data.code and data.code ~= 200 and not any_code then
    return nil, "The music service refused the request (code " .. sid(data.code) .. ")"
  end
  return data
end

-- 问一个接口，像网页版那样把数据加密了再 POST（加密的办法见 engine/engine.swift）。path 不带前面的 /weapi。
-- opts：cookies 这一次多带的 cookie；query 接在地址后面的参数；host 这个接口在真的服务上用的另一个域名
local function call(path, data, opts)
  opts = opts or {}
  data = data or {}
  data.csrf_token = csrf()
  local body, err = engine.weapi(rex.json.encode(data))
  if not body then return nil, err end
  local base = opts.host and BASE == REAL and opts.host or BASE
  return fetch(base .. "/weapi" .. path .. (opts.query or ""), body, opts.cookies)
end

-- 扫码登录的两个接口不加密，直接 GET：这样登录是用真的手机扫过、确认能成的
local function get(path, params, any_code)
  local query = {}
  for _, p in ipairs(params or {}) do query[#query + 1] = enc(p[1]) .. "=" .. enc(p[2]) end
  return fetch(BASE .. path .. (#query > 0 and "?" .. table.concat(query, "&") or ""), nil, nil, any_code)
end

local function names(list)
  local out = {}
  for _, x in ipairs(type(list) == "table" and list or {}) do
    if type(x) == "table" and type(x.name) == "string" and x.name ~= "" then out[#out + 1] = x.name end
  end
  return table.concat(out, " / ")
end

-- 各个接口里的歌长得不一样（ar/al/dt 或 artists/album/duration），统一成：
-- { id, name, artists, album, dur（秒）, fee（1 = 会员专享）, pic（封面图的地址，可能没有） }
local function track(s)
  if type(s) ~= "table" or not s.id then return nil end
  local album = s.al or s.album
  return {
    id = sid(s.id), name = tostring(s.name or "?"), artists = names(s.ar or s.artists),
    album = type(album) == "table" and tostring(album.name or "") or "",
    dur = math.floor((tonumber(s.dt or s.duration) or 0) / 1000), fee = tonumber(s.fee) or 0,
    pic = type(album) == "table" and type(album.picUrl) == "string" and album.picUrl or nil,
  }
end

local function tracks(list)
  local out = {}
  for _, s in ipairs(type(list) == "table" and list or {}) do
    local t = track(s)
    if t then out[#out + 1] = t end
  end
  return out
end

local function playlists(list)
  local out = {}
  for _, p in ipairs(type(list) == "table" and list or {}) do
    if type(p) == "table" and p.id then
      out[#out + 1] = { id = sid(p.id), name = tostring(p.name or "?"), count = tonumber(p.trackCount), note = p.updateFrequency,
        liked = p.specialType == 5 or nil }
    end
  end
  return out
end

function A.charts()
  local d, err = call("/toplist")
  if not d then return nil, err end
  return playlists(d.list)
end

function A.recommended()
  local d, err = call("/personalized/playlist", { limit = "40", total = "true", n = "1000" })
  if not d then return nil, err end
  return playlists(d.result)
end

function A.popular()
  local d, err = call("/playlist/list", { cat = "全部", order = "hot", limit = "50", offset = "0", total = "true" })
  if not d then return nil, err end
  return playlists(d.playlists)
end

-- 歌单里的歌，最多 1000 首。接口一次只给一部分歌的完整信息，剩下的只有 id，分批补上
function A.playlist(id)
  local d, err, code = call("/v6/playlist/detail", { id = id, n = "1000", s = "8" })
  if not d then return nil, err, code end
  local p = type(d.playlist) == "table" and d.playlist or {}
  local list = tracks(p.tracks)
  local have = {}
  for _, t in ipairs(list) do have[t.id] = true end
  local missing = {}
  for _, x in ipairs(type(p.trackIds) == "table" and p.trackIds or {}) do
    local tid = type(x) == "table" and sid(x.id) or ""
    if tid ~= "" and not have[tid] and #list + #missing < 1000 then missing[#missing + 1] = tid end
  end
  for from = 1, #missing, 200 do
    local c = {}
    for i = from, math.min(#missing, from + 199) do c[#c + 1] = '{"id":' .. missing[i] .. "}" end
    local more = call("/v3/song/detail", { c = "[" .. table.concat(c, ",") .. "]" })
    for _, t in ipairs(tracks(more and more.songs)) do list[#list + 1] = t end
  end
  return { id = sid(id), name = tostring(p.name or "Playlist"), tracks = list }
end

local SEARCH = { songs = 1, albums = 10, artists = 100, playlists = 1000 }
-- kind：songs、playlists、albums、artists
function A.search(text, kind)
  local d, err = call("/cloudsearch/pc", { s = text, type = tostring(SEARCH[kind] or 1), limit = "60", offset = "0", total = "true" })
  if not d then return nil, err end
  local r = type(d.result) == "table" and d.result or {}
  if kind == "playlists" then return playlists(r.playlists) end
  if kind == "albums" or kind == "artists" then
    local out = {}
    for _, x in ipairs(type(r[kind]) == "table" and r[kind] or {}) do
      if type(x) == "table" and x.id then
        out[#out + 1] = { id = sid(x.id), name = tostring(x.name or "?"), note = kind == "albums" and names({ x.artist }) or nil }
      end
    end
    return out
  end
  return tracks(r.songs)
end

function A.artist(id)
  local d, err = call("/artist/top/song", { id = id })
  if not d then return nil, err end
  return tracks(d.songs)
end

function A.album(id)
  local d, err = call("/v1/album/" .. enc(id))
  if not d then return nil, err end
  return tracks(d.songs)
end

-- 音质从低到高。label 是给人看的；服务给不了要的那一档（没登录、不是会员、这首歌没有）就给它有的最高一档
A.LEVELS = {
  { name = "standard", label = "128k" }, { name = "higher", label = "192k" }, { name = "exhigh", label = "320k" },
  { name = "lossless", label = "lossless" }, { name = "hires", label = "hi-res" },
}

-- 一首歌现在能用的播放地址。地址二十分钟左右过期，所以每次要放的时候现取。level 是 A.LEVELS 里的 name。
-- 成功返回地址和 { br 码率, kind 格式, level 实际给的那一档 }。
-- 失败返回 nil、原因、哪一种："network" 是没问到（等会儿再试可能就好了），"unavailable" 是这首歌就是放不了
function A.url(id, level)
  local d, err = call("/song/enhance/player/url/v1", { ids = "[" .. id .. "]", level = level or "exhigh", encodeType = "flac" })
  if not d then return nil, err, "network" end
  local x = type(d.data) == "table" and d.data[1] or nil
  local url = type(x) == "table" and type(x.url) == "string" and x.url or nil
  if not url or url == "" then
    return nil, "This song is not available without a subscription or in this region", "unavailable"
  end
  -- 试听片段不算能放
  if type(x.freeTrialInfo) == "table" then
    return nil, "Only a preview of this song is available without a subscription", "unavailable"
  end
  -- 给的是 http 地址，同一个地址换成 https 也能取
  url = url:gsub("^http://([%w%-%.]+%.music%.126%.net/)", "https://%1")
  return url, { br = tonumber(x.br), kind = x.type, level = x.level }
end

-- 一首歌的封面图地址。列表里没带的（比如以前存下的队列）用这个补
function A.cover_url(id)
  local d = call("/v3/song/detail", { c = '[{"id":' .. id .. "}]" })
  local t = d and tracks(d.songs)[1]
  return t and t.pic
end

-- 歌词原文和翻译，都是 LRC 文本；没有就是空字符串
function A.lyric(id)
  local d, err = call("/song/lyric", { id = id, lv = "-1", tv = "-1", kv = "-1", rv = "-1" })
  if not d then return nil, err end
  local function text(x) return type(x) == "table" and type(x.lyric) == "string" and x.lyric or "" end
  return { lrc = text(d.lrc), tr = text(d.tlyric) }
end

-- ---------- 登录 ----------

-- 要一个扫码登录用的 key。手机上的网易云音乐扫 A.qr_text(key) 编成的二维码
function A.qr_key()
  local d, err = get("/api/login/qrcode/unikey", { { "type", 1 } })
  if not d then return nil, err end
  if type(d.unikey) ~= "string" or d.unikey == "" then return nil, "The music service gave no sign-in code" end
  return d.unikey
end

-- 二维码里写的登录链接。chainId 是新版 App 要的：没有它，手机扫了不会有任何反应。
-- 它的样子是 v1_设备号_web_login_毫秒时间，设备号就是 cookie 里的 sDeviceId
function A.qr_text(key)
  jar()
  return "https://music.163.com/login?codekey=" .. key
    .. "&chainId=" .. string.format("v1_%s_web_login_%.0f", device, rex.time.now() * 1000)
end

-- 扫得怎么样了："waiting" 还没扫，"scanned" 扫了、等手机上点确认，"done" 登录好了（cookie 已经存下），"expired" 二维码过期了
local QR = { [800] = "expired", [801] = "waiting", [802] = "scanned", [803] = "done" }
function A.qr_check(key)
  local d, err = get("/api/login/qrcode/client/login", { { "key", key }, { "type", 1 } }, true)
  if not d then return nil, err end
  return QR[d.code] or "waiting"
end

-- 现在登录的是谁：{ id, name }；没登录返回 false（问到了，但没有人）；没问到返回 nil 和原因
function A.account()
  local d, err = call("/nuser/account/get")
  if not d then return nil, err end
  local p = type(d.profile) == "table" and d.profile or nil
  if not p or not p.userId then
    A.user = nil
    return false
  end
  A.user = { id = sid(p.userId), name = tostring(p.nickname or "you") }
  return A.user
end

-- 退出：告诉服务这次登录作废，再把存的 cookie 删掉
function A.sign_out()
  if not cookie then
    call("/logout")
    os.remove(JAR)
    device = nil
  end
  A.user = nil
end

-- ---------- 账号里的东西（都要登录） ----------

-- 登录的人自己的歌单（建的和收藏的）。「我喜欢的音乐」那个带 liked = true
function A.my_playlists()
  if not A.user then return nil, "Sign in first" end
  local d, err, code = call("/user/playlist", { uid = A.user.id, limit = "200", offset = "0", includeVideo = "true" })
  if not d then return nil, err, code end
  return playlists(d.playlist)
end

-- 每日推荐的歌
function A.daily()
  local d, err, code = call("/v3/discovery/recommend/songs")
  if not d then return nil, err, code end
  return tracks(type(d.data) == "table" and d.data.dailySongs or nil)
end

-- 账号里收藏了哪些歌：返回 { [id] = true } 和一共几首
function A.liked_ids()
  if not A.user then return nil, "Sign in first" end
  local d, err, code = call("/song/like/get", { uid = A.user.id })
  if not d then return nil, err, code end
  local set, n = {}, 0
  for _, id in ipairs(type(d.ids) == "table" and d.ids or {}) do
    set[sid(id)], n = true, n + 1
  end
  return set, n
end

-- 收藏或者取消收藏一首歌，改的是账号里的「我喜欢的音乐」。这个接口要装成桌面客户端才认
function A.like(id, on)
  local d, err, code = call("/radio/like", { trackId = id, alg = "itembased", time = "3", like = on and "true" or "false" },
    { cookies = "os=pc; appver=2.7.1.198277" })
  if not d then return nil, err, code end
  return true
end

-- 「我喜欢的音乐」这个歌单的 id。问到一次就记着，换了人再重新问
local liked_pid
function A.liked_playlist()
  if liked_pid and liked_pid.user == (A.user and A.user.id) then return liked_pid.id end
  local lists, err, code = A.my_playlists()
  if not lists then return nil, err, code end
  local mine = lists[1]
  for _, p in ipairs(lists) do
    if p.liked then mine = p break end
  end
  if not mine then return nil, "Your account has no liked songs yet" end
  liked_pid = { id = mine.id, user = A.user.id }
  return mine.id
end

-- 「我喜欢的音乐」里的歌
function A.liked_tracks()
  local pid, err, code = A.liked_playlist()
  if not pid then return nil, err, code end
  local r, why, c = A.playlist(pid)
  if not r then return nil, why, c end
  return r.tracks
end

-- 私人 FM：服务按你的口味挑的歌，一次给几首，放完了再要
function A.fm()
  local d, err, code = call("/v1/radio/get")
  if not d then return nil, err, code end
  return tracks(d.data)
end

-- 私人 FM 里「不要再放这首」
function A.fm_trash(id)
  local d, err, code = call("/radio/trash/add", { songId = id }, { query = "?alg=RT&songId=" .. enc(id) .. "&time=25" })
  if not d then return nil, err, code end
  return true
end

-- 心动模式：从「我喜欢的音乐」（歌单 pid）里的一首歌出发，服务接着挑相近的歌
function A.heartbeat(id, pid)
  local d, err, code = call("/playmode/intelligence/list",
    { songId = id, type = "fromPlayOne", playlistId = pid, startMusicId = id, count = "1" })
  if not d then return nil, err, code end
  local list = {}
  for _, x in ipairs(type(d.data) == "table" and d.data or {}) do
    list[#list + 1] = type(x) == "table" and x.songInfo or nil
  end
  return tracks(list)
end

-- 云盘里自己传的歌
function A.cloud()
  local d, err, code = call("/v1/cloud/get", { limit = "200", offset = "0" }, { cookies = "os=pc" })
  if not d then return nil, err, code end
  local list = {}
  for _, x in ipairs(type(d.data) == "table" and d.data or {}) do
    local s = type(x) == "table" and x.simpleSong or nil
    if type(s) == "table" then
      -- 没对上曲库的歌只有上传时的文件信息
      if not s.name then s.name = x.songName end
      if type(s.ar) ~= "table" or not s.ar[1] or not s.ar[1].name then s.ar = { { name = x.artist } } end
      if type(s.al) ~= "table" or not s.al.name then s.al = { name = x.album } end
      list[#list + 1] = s
    end
  end
  return tracks(list)
end

-- 告诉服务听了一首歌（听歌记录、听歌排行、推荐都靠它）：听的是哪首、从哪个歌单来的、听了几秒
function A.scrobble(id, source, seconds)
  local logs = rex.json.encode(rex.json.array({ { action = "play", json = {
    download = 0, ["end"] = "playend", id = id, sourceId = source or "", time = math.floor(seconds), type = "song", wifi = 1, source = "list",
  } } }))
  local d, err, code = call("/feedback/weblog", { logs = logs },
    { host = "https://clientlogusf.music.163.com", query = "?csrf_token=" .. enc(csrf()), cookies = "" })
  if not d then return nil, err, code end
  return true
end

return A
