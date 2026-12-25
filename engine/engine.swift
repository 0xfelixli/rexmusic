// RexMusic 的播放进程：用系统自带的 AVPlayer 放一个地址（http、https 或本地文件），没有界面。
// 窗格插件不能留一个一直连着管道的子进程，所以这里自己转到后台，和插件之间用一个目录里的三个文件说话：
//   q/      插件往里放命令，一个文件一条 JSON：{"seq":数字,"ts":秒,"op":"play|pause|resume|seek|volume|liked|stop|quit", ...}，文件名是序号
//   status  这里写的一行 JSON：现在在放什么、放到哪了，还有最近几条要插件来办的事（events）。每半秒写一次，有变化立刻写
//   alive   插件隔几秒碰一下。超过 20 秒没人碰，说明插件不在了，这里自己退出，不留一个没人管的进程
// 放歌时它还向系统登记「正在播放」：控制中心里看得到歌名和封面，键盘的媒体键、耳机线控能暂停和换歌。
// 用法：engine --dir 目录              转到后台后立刻返回
//       engine --dir 目录 --fg         留在前台，调试用
//       engine --dir 目录 --no-media   不向系统登记「正在播放」，不接媒体键（测试用）
//       engine --qr 文字               不放歌，只把文字编成二维码打出来
//       engine --cover 地址 边长        不放歌，只把一张图缩小成像素打出来
//       engine --weapi                 不放歌，把标准输入里的 JSON 按音乐服务网页版的办法加密，打出要发的表单
import AVFoundation
import AppKit
import CommonCrypto
import CoreImage
import Foundation
import ImageIO
import MediaPlayer
import Security

// engine --weapi：音乐服务的网页版发请求前这样加密（和服务约定好的，不是为了保密，保密靠 https）：
//   随机取 16 个字符当密钥 k；params = base64(AES(base64(AES(JSON, 固定密钥)), 把 k 倒过来))，AES 是 CBC 模式、固定的 iv；
//   encSecKey = 用服务的 RSA 公钥加密 k（不带填充，前面补零到 128 字节）。
// 测试时设环境变量 REXMUSIC_TEST_KEY 来固定 k，假的服务才解得开
let presetKey = "0CoJUm6Qyw8W8jud"
let presetIV = "0102030405060708"
let servicePublicKey = "MIGfMA0GCSqGSIb3DQEBAQUAA4GNADCBiQKBgQDgtQn2JZ34ZC28NWYpAUd98iZ37BUrX/aKzmFbt7clFSs6sXqHauqKWqdtLkF2KexO40H1YTX8z2lSgBBOAxLsvaklV8k4cBFK9snQXE9/DDaFt6Rr7iVZMldczhC0JNgTz+SHXT6CBHuX3e9SdB1Ua44oncaTWz7OBGLbCiK45wIDAQAB"

func aesCBC(_ data: Data, _ key: String) -> Data? {
  let k = Array(key.utf8), iv = Array(presetIV.utf8)
  var out = [UInt8](repeating: 0, count: data.count + kCCBlockSizeAES128)
  var n = 0
  let rc = data.withUnsafeBytes { p in
    CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
      k, k.count, iv, p.baseAddress, data.count, &out, out.count, &n)
  }
  return rc == kCCSuccess ? Data(out[0..<n]) : nil
}

func rsaRaw(_ block: Data) -> Data? {
  // 公钥是 X.509 的包装，去掉前 22 个字节的头，剩下的是系统认的 PKCS#1
  guard let der = Data(base64Encoded: servicePublicKey), der.count > 22 else { return nil }
  let attrs: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic, kSecAttrKeySizeInBits: 1024]
  guard let key = SecKeyCreateWithData(Data(der.dropFirst(22)) as CFData, attrs as CFDictionary, nil) else { return nil }
  return SecKeyCreateEncryptedData(key, .rsaEncryptionRaw, block as CFData, nil) as Data?
}

