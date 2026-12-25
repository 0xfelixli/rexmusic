-- 窗格 felix.rexmusic.player：菜单一层层往里走，选一首歌回车就放；下面是歌词、现在这首和进度条。
-- 所有按键都走下面的 key 函数（不用 methods 的 keys），这样一处就能看全；methods 是给脚本和快捷键调用的。

local api = require("rexmusic.api")
local P = require("rexmusic.player")
local engine = require("rexmusic.engine")
local lyrics = require("rexmusic.lyrics")

local NAME = "RexMusic"
local width = rex.text.width
local unpack = table.unpack or unpack
local style = rex.tui.style

-- ---------- 样式 ----------

local S = {
  plain = style {}, bold = style { bold = true }, dim = style { dim = true },
  accent = style { fg = "#f472b6", bold = true },  -- 标题、选中的那一项、正在唱的那句歌词
  playing = style { fg = "#34d399", bold = true }, -- 正在放的那首
  heart = style { fg = "#fb7185" },
  off = style { dim = true, italic = true },       -- 放不了的歌
  bad = style { fg = "red", bold = true },
  rail = style { fg = "#4b5563" },                 -- 进度条还没走到的部分
  code = style { fg = "#000000", bg = "#ffffff" }, -- 二维码：不管什么主题都是白底黑格
}

