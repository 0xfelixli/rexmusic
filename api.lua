-- 音乐从哪来：网易云音乐网页版用的那些接口。搜歌、排行榜、歌单、歌词、播放地址都从这里取，扫码登录也在这里。
-- 每个函数成功返回结果，失败返回 nil 和一句给人看的原因。请求用 curl 发，等它的时间不算在回调的 1 秒限制里。
-- 没登录能听的是免费的歌；会员专享的歌拿不到播放地址，播放器会跳过。

local engine = require("rexmusic.engine")

local settings = rex.settings or {}
local BASE = ((settings.api or "https://music.163.com"):gsub("/+$", ""))
local UA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Safari/537.36"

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
-- 不要加 os=pc：不加密的接口带上它会被服务当成有风险，拒绝（code -462）。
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

local function enc(s)
  return (tostring(s):gsub("[^%w%-_%.~]", function(c) return string.format("%%%02X", c:byte()) end))
end

-- 接口里的 id 是很大的整数，Lua 直接转成字符串会变成科学计数法
local function sid(n)
  if type(n) == "number" then return string.format("%.0f", n) end
  return tostring(n or "")
end
A.sid = sid

-- any_code：服务回的 code 不是 200 也把内容交回去（扫码登录用 800 到 803 表示进度）
local function get(path, params, any_code)
  local query = {}
  for _, p in ipairs(params or {}) do query[#query + 1] = enc(p[1]) .. "=" .. enc(p[2]) end
  local url = BASE .. path .. (#query > 0 and "?" .. table.concat(query, "&") or "")
  local argv = { "/usr/bin/curl", "-s", "-m", "12", "-A", UA, "-H", "Referer: https://music.163.com/" }
  if cookie then
    argv[#argv + 1] = "-H"
    argv[#argv + 1] = "Cookie: " .. cookie
  else
    local file = jar()
    argv[#argv + 1] = "-b"
    argv[#argv + 1] = file
    argv[#argv + 1] = "-c"
    argv[#argv + 1] = file
  end
  argv[#argv + 1] = url
  local r, err = rex.exec(argv, { timeout = 15 })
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

local function names(list)
  local out = {}
  for _, x in ipairs(type(list) == "table" and list or {}) do
    if type(x) == "table" and type(x.name) == "string" and x.name ~= "" then out[#out + 1] = x.name end
  end
  return table.concat(out, " / ")
end

-- 各个接口里的歌长得不一样（ar/al/dt 或 artists/album/duration），统一成：
-- { id, name, artists, album, dur（秒）, fee（1 = 会员专享） }
local function track(s)
  if type(s) ~= "table" or not s.id then return nil end
  local album = s.al or s.album
  return {
    id = sid(s.id), name = tostring(s.name or "?"), artists = names(s.ar or s.artists),
    album = type(album) == "table" and tostring(album.name or "") or "",
    dur = math.floor((tonumber(s.dt or s.duration) or 0) / 1000), fee = tonumber(s.fee) or 0,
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
      out[#out + 1] = { id = sid(p.id), name = tostring(p.name or "?"), count = tonumber(p.trackCount), note = p.updateFrequency }
    end
  end
  return out
end

function A.charts()
  local d, err = get("/api/toplist")
  if not d then return nil, err end
  return playlists(d.list)
end

function A.recommended()
  local d, err = get("/api/personalized/playlist", { { "limit", 40 } })
  if not d then return nil, err end
  return playlists(d.result)
end

function A.popular()
  local d, err = get("/api/playlist/list", { { "cat", "全部" }, { "order", "hot" }, { "limit", 50 }, { "offset", 0 } })
  if not d then return nil, err end
  return playlists(d.playlists)
end

-- 歌单里的歌，最多 1000 首。接口一次只给一部分歌的完整信息，剩下的只有 id，分批补上
function A.playlist(id)
  local d, err = get("/api/v6/playlist/detail", { { "id", id }, { "n", 1000 } })
  if not d then return nil, err end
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
    local more = get("/api/v3/song/detail", { { "c", "[" .. table.concat(c, ",") .. "]" } })
    for _, t in ipairs(tracks(more and more.songs)) do list[#list + 1] = t end
  end
  return { id = sid(id), name = tostring(p.name or "Playlist"), tracks = list }
end

local SEARCH = { songs = 1, albums = 10, artists = 100, playlists = 1000 }
-- kind：songs、playlists、albums、artists
function A.search(text, kind)
  local d, err = get("/api/cloudsearch/pc", { { "s", text }, { "type", SEARCH[kind] or 1 }, { "limit", 60 } })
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
  local d, err = get("/api/artist/top/song", { { "id", id } })
  if not d then return nil, err end
  return tracks(d.songs)
end

function A.album(id)
  local d, err = get("/api/v1/album/" .. enc(id))
  if not d then return nil, err end
  return tracks(d.songs)
end

-- 一首歌现在能用的播放地址。地址二十分钟左右过期，所以每次要放的时候现取。
-- 失败返回 nil、原因、哪一种："network" 是没问到（等会儿再试可能就好了），"unavailable" 是这首歌就是放不了
function A.url(id)
  local d, err = get("/api/song/enhance/player/url", { { "ids", "[" .. id .. "]" }, { "br", 320000 } })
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
  return url, { br = tonumber(x.br), kind = x.type }
end

-- 歌词原文和翻译，都是 LRC 文本；没有就是空字符串
function A.lyric(id)
  local d, err = get("/api/song/lyric", { { "id", id }, { "lv", 1 }, { "tv", -1 } })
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
  local d, err = get("/api/nuser/account/get")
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
    get("/api/logout")
    os.remove(JAR)
    device = nil
  end
  A.user = nil
end

-- 登录的人自己的歌单（建的和收藏的），第一个是「我喜欢的音乐」
function A.my_playlists()
  if not A.user then return nil, "Sign in first" end
  local d, err, code = get("/api/user/playlist", { { "uid", A.user.id }, { "limit", 200 }, { "offset", 0 } })
  if not d then return nil, err, code end
  return playlists(d.playlist)
end

-- 每日推荐的歌，要登录
function A.daily()
  local d, err, code = get("/api/v3/discovery/recommend/songs")
  if not d then return nil, err, code end
  return tracks(type(d.data) == "table" and d.data.dailySongs or nil)
end

return A
