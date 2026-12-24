-- LRC 歌词：把「[01:23.45]歌词」变成按时间排好的行，再找出某一秒唱到哪一行。

local L = {}

local function stamps(line)
  local times, rest = {}, line
  while true do
    local m, s, tail = rest:match("^%[(%d+):(%d+%.?%d*)%](.*)$")
    if not m then break end
    times[#times + 1] = tonumber(m) * 60 + tonumber(s)
    rest = tail
  end
  return times, rest
end

-- lrc 原文，tr 翻译（可以没有）。返回 { { t = 秒, text = 原文, tr = 翻译 } }，按时间排
function L.parse(lrc, tr)
  local translated = {}
  for line in ((tr or "") .. "\n"):gmatch("([^\n]*)\n") do
    local times, text = stamps((line:gsub("\r", "")))
    text = text:gsub("^%s+", ""):gsub("%s+$", "")
    for _, t in ipairs(times) do
      if text ~= "" then translated[string.format("%.2f", t)] = text end
    end
  end
  local out = {}
  for line in ((lrc or "") .. "\n"):gmatch("([^\n]*)\n") do
    local times, text = stamps((line:gsub("\r", "")))
    text = text:gsub("^%s+", ""):gsub("%s+$", "")
    for _, t in ipairs(times) do
      if text ~= "" then out[#out + 1] = { t = t, text = text, tr = translated[string.format("%.2f", t)] } end
    end
  end
  table.sort(out, function(a, b) return a.t < b.t end)
  return out
end

-- pos 秒时唱到第几行；还没开始唱返回 0
function L.at(lines, pos)
  local lo, hi = 1, #lines
  local at = 0
  while lo <= hi do
    local mid = math.floor((lo + hi) / 2)
    if lines[mid].t <= pos then
      at, lo = mid, mid + 1
    else
      hi = mid - 1
    end
  end
  return at
end

return L