-- 进度条的渐变：青 → 紫 → 粉。每个颜色的样式只建一次
local STOPS = { { 0x22, 0xd3, 0xee }, { 0xa7, 0x8b, 0xfa }, { 0xf4, 0x72, 0xb6 } }
local shades = {}
local function shade(at) -- at：0 到 1
  local x = math.max(0, math.min(1, at)) * (#STOPS - 1)
  local i = math.min(#STOPS - 2, math.floor(x)) + 1
  local a, b, k = STOPS[i], STOPS[i + 1], x - (i - 1)
  local function mix(c) return math.floor(a[c] + (b[c] - a[c]) * k + 0.5) end
  local hex = string.format("#%02x%02x%02x", mix(1), mix(2), mix(3))
  shades[hex] = shades[hex] or style { fg = hex }
  return shades[hex]
end

local function fit(text, w)
  if w <= 0 then return "" end
  return width(text) <= w and text or rex.text.truncate(text, w, "…")
end

local function pad(text, w)
  text = fit(text, w)
  return text .. string.rep(" ", math.max(0, w - width(text)))
end

local function clock(sec)
  sec = math.max(0, math.floor(sec or 0))
  return string.format("%d:%02d", math.floor(sec / 60), sec % 60)
end

-- 标题、歌名里的控制字符换成空格，免得把画面带乱
local function clean(text)
  return (tostring(text or ""):gsub("%c", " "))
end

-- ---------- 封面 ----------
-- 封面存的是 48×48 个像素（P.cover.px）。画成 cols×rows 个字：每个字是 ▀，上半格用前景色、下半格用背景色，
-- 所以一个字是上下两个像素。每个像素取它盖住的那一块原图的平均色。算一次存着，换了歌再重算

local art = {}    -- art.src 是算的时候的 P.cover，art["列x行"] 是算好的一行行 span
local pairs_of = {} -- 上下两个颜色 → 样式

local function cover_lines(cols, rows)
  local cover = P.cover
  if not cover or cols < 2 or rows < 1 then return nil end
  if art.src ~= cover then art, pairs_of = { src = cover }, {} end
  local key = cols .. "x" .. rows
  if art[key] then return art[key] end
  local px, n = cover.px, #cover.px
  local function average(tx, ty, th)
    local x1, y1 = math.floor(tx * n / cols) + 1, math.floor(ty * n / th) + 1
    local x2, y2 = math.max(x1, math.floor((tx + 1) * n / cols)), math.max(y1, math.floor((ty + 1) * n / th))
    local r, g, b, count = 0, 0, 0, 0
    for y = y1, y2 do
      for x = x1, x2 do
        local c = px[y][x]
        r, g, b, count = r + c[1], g + c[2], b + c[3], count + 1
      end
    end
    return string.format("#%02x%02x%02x", math.floor(r / count), math.floor(g / count), math.floor(b / count))
  end
  local lines = {}
  for row = 0, rows - 1 do
    -- 相邻的字颜色一样就并成一段
    local spans, last, run = {}, nil, 0
    local function flush()
      if last then spans[#spans + 1] = pairs_of[last](string.rep("▀", run)) end
    end
    for col = 0, cols - 1 do
      local up, down = average(col, row * 2, rows * 2), average(col, row * 2 + 1, rows * 2)
      local pair = up .. down
      pairs_of[pair] = pairs_of[pair] or style { fg = up, bg = down }
      if pair ~= last then
        flush()
        last, run = pair, 0
      end
      run = run + 1
    end
    flush()
    lines[row + 1] = spans
  end
  art[key] = lines
  return lines
end

-- 在 (x, y) 画 cols×rows 的封面。封面还没取到就画一块暗底占着地方，免得取到时画面跳一下
local function draw_cover(f, x, y, cols, rows)
  local lines = cover_lines(cols, rows)
  for r = 1, rows do
    if lines then f:print(x, y + r - 1, unpack(lines[r])) else f:print(x, y + r - 1, S.rail(string.rep("░", cols))) end
  end
end

-- 现在这首的强调色：封面里挑出来的那个，没有就用默认的粉色
local accents = {}
local function highlight()
  local hex = P.cover and P.cover.accent
  if not hex then return S.accent end
  accents[hex] = accents[hex] or style { fg = hex, bold = true }
  return accents[hex]
end

-- ---------- 菜单 ----------
-- 一层菜单是一个 node：{ title, kind = "menu" | "tracks" | "login" | "now", items, load, sel, top, ... }
--   menu 的 item：{ label, note, open = function() return node end } 或 { label, run = function(self) end }
--   tracks 的 item：一首歌 { id, name, artists, album, dur, fee }
-- load 是取 items 的函数（要联网的在打开之后才调）；live 的 node 每次用之前都重新取（队列、收藏这些会变的）

local function node(t)
  t.sel, t.top = t.sel or 1, t.top or 0
  return t
end

local function tracks_node(title, load, extra)
  local n = node { title = title, kind = "tracks", load = load }
  for k, v in pairs(extra or {}) do n[k] = v end
  return n
end

local function playlist_node(p)
  local n
  n = tracks_node(p.name, function()
    local r, err = api.playlist(p.id)
    if not r then return nil, err end
    -- 按链接打开的歌单，这时才知道它叫什么
    n.title, n.playlist.name = r.name, r.name
    return r.tracks
  end, { playlist = { id = p.id, name = p.name } })
  return n
end

-- 一串能点进去的东西（歌单、专辑、歌手）：fetch 取回 { id, name, note, count } 的列表，open 把其中一个变成下一层
local function list_node(title, fetch, open, extra)
  local n = node { title = title, kind = "menu", load = function()
    local list, err = fetch()
    if not list then return nil, err end
    local items = {}
    for i, x in ipairs(list) do
      items[i] = { label = x.name, id = x.id, note = x.note or (x.count and x.count .. " songs") or nil,
        open = function() return open(x) end }
    end
    return items
  end }
  for k, v in pairs(extra or {}) do n[k] = v end
  return n
end

local function queue_node()
  return tracks_node("Queue", function() return P.queue end, { live = true, queue = true, sel = math.max(1, P.index) })
end

-- 搜索的四种结果，以及点开其中一个是什么
local KINDS = { "songs", "playlists", "albums", "artists" }
local OPEN = {
  playlists = playlist_node,
  albums = function(x) return tracks_node(x.name, function() return api.album(x.id) end) end,
  artists = function(x) return tracks_node(x.name, function() return api.artist(x.id) end) end,
}
local function search_node(text, kind)
  if not OPEN[kind] then kind = "songs" end
  local title = "Search “" .. fit(clean(text), 24) .. "” · " .. kind
  local function fetch() return api.search(text, kind) end
  local n = kind == "songs" and tracks_node(title, fetch) or list_node(title, fetch, OPEN[kind])
  n.search = { text = text, kind = kind }
  return n
end

local search, open_link, open_login, sign_out, start_fm

-- 要登录才有的列表。服务说登录失效了，就把登录的人忘掉，首页回到 Sign in
local function mine(fetch)
  return function()
    local list, err, code = fetch()
    if not list and code == 301 then
      api.user = nil
      P.sync_likes()
      P.save()
    end
    return list, err
  end
end

-- 首页。登录了的话前面多两项自己的东西；最后一项是登录或退出
local function home()
  return node { title = NAME, kind = "menu", live = true, load = function()
    local user = api.user
    local function count(list, what) return #list > 0 and #list .. " " .. what .. (#list == 1 and "" or "s") or nil end
    local items = {
      { label = "Charts", open = function() return list_node("Charts", api.charts, playlist_node) end },
      { label = "Recommended playlists", open = function() return list_node("Recommended playlists", api.recommended, playlist_node) end },
      { label = "Popular playlists", open = function() return list_node("Popular playlists", api.popular, playlist_node) end },
      { label = "Search", note = "/", run = function(self) return search(self) end },
      -- 登录了是账号里的「我喜欢的音乐」，没登录是存在本机的
      { label = "Liked songs", note = user and "in your account" or count(P.liked, "song"), open = function()
        if user then return tracks_node("Liked songs", mine(api.liked_tracks), { liked = true }) end
        return tracks_node("Liked songs", function() return P.liked end, { live = true, liked = true })
      end },
      { label = "Recently played", note = count(P.history, "song"), open = function() return tracks_node("Recently played", function() return P.history end, { live = true }) end },
      { label = "Queue", note = count(P.queue, "song"), open = queue_node },
      { label = "Saved playlists", note = count(P.saved, "playlist"), open = function()
        return list_node("Saved playlists", function() return P.saved end, playlist_node, { live = true, saved = true })
      end },
      { label = "Open a playlist by link", run = function(self) return open_link(self) end },
    }
    if user then
      table.insert(items, 1, { label = "Daily recommendations", note = "for " .. user.name,
        open = function() return tracks_node("Daily recommendations", mine(api.daily)) end })
      table.insert(items, 2, { label = "Private FM", note = P.fm and P.track and "playing" or "an endless stream picked for you",
        run = function(self) return start_fm(self) end })
      table.insert(items, 3, { label = "My playlists",
        open = function() return list_node("My playlists", mine(api.my_playlists), playlist_node) end })
      table.insert(items, 4, { label = "Cloud disk", note = "songs you uploaded",
        open = function() return tracks_node("Cloud disk", mine(api.cloud)) end })
    end
    if not api.fixed_session then
      items[#items + 1] = user and { label = "Sign out", note = user.name, run = function(self) return sign_out(self) end }
        or { label = "Sign in", note = "scan a code with your phone", run = function(self) return open_login(self) end }
    end
    return items
  end }
end

local function stack(self)
  local c = self.cache
  if not c.stack then c.stack = { home() } end
  return c.stack
end

local function top(self)
  local s = stack(self)
  return s[#s]
end

local function items_of(n)
  if n.live and n.load then n.items = n.load() or {} end
  return n.items or {}
end

local function selected(self)
  local n = top(self)
  return items_of(n)[n.sel], n
end

-- 在最后一行说一句话，过几秒自己消失
local function say(self, msg, bad)
  local c = self.cache
  c.msg, c.msg_bad = msg, bad
  local id = (c.msg_n or 0) + 1
  c.msg_n = id
  self:redraw()
  self:after(bad and 8 or 4, function()
    if c.msg_n == id then
      c.msg = nil
      self:redraw()
    end
  end)
end

-- 取一层菜单的内容。先画出「Loading…」，再在下一个回调里联网，这样按键不会像卡住了一样没反应
local function load(self, n)
  if n.items or not n.load or n.live then return self:redraw() end
  -- 请求要靠播放进程加密，第一次用得先把它编出来
  n.loading = engine.built() and "Loading…" or "First run: building the audio engine. This takes about half a minute…"
  self:redraw()
  self:after(0, function()
    local items, err = n.load()
    n.loading, n.items, n.err = nil, items or {}, err
    n.sel = math.max(1, math.min(n.sel, #n.items))
    self:redraw()
  end)
end

-- 进到下一层。replace：换掉现在这一层（换一种搜索结果时用），首页不会被换掉
local function push(self, n, replace)
  local s = stack(self)
  s[replace and math.max(2, #s) or #s + 1] = n
  load(self, n)
end

local function back(self)
  local s = stack(self)
  if #s > 1 then s[#s] = nil end
  self:redraw()
end

function search(self, text, kind)
  text = text or self:input { title = "Search songs, playlists, albums and artists" }
  text = text and text:gsub("^%s+", ""):gsub("%s+$", "") or ""
  if text == "" then return { ok = false, error = "cancelled" } end
  push(self, search_node(text, kind), top(self).search ~= nil)
  return { ok = true }
end

-- 歌单的链接（https://music.163.com/playlist?id=123）或者光一个数字
function open_link(self, text)
  text = text or self:input { title = "Playlist link or ID" }
  local id = text and (text:match("[?&]id=(%d+)") or text:match("playlist/(%d+)") or text:match("^%s*(%d+)%s*$"))
  if not id then
    if text and text ~= "" then say(self, "That does not look like a playlist link or ID", true) end
    return { ok = false, error = "no playlist id" }
  end
  push(self, playlist_node({ id = id, name = "Playlist " .. id }))
  return { ok = true, id = id }
end

-- ---------- 登录 ----------
-- 扫码登录：要一个 key，把它编成二维码画出来，每两秒问一次扫得怎么样了。
-- 这一层菜单是 kind = "login" 的 node：qr 是二维码的格子，state 是 waiting / scanned，codes 是已经换过几个码

local fetch_login

local function poll_login(self, n, key)
  self:after(2, function()
    -- 已经退出这一层，或者换了新的码：这一轮不问了
    if top(self) ~= n or n.key ~= key then return end
    local state = api.qr_check(key)
    if state == "done" then
      local user = api.account()
      if user then
        P.sync_likes()
        P.save()
        self.cache.stack = nil
        return say(self, "Signed in as " .. user.name)
      end
      n.qr, n.key, n.err = nil, nil, "The sign-in did not finish. Press r to try again."
      return self:redraw()
    elseif state == "expired" then
      -- 码过期了自动换新的；换过几次还没人扫，就停下等按 r，不在没人看的窗格里一直问
      if (n.codes or 0) < 5 then return fetch_login(self, n) end
      n.qr, n.key, n.err = nil, nil, "The sign-in code expired. Press r for a new one."
      return self:redraw()
    end
    n.state = state or n.state -- 这次没问到：下次再问
    self:redraw()
    poll_login(self, n, key)
  end)
end

function fetch_login(self, n)
  n.loading, n.err, n.qr, n.key = true, nil, nil, nil
  self:redraw()
  self:after(0, function()
    local key, err = api.qr_key()
    local rows
    if key then rows, err = engine.qr(api.qr_text(key)) end
    n.loading = nil
    if not rows then
      n.err = err
      return self:redraw()
    end
    n.key, n.qr, n.state, n.codes = key, rows, "waiting", (n.codes or 0) + 1
    self:redraw()
    poll_login(self, n, key)
  end)
end

function open_login(self)
  local n = node { title = "Sign in", kind = "login" }
  push(self, n)
  fetch_login(self, n)
  return { ok = true }
end

-- 开始放私人 FM，并切到「正在播放」那一页
function start_fm(self)
  local ok, err, code = P.play_fm()
  if err then
    if code == 301 then
      api.user = nil
      P.sync_likes()
      P.save()
    end
    say(self, err, true)
    return { ok = false, error = err }
  end
  if ok and top(self).kind ~= "now" then push(self, node { title = "Now playing", kind = "now" }) end
  return { ok = ok or false }
end

function sign_out(self)
  api.sign_out()
  P.sync_likes()
  P.save()
  self.cache.stack = nil
  say(self, "Signed out")
  return { ok = true }
end

-- ---------- 画面 ----------

local MODE = { order = "→ in order", loop = "↻ repeat all", one = "↻ repeat one", shuffle = "⤮ shuffle" }
local FM = "◉ private FM" -- 放私人 FM 时顺序由服务定，播放模式那一栏显示这个
local ICON = { playing = "▶", paused = "‖", loading = "…", idle = "■" }

-- 把窗格分成几块：返回各块的行号和大小，draw 和鼠标都用它。从上往下：
-- 第 1 行路径，（空行），列表，（空行，歌词），现在这首，进度条，最后一行提示
local function layout(n, w, h)
  local g = { w = w, h = h, margin = w >= 110 and 4 or (w >= 60 and 2 or 1) }
  g.inner = math.max(1, w - 2 * g.margin)
  g.x = g.margin + 1
  local lyric_rows = h >= 40 and 7 or (h >= 30 and 5 or (h >= 22 and 3 or (h >= 15 and 1 or 0)))
  local gap = h >= 12 and 1 or 0
  -- 登录时地方都留给二维码；「正在播放」那一页自己画歌词
  if n.kind == "login" then lyric_rows, gap = 0, 0 end
  if n.kind == "now" then lyric_rows = 0 end
  g.hints, g.bar, g.now = h, h - 1, h - 2
  g.lyric_rows = lyric_rows
  g.lyric_y = g.now - (lyric_rows > 0 and lyric_rows + gap or 0)
  g.list_y = 2 + gap
  g.list_h = g.lyric_y - g.list_y - gap
  g.cols = g.inner >= 140 and 2 or 1
  g.cw = math.floor(g.inner / g.cols)
  return g
end

-- 一首歌占一行，各栏对齐：歌名、歌手、（够宽时）专辑、♥、时长。窄了先去掉专辑，再去掉歌手
local function track_spans(t, w, selected)
  local now = P.track and P.track.id == t.id
  -- 会员专享、付费专辑的歌没登录放不了，先标暗
  local locked = t.unavailable or ((t.fee == 1 or t.fee == 4) and not api.signed_in())
  local name_style = now and S.playing or (locked and S.off or (selected and S.accent or S.plain))
  local name = (now and "♪ " or "") .. clean(t.name)
  local room = w - 8 -- 尾巴 8 格：♥ 和右对齐的时长
  if room < 4 then return { name_style(fit(name, w)) } end
  local album_w = (w >= 90 and t.album ~= "") and math.floor(room * 0.3) or 0
  local artist_w = room >= 16 and math.floor(room * (album_w > 0 and 0.26 or 0.4)) or 0
  local spans = { name_style(pad(name, room - artist_w - album_w)) }
  if artist_w > 0 then spans[#spans + 1] = S.dim("  " .. pad(clean(t.artists), artist_w - 2)) end
  if album_w > 0 then spans[#spans + 1] = S.dim("  " .. pad(clean(t.album), album_w - 2)) end
  spans[#spans + 1] = S.heart(P.is_liked(t.id) and " ♥ " or "   ")
  spans[#spans + 1] = S.dim(string.format("%5s", t.dur > 0 and clock(t.dur) or ""))
  return spans
end

local function draw_item(f, x, y, w, n, item, head, selected)
  local spans = { (selected and S.accent or S.dim)(head) }
  local room = w - width(head)
  if n.kind == "tracks" then
    for _, span in ipairs(track_spans(item, room, selected)) do spans[#spans + 1] = span end
  else
    local label = fit(clean(item.label), room)
    spans[#spans + 1] = (selected and S.accent or S.plain)(label)
    local left = room - width(label)
    if item.note and left >= 6 then spans[#spans + 1] = S.dim(fit("  " .. clean(item.note), left)) end
  end
  f:print(x, y, unpack(spans))
end

local EMPTY = {
  liked = "No liked songs yet. Press f on a song to like it.",
  queue = "The queue is empty. Open a list and press enter on a song.",
  saved = "No saved playlists yet. Press s inside a playlist to save it.",
}

local function draw_list(f, g, n)
  local items = items_of(n)
  if n.loading then return f:print(g.x, g.list_y, S.dim(fit(n.loading == true and "Loading…" or n.loading, g.inner))) end
  if n.err then return f:print(g.x, g.list_y, S.bad(fit(n.err, g.inner))) end
  if #items == 0 then
    local empty = n.liked and EMPTY.liked or n.queue and EMPTY.queue or n.saved and EMPTY.saved or "Nothing here."
    return f:print(g.x, g.list_y, S.dim(fit(empty, g.inner)))
  end
  n.sel = math.max(1, math.min(n.sel, #items))
  local row = math.floor((n.sel - 1) / g.cols)
  n.top = math.max(0, math.min(n.top, row), row - g.list_h + 1)
  local number = "%" .. #tostring(#items) .. "d. "
  for i = n.top * g.cols + 1, math.min(#items, (n.top + g.list_h) * g.cols) do
    local col, r = (i - 1) % g.cols, math.floor((i - 1) / g.cols) - n.top
    local head = (i == n.sel and "▸" or " ") .. string.format(number, i)
    draw_item(f, g.x + col * g.cw, g.list_y + r, g.cw - 2, n, items[i], head, i == n.sel)
  end
end

local SCAN = { waiting = "Waiting for the scan…", scanned = "Scanned. Now confirm on your phone." }
local QUIET = 2 -- 二维码四周留白的格数，扫码要靠它认边

-- 二维码一行字画两行格子：上下都黑是 █，只有上面黑是 ▀，只有下面黑是 ▄
local function draw_login(f, g, n)
  if n.loading then return f:print(g.x, g.list_y, S.dim("Getting a sign-in code…")) end
  if n.err then return f:print(g.x, g.list_y, S.bad(fit(n.err, g.inner))) end
  local rows = n.qr
  if not rows then return end
  local size = #rows + QUIET * 2
  local qh = math.ceil(size / 2)
  local status = SCAN[n.state] or SCAN.waiting
  -- 够宽就把说明放在码的右边，不够就在码下面放两行
  local side = g.inner >= size + 3 + 32
  local need = side and qh or qh + 2
  if g.inner < size or g.list_h < need then
    f:print(g.x, g.list_y, S.bad(fit("This pane is too small to show the sign-in code.", g.inner)))
    if g.list_h >= 2 then
      f:print(g.x, g.list_y + 1, S.dim(fit(string.format(
        "Make it at least %d columns by %d rows, or run Open RexMusic in a New Tab.",
        size + 2 * g.margin, need + g.h - g.list_h), g.inner)))
    end
    return
  end
  local function dark(y, x)
    local row = rows[y]
    return row ~= nil and x >= 1 and row:sub(x, x) == "1"
  end
  for r = 0, qh - 1 do
    local line = {}
    for x = 1 - QUIET, #rows + QUIET do
      local up, down = dark(2 * r + 1 - QUIET, x), dark(2 * r + 2 - QUIET, x)
      line[#line + 1] = up and (down and "█" or "▀") or (down and "▄" or " ")
    end
    f:print(g.x, g.list_y + r, S.code(table.concat(line)))
  end
  if side then
    local x, room = g.x + size + 3, g.inner - size - 3
    local text = {
      { S.accent, "Sign in to NetEase Cloud Music" }, {},
      { S.plain, "1. Open the app on your phone" }, { S.plain, "2. Scan this code" }, { S.plain, "3. Confirm on the phone" }, {},
      { S.bold, status }, {}, { S.dim, "r new code · esc cancel" },
    }
    for i, line in ipairs(text) do
      if line[2] and i <= g.list_h then f:print(x, g.list_y + i - 1, line[1](fit(line[2], room))) end
    end
  else
    f:print(g.x, g.list_y + qh, S.bold(fit(status, g.inner)))
    f:print(g.x, g.list_y + qh + 1, S.dim(fit("Scan with the NetEase Cloud Music app · r new code · esc cancel", g.inner)))
  end
end

-- text 里前面显示宽度不超过 w 的那一段（不拆开一个字）
local function prefix(text, w)
  local used, bytes = 0, 0
  for ch in text:gmatch("[%z\1-\127\194-\244][\128-\191]*") do
    used = used + width(ch)
    if used > w then break end
    bytes = bytes + #ch
  end
  return text:sub(1, bytes)
end

-- 在 (x, y) 起、宽 w、高 rows 的一块里画歌词：正在唱的那句在中间，唱过的字用 hl 这个样式，前后各几句。
-- stacked：翻译另起一行放在那句下面（地方大时用）；否则跟在那句后面
local function draw_lyrics(f, x, y, w, rows, hl, stacked)
  if rows < 1 or w < 4 then return end
  local half = math.floor((rows - 1) / 2)
  local lines = P.lines
  local note = not P.track and "Pick a song and press enter. The music keeps playing when you close this pane."
    or not lines and "…" or #lines == 0 and "No lyrics for this song"
  if note then return f:print(x, y + half, S.dim(fit(note, w))) end
  local at = lyrics.at(lines, P.pos() + 0.2)
  local i, translation = at - half, nil
  for r = 0, rows - 1 do
    if translation then
      f:print(x, y + r, S.dim(fit(translation, w)))
      translation = nil
    else
      local line = lines[i]
      if line then
        local text = fit(clean(line.text), w)
        local spans = { S.dim(text) }
        if i == at then
          -- 这一句唱到哪了：按它到下一句之间过去了多少时间来算（没有下一句就当它 5 秒）
          local till = lines[i + 1] and lines[i + 1].t or line.t + 5
          local sung = prefix(text, math.ceil(width(text) * math.min(1, (P.pos() + 0.5 - line.t) / math.max(0.5, till - line.t))))
          spans = { hl(sung), S.bold(text:sub(#sung + 1)) }
        end
        if i == at and line.tr then
          if stacked then
            translation = clean(line.tr)
          elseif w - width(text) >= 8 then
            spans[#spans + 1] = S.dim(fit("   " .. clean(line.tr), w - width(text)))
          end
        end
        f:print(x, y + r, unpack(spans))
      end
      i = i + 1
    end
  end
end

-- 列表下面那一小块：够高时左边一张小封面，右边歌词
local function draw_strip(f, g)
  local rows = g.lyric_rows
  if rows == 0 then return end
  local x, w = g.x, g.inner
  if rows >= 5 and P.track and w >= rows * 2 + 30 then
    draw_cover(f, x, g.lyric_y, rows * 2, rows)
    x, w = x + rows * 2 + 2, w - rows * 2 - 2
  end
  draw_lyrics(f, x, g.lyric_y, w, rows, highlight(), false)
end

-- 「正在播放」那一页：封面、歌名、歌手、专辑、接下来放什么，剩下的地方全给歌词
local function draw_now(f, g)
  local t = P.track
  if not t then return f:print(g.x, g.list_y, S.dim(fit("Nothing is playing. Pick a song and press enter.", g.inner))) end
  local x, y, w, h = g.x, g.list_y, g.inner, g.list_h
  -- 封面：够宽放在左边，不够宽放在上面，再小就不画
  local rows = math.min(h, 22, math.floor(w * 0.42 / 2))
  if rows >= 6 and w - rows * 2 - 3 >= 30 then
    draw_cover(f, x, y, rows * 2, rows)
    x, w = x + rows * 2 + 3, w - rows * 2 - 3
  else
    rows = math.min(math.floor(h * 0.4), math.floor(w / 2), 14)
    if rows >= 4 then
      draw_cover(f, x, y, rows * 2, rows)
      y, h = y + rows + 1, h - rows - 1
    end
  end
  local hl = highlight()
  -- 单曲的专辑名常常就是歌名，那就不重复一遍
  local info = { { hl, clean(t.name) }, { S.plain, clean(t.artists) }, { S.dim, t.album ~= t.name and clean(t.album) or "" } }
  local nxt = P.upcoming()
  if nxt then info[#info + 1] = { S.dim, "Next: " .. clean(nxt.name) .. " - " .. clean(nxt.artists) } end
  local used = 0
  for _, line in ipairs(info) do
    if line[2] ~= "" and used < h then
      f:print(x, y + used, line[1](fit(line[2], w)))
      used = used + 1
    end
  end
  draw_lyrics(f, x, y + used + 1, w, h - used - 1, hl, true)
end

-- 最后一行的按键提示，按现在这一层能做什么来给；放不下的从后面截掉
local function hints(n)
  if n.kind == "login" then return "r new code · esc back · ? keys · q close" end
  local play = "space pause · [ ] prev next"
  if n.kind == "now" then
    return play .. " · , . seek · f like · " .. (P.fm and "D never again · " or "m mode · ") .. "b quality · esc back · ? keys"
  end
  if n.queue then return "enter play · d remove · n now playing · " .. play .. " · esc back · ? keys" end
  if n.kind == "tracks" then
    return "enter play · n now playing · a play next · f like · " .. (n.playlist and "s save · " or "") .. play .. " · ? keys"
  end
  return "enter open · / search · n now playing · " .. play .. " · ? keys · q close"
end

local function draw_player(self, f, g, n)
  local c = self.cache
  local state, t = P.state(), P.track
  -- 现在这首。右边是音质、播放模式、音量，太窄就不要了
  local right = (P.fm and FM or MODE[P.mode]) .. "   vol " .. math.floor(P.volume * 100 + 0.5) .. "%"
  if t and P.quality then right = P.quality .. "   " .. right end
  if g.inner - width(right) < 12 then right = "" end
  local room = g.inner - width(right) - (right ~= "" and 2 or 0)
  local spans
  if t then
    local head = ICON[state] .. " "
    local heart = P.is_liked(t.id) and "♥ " or ""
    local name = fit(clean(t.name), math.max(4, room - width(head .. heart)))
    local by = fit(" - " .. clean(t.artists), room - width(head .. heart .. name))
    spans = { (state == "playing" and S.playing or S.bold)(head), S.heart(heart), highlight()(name), S.dim(by),
      S.plain(string.rep(" ", g.inner - width(head .. heart .. name .. by .. right))) }
  else
    spans = { S.dim(pad(ICON.idle .. " Nothing is playing", g.inner - width(right))) }
  end
  spans[#spans + 1] = S.dim(right)
  f:print(g.x, g.now, unpack(spans))
  -- 进度条：走过的部分是渐变的，头上一个圆点
  local pos, dur = P.pos(), P.dur()
  local time = " " .. clock(t and pos or 0) .. " / " .. clock(t and dur or 0)
  local cells = math.max(4, g.inner - width(time))
  local filled = (t and dur > 0) and math.max(1, math.floor(cells * math.min(1, pos / dur) + 0.5)) or 0
  local bar = {}
  for i = 1, cells do
    bar[i] = i > filled and S.rail("─") or shade((i - 1) / math.max(1, cells - 1))(i == filled and "●" or "━")
  end
  bar[#bar + 1] = S.dim(time)
  f:print(g.x, g.bar, unpack(bar))
  c.bar = { x = g.x, n = cells }
  -- 最后一行：一句话（窗格自己的优先，然后是播放器的），没有就是按键提示
  local note = P.note and rex.time.now() - (P.note_at or 0) < 6
  if c.msg or note then
    local bad = c.msg and c.msg_bad or not c.msg and P.note_bad
    f:print(g.x, g.hints, (bad and S.bad or S.bold)(fit(clean(c.msg or P.note), g.inner)))
  else
    f:print(g.x, g.hints, S.dim(fit(hints(n), g.inner)))
  end
end

local HELP = {
  { "enter", "Open, or play song" }, { "esc  backspace", "Back" }, { "h j k l  arrows", "Move" },
  { "g  G", "First, last" }, { "space", "Pause, resume" }, { "[  ]", "Prev, next song" },
  { ",  .", "Back, forward 10 s" }, { "-  =", "Volume down, up" }, { "m", "Play mode" },
  { "f", "Like, unlike" }, { "a", "Play next" }, { "d", "Remove from list" },
  { "s", "Save this playlist" }, { "/", "Search" }, { "tab", "Other search kinds" },
  { "n", "Now playing" }, { "t", "Show the queue" }, { "r", "Reload this list" }, { "x", "Stop" },
  { "b", "Sound quality" }, { "i", "Heartbeat mode" }, { "D", "FM: never play this" },
  { "?", "These keys" }, { "q", "Close the pane" },
}

-- 一列放不下就分成几列；窄到一列也不够宽时，说明文字截短
local function draw_help(f)
  f:print(1, 1, S.accent(" " .. NAME .. " keys"), S.dim("   any key closes this"))
  local per = math.max(1, f.height - 2)
  local cols = math.max(1, math.min(math.ceil(#HELP / per), math.floor(f.width / 28)))
  local cw = math.floor(f.width / cols)
  for i, row in ipairs(HELP) do
    local col, y = math.floor((i - 1) / per), 3 + (i - 1) % per
    if col < cols and y <= f.height then
      f:print(1 + col * cw, y, S.bold(pad(" " .. row[1], 17)), S.plain(fit(row[2], cw - 18)))
    end
  end
end

local function draw(self, f)
  local w, h = f.width, f.height
  local c = self.cache
  c.g = nil
  -- 小到放不下三块东西：只说在放什么
  if w < 24 or h < 4 then
    if w >= 4 and h >= 1 then f:print(1, 1, S.accent(fit("♪ " .. (P.track and clean(P.track.name) or NAME), w))) end
    return
  end
  if c.helping then return draw_help(f) end
  local n = top(self)
  local g = layout(n, w, h)
  c.g = g
  -- 第一行：现在在菜单的哪一层；右边是这一层有几首歌，首页是登录的人
  local levels = stack(self)
  local path = {}
  for i = 2, #levels do path[#path + 1] = clean(levels[i].title) end
  local count = #items_of(n)
  local right = n.kind == "tracks" and count .. (count == 1 and " song" or " songs")
    or (n.kind == "now" and P.track and (P.fm and FM or P.index .. " / " .. #P.queue))
    or (#levels == 1 and api.user and "♪ " .. clean(api.user.name)) or ""
  local crumb = fit(table.concat(path, " › "), g.inner - width(NAME) - width(right) - 5)
  local left = NAME .. (crumb ~= "" and " › " .. crumb or "")
  f:print(g.x, 1, S.accent(NAME), S.bold(left:sub(#NAME + 1)),
    S.dim(string.rep(" ", math.max(1, g.inner - width(left) - width(right))) .. right))
  if g.list_h >= 1 then
    if n.kind == "login" then draw_login(f, g, n) elseif n.kind == "now" then draw_now(f, g) else draw_list(f, g, n) end
  end
  draw_strip(f, g)
  draw_player(self, f, g, n)
end

-- 画的时候出错不能让窗格变成一片空白：记一次日志，在第一行说出来
local function safe(fn)
  return function(self, f)
    local ok, err = pcall(fn, self, f)
    if ok then return end
    if self.cache.draw_error ~= err then
      self.cache.draw_error = err
      rex.log("warn", "rexmusic: draw failed: " .. tostring(err))
    end
    pcall(function() f:print(1, 1, S.bad(fit("Drawing failed: " .. tostring(err), f.width))) end)
  end
end

-- ---------- 操作 ----------

local function move(self, dx, dy)
  local n = top(self)
  local items, g = items_of(n), self.cache.g
  if #items == 0 then return end
  local cols = g and g.cols or 1
  local to = n.sel + dx + dy * cols
  -- 左右不换行
  if dx ~= 0 and math.floor((to - 1) / cols) ~= math.floor((n.sel - 1) / cols) then return end
  n.sel = math.max(1, math.min(#items, to))
  self:redraw()
end

local function page(self, direction)
  local g = self.cache.g
  move(self, 0, direction * (g and g.list_h or 10))
end

local function activate(self)
  local item, n = selected(self)
  if not item then return { ok = false, error = "nothing selected" } end
  if n.kind == "tracks" then
    -- 在队列里回车是跳到那一首，别的列表是把整个列表换成队列从这首放起
    local ok
    if n.queue then
      ok = P.start(n.sel, { manual = true })
    else
      ok = P.play_list(items_of(n), n.sel, n.playlist and n.playlist.id)
    end
    return { ok = ok or false }
  end
  if item.run then return item.run(self) or { ok = true } end
  push(self, item.open())
  return { ok = true }
end

local function save_playlist(self)
  local p = top(self).playlist
  if not p then return say(self, "Open a playlist first, then press s to save it") end
  for i, old in ipairs(P.saved) do
    if old.id == p.id then
      table.remove(P.saved, i)
      P.save()
      return say(self, "Removed from saved playlists: " .. p.name)
    end
  end
  table.insert(P.saved, 1, { id = p.id, name = p.name })
  P.save()
  say(self, "Saved: " .. p.name)
end

local function remove(self)
  local item, n = selected(self)
  if not item then return end
  if n.queue then
    P.remove(n.sel)
  elseif n.saved then
    table.remove(P.saved, n.sel)
    P.save()
  elseif n.liked then
    local _, err = P.like(item)
    if err then return say(self, err, true) end
    -- 账号里的那份是联网取来的，不会自己变：把这一行拿掉
    if not n.live then table.remove(n.items, n.sel) end
  else
    return say(self, "d removes from the queue, the liked songs or the saved playlists")
  end
  self:redraw()
end

local KEYS = {
  enter = activate,
  esc = back,
  j = function(self) move(self, 0, 1) end,
  k = function(self) move(self, 0, -1) end,
  h = function(self) move(self, -1, 0) end,
  l = function(self) move(self, 1, 0) end,
  g = function(self) top(self).sel = 1 self:redraw() end,
  G = function(self) local n = top(self) n.sel = math.max(1, #items_of(n)) self:redraw() end,
  pageup = function(self) page(self, -1) end,
  pagedown = function(self) page(self, 1) end,
  space = function() P.toggle() end,
  ["]"] = function() P.next() end,
  ["["] = function() P.prev() end,
  [","] = function() P.seek(-10) end,
  ["."] = function() P.seek(10) end,
  ["-"] = function() P.set_volume(P.volume - 0.05) end,
  ["="] = function() P.set_volume(P.volume + 0.05) end,
  m = function(self)
    if P.fm then return say(self, "Private FM picks the order. Play a list to use the play modes.") end
    say(self, "Play mode: " .. MODE[P.cycle_mode()])
  end,
  f = function(self)
    local item, n = selected(self)
    local t = n.kind == "tracks" and item or P.track
    if not t then return say(self, "Select a song to like it") end
    local liked, err = P.like(t)
    if err then return say(self, err, true) end
    say(self, (liked and "Liked: " or "Unliked: ") .. t.name .. (api.user and " (in your account)" or ""))
  end,
  b = function(self)
    local level = P.cycle_level()
    for _, l in ipairs(api.LEVELS) do
      if l.name == level then
        say(self, "Sound quality: " .. l.label .. (l.name ~= "standard" and ", when the song and your account have it" or ""))
      end
    end
  end,
  i = function(self)
    local item, n = selected(self)
    local t = n.kind == "tracks" and item or P.track
    if not t then return say(self, "Select a song to start heartbeat mode from it") end
    local count, err = P.heartbeat(t)
    if not count then return say(self, err, true) end
    say(self, "Heartbeat mode: " .. count .. " songs that go with " .. t.name)
  end,
  D = function(self)
    local t, err = P.trash()
    if not t then return say(self, err, err ~= "This only works while Private FM is playing") end
    say(self, "Private FM will not play this again: " .. t.name)
  end,
  a = function(self)
    local item, n = selected(self)
    if n.kind ~= "tracks" or not item then return say(self, "Select a song to play it next") end
    P.enqueue(item)
    say(self, "Plays next: " .. item.name)
  end,
  d = remove,
  s = save_playlist,
  ["/"] = function(self) search(self) end,
  tab = function(self)
    local found = top(self).search
    if not found then return end
    for i, kind in ipairs(KINDS) do
      if kind == found.kind then return push(self, search_node(found.text, KINDS[i % #KINDS + 1]), true) end
    end
  end,
  n = function(self)
    if top(self).kind == "now" then return back(self) end
    push(self, node { title = "Now playing", kind = "now" })
  end,
  t = function(self)
    self.cache.stack = nil
    push(self, queue_node())
  end,
  r = function(self)
    local n = top(self)
    if n.kind == "login" then
      n.codes = 0
      fetch_login(self, n)
    elseif n.load and not n.live then
      n.items, n.err = nil, nil
      load(self, n)
    end
  end,
  x = function() P.stop() end,
  ["?"] = function(self) self.cache.helping = true self:redraw() end,
  q = function(self) self:close() end,
}
for other, name in pairs { down = "j", up = "k", left = "h", right = "l", backspace = "esc", ["+"] = "=",
  page_up = "pageup", page_down = "pagedown", ["return"] = "enter" } do
  KEYS[other] = KEYS[name]
end

local function key(self, ev)
  local c = self.cache
  if c.helping then
    c.helping = nil
    return self:redraw()
  end
  local handler = KEYS[ev.key] or (ev.text and KEYS[ev.text])
  if handler then handler(self) end
end

local function mouse(self, ev)
  local c = self.cache
  if c.helping then
    if ev.kind == "press" then c.helping = nil self:redraw() end
    return
  end
  local g, n = c.g, top(self)
  if not g then return end
  if ev.kind == "wheel" then return move(self, 0, (ev.dy or 0) > 0 and 1 or -1) end
  if ev.kind ~= "press" or ev.button ~= "left" then return end
  -- 点进度条：跳到那个位置
  if ev.y == g.bar and c.bar and P.track and P.dur() > 0 and ev.x >= c.bar.x and ev.x < c.bar.x + c.bar.n then
    return P.seek_to(P.dur() * (ev.x - c.bar.x) / math.max(1, c.bar.n - 1))
  end
  if ev.y == g.now then return P.toggle() end
  local row, col = ev.y - g.list_y, math.floor((ev.x - g.x) / g.cw)
  if row < 0 or row >= g.list_h or col < 0 or col >= g.cols then return end
  local i = (n.top + row) * g.cols + col + 1
  if not items_of(n)[i] then return end
  -- 点一下选中，再点一下打开或者播放
  if n.sel == i then return activate(self) end
  n.sel = i
  self:redraw()
end

-- ---------- 给脚本用的方法 ----------

local function status()
  local t = P.track
  return {
    state = P.state(), track = t and { id = t.id, name = t.name, artists = t.artists, liked = P.is_liked(t.id) } or nil,
    pos = math.floor(P.pos() * 10) / 10, dur = P.dur(), volume = P.volume, mode = P.mode,
    index = P.index, queue = #P.queue, liked = #P.liked, note = P.note, user = api.user and api.user.name or nil,
    cover = P.cover ~= nil, fm = P.fm, level = P.level, quality = P.quality,
  }
end

-- 做完一件事再报一次状态
local function then_status(fn)
  return function(_, args)
    fn(args)
    return status()
  end
end

local methods = {
  status = { description = "Say what is playing, where it is in the song, the volume, the play mode and the size of the queue", run = status },
  toggle = { title = "Play or Pause", description = "Pause the music, or resume it", run = then_status(P.toggle) },
  next = { title = "Next Song", description = "Play the next song in the queue", run = then_status(P.next) },
  previous = { title = "Previous Song", description = "Go back to the start of the song, or to the previous song", run = then_status(P.prev) },
  stop = { title = "Stop Playing", description = "Stop the music", run = then_status(P.stop) },
  volume = { args = { value = "number" }, description = "Set the volume, from 0 to 100",
    run = then_status(function(args) P.set_volume(args.value / 100) end) },
  seek = { args = { to = "number" }, description = "Jump to a position in the song, in seconds",
    run = then_status(function(args) P.seek_to(args.to) end) },
  mode = { title = "Change Play Mode", description = "Switch between playing in order, repeating the queue, repeating one song and shuffle",
    run = then_status(P.cycle_mode) },
  like = { title = "Like Song", description = "Like the song that is playing, or unlike it. Signed in, this changes the liked songs of your account.",
    run = function()
      local liked, err = P.like(P.track)
      return { liked = liked or false, error = err }
    end },
  fm = { title = "Play Private FM", description = "Play the endless stream the service picks for you. Needs you to be signed in.",
    run = function(self) return start_fm(self) end },
  trash = { description = "In Private FM: never play this song again, and go to the next one",
    run = function()
      local t, err = P.trash()
      return { ok = t ~= nil, error = err }
    end },
  quality = { title = "Change Sound Quality", description = "Switch to the next sound quality: 128k, 192k, 320k, lossless, hi-res",
    run = then_status(P.cycle_level) },
  heartbeat = { description = "Heartbeat mode: fill the queue with songs that go with the one that is playing",
    run = function()
      if not P.track then return { ok = false, error = "nothing is playing" } end
      local count, err = P.heartbeat(P.track)
      return { ok = count ~= nil, songs = count, error = err }
    end },
  search = { title = "Search Music", args = { text = "string?", kind = "string?" },
    description = "Search for songs. kind is songs, playlists, albums or artists. Without text, asks for it.",
    run = function(self, args) return search(self, args.text, args.kind) end },
  playlist = { args = { link = "string" }, description = "Open a playlist by its link or ID",
    run = function(self, args) return open_link(self, args.link) end },
  select = { args = { index = "number" }, description = "Select an item of the list that is showing, counting from 1",
    run = function(self, args)
      local n = top(self)
      if not items_of(n)[args.index] then return { ok = false, error = "no such item" } end
      n.sel = args.index
      self:redraw()
      return { ok = true }
    end },
  open = { description = "Open the selected menu, or play the selected song", run = activate },
  back = { description = "Go back one menu", run = function(self) back(self) return { ok = true } end },
  view = { description = "Say which menu is showing, its items and which one is selected",
    run = function(self)
      local n, path, items = top(self), {}, {}
      for i, level in ipairs(stack(self)) do path[i] = level.title end
      for i, item in ipairs(items_of(n)) do
        if i <= 200 then items[i] = { label = item.label or item.name, id = item.id, artists = item.artists } end
      end
      return { path = rex.json.array(path), kind = n.kind, items = rex.json.array(items), selected = n.sel,
        loading = n.loading and true or false, error = n.err, sign_in = n.kind == "login" and n.qr and n.state or nil }
    end },
}

rex.block_type {
  name = "felix.rexmusic.player",
  title = NAME,
  description = "A music player: charts, playlists, search, lyrics. Pick a song and press enter. The music keeps playing when the pane is closed.",
  create = function(self)
    P.views[self.id] = self
    self:set_title(NAME)
    -- 有登录凭据但还不知道是谁（用的是 cookie 文件，或者状态文件丢了）：问一次
    if not api.user and api.has_session() then
      self:after(0, function()
        if api.account() then
          P.sync_likes()
          P.save()
        end
        self:redraw()
      end)
    end
    -- 进度条和歌词要动：有歌在放时每半秒重画一次。标签页的标题跟着歌名走
    self:every(0.5, function()
      local title = P.track and ("♪ " .. fit(clean(P.track.name), 24)) or NAME
      if self.cache.title ~= title then
        self.cache.title = title
        self:set_title(title)
      end
      -- 没歌在放时，播放器说的那句话到时间也要擦掉
      if P.track or (P.note and rex.time.now() - (P.note_at or 0) < 7) then self:redraw() end
    end)
  end,
  close = function(self) P.views[self.id] = nil end,
  draw = safe(draw),
  key = key,
  on = { mouse = mouse },
  methods = methods,
}
