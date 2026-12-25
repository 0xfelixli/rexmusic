-- 后台那个小程序（engine/engine.swift）在哪：放歌要它，登录时画二维码也要它。
-- settings.engine 可以指定一条现成的命令；否则用源码编出来的，第一次用时编一次，要几秒。

local settings = rex.settings or {}
local HOME = rex.fs.home_dir()
local DIR = settings.state or (HOME .. "/.local/state/rexmusic")

local E = { dir = DIR }

function E.mkdir(path)
  rex.exec({ "/bin/mkdir", "-p", path }, { timeout = 5 })
end

-- 返回启动它的命令（一个数组，调用的人可以往后加参数），或者 nil 和原因
function E.argv()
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
  E.mkdir(DIR .. "/bin")
  local r, err = rex.exec({ "/usr/bin/swiftc", "-O", "-swift-version", "5", "-o", bin, src .. "/engine.swift",
    "-Xlinker", "-sectcreate", "-Xlinker", "__TEXT", "-Xlinker", "__info_plist", "-Xlinker", src .. "/Info.plist" }, { timeout = 240 })
  if not r or not r.ok then
    local why = r and (r.stderr or ""):match("error:[^\n]*") or tostring(err)
    return nil, "Could not build the audio engine (it needs the Xcode command line tools): " .. tostring(why)
  end
  return { bin }
end

-- 把一段文字编成二维码：返回一行一行的 "0"/"1" 字符串（1 是黑格），四周不带留白
function E.qr(text)
  local argv, err = E.argv()
  if not argv then return nil, err end
  argv[#argv + 1] = "--qr"
  argv[#argv + 1] = text
  local r, run_err = rex.exec(argv, { timeout = 15 })
  if not r or not r.ok then return nil, "Could not make the sign-in code: " .. tostring(run_err or r.stderr) end
  local rows = {}
  for line in (r.stdout or ""):gmatch("[01]+") do rows[#rows + 1] = line end
  if #rows < 21 then return nil, "Could not make the sign-in code" end
  return rows
end

return E
