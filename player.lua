-- 播放器本体：播放队列、现在放到哪、音量、收藏和最近播放，以及和后台播放进程（engine/engine.swift）说话。
-- 这些都不属于某个窗格：窗格关了音乐照样放，再打开看到的还是现在的状态。窗格只负责画和按键（view.lua）。

local api = require("rexmusic.api")
local lyrics = require("rexmusic.lyrics")

local settings = rex.settings or {}
local HOME = rex.fs.home_dir()
local DIR = settings.state or (HOME .. "/.local/state/rexmusic")
local IPC = DIR .. "/engine"
local STATE = DIR .. "/state.json"

local P = {
  queue = {}, index = 0,   -- 播放队列和现在是第几首
  mode = "order",          -- order 放完停，loop 列表循环，one 单曲循环，shuffle 随机
  volume = 0.8,
  liked = {}, history = {}, saved = {}, -- 收藏的歌、最近播放、存下的歌单 { id, name }
  track = nil,             -- 现在这首
  status = {},             -- 播放进程最近报的状态
  lines = nil,             -- 现在这首的歌词
  note = nil,              -- 要给人看的一句话（出错、跳过了哪首）
  views = {},              -- 开着的窗格，状态变了要重画
}
P.MODES = { "order", "loop", "one", "shuffle" }

local now = rex.time.now

-- ---------- 存盘 ----------

local function slim(t)
  return { id = t.id, name = t.name, artists = t.artists, album = t.album, dur = t.dur, fee = t.fee }
end

local function clean_tracks(list, limit)
  local out = {}
  for _, t in ipairs(type(list) == "table" and list or {}) do
    if type(t) == "table" and type(t.id) == "string" and type(t.name) == "string" and #out < limit then
      out[#out + 1] = { id = t.id, name = t.name, artists = tostring(t.artists or ""), album = tostring(t.album or ""),
        dur = tonumber(t.dur) or 0, fee = tonumber(t.fee) or 0 }
    end
  end
  return out
end

