-- 窗格 felix.rexmusic.player：菜单一层层往里走，选一首歌回车就放；下面是歌词、现在这首和进度条。
-- 所有按键都走下面的 key 函数（不用 methods 的 keys），这样一处就能看全；methods 是给脚本和快捷键调用的。

local api = require("rexmusic.api")
local P = require("rexmusic.player")

local NAME = "RexMusic"
local width = rex.text.width
local unpack = table.unpack or unpack

-- ---------- 样式 ----------

local function style(t) return rex.tui.style(t) end
local PRIMARY = "#f472b6"
local S = {
  plain = style {}, bold = style { bold = true }, dim = style { dim = true },
  title = style { fg = PRIMARY, bold = true },
  picked = style { fg = PRIMARY, bold = true },
  playing = style { fg = "#34d399", bold = true },
  liked = style { fg = "#fb7185" },
  off = style { dim = true, italic = true },
  lyric = style { fg = PRIMARY, bold = true },
  bad = style { fg = "red", bold = true },
  rail = style { fg = "#4b5563" },
}

-- 进度条的渐变：青 → 紫 → 粉。每个颜色的样式只建一次
local STOPS = { { 0x22, 0xd3, 0xee }, { 0xa7, 0x8b, 0xfa }, { 0xf4, 0x72, 0xb6 } }
local shades = {}
local function shade(at) -- at：0 到 1
  local x = math.max(0, math.min(1, at)) * (#STOPS - 1)
  local i = math.min(#STOPS - 2, math.floor(x)) + 1
  local k = x - (i - 1)
  local a, b = STOPS[i], STOPS[i + 1]
  local hex = string.format("#%02x%02x%02x", math.floor(a[1] + (b[1] - a[1]) * k + 0.5),
    math.floor(a[2] + (b[2] - a[2]) * k + 0.5), math.floor(a[3] + (b[3] - a[3]) * k + 0.5))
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

-- ---------- 菜单 ----------
-- 一层菜单是一个 node：{ title, kind = "menu" | "tracks", items, load, sel, top, ... }
--   menu 的 item：{ label, note, open = function() return node end } 或 { label, run = function(self) end }
--   tracks 的 item：一首歌 { id, name, artists, album, dur, fee }
-- load 是取 items 的函数（要联网的在打开之后才调）；live 的 node 每次画之前都重新取（队列、收藏这些会变的）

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

-- 一串歌单：排行榜、推荐、热门
local function playlists_node(title, fetch)
  return node { title = title, kind = "menu", load = function()
    local list, err = fetch()
    if not list then return nil, err end
    local items = {}
    for _, p in ipairs(list) do
      items[#items + 1] = { label = p.name, note = p.note or (p.count and p.count .. " songs") or nil,
        open = function() return playlist_node(p) end }
    end
    return items
  end }
end

local KINDS = { "songs", "playlists", "albums", "artists" }
local function search_node(text, kind)
  local known = false
  for _, k in ipairs(KINDS) do known = known or k == kind end
  if not known then kind = "songs" end
  local title = "Search “" .. fit(clean(text), 24) .. "” · " .. kind
  local n
  if kind == "songs" then
    n = tracks_node(title, function() return api.search(text, "songs") end)
  else
    n = node { title = title, kind = "menu", load = function()
      local list, err = api.search(text, kind)
      if not list then return nil, err end
      local items = {}
      for _, x in ipairs(list) do
        items[#items + 1] = { label = x.name, note = x.note or (x.count and x.count .. " songs") or nil, open = function()
          if kind == "playlists" then return playlist_node(x) end
          if kind == "albums" then return tracks_node(x.name, function() return api.album(x.id) end) end
          return tracks_node(x.name, function() return api.artist(x.id) end)
        end }
      end
      return items
    end }
  end
  n.search = { text = text, kind = kind }
  return n
end

local function copy(list)
  local out = {}
  for i, t in ipairs(list) do out[i] = t end
  return out
end

local push, replace, search, open_link

local function home()
  return node { title = NAME, kind = "menu", items = {
    { label = "Charts", open = function() return playlists_node("Charts", api.charts) end },
    { label = "Recommended playlists", open = function() return playlists_node("Recommended playlists", api.recommended) end },
    { label = "Popular playlists", open = function() return playlists_node("Popular playlists", api.popular) end },
    { label = "Search", note = "/", run = function(self) search(self) end },
    { label = "Liked songs", open = function() return tracks_node("Liked songs", function() return copy(P.liked) end, { live = true, liked = true }) end },
    { label = "Recently played", open = function() return tracks_node("Recently played", function() return copy(P.history) end, { live = true }) end },
    { label = "Queue", open = function() return tracks_node("Queue", function() return copy(P.queue) end, { live = true, queue = true, sel = math.max(1, P.index) }) end },
    { label = "Saved playlists", open = function()
      return node { title = "Saved playlists", kind = "menu", live = true, saved = true, load = function()
        local items = {}
        for _, p in ipairs(P.saved) do items[#items + 1] = { label = p.name, id = p.id, open = function() return playlist_node(p) end } end
        return items
      end }
    end },
    { label = "Open a playlist by link", run = function(self) open_link(self) end },
  } }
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
  n.loading = true
  self:redraw()
  self:after(0, function()
    local items, err = n.load()
    n.loading, n.items, n.err = nil, items or {}, err
    n.sel = math.max(1, math.min(n.sel, #n.items))
    self:redraw()
  end)
end

function push(self, n)
  local s = stack(self)
  s[#s + 1] = n
  load(self, n)
end

function replace(self, n)
  local s = stack(self)
  s[math.max(2, #s)] = n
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
  local n = search_node(text, kind)
  if top(self).search then replace(self, n) else push(self, n) end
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

-- ---------- 画面 ----------

local MODE = { order = "→ in order", loop = "↻ repeat all", one = "↻ repeat one", shuffle = "⤮ shuffle" }
local ICON = { playing = "▶", paused = "‖", loading = "…", idle = "■" }

-- 把窗格分成几块：返回各块的行号和大小，draw 和鼠标都用它
local function layout(n, w, h)
  local g = { w = w, h = h, margin = w >= 110 and 4 or (w >= 60 and 2 or 1) }
  g.inner = math.max(1, w - 2 * g.margin)
  local lyric_rows = h >= 30 and 5 or (h >= 22 and 3 or (h >= 15 and 1 or 0))
  local gaps = h >= 12
  -- 从下往上：按键提示、进度条、现在这首、（空行、歌词）
  g.hints, g.bar, g.now = h, h - 1, h - 2
  g.lyric_rows = lyric_rows
  g.lyric_y = g.now - (lyric_rows > 0 and (lyric_rows + (gaps and 1 or 0)) or 0)
  g.list_y = gaps and 3 or 2
  g.list_h = (lyric_rows > 0 and g.lyric_y or g.now) - g.list_y - (gaps and 1 or 0)
  g.cols = g.inner >= 100 and 2 or 1
  g.cw = math.floor(g.inner / g.cols)
  return g
end

local function draw_item(f, x, y, cw, n, item, i, digits, selected)
  local w = cw - 2
  local head = (selected and "▸" or " ") .. string.format("%" .. digits .. "d. ", i)
  local spans = { (selected and S.picked or S.dim)(head) }
  local room = w - width(head)
  if n.kind == "tracks" then
    local now = P.track and P.track.id == item.id
    local tail = (P.is_liked(item.id) and "♥ " or "") .. (item.dur > 0 and clock(item.dur) or "")
    room = room - width(tail) - 1
    local name = fit((now and "♪ " or "") .. clean(item.name), room)
    -- 会员专享、付费专辑的歌没登录放不了，先标暗
    local locked = item.unavailable or ((item.fee == 1 or item.fee == 4) and not api.signed_in)
    local st = now and S.playing or (locked and S.off or (selected and S.picked or S.plain))
    spans[#spans + 1] = st(name)
    local left = room - width(name)
    local by = left >= 6 and item.artists ~= "" and fit("  " .. clean(item.artists), left) or ""
    spans[#spans + 1] = S.dim(by .. string.rep(" ", math.max(0, left - width(by)) + 1))
    spans[#spans + 1] = S.dim(tail)
  else
    local label = fit(clean(item.label), room)
    spans[#spans + 1] = (selected and S.picked or S.plain)(label)
    local left = room - width(label)
    if item.note and left >= 6 then spans[#spans + 1] = S.dim(fit("  " .. clean(item.note), left)) end
  end
  f:print(x, y, unpack(spans))
end

local HELP = {
  { "enter", "Open, or play song" }, { "esc  backspace", "Back" }, { "h j k l  arrows", "Move" },
  { "g  G", "First, last" }, { "space", "Pause, resume" }, { "[  ]", "Prev, next song" },
  { ",  .", "Back, forward 10 s" }, { "-  =", "Volume down, up" }, { "m", "Play mode" },
  { "f", "Like, unlike" }, { "a", "Play next" }, { "d", "Remove from list" },
  { "s", "Save this playlist" }, { "/", "Search" }, { "tab", "Other search kinds" },
  { "t", "Show the queue" }, { "r", "Reload this list" }, { "x", "Stop" },
  { "?", "These keys" }, { "q", "Close the pane" },
}

-- 一列放不下就分成几列；窄到一列也不够宽时，说明文字截短
local function draw_help(f)
  f:print(1, 1, S.title(" " .. NAME .. " keys"), S.dim("   any key closes this"))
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

local function draw_list(self, f, g, n)
  local items = items_of(n)
  local x0 = g.margin + 1
  if n.loading then return f:print(x0, g.list_y, S.dim("Loading…")) end
  if n.err then return f:print(x0, g.list_y, S.bad(fit(n.err, g.inner)), S.dim("")) end
  if #items == 0 then
    local empty = n.liked and "No liked songs yet. Press f on a song to like it."
      or n.queue and "The queue is empty. Open a list and press enter on a song."
      or n.saved and "No saved playlists yet. Press s inside a playlist to save it."
      or "Nothing here."
    return f:print(x0, g.list_y, S.dim(fit(empty, g.inner)))
  end
  n.sel = math.max(1, math.min(n.sel, #items))
  local row = math.floor((n.sel - 1) / g.cols)
  n.top = math.max(0, math.min(n.top, row), row - g.list_h + 1)
  local digits = #tostring(#items)
  for i = n.top * g.cols + 1, math.min(#items, (n.top + g.list_h) * g.cols) do
    local col, r = (i - 1) % g.cols, math.floor((i - 1) / g.cols) - n.top
    draw_item(f, x0 + col * g.cw, g.list_y + r, g.cw, n, items[i], i, digits, i == n.sel)
  end
end

local function draw_lyrics(f, g)
  if g.lyric_rows == 0 then return end
  local x0, lines = g.margin + 1, P.lines
  local mid = g.lyric_y + math.floor(g.lyric_rows / 2)
  if not P.track then
    return f:print(x0, mid, S.dim(fit("Pick a song and press enter. The music keeps playing when you close this pane.", g.inner)))
  end
  if not lines then return f:print(x0, mid, S.dim("…")) end
  if #lines == 0 then return f:print(x0, mid, S.dim("No lyrics for this song")) end
  local at = require("rexmusic.lyrics").at(lines, P.pos() + 0.2)
  for r = 0, g.lyric_rows - 1 do
    local line = lines[at + r - math.floor(g.lyric_rows / 2)]
    if line then
      local current = at + r - math.floor(g.lyric_rows / 2) == at
      local text = fit(clean(line.text), g.inner)
      local spans = { (current and S.lyric or S.dim)(text) }
      local left = g.inner - width(text)
      if line.tr and current and left >= 8 then spans[#spans + 1] = S.dim(fit("   " .. clean(line.tr), left)) end
      f:print(x0, g.lyric_y + r, unpack(spans))
    end
  end
end

local function draw_player(self, f, g)
  local x0, c = g.margin + 1, self.cache
  local state, t = P.state(), P.track
  -- 现在这首
  if g.now >= 2 then
    local right = MODE[P.mode] .. "   vol " .. math.floor(P.volume * 100 + 0.5) .. "%"
    if t and P.quality then right = P.quality .. "   " .. right end
    local room = g.inner - width(right) - 2
    local spans
    if t then
      local head = ICON[state] .. " " .. (P.is_liked(t.id) and "♥ " or "")
      local name = fit(clean(t.name), math.max(4, room - width(head)))
      local by = fit(" - " .. clean(t.artists), math.max(0, room - width(head) - width(name)))
      spans = { (state == "playing" and S.playing or S.bold)(head), S.title(name), S.dim(by) }
      spans[#spans + 1] = S.plain(string.rep(" ", math.max(1, g.inner - width(head) - width(name) - width(by) - width(right))))
    else
      spans = { S.dim(pad(ICON.idle .. " Nothing is playing", math.max(1, g.inner - width(right)))) }
    end
    if room >= 10 then spans[#spans + 1] = S.dim(right) end
    f:print(x0, g.now, unpack(spans))
  end
  -- 进度条
  if g.bar >= 2 then
    local pos, dur = P.pos(), P.dur()
    local time = t and (" " .. clock(pos) .. " / " .. clock(dur)) or " 0:00 / 0:00"
    local n = math.max(4, g.inner - width(time))
    local filled = (t and dur > 0) and math.floor(n * math.min(1, pos / dur) + 0.5) or 0
    local spans = {}
    for i = 1, n do
      spans[i] = i <= filled and shade((i - 1) / math.max(1, n - 1))("━") or S.rail("─")
    end
    spans[#spans + 1] = S.dim(time)
    f:print(x0, g.bar, unpack(spans))
    c.bar = { x = x0, n = n }
  end
  -- 最后一行：一句话，或者按键提示
  local note = P.note and rex.time.now() - (P.note_at or 0) < 6 and P.note or nil
  if c.msg then
    f:print(x0, g.hints, (c.msg_bad and S.bad or S.bold)(fit(clean(c.msg), g.inner)))
  elseif note then
    f:print(x0, g.hints, (P.note_bad and S.bad or S.bold)(fit(clean(note), g.inner)))
  else
    f:print(x0, g.hints, S.dim(fit("enter play · space pause · [ ] prev next · / search · f like · m mode · ? keys · q close", g.inner)))
  end
end

local function draw(self, f)
  local w, h = f.width, f.height
  local c = self.cache
  c.g = nil
  if w < 24 or h < 4 then
    if w >= 4 and h >= 1 then f:print(1, 1, S.title(fit("♪ " .. (P.track and clean(P.track.name) or NAME), w))) end
    return
  end
  if c.helping then return draw_help(f) end
  local n = top(self)
  local g = layout(n, w, h)
  c.g = g
  -- 第一行：现在在菜单的哪一层
  local path = {}
  for i, level in ipairs(stack(self)) do path[i] = clean(level.title) end
  local count = #items_of(n)
  local right = n.kind == "tracks" and count .. (count == 1 and " song" or " songs") or ""
  local crumb = fit(table.concat(path, " › ", 2), math.max(0, g.inner - width(NAME) - width(right) - 5))
  local spans = { S.title(NAME) }
  if crumb ~= "" then spans[#spans + 1] = S.bold(" › " .. crumb) end
  local used = width(NAME) + (crumb ~= "" and width(crumb) + 3 or 0)
  spans[#spans + 1] = S.dim(string.rep(" ", math.max(1, g.inner - used - width(right))) .. right)
  f:print(g.margin + 1, 1, unpack(spans))
  if g.list_h >= 1 then draw_list(self, f, g, n) end
  draw_lyrics(f, g)
  draw_player(self, f, g)
end

local function safe(fn)
  return function(self, f)
    local ok, err = pcall(fn, self, f)
    if not ok then
      if self.cache.draw_error ~= err then
        self.cache.draw_error = err
        rex.log("warn", "rexmusic: draw failed: " .. tostring(err))
      end
      pcall(function() f:print(1, 1, S.bad(fit("Drawing failed: " .. tostring(err), f.width))) end)
    end
  end
end

-- ---------- 操作 ----------

local function selected(self)
  local n = top(self)
  return items_of(n)[n.sel], n
end

local function move(self, dx, dy)
  local n = top(self)
  local items, g = items_of(n), self.cache.g
  if #items == 0 then return end
  local cols = g and g.cols or 1
  local to = n.sel + dx + dy * cols
  if dx ~= 0 and math.floor((to - 1) / cols) ~= math.floor((n.sel - 1) / cols) then return end
  n.sel = math.max(1, math.min(#items, to))
  self:redraw()
end

local function activate(self)
  local item, n = selected(self)
  if not item then return { ok = false, error = "nothing selected" } end
  if n.kind == "tracks" then
    -- 在队列里回车是跳到那一首，别的列表是把整个列表换成队列从这首放起
    local ok
    if n.queue then ok = P.start(n.sel, { manual = true }) else ok = P.play_list(items_of(n), n.sel) end
    return { ok = ok or false }
  end
  if item.run then return item.run(self) or { ok = true } end
  push(self, item.open())
  return { ok = true }
end

local function save_playlist(self)
  local n = top(self)
  local p = n.playlist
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
    P.like(item)
  else
    return say(self, "d removes from the queue, the liked songs or the saved playlists")
  end
  self:redraw()
end

local KEYS
KEYS = {
  enter = activate,
  esc = back, backspace = back,
  j = function(self) move(self, 0, 1) end, down = function(self) move(self, 0, 1) end,
  k = function(self) move(self, 0, -1) end, up = function(self) move(self, 0, -1) end,
  h = function(self) move(self, -1, 0) end, left = function(self) move(self, -1, 0) end,
  l = function(self) move(self, 1, 0) end, right = function(self) move(self, 1, 0) end,
  g = function(self) top(self).sel = 1 self:redraw() end,
  G = function(self) local n = top(self) n.sel = math.max(1, #items_of(n)) self:redraw() end,
  pageup = function(self) move(self, 0, -(self.cache.g and self.cache.g.list_h or 10)) end,
  pagedown = function(self) move(self, 0, self.cache.g and self.cache.g.list_h or 10) end,
  space = function() P.toggle() end,
  ["]"] = function() P.next() end,
  ["["] = function() P.prev() end,
  [","] = function() P.seek(-10) end,
  ["."] = function() P.seek(10) end,
  ["-"] = function() P.set_volume(P.volume - 0.05) end,
  ["="] = function() P.set_volume(P.volume + 0.05) end,
  ["+"] = function() P.set_volume(P.volume + 0.05) end,
  m = function(self) say(self, "Play mode: " .. MODE[P.cycle_mode()]) end,
  f = function(self)
    local item, n = selected(self)
    local t = n.kind == "tracks" and item or P.track
    if not t then return say(self, "Select a song to like it") end
    say(self, (P.like(t) and "Liked: " or "Unliked: ") .. t.name)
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
    local n = top(self)
    if not n.search then return end
    local at = 1
    for i, kind in ipairs(KINDS) do
      if kind == n.search.kind then at = i end
    end
    replace(self, search_node(n.search.text, KINDS[at % #KINDS + 1]))
  end,
  t = function(self)
    local s = stack(self)
    while #s > 1 do s[#s] = nil end
    push(self, tracks_node("Queue", function() return copy(P.queue) end, { live = true, queue = true, sel = math.max(1, P.index) }))
  end,
  r = function(self)
    local n = top(self)
    if n.load and not n.live then
      n.items, n.err = nil, nil
      load(self, n)
    end
  end,
  x = function() P.stop() end,
  ["?"] = function(self) self.cache.helping = true self:redraw() end,
  q = function(self) self:close() end,
}
KEYS.page_up, KEYS.page_down, KEYS["return"] = KEYS.pageup, KEYS.pagedown, KEYS.enter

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
  local row, col = ev.y - g.list_y, math.floor((ev.x - g.margin - 1) / g.cw)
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
    state = P.state(), track = t and { id = t.id, name = t.name, artists = t.artists } or nil,
    pos = math.floor(P.pos() * 10) / 10, dur = P.dur(), volume = P.volume, mode = P.mode,
    index = P.index, queue = #P.queue, liked = #P.liked, note = P.note,
  }
end

local methods = {
  status = { description = "Say what is playing, where it is in the song, the volume, the play mode and the size of the queue", run = status },
  toggle = { title = "Play or Pause", description = "Pause the music, or resume it", run = function() P.toggle() return status() end },
  next = { title = "Next Song", description = "Play the next song in the queue", run = function() P.next() return status() end },
  previous = { title = "Previous Song", description = "Go back to the start of the song, or to the previous song", run = function() P.prev() return status() end },
  stop = { title = "Stop Playing", description = "Stop the music", run = function() P.stop() return status() end },
  volume = { args = { value = "number" }, description = "Set the volume, from 0 to 100",
    run = function(_, args) P.set_volume(args.value / 100) return status() end },
  seek = { args = { to = "number" }, description = "Jump to a position in the song, in seconds",
    run = function(_, args) P.seek_to(args.to) return status() end },
  mode = { title = "Change Play Mode", description = "Switch between playing in order, repeating the queue, repeating one song and shuffle",
    run = function() P.cycle_mode() return status() end },
  like = { title = "Like Song", description = "Like the song that is playing, or unlike it",
    run = function() return { liked = P.like(P.track) or false } end },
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
  open = { description = "Open the selected menu, or play the selected song", run = function(self) return activate(self) end },
  back = { description = "Go back one menu", run = function(self) back(self) return { ok = true } end },
  view = { description = "Say which menu is showing, its items and which one is selected",
    run = function(self)
      local n, path, items = top(self), {}, {}
      for i, level in ipairs(stack(self)) do path[i] = level.title end
      for i, item in ipairs(items_of(n)) do
        if i <= 200 then items[i] = { label = item.label or item.name, id = item.id, artists = item.artists } end
      end
      return { path = rex.json.array(path), kind = n.kind, items = rex.json.array(items), selected = n.sel,
        loading = n.loading or false, error = n.err }
    end },
}

rex.block_type {
  name = "felix.rexmusic.player",
  title = NAME,
  description = "A music player: charts, playlists, search, lyrics. Pick a song and press enter. The music keeps playing when the pane is closed.",
  create = function(self)
    P.views[self.id] = self
    self:set_title(NAME)
    -- 进度条和歌词要动：有歌在放时每半秒重画一次
    self:every(0.5, function()
      local title = P.track and ("♪ " .. fit(clean(P.track.name), 24)) or NAME
      if self.cache.title ~= title then
        self.cache.title = title
        self:set_title(title)
      end
      if P.track or self.cache.msg then self:redraw() end
    end)
  end,
  close = function(self) P.views[self.id] = nil end,
  draw = safe(draw),
  key = key,
  on = { mouse = mouse },
  methods = methods,
}