func printWeapi() -> Bool {
  let json = FileHandle.standardInput.readDataToEndOfFile()
  var key = ProcessInfo.processInfo.environment["REXMUSIC_TEST_KEY"] ?? ""
  if key.utf8.count != 16 {
    let chars = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789")
    var random = SystemRandomNumberGenerator()
    key = String((0..<16).map { _ in chars[Int.random(in: 0..<chars.count, using: &random)] })
  }
  guard let first = aesCBC(json, presetKey),
    let second = aesCBC(first.base64EncodedString().data(using: .utf8)!, String(key.reversed())),
    let sealed = rsaRaw(Data(repeating: 0, count: 112) + key.data(using: .utf8)!)
  else { return false }
  let safe = CharacterSet.alphanumerics
  let params = second.base64EncodedString().addingPercentEncoding(withAllowedCharacters: safe) ?? ""
  print("params=" + params + "&encSecKey=" + sealed.map { String(format: "%02x", $0) }.joined())
  return true
}
if CommandLine.arguments.count == 2 && CommandLine.arguments[1] == "--weapi" {
  exit(printWeapi() ? 0 : 1)
}

// engine --qr 文字：把文字编成二维码，一行一行打出来，1 是黑格，0 是白格，四周不带留白。登录时窗格用它画二维码
func printCode(_ text: String) -> Bool {
  guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return false }
  filter.setValue(text.data(using: .utf8), forKey: "inputMessage")
  filter.setValue("L", forKey: "inputCorrectionLevel")
  guard let image = filter.outputImage else { return false }
  let w = Int(image.extent.width), h = Int(image.extent.height)
  if w <= 0 || h <= 0 || w > 200 { return false }
  var pixels = [UInt8](repeating: 255, count: w * h * 4)
  CIContext(options: [.useSoftwareRenderer: true]).render(
    image, toBitmap: &pixels, rowBytes: w * 4, bounds: image.extent, format: .RGBA8,
    colorSpace: CGColorSpaceCreateDeviceRGB())
  var rows: [[Bool]] = []
  for y in 0..<h {
    rows.append((0..<w).map { pixels[(y * w + $0) * 4] < 128 })
  }
  // 去掉四周全白的边，留白由画的那边加
  while let first = rows.first, !first.contains(true) { rows.removeFirst() }
  while let last = rows.last, !last.contains(true) { rows.removeLast() }
  guard !rows.isEmpty else { return false }
  let left = rows.map { $0.firstIndex(of: true) ?? w }.min() ?? 0
  let right = rows.map { $0.lastIndex(of: true) ?? 0 }.max() ?? (w - 1)
  for row in rows {
    print(row[left...right].map { $0 ? "1" : "0" }.joined())
  }
  return true
}
// engine --cover 地址 边长：把一张图（http、https 或 file 地址）缩成 边长×边长 个像素打出来，
// 一行一排像素，每个像素 6 位十六进制的 rrggbb。窗格用它把专辑封面画成色块
func printCover(_ source: String, _ size: Int) -> Bool {
  guard size > 0, size <= 128, let url = URL(string: source), let data = try? Data(contentsOf: url),
    let decoded = CGImageSourceCreateWithData(data as CFData, nil),
    let image = CGImageSourceCreateImageAtIndex(decoded, 0, nil)
  else { return false }
  var pixels = [UInt8](repeating: 0, count: size * size * 4)
  guard let context = CGContext(
    data: &pixels, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
  else { return false }
  context.interpolationQuality = .high
  context.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
  for y in 0..<size {
    print((0..<size).map { x -> String in
      let i = (y * size + x) * 4
      return String(format: "%02x%02x%02x", pixels[i], pixels[i + 1], pixels[i + 2])
    }.joined())
  }
  return true
}
if CommandLine.arguments.count == 4 && CommandLine.arguments[1] == "--cover" {
  exit(printCover(CommandLine.arguments[2], Int(CommandLine.arguments[3]) ?? 0) ? 0 : 1)
}
if CommandLine.arguments.count == 3 && CommandLine.arguments[1] == "--qr" {
  exit(printCode(CommandLine.arguments[2]) ? 0 : 1)
}

var dir = ""
var foreground = false
var child = false
var media = true
var args = Array(CommandLine.arguments.dropFirst())
while !args.isEmpty {
  let a = args.removeFirst()
  if a == "--dir", !args.isEmpty { dir = args.removeFirst() }
  else if a == "--fg" { foreground = true }
  else if a == "--child" { child = true }
  else if a == "--no-media" { media = false }
}
if dir.isEmpty {
  FileHandle.standardError.write("usage: engine --dir DIR [--fg] [--no-media]\n".data(using: .utf8)!)
  exit(2)
}
try? FileManager.default.createDirectory(atPath: dir + "/q", withIntermediateDirectories: true)

// 转到后台：用新的会话再起一份自己，原来这份退出。新会话不在调用者的进程组里，调用者收拾子进程时不会带走它
if !foreground && !child {
  var attr: posix_spawnattr_t?
  posix_spawnattr_init(&attr)
  posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID))
  var actions: posix_spawn_file_actions_t?
  posix_spawn_file_actions_init(&actions)
  posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
  posix_spawn_file_actions_addopen(&actions, 1, dir + "/engine.log", O_WRONLY | O_CREAT | O_TRUNC, 0o600)
  posix_spawn_file_actions_adddup2(&actions, 1, 2)
  let argv = [CommandLine.arguments[0], "--dir", dir, "--child"] + (media ? [] : ["--no-media"])
  var cargs: [UnsafeMutablePointer<CChar>?] = argv.map { strdup($0) }
  cargs.append(nil)
  var pid: pid_t = 0
  let rc = posix_spawn(&pid, CommandLine.arguments[0], &actions, &attr, cargs, environ)
  exit(rc == 0 ? 0 : 1)
}