do
  local text = rex.fs.exists(STATE) and rex.fs.read(STATE)
  local ok, saved = pcall(rex.json.decode, text or "")
  if ok and type(saved) == "table" then
    P.queue = clean_tracks(saved.queue, 1000)
    P.index = math.max(0, math.min(#P.queue, math.floor(tonumber(saved.index) or 0)))
    P.liked = clean_tracks(saved.liked, 5000)
    P.history = clean_tracks(saved.history, 200)
    for _, m in ipairs(P.MODES) do
      if saved.mode == m then P.mode = m end
    end
    P.volume = math.max(0, math.min(1, tonumber(saved.volume) or 0.8))
    for _, p in ipairs(type(saved.saved) == "table" and saved.saved or {}) do
      if type(p) == "table" and type(p.id) == "string" then P.saved[#P.saved + 1] = { id = p.id, name = tostring(p.name or "Playlist") } end
    end
  end
end

local function mkdir(path)
  rex.exec({ "/bin/mkdir", "-p", path }, { timeout = 5 })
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
      queue = list(P.queue), index = P.index, mode = P.mode, volume = P.volume,
      liked = list(P.liked), history = list(P.history), saved = list(P.saved),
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

-- 播放进程真的还在：状态是新的，而且那个进程号还活着（刚被杀掉的头一两秒，状态文件看着还是新的）
local function alive()
  local st = read_status()
  if not fresh(st) or type(st.pid) ~= "number" then return false end
  local r = rex.exec({ "/bin/kill", "-0", string.format("%.0f", st.pid) }, { timeout = 5 })
  return r ~= nil and r.ok == true
end

local function touch()
  local file = io.open(IPC .. "/alive", "w")
  if file then
    file:write(tostring(os.time()))
    file:close()
  end
end

-- 播放进程的程序在哪。settings.engine 可以指定一条现成的命令；否则用 engine/engine.swift 编出来的，第一次用时编一次
local function engine_argv()
  local custom = settings.engine
  if type(custom) == "table" then
    local argv = {}
    for _, word in ipairs(custom) do argv[#argv + 1] = word end
    return argv
  elseif type(custom) == "string" then
    return { custom }
  end
  -- 插件目录在 Rex 配置目录下，名字就是模块名 rexmusic（可以是软链）
  local config = (package.path or ""):match("^(.-)/%?%.lua") or (HOME .. "/.config/rex")
  local src = config .. "/rexmusic/engine"
  local st = rex.fs.exists(src .. "/engine.swift") and rex.fs.stat(src .. "/engine.swift")
  if not st then return nil, "The audio engine's source is missing: " .. src .. "/engine.swift" end
  -- 源码变了就换个名字重新编
  local bin = DIR .. "/bin/engine-" .. string.format("%.0f-%.0f", st.size or 0, st.mtime or 0)
  if rex.fs.exists(bin) then return { bin } end
  mkdir(DIR .. "/bin")
  local r, err = rex.exec({ "/usr/bin/swiftc", "-O", "-swift-version", "5", "-o", bin, src .. "/engine.swift",
    "-Xlinker", "-sectcreate", "-Xlinker", "__TEXT", "-Xlinker", "__info_plist", "-Xlinker", src .. "/Info.plist" }, { timeout = 240 })
  if not r or not r.ok then
    local why = r and (r.stderr or ""):match("error:[^\n]*") or tostring(err)
    return nil, "Could not build the audio engine (it needs the Xcode command line tools): " .. tostring(why)
  end
  return { bin }
end

-- 让播放进程跑着。已经在跑就什么都不做
local function ensure()
  if not rex.fs.exists(IPC .. "/q") then mkdir(IPC .. "/q") end
  touch()
  if alive() then return true end
  local argv, err = engine_argv()
  if not argv then return nil, err end
  argv[#argv + 1] = "--dir"
  argv[#argv + 1] = IPC
  local r, run_err = rex.exec(argv, { timeout = 15 })
  if not r or not r.ok then return nil, "Could not start the audio engine: " .. tostring(run_err or r.stderr) end
  for _ = 1, 30 do
    if fresh(read_status()) then return true end
    rex.sleep(0.1)
  end
  return nil, "The audio engine did not start"
end

-- 给播放进程一条命令：q/ 里一个文件一条，文件名是序号，它按序号处理。连着发几条也不会互相盖掉
local seq = 0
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
  P.sent = { op = op, at = now() }
  return true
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

function P.is_liked(id)
  for _, t in ipairs(P.liked) do
    if t.id == id then return true end
  end
  return false
end

-- ---------- 播放 ----------

local function clear()
  P.track, P.status, P.lines, P.broken = nil, {}, nil, nil
end

-- 不放了：让播放进程也停下，别留着上一首的声音
local function halt()
  if fresh(read_status()) then send("stop") end
  clear()
end

local function say(msg, bad)
  P.note, P.note_bad, P.note_at = msg, bad, now()
  P.changed()
end
P.say = say

local function remember(t)
  local list = { slim(t) }
  for _, old in ipairs(P.history) do
    if old.id ~= t.id and #list < 200 then list[#list + 1] = old end
  end
  P.history = list
end

-- 下一首是第几个。manual：是人按的「下一首」（单曲循环时也要换歌）。没有下一首返回 nil
local function following(step, manual)
  local n = #P.queue
  if n == 0 then return nil end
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

-- 放队列里的第 i 首。opts：step 这首放不了时往哪边找下一首（1、-1，0 是不找），manual 是不是人按的，
-- at 从第几秒开始（断了重连时用）。
-- 这首歌就是放不了（会员歌曲、下架）：标出来，试下一首，最多连着跳过 5 首。
-- 没问到地址（网络、服务的问题）：等一秒再问一次，还不行就停下说一句，不去跳歌——换哪首都一样问不到
function P.start(i, opts)
  opts = opts or {}
  local step, tried = opts.step or 1, 0
  touch()
  while true do
    local t = P.queue[i]
    if not t then return nil end
    P.index, P.track, P.lines, P.starting, P.broken = i, t, nil, true, nil
    P.status = { state = "loading", pos = opts.at or 0, dur = t.dur, ts = now(), id = t.id }
    if not opts.at then P.retried = nil end
    P.changed()
    local url, info, why = api.url(t.id)
    if not url and why == "network" then
      rex.sleep(1)
      touch()
      url, info, why = api.url(t.id)
    end
    local ok, err
    if url then ok, err = ensure() end
    if url and ok then
      send("play", { url = url, id = t.id, volume = P.volume, pos = opts.at })
      P.starting, t.unavailable = nil, nil
      P.quality = type(info) == "table" and info.br and math.floor(info.br / 1000) .. "k" or nil
      remember(t)
      P.save()
      P.changed()
      -- 歌词晚一步取，先让声音出来
      rex.after(0, function()
        local l = api.lyric(t.id)
        if P.track == t then
          P.lines = l and lyrics.parse(l.lrc, l.tr) or {}
          P.changed()
        end
      end)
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

-- 换一个队列，从第 i 首开始放
function P.play_list(tracks, i)
  P.queue = {}
  for _, t in ipairs(tracks) do
    if #P.queue < 1000 then P.queue[#P.queue + 1] = slim(t) end
  end
  return P.start(math.max(1, math.min(#P.queue, i or 1)), { manual = true })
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
  say("The queue is empty")
end

function P.prev()
  -- 放了几秒之后按「上一首」是回到这首的开头
  if P.track and P.pos() > 5 then return P.seek_to(0) end
  local i = following(-1, true)
  if i then return P.start(i, { step = -1, manual = true }) end
  say("The queue is empty")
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
  for i, m in ipairs(P.MODES) do
    if m == P.mode then
      P.mode = P.MODES[i % #P.MODES + 1]
      break
    end
  end
  P.save()
  P.changed()
  return P.mode
end

function P.like(t)
  if not t then return nil end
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
local beat = 0
function P.tick()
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
  if st.id ~= P.track.id then
    -- 让它放这首已经好几秒了，它报的还是别的歌：命令没到，重来
    if active and P.sent and now() - P.sent.at > 4 then recover("the audio engine did not start the song") end
    return
  end
  -- 刚发了命令，播放进程还没处理到，它报的还是旧状态，先不信
  if P.sent and (tonumber(st.seq) or 0) < seq and now() - P.sent.at < 1.5 then return end
  local before = P.status
  if st.state == "error" and before.state == "paused" then
    -- 暂停着的时候断了（地址过期）：不自己响起来，记着，等按空格时重新取地址接着放
    P.broken = true
    return
  end
  P.status = st
  if st.state == "playing" then
    P.failures = 0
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
  if fresh(st) and t and st.id == t.id and (st.state == "playing" or st.state == "paused" or st.state == "loading") then
    P.track, P.status = t, st
    seq = math.max(seq, math.floor(tonumber(st.seq) or 0))
    rex.after(0, function()
      local l = api.lyric(t.id)
      if P.track == t then P.lines = l and lyrics.parse(l.lrc, l.tr) or {} end
    end)
  end
end

return P
