-- 给 Rex 配置文件用的（不是插件的一部分）：在 ~/.config/rex/init.lua 里 rex.plugin{...} 之后写
--   require("rexmusic.config") {}
-- 命令面板里就有 Toggle RexMusic（在当前标签页下面开、关播放器）、Open RexMusic in a New Tab（单独一个标签页），
-- 和几个不用打开播放器也能用的播放控制。
-- 想绑键：require("rexmusic.config") { panel = "shift+cmd+j", toggle = "f8" }

local PLAYER = "felix.rexmusic.player"

local function blocks(session_id)
  local ok, r = pcall(rex.call, "session.list_blocks", { session_id = session_id })
  return ok and type(r) == "table" and r.blocks or {}
end

-- 找一个开着的播放器；没有就开一个不显示的（只为了能调它的方法，音乐本来就不属于哪个窗格）
local function player(ctx)
  for _, b in ipairs(blocks(ctx.session_id)) do
    if b.flavor == PLAYER then return b.block_id end
  end
  local r = rex.call("session.new_block", { session_id = ctx.session_id, flavor = PLAYER, label = "rexmusic" })
  return r.block_id
end

local function ask(ctx, method, args)
  return rex.call("block.method", { session_id = ctx.session_id, block_id = player(ctx), method = method, args = args or {} })
end

local function panel(ctx)
  local view = rex.call("session.view", { session_id = ctx.session_id })
  local here, open = view.active_window_id, nil
  for _, b in ipairs(blocks(ctx.session_id)) do
    if b.flavor == PLAYER and (b.placement ~= "placed" or b.window_id == here) then
      if b.placement == "placed" then open = true end
      rex.call("block.close", { session_id = ctx.session_id, block_id = b.block_id })
    end
  end
  if open then return { open = false } end
  local r = rex.call("session.new_split", {
    session_id = ctx.session_id, anchor_id = ctx.block_id, direction = "vertical", side = "after", ratio = 0.55, focus = true,
    layout = { block = { flavor = PLAYER } },
  })
  return { open = true, id = r.block_ids and r.block_ids[1] }
end

-- 在新标签页里打开播放器；这个会话里已经有一个摆着的，就切过去，不再开第二个
local function tab(ctx)
  for _, b in ipairs(blocks(ctx.session_id)) do
    if b.flavor == PLAYER then
      if b.placement == "placed" then
        rex.call("session.focus_block", { session_id = ctx.session_id, block_id = b.block_id })
        return { open = true, id = b.block_id, existing = true }
      end
      rex.call("block.close", { session_id = ctx.session_id, block_id = b.block_id })
    end
  end
  local r = rex.call("session.new_window", {
    session_id = ctx.session_id, focus = true, layout = { block = { flavor = PLAYER } },
  })
  return { open = true, id = r.block_ids and r.block_ids[1] }
end

return function(keys)
  keys = keys or {}
  local actions = {
    { "panel", "rexmusic_panel", "Toggle RexMusic", "Open the music player under this pane, or close it. The music keeps playing.", panel },
    { "tab", "rexmusic_tab", "Open RexMusic in a New Tab", "Open the music player in its own tab, or go to the one that is open", tab },
    { "toggle", "rexmusic_toggle", "RexMusic: Play or Pause", "Pause the music, or resume it", function(ctx) return ask(ctx, "toggle") end },
    { "next", "rexmusic_next", "RexMusic: Next Song", "Play the next song in the queue", function(ctx) return ask(ctx, "next") end },
    { "previous", "rexmusic_previous", "RexMusic: Previous Song", "Go back to the previous song", function(ctx) return ask(ctx, "previous") end },
    { "like", "rexmusic_like", "RexMusic: Like Song", "Like the song that is playing, or unlike it", function(ctx) return ask(ctx, "like") end },
    { "fm", "rexmusic_fm", "RexMusic: Play Private FM", "Play the endless stream picked for you (needs you to be signed in)", function(ctx) return ask(ctx, "fm") end },
    { "quality", "rexmusic_quality", "RexMusic: Change Sound Quality", "Switch to the next sound quality", function(ctx) return ask(ctx, "quality") end },
  }
  for _, a in ipairs(actions) do
    rex.action { name = a[2], title = a[3], description = a[4], category = "RexMusic", keywords = "rexmusic music song player 音乐 播放器", run = a[5] }
    if keys[a[1]] then rex.bind(keys[a[1]], a[2]) end
  end
end
