-- 音乐从哪来：网易云音乐网页版用的那些不用登录的接口。搜歌、排行榜、歌单、歌词、播放地址都从这里取。
-- 每个函数成功返回结果，失败返回 nil 和一句给人看的原因。请求用 curl 发，等它的时间不算在回调的 1 秒限制里。
-- 没登录能听的是免费的歌；会员专享的歌拿不到播放地址，播放器会跳过。

local settings = rex.settings or {}
local BASE = ((settings.api or "https://music.163.com"):gsub("/+$", ""))
local UA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Safari/537.36"

local A = {}

-- 可选：settings.cookie_file 指向一个你自己放的文件，里面是浏览器里登录后的 Cookie（一行）。
-- 有它就能拿到会员歌曲的地址。插件只读这个文件，不去别处找登录信息
local cookie
do
  local path = settings.cookie_file
  local file = path and io.open(path)
  if file then
    cookie = (file:read("*a") or ""):gsub("%s+$", "")
    file:close()
    if cookie == "" then cookie = nil end
  end
end

A.signed_in = cookie ~= nil

local function enc(s)
  return (tostring(s):gsub("[^%w%-_%.~]", function(c) return string.format("%%%02X", c:byte()) end))
end

-- 接口里的 id 是很大的整数，Lua 直接转成字符串会变成科学计数法
local function sid(n)
  if type(n) == "number" then return string.format("%.0f", n) end
  return tostring(n or "")
end
A.sid = sid

local function get(path, params)
  local query = {}
  for _, p in ipairs(params or {}) do query[#query + 1] = enc(p[1]) .. "=" .. enc(p[2]) end
  local url = BASE .. path .. (#query > 0 and "?" .. table.concat(query, "&") or "")
  local argv = { "/usr/bin/curl", "-s", "-m", "12", "-A", UA, "-H", "Referer: https://music.163.com/" }
  if cookie then argv[#argv + 1] = "-H" argv[#argv + 1] = "Cookie: " .. cookie end
  argv[#argv + 1] = url
  local r, err = rex.exec(argv, { timeout = 15 })
  if not r then return nil, "Could not run curl: " .. tostring(err) end
  if not r.ok then return nil, "No answer from the music service (check the network)" end
  local ok, data = pcall(rex.json.decode, r.stdout or "")
  if not ok or type(data) ~= "table" then return nil, "The music service sent something unreadable" end
  if data.code and data.code ~= 200 then return nil, "The music service refused the request (code " .. sid(data.code) .. ")" end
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

return A
