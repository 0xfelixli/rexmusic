-- 播放器本体：播放队列、现在放到哪、音量、收藏和最近播放，以及和后台播放进程（engine/engine.swift）说话。
-- 这些都不属于某个窗格：窗格关了音乐照样放，再打开看到的还是现在的状态。窗格只负责画和按键（view.lua）。

local api = require("rexmusic.api")
local lyrics = require("rexmusic.lyrics")

local engine = require("rexmusic.engine")
local settings = rex.settings or {}
local DIR, mkdir = engine.dir, engine.mkdir
local IPC = DIR .. "/engine"
local STATE = DIR .. "/state.json"

local P = {
  queue = {}, index = 0,   -- 播放队列和现在是第几首
  mode = "order",          -- order 放完停，loop 列表循环，one 单曲循环，shuffle 随机
  fm = false,              -- 在放私人 FM：队列由服务一批批给，放完了再要，不看 mode
  source = nil,            -- 队列是从哪个歌单来的（歌单 id），上报听歌记录时用
  level = "exhigh",        -- 想要的音质，api.LEVELS 里的 name
  volume = 0.8,
  liked = {}, history = {}, saved = {}, -- 没登录时收藏的歌、最近播放、存下的歌单 { id, name }
  account = nil,           -- 登录后：账号里收藏了哪些歌 { [id] = true }。还没问到是 nil
  heard = 0,               -- 现在这首真的听了几秒
  track = nil,             -- 现在这首
  status = {},             -- 播放进程最近报的状态
  lines = nil,             -- 现在这首的歌词
  cover = nil,             -- 现在这首的封面：{ px = 像素, accent = 从封面里挑的一个鲜艳的颜色 }
  note = nil,              -- 要给人看的一句话（出错、跳过了哪首）
  views = {},              -- 开着的窗格，状态变了要重画
}
local MODES = { "order", "loop", "one", "shuffle" }

local now = rex.time.now

-- ---------- 存盘 ----------

-- 一首歌只留这几样。来路不明的（状态文件被改过）缺了 id 或名字就不要
local function slim(t)
  if type(t) ~= "table" or type(t.id) ~= "string" or type(t.name) ~= "string" then return nil end
  return { id = t.id, name = t.name, artists = tostring(t.artists or ""), album = tostring(t.album or ""),
    dur = tonumber(t.dur) or 0, fee = tonumber(t.fee) or 0, pic = type(t.pic) == "string" and t.pic or nil }
end

local function slim_list(list, limit)
  local out = {}
  for _, t in ipairs(type(list) == "table" and list or {}) do
    if #out < limit then out[#out + 1] = slim(t) end
  end
  return out
end