// 一个目录只留一个播放进程
let lock = open(dir + "/lock", O_CREAT | O_RDWR, 0o600)
if lock < 0 || flock(lock, LOCK_EX | LOCK_NB) != 0 { exit(0) }

let player = AVPlayer()
player.automaticallyWaitsToMinimizeStalling = true
var trackId = ""
var state = "idle"     // idle loading playing paused ended error
var problem = ""
var lastSeq: Double = 0
var lastStatus = ""
var lastWrite = Date.distantPast
var wanted = false     // 要它放着（没暂停）
let started = Date()
// 要插件来办的事（媒体键按了下一首、上一首、收藏；没有歌可放时按了播放）。留最近 8 条，插件按 n 认哪些是新的
var events: [[String: Any]] = []
var eventCount = 0
// 登记给系统的「正在播放」：歌名、歌手、专辑、封面
var playing: [String: Any] = [:]
var published = ""

func now() -> Double { return Date().timeIntervalSince1970 }

func position() -> (pos: Double, dur: Double) {
  var pos = player.currentTime().seconds
  if !pos.isFinite || pos < 0 { pos = 0 }
  var dur = player.currentItem?.duration.seconds ?? 0
  if !dur.isFinite || dur < 0 { dur = 0 }
  return (pos, dur)
}

func writeStatus(force: Bool = false) {
  let (pos, dur) = position()
  let body: [String: Any] = [
    "seq": lastSeq, "state": state, "id": trackId, "pos": (pos * 10).rounded() / 10, "dur": (dur * 10).rounded() / 10,
    "volume": Double(player.volume), "error": problem, "pid": Int(getpid()), "bin": CommandLine.arguments[0],
    "events": events,
  ]
  guard let data = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys]) else { return }
  let text = String(data: data, encoding: .utf8) ?? "{}"
  if !force && text == lastStatus && Date().timeIntervalSince(lastWrite) < 0.5 { return }
  lastStatus = text
  lastWrite = Date()
  var full = body
  full["ts"] = now()
  guard let out = try? JSONSerialization.data(withJSONObject: full, options: [.sortedKeys]) else { return }
  let tmp = dir + "/status.tmp"
  FileManager.default.createFile(atPath: tmp, contents: out, attributes: [.posixPermissions: 0o600])
  rename(tmp, dir + "/status")
}

// 把现在的状态告诉系统。force：位置跳了（拖了进度），状态没变也要说一次
func publish(force: Bool = false) {
  guard media else { return }
  let mark = trackId + "/" + state
  if !force && mark == published { return }
  published = mark
  let center = MPNowPlayingInfoCenter.default()
  if trackId.isEmpty || state == "idle" || state == "error" {
    center.nowPlayingInfo = nil
    center.playbackState = .stopped
    return
  }
  let (pos, dur) = position()
  var info = playing
  info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = pos
  info[MPNowPlayingInfoPropertyPlaybackRate] = state == "playing" ? 1.0 : 0.0
  if dur > 0 { info[MPMediaItemPropertyPlaybackDuration] = dur }
  center.nowPlayingInfo = info
  center.playbackState = state == "paused" ? .paused : (state == "ended" ? .stopped : .playing)
}

