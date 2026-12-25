-- RexMusic：Rex 里的音乐播放器窗格。这是插件的入口，~/.config/rex/init.lua 里写 rex.plugin{ name = "rexmusic", module = "rexmusic" }，
-- 并把这个目录软链成 ~/.config/rex/rexmusic。打开：rex block new felix.rexmusic.player
--
-- 文件：
--   api.lua            音乐从哪来：搜歌、排行榜、歌单、歌词、播放地址；扫码登录；账号里的收藏、私人 FM、云盘、听歌上报
--   lyrics.lua         解析 LRC 歌词
--   engine.lua         找到（第一次用时编出）后台那个小程序；请求的加密、登录用的二维码、封面的像素也是它算的
--   player.lua         播放队列、音量、音质、收藏、私人 FM；和后台播放进程说话。窗格关了音乐照样放
--   view.lua           窗格 felix.rexmusic.player：菜单、「正在播放」页、歌词、进度条、按键
--   engine/engine.swift 后台播放进程，第一次用时用 swiftc 编出来。放歌时向系统登记「正在播放」，接媒体键
--   config.lua         不属于插件：给 Rex 配置文件 require 的，命令面板里的开关和播放控制
--
-- 两个坑：窗格里不能留一个一直连着管道的子进程（回调一结束它就被收走），所以播放进程自己转到后台，用文件通信；
-- draw 里不能调 API，要用的东西先在别的回调里取好存着。

require("rexmusic.view")