do
  local text = rex.fs.exists(STATE) and rex.fs.read(STATE)
  local ok, saved = pcall(rex.json.decode, text or "")
  if ok and type(saved) == "table" then
    P.queue = slim_list(saved.queue, 1000)
    P.index = math.max(0, math.min(#P.queue, math.floor(tonumber(saved.index) or 0)))
    P.liked = slim_list(saved.liked, 5000)
    P.history = slim_list(saved.history, 200)
    for _, m in ipairs(MODES) do
      if saved.mode == m then P.mode = m end
    end
    for _, l in ipairs(api.LEVELS) do
      if saved.level == l.name then P.level = l.name end
    end
    P.fm = saved.fm == true
    P.source = type(saved.source) == "string" and saved.source or nil
    P.volume = math.max(0, math.min(1, tonumber(saved.volume) or 0.8))
    -- 登录的是谁。真正的登录凭据在 api.lua 管的 cookie 文件里；那个文件没了，这里记的也不算数
    local u = saved.user
    if type(u) == "table" and type(u.id) == "string" and type(u.name) == "string" and api.has_session() then
      api.user = { id = u.id, name = u.name }
    end
    for _, p in ipairs(type(saved.saved) == "table" and saved.saved or {}) do
      if type(p) == "table" and type(p.id) == "string" then P.saved[#P.saved + 1] = { id = p.id, name = tostring(p.name or "Playlist") } end
    end
  end
end

local saving
function P.save()
  if saving then return end
  saving = true
  rex.after(0.5, function()
    saving = false
    mkdir(DIR)
    local tmp = STATE .. ".tmp"
    local file = io.open(tmp, "w")
    if not file then return rex.log("warn", "rexmusic: cannot write " .. tmp) end
    local list = function(l) return #l > 0 and l or rex.json.array({}) end
    local ok = file:write(rex.json.encode({
      queue = list(P.queue), index = P.index, mode = P.mode, volume = P.volume, level = P.level, fm = P.fm, source = P.source,
      liked = list(P.liked), history = list(P.history), saved = list(P.saved), user = api.user,
    }))
    if not file:close() or not ok then return rex.log("warn", "rexmusic: could not finish writing " .. tmp) end
    os.rename(tmp, STATE)
  end)
end

function P.changed()
  for _, view in pairs(P.views) do view:redraw() end
end

-- ---------- 播放进程 ----------

local function read_status()
  local file = io.open(IPC .. "/status")
  if not file then return nil end
  local text = file:read("*a")
  file:close()
  local ok, st = pcall(rex.json.decode, text or "")
  return ok and type(st) == "table" and st or nil
end

local function fresh(st)
  return st and type(st.ts) == "number" and now() - st.ts < 2.5
end

-- 播放进程真的还在：状态是新的，而且那个进程号还活着（刚被杀掉的头一两秒，状态文件看着还是新的）。在就返回它的状态
local function alive()
  local st = read_status()
  if not fresh(st) or type(st.pid) ~= "number" then return nil end
  local r = rex.exec({ "/bin/kill", "-0", string.format("%.0f", st.pid) }, { timeout = 5 })
  return r ~= nil and r.ok == true and st or nil
end

local function touch()
  local file = io.open(IPC .. "/alive", "w")
  if file then
    file:write(tostring(os.time()))
    file:close()
  end
end

-- 给播放进程一条命令：q/ 里一个文件一条，文件名是序号，它按序号处理。连着发几条也不会互相盖掉
local seq, sent_at = 0, 0 -- 最后一条命令的序号和发出的时间
local function send(op, fields)
  seq = math.max(seq + 1, math.floor(now() * 1000))
  local body = fields or {}
  body.seq, body.ts, body.op = seq, now(), op
  local name = string.format("%.0f", seq)
  local tmp = IPC .. "/" .. name .. ".tmp"
  local file = io.open(tmp, "w")
  if not file then return nil end
  file:write(rex.json.encode(body))
  file:close()
  os.rename(tmp, IPC .. "/q/" .. name .. ".json")
  sent_at = now()
  return true
end

-- 让播放进程跑着。已经在跑就什么都不做；在跑的是插件更新之前的那一份，就让它退出、换新的（只在要放下一首时才会走到这）
local function ensure()
  if not rex.fs.exists(IPC .. "/q") then mkdir(IPC .. "/q") end
  touch()
  local argv, err = engine.argv()
  if not argv then return nil, err end
  local old = alive()
  if old and old.bin == argv[1] then return true end
  if old then
    send("quit")
    for _ = 1, 30 do
      if not alive() then break end
      rex.sleep(0.1)
    end
  end
  argv[#argv + 1] = "--dir"
  argv[#argv + 1] = IPC
  -- settings.media_keys = false：不向系统登记「正在播放」，不接媒体键
  if settings.media_keys == false then argv[#argv + 1] = "--no-media" end
  local r, run_err = rex.exec(argv, { timeout = 15 })
  if not r or not r.ok then return nil, "Could not start the audio engine: " .. tostring(run_err or r.stderr) end
  for _ = 1, 30 do
    local st = read_status()
    if fresh(st) and (not old or st.pid ~= old.pid) then return true end
    rex.sleep(0.1)
  end
  return nil, "The audio engine did not start"
end

-- ---------- 现在放到哪 ----------

-- 播放进程半秒报一次位置，画的时候按过去了多久往前推，进度条和歌词才走得匀
function P.pos()
  local st = P.status
  local pos = tonumber(st.pos) or 0
  if st.state == "playing" and type(st.ts) == "number" then pos = pos + math.max(0, math.min(2, now() - st.ts)) end
  local dur = P.dur()
  return dur > 0 and math.min(pos, dur) or pos
end

function P.dur()
  local d = tonumber(P.status.dur) or 0
  return d > 0 and d or (P.track and P.track.dur or 0)
end

-- idle loading playing paused
function P.state()
  if not P.track then return "idle" end
  local st = P.status.state
  if P.starting then return "loading" end
  if st == "playing" or st == "paused" or st == "loading" then return st end
  return "idle"
end

-- 登录了看账号里的收藏，没登录看本机存的
function P.is_liked(id)
  if api.user and P.account then return P.account[id] == true end
  for _, t in ipairs(P.liked) do
    if t.id == id then return true end
  end
  return false
end

-- ---------- 播放 ----------

local function clear()
  P.track, P.status, P.lines, P.cover, P.broken = nil, {}, nil, nil, nil
end

-- 一首歌听完或者被换掉了：登录了就告诉服务听了它多久（听歌记录和推荐靠这个）。只听了几秒的不算。
-- settings.report_plays = false 可以关掉
local function finish()
  local t, secs, source = P.track, P.heard, P.source
  P.heard = 0
  if not t or secs < 5 or not api.user or settings.report_plays == false then return end
  rex.after(0, function() api.scrobble(t.id, source, secs) end)
end

-- 不放了：让播放进程也停下，别留着上一首的声音
local function halt()
  finish()
  if fresh(read_status()) then send("stop") end
  clear()
end

-- 给人看一句话（窗格画在最后一行，几秒后不再显示）
local function say(msg, bad)
  P.note, P.note_bad, P.note_at = msg, bad, now()
  P.changed()
end

local function remember(t)
  local list = { slim(t) }
  for _, old in ipairs(P.history) do
    if old.id ~= t.id and #list < 200 then list[#list + 1] = old end
  end
  P.history = list
end

-- 私人 FM：再要几首接在队列后面。听过的只留最近 30 首
local function fm_fill()
  local more = api.fm()
  if not more then return false end
  local have, added = {}, 0
  for _, t in ipairs(P.queue) do have[t.id] = true end
  for _, t in ipairs(more) do
    if not have[t.id] then
      P.queue[#P.queue + 1] = slim(t)
      added = added + 1
    end
  end
  while P.index > 31 do
    table.remove(P.queue, 1)
    P.index = P.index - 1
  end
  P.save()
  return added > 0
end

-- 下一首是第几个。manual：是人按的「下一首」（单曲循环时也要换歌）。没有下一首返回 nil。
-- peek：只是看一眼（画的时候用），不去联网要歌
local function following(step, manual, peek)
  if #P.queue == 0 then return nil end
  if P.fm then
    if P.index + step > #P.queue and not peek then fm_fill() end
    local i = P.index + step
    return i >= 1 and i <= #P.queue and i or nil
  end
  local n = #P.queue
  if P.mode == "one" and not manual then return P.index end
  if P.mode == "shuffle" and n > 1 then
    local i = P.index
    while i == P.index do i = math.random(1, n) end
    return i
  end
  local i = P.index + step
  if i < 1 then return (P.mode == "loop" or manual) and n or nil end
  if i > n then return (P.mode == "loop" or (manual and n > 0)) and 1 or nil end
  return i
end

local COVER = 48 -- 封面缩成 48×48 个像素存着，画的时候再按地方大小合并

-- 从封面里挑一个最鲜艳的颜色，调亮到在深色背景上看得清。整张图都是灰的就没有
local function accent_of(px)
  local best, score = nil, 0
  for _, row in ipairs(px) do
    for _, c in ipairs(row) do
      local hi, lo = math.max(c[1], c[2], c[3]), math.min(c[1], c[2], c[3])
      local vivid = hi > 0 and (hi - lo) / hi * hi or 0
      if vivid > score then best, score = c, vivid end
    end
  end
  if not best or score < 60 then return nil end
  local k = 235 / math.max(best[1], best[2], best[3])
  return string.format("#%02x%02x%02x", math.min(255, math.floor(best[1] * k)), math.min(255, math.floor(best[2] * k)),
    math.min(255, math.floor(best[3] * k)))
end

-- 歌词和封面晚一步取（下一个回调里），先让声音出来。取回来时已经换歌了就不要了
local function fetch_extras(t)
  rex.after(0, function()
    local l = api.lyric(t.id)
    if P.track ~= t then return end
    P.lines = l and lyrics.parse(l.lrc, l.tr) or {}
    P.changed()
    local url = t.pic or api.cover_url(t.id)
    -- 图床认 param=宽y高，让它先缩小，下载就快
    if url and url:find("^https?://") then url = url .. "?param=96y96" end
    local px = url and engine.cover(url, COVER)
    if P.track == t and px then
      P.cover = { px = px, accent = accent_of(px) }
      P.changed()
    end
  end)
end

-- 接下来放哪首（只是看一眼，不动队列）。随机播放时不知道，返回 nil
function P.upcoming()
  if (P.mode == "shuffle" and not P.fm) or not P.track then return nil end
  local i = following(1, false, true)
  return i and i ~= P.index and P.queue[i] or nil
end

-- 实际拿到的音质，给人看的：mp3 只说码率（320k），别的格式带上名字（FLAC 1411k）
local function quality(info)
  if type(info) ~= "table" then return nil end
  local rate = info.br and info.br > 0 and math.floor(info.br / 1000 + 0.5) .. "k" or nil
  local kind = type(info.kind) == "string" and info.kind:lower() or "mp3"
  if kind ~= "mp3" then return kind:upper() .. (rate and " " .. rate or "") end
  return rate
end

-- 放队列里的第 i 首。opts：step 这首放不了时往哪边找下一首（1、-1，0 是不找），manual 是不是人按的，
-- at 从第几秒开始（断了重连时用）。
-- 这首歌就是放不了（会员歌曲、下架）：标出来，试下一首，最多连着跳过 5 首。
-- 没问到地址（网络、服务的问题）：等一秒再问一次，还不行就停下说一句，不去跳歌——换哪首都一样问不到
function P.start(i, opts)
  opts = opts or {}
  local step, tried = opts.step or 1, 0
  touch()
  if not opts.at then finish() end
  while true do
    local t = P.queue[i]
    if not t then return nil end
    if P.track ~= t then P.lines, P.cover = nil, nil end
    P.index, P.track, P.starting, P.broken = i, t, true, nil
    P.status = { state = "loading", pos = opts.at or 0, dur = t.dur, ts = now(), id = t.id }
    if not opts.at then P.retried = nil end
    P.changed()
    local url, info, why = api.url(t.id, P.level)
    if not url and why == "network" then
      rex.sleep(1)
      touch()
      url, info, why = api.url(t.id, P.level)
    end
    local ok, err
    if url then ok, err = ensure() end
    if url and ok then
      -- 歌名、封面这些是给系统的「正在播放」看的
      send("play", { url = url, id = t.id, volume = P.volume, pos = opts.at, name = t.name, artists = t.artists, album = t.album,
        dur = t.dur, liked = P.is_liked(t.id), pic = t.pic and t.pic:find("^https?://") and t.pic .. "?param=300y300" or t.pic })
      P.starting, t.unavailable = nil, nil
      P.quality = quality(info)
      remember(t)
      P.save()
      P.changed()
      fetch_extras(t)
      -- 私人 FM 放到最后一首了：先把后面的要来
      if P.fm and i >= #P.queue then
        rex.after(0, function()
          if P.fm and P.index >= #P.queue then
            fm_fill()
            P.changed()
          end
        end)
      end
      return true
    end
    P.starting = nil
    if url or why == "network" then
      -- 播放进程起不来，或者问不到地址：换一首也没用。队列和位置留着，好了以后按空格接着放
      halt()
      say(url and (err or "Could not start the audio engine") or ("Stopped at " .. t.name .. ": " .. tostring(info)), true)
      return nil
    end
    t.unavailable = true
    tried = tried + 1
    say("Skipped " .. t.name .. ": " .. tostring(info), true)
    local nxt = tried < 5 and step ~= 0 and following(step, opts.manual) or nil
    if not nxt or nxt == i then
      halt()
      P.changed()
      return nil
    end
    i = nxt
  end
end

-- 换一个队列，从第 i 首开始放。source：这些歌是哪个歌单里的（歌单 id）
function P.play_list(tracks, i, source)
  finish()
  P.queue, P.fm, P.source = slim_list(tracks, 1000), false, source
  return P.start(math.max(1, math.min(#P.queue, i or 1)), { manual = true })
end

-- 开始放私人 FM（要登录）。失败返回 nil、原因、301（登录失效）
function P.play_fm()
  local list, err, code = api.fm()
  if not list or #list == 0 then return nil, err or "Private FM has nothing to play right now", code end
  finish()
  P.queue, P.fm, P.source = slim_list(list, 1000), true, nil
  return P.start(1, { manual = true })
end

-- 私人 FM 里：这首以后不要再放，换下一首
function P.trash()
  local t = P.track
  if not (P.fm and t) then return nil, "This only works while Private FM is playing" end
  local ok, err = api.fm_trash(t.id)
  if not ok then return nil, "Could not bin " .. t.name .. ": " .. tostring(err) end
  P.heard = 0
  table.remove(P.queue, P.index)
  P.index = P.index - 1
  local i = following(1, true)
  if i then P.start(i, { manual = true }) else halt() end
  P.changed()
  return t
end

-- 心动模式：从 t 这首出发，服务从你喜欢的歌里接着挑相近的，换成队列放
function P.heartbeat(t)
  if not api.user then return nil, "Sign in to use heartbeat mode" end
  local pid, err = api.liked_playlist()
  if not pid then return nil, err end
  local list, why = api.heartbeat(t.id, pid)
  if not list then return nil, why end
  if #list == 0 then return nil, "The service has no heartbeat songs for " .. t.name end
  table.insert(list, 1, t)
  P.play_list(list, 1, pid)
  return #list - 1
end

-- 排到现在这首后面
function P.enqueue(t)
  table.insert(P.queue, math.min(#P.queue, P.index) + 1, slim(t))
  P.save()
  P.changed()
end

-- 从队列里拿掉第 i 首。拿掉的是正在放的那首：接着放原来排在它后面的；它是最后一首，或者正暂停着，就停下
function P.remove(i)
  if not P.queue[i] then return end
  local current, was = i == P.index, P.state()
  table.remove(P.queue, i)
  if i < P.index then P.index = P.index - 1 end
  P.index = math.min(P.index, #P.queue)
  P.save()
  if current and P.track then
    if (was == "playing" or was == "loading") and P.queue[i] then return P.start(i) end
    halt()
  end
  P.changed()
end

function P.toggle()
  local st = P.state()
  if st == "playing" or st == "loading" then
    send("pause")
    P.status.state = "paused"
    P.status.pos = P.pos()
  elseif st == "paused" then
    -- 播放进程已经退了：重新取地址，从停下的地方接着放
    if P.broken or not alive() then return P.start(P.index, { step = 0, at = P.pos() }) end
    send("resume")
    P.status.state, P.status.ts = "playing", now()
  elseif #P.queue > 0 then
    return P.start(math.max(1, P.index), { manual = true })
  else
    say("Nothing to play yet: pick a song and press enter")
  end
  P.changed()
end

function P.next()
  local i = following(1, true)
  if i then return P.start(i, { manual = true }) end
  say(#P.queue == 0 and "The queue is empty" or "No more songs")
end

function P.prev()
  -- 放了几秒之后按「上一首」是回到这首的开头
  if P.track and P.pos() > 5 then return P.seek_to(0) end
  local i = following(-1, true)
  if i then return P.start(i, { step = -1, manual = true }) end
  say(#P.queue == 0 and "The queue is empty" or "This is the first song")
end

function P.seek_to(pos)
  if not P.track or P.state() == "idle" then return end
  pos = math.max(0, math.min(P.dur() > 0 and P.dur() - 1 or pos, pos))
  send("seek", { pos = pos })
  P.status.pos, P.status.ts = pos, now()
  P.changed()
end

function P.seek(delta)
  P.seek_to(P.pos() + delta)
end

function P.set_volume(v)
  P.volume = math.max(0, math.min(1, math.floor(v * 20 + 0.5) / 20))
  if P.track and fresh(read_status()) then send("volume", { volume = P.volume }) end
  P.save()
  P.changed()
end

function P.cycle_mode()
  for i, m in ipairs(MODES) do
    if m == P.mode then
      P.mode = MODES[i % #MODES + 1]
      break
    end
  end
  P.save()
  P.changed()
  return P.mode
end

-- 换一档音质。正在放的这首从现在的位置用新的音质接着放；暂停着的等按空格时再换
function P.cycle_level()
  for i, l in ipairs(api.LEVELS) do
    if l.name == P.level then
      P.level = api.LEVELS[i % #api.LEVELS + 1].name
      break
    end
  end
  P.save()
  local st = P.state()
  if st == "playing" or st == "loading" then
    P.start(P.index, { step = 0, at = P.pos() })
  elseif st == "paused" then
    P.broken = true
  end
  P.changed()
  return P.level
end

-- 登录后把账号里的收藏问回来（晚一步，不挡着别的）；没登录就把记着的忘掉
function P.sync_likes()
  if not api.user then
    P.account = nil
    return
  end
  rex.after(0, function()
    local set = api.liked_ids()
    if set and api.user then
      P.account = set
      P.changed()
    end
  end)
end

-- 收藏或者取消收藏。登录了改的是账号里的「我喜欢的音乐」，没登录存在本机。
-- 返回现在是不是收藏着；没改成再多返回一句原因
function P.like(t)
  if not t then return nil end
  if api.user then
    if not P.account then
      local set, err = api.liked_ids()
      if not set then return false, "Could not read your liked songs: " .. tostring(err) end
      P.account = set
    end
    local want = not P.is_liked(t.id)
    local ok, err = api.like(t.id, want)
    if not ok then return not want, "Could not " .. (want and "like " or "unlike ") .. t.name .. ": " .. tostring(err) end
    P.account[t.id] = want or nil
    if P.track and P.track.id == t.id and fresh(read_status()) then send("liked", { value = want }) end
    P.changed()
    return want
  end
  if P.is_liked(t.id) then
    local kept = {}
    for _, old in ipairs(P.liked) do
      if old.id ~= t.id then kept[#kept + 1] = old end
    end
    P.liked = kept
  else
    table.insert(P.liked, 1, slim(t))
  end
  P.save()
  P.changed()
  return P.is_liked(t.id)
end

function P.stop()
  halt()
  P.changed()
end

-- ---------- 定时 ----------

-- 放着放着不行了（地址过期、网络断了、播放进程没了）：先在断的地方重连一次；还不行就说一句，换下一首。
-- 连着三首都不行就停下，不在一个全坏的列表里转圈
local function recover(why)
  local t = P.track
  if P.retried ~= t.id then
    P.retried, P.retried_at = t.id, now()
    return P.start(P.index, { step = 0, at = P.pos() })
  end
  P.failures = (P.failures or 0) + 1
  say("Could not play " .. t.name .. ": " .. tostring(why), true)
  local i = P.failures < 3 and following(1, false) or nil
  if i and i ~= P.index then
    P.start(i)
  else
    halt()
  end
  P.changed()
end

-- 每半秒：读播放进程的状态；一首放完了接下一首；出错了重连或者换下一首。
-- 有歌在放或暂停着，就隔两秒碰一下 alive，播放进程靠它知道插件还在
local beat, ticked = 0, 0
local seen = { pid = nil, n = 0 } -- 播放进程报上来的事，处理到第几条了

-- 媒体键、控制中心来的换歌和收藏（暂停、继续播放进程自己就办了）。返回有没有办了什么
local function remote_events(st)
  if type(st.events) ~= "table" then return false end
  if seen.pid ~= st.pid then seen.pid, seen.n = st.pid, 0 end
  local did = false
  for _, e in ipairs(st.events) do
    local n = type(e) == "table" and tonumber(e.n) or 0
    if n > seen.n then
      seen.n = n
      -- 插件重启之前的旧事不算
      if now() - (tonumber(e.ts) or 0) < 5 then
        did = true
        if e.name == "next" then
          P.next()
        elseif e.name == "previous" then
          P.prev()
        elseif e.name == "toggle" then
          P.toggle()
        elseif e.name == "like" and P.track then
          local liked, err = P.like(P.track)
          say(err or ((liked and "Liked: " or "Unliked: ") .. P.track.name), err ~= nil)
        end
      end
    end
  end
  return did
end

function P.tick()
  local last = ticked
  ticked = now()
  if not P.track then return end
  beat = beat + 1
  if beat % 4 == 0 then touch() end
  if P.starting then return end
  local st = read_status()
  local active = P.status.state == "playing" or P.status.state == "loading"
  if not fresh(st) then
    if active then recover("the audio engine stopped") end
    return
  end
  if remote_events(st) then return end
  if st.id ~= P.track.id then
    -- 让它放这首已经好几秒了，它报的还是别的歌：命令没到，重来
    if active and now() - sent_at > 4 then recover("the audio engine did not start the song") end
    return
  end
  -- 刚发了命令，播放进程还没处理到，它报的还是旧状态，先不信
  if (tonumber(st.seq) or 0) < seq and now() - sent_at < 1.5 then return end
  local before = P.status
  if st.state == "error" and before.state == "paused" then
    -- 暂停着的时候断了（地址过期）：不自己响起来，记着，等按空格时重新取地址接着放
    P.broken = true
    return
  end
  P.status = st
  if st.state == "playing" then
    P.failures = 0
    if before.state == "playing" then P.heard = P.heard + math.min(1, ticked - last) end
    -- 重连之后好好放了一阵，下次再断还可以再重连
    if P.retried and now() - (P.retried_at or 0) > 8 then P.retried = nil end
  elseif st.state == "ended" then
    local i = following(1, false)
    if i then
      P.start(i)
    else
      halt()
    end
    P.changed()
    return
  elseif st.state == "error" then
    return recover(st.error)
  end
  if before.state ~= st.state then P.changed() end
end

math.randomseed(os.time())
rex.every(0.5, P.tick)

-- 插件重启时音乐可能还在放（播放进程是独立的）：接着认它
do
  local st = read_status()
  local t = P.queue[P.index]
  -- 重启的那一两秒里歌正好放完了（ended）也要认：接下来的 tick 会去放下一首，不然音乐就停在这了
  if fresh(st) and t and st.id == t.id and (st.state == "playing" or st.state == "paused" or st.state == "loading" or st.state == "ended") then
    P.track, P.status = t, st
    seq = math.max(seq, math.floor(tonumber(st.seq) or 0))
    fetch_extras(t)
  end
  -- 重启之前的媒体键不再算一遍
  if st and type(st.events) == "table" then
    seen.pid = st.pid
    for _, e in ipairs(st.events) do seen.n = math.max(seen.n, type(e) == "table" and tonumber(e.n) or 0) end
  end
end
P.sync_likes()

return P