func emit(_ name: String) {
  eventCount += 1
  events.append(["n": eventCount, "name": name, "ts": now()])
  if events.count > 8 { events.removeFirst() }
  writeStatus(force: true)
}

func fail(_ message: String) {
  state = "error"
  problem = message
  wanted = false
  writeStatus(force: true)
  publish()
}

func handle(_ c: [String: Any]) {
  let op = c["op"] as? String ?? ""
  switch op {
  case "play":
    guard let text = c["url"] as? String, let url = URL(string: text) else { return fail("bad address") }
    let id = c["id"] as? String ?? ""
    trackId = id
    problem = ""
    state = "loading"
    wanted = true
    if let v = c["volume"] as? Double { player.volume = Float(max(0, min(1, v))) }
    let item = AVPlayerItem(url: url)
    player.replaceCurrentItem(with: item)
    if let pos = c["pos"] as? Double, pos > 0 {
      player.seek(to: CMTime(seconds: pos, preferredTimescale: 1000))
    }
    player.play()
    playing = [MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue]
    if let name = c["name"] as? String { playing[MPMediaItemPropertyTitle] = name }
    if let artists = c["artists"] as? String { playing[MPMediaItemPropertyArtist] = artists }
    if let album = c["album"] as? String { playing[MPMediaItemPropertyAlbumTitle] = album }
    if let dur = c["dur"] as? Double, dur > 0 { playing[MPMediaItemPropertyPlaybackDuration] = dur }
    if media {
      MPRemoteCommandCenter.shared().likeCommand.isActive = c["liked"] as? Bool ?? false
      // 封面另外取，取到了再补上；这时已经换歌了就不要了
      if let pic = c["pic"] as? String, let address = URL(string: pic) {
        DispatchQueue.global().async {
          guard let data = try? Data(contentsOf: address), let image = NSImage(data: data) else { return }
          DispatchQueue.main.async {
            if trackId != id { return }
            playing[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
            publish(force: true)
          }
        }
      }
    }
    publish(force: true)
  case "pause":
    wanted = false
    player.pause()
    if state == "playing" || state == "loading" { state = "paused" }
  case "resume":
    if player.currentItem != nil && state != "ended" && state != "error" {
      wanted = true
      player.play()
    }
  case "seek":
    if let pos = c["pos"] as? Double, player.currentItem != nil {
      player.seek(to: CMTime(seconds: max(0, pos), preferredTimescale: 1000), toleranceBefore: .zero, toleranceAfter: .zero) { _ in
        publish(force: true)
      }
      if state == "ended" { state = wanted ? "playing" : "paused" }
    }
  case "volume":
    if let v = c["volume"] as? Double { player.volume = Float(max(0, min(1, v))) }
  case "liked":
    if media { MPRemoteCommandCenter.shared().likeCommand.isActive = c["value"] as? Bool ?? false }
  case "remote":
    // 假装系统来了一条媒体键命令（测试用）
    remote(c["command"] as? String ?? "", c["pos"] as? Double)
    return
  case "stop":
    wanted = false
    player.pause()
    player.replaceCurrentItem(with: nil)
    trackId = ""
    state = "idle"
    problem = ""
  case "quit":
    state = "idle"
    trackId = ""
    publish()
    writeStatus(force: true)
    exit(0)
  default:
    break
  }
  writeStatus(force: true)
  publish()
}

// 系统来的命令（媒体键、控制中心、耳机线控）。暂停、继续、拖进度这里自己就办了，插件从 status 里看到结果；
// 换歌和收藏要插件来办，没有歌可以继续时按的播放也是，记成事件
func remote(_ command: String, _ pos: Double? = nil) {
  let loaded = player.currentItem != nil && (state == "playing" || state == "loading" || state == "paused")
  switch command {
  case "play": loaded ? handle(["op": "resume"]) : emit("toggle")
  case "pause": if loaded { handle(["op": "pause"]) }
  case "toggle": loaded ? handle(["op": state == "paused" ? "resume" : "pause"]) : emit("toggle")
  case "seek": if loaded, let pos = pos { handle(["op": "seek", "pos": pos]) }
  case "next", "previous", "like": emit(command)
  default: break
  }
}

if media {
  let center = MPRemoteCommandCenter.shared()
  func on(_ command: MPRemoteCommand, _ name: String) {
    command.isEnabled = true
    command.addTarget { event in
      remote(name, (event as? MPChangePlaybackPositionCommandEvent)?.positionTime)
      return .success
    }
  }
  on(center.playCommand, "play")
  on(center.pauseCommand, "pause")
  on(center.togglePlayPauseCommand, "toggle")
  on(center.nextTrackCommand, "next")
  on(center.previousTrackCommand, "previous")
  on(center.changePlaybackPositionCommand, "seek")
  center.likeCommand.localizedTitle = "Like"
  on(center.likeCommand, "like")
}

// 命令一个文件一条，按序号从小到大处理，处理一条删一条：连着来的几条命令一条都不会丢
func readCommands() {
  let queue = dir + "/q"
  guard let names = try? FileManager.default.contentsOfDirectory(atPath: queue) else { return }
  let files = names.filter { $0.hasSuffix(".json") }
    .sorted { (Double($0.dropLast(5)) ?? 0) < (Double($1.dropLast(5)) ?? 0) }
  for name in files {
    let path = queue + "/" + name
    let data = FileManager.default.contents(atPath: path)
    try? FileManager.default.removeItem(atPath: path)
    guard let data = data,
      let c = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
      let seq = c["seq"] as? Double, seq > lastSeq
    else { continue }
    lastSeq = seq
    // 启动之前留下的旧命令不算
    if now() - (c["ts"] as? Double ?? 0) > 10 { continue }
    handle(c)
  }
}

NotificationCenter.default.addObserver(forName: NSNotification.Name("AVPlayerItemDidPlayToEndTimeNotification"), object: nil, queue: .main) { note in
  if (note.object as? AVPlayerItem) === player.currentItem {
    state = "ended"
    wanted = false
    writeStatus(force: true)
    publish()
  }
}
NotificationCenter.default.addObserver(forName: NSNotification.Name("AVPlayerItemFailedToPlayToEndTimeNotification"), object: nil, queue: .main) { note in
  if (note.object as? AVPlayerItem) === player.currentItem {
    let err = (note.userInfo?["AVPlayerItemFailedToPlayToEndTimeErrorKey"] as? Error)?.localizedDescription ?? "playback failed"
    fail(err)
  }
}

var ticks = 0
Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in
  ticks += 1
  readCommands()
  if let item = player.currentItem, state != "error", state != "ended", state != "idle" {
    if item.status == .failed {
      fail(item.error?.localizedDescription ?? "cannot play this address")
    } else if wanted {
      state = player.timeControlStatus == .playing ? "playing" : "loading"
    } else {
      state = "paused"
    }
  }
  writeStatus()
  // 状态变了告诉系统；没变也每 5 秒对一次位置
  publish(force: ticks % 50 == 0 && state == "playing")
  // 插件不在了就退出。刚起来的头 20 秒不查，等插件来得及碰 alive
  if ticks % 20 == 0 && Date().timeIntervalSince(started) > 20 {
    let attrs = try? FileManager.default.attributesOfItem(atPath: dir + "/alive")
    let seen = (attrs?[.modificationDate] as? Date) ?? Date.distantPast
    if Date().timeIntervalSince(seen) > 20 { exit(0) }
  }
}
writeStatus(force: true)
if media && CGSessionCopyCurrentDictionary() != nil {
  // 系统把媒体键送给「应用」，所以要像一个应用那样跑事件循环；不出现在 Dock 里，也不抢焦点。
  // 没有图形界面的会话（比如远程登录进来的）里没有媒体键可接，走下面那条
  let app = NSApplication.shared
  app.setActivationPolicy(.prohibited)
  app.run()
} else {
  RunLoop.main.run()
}
