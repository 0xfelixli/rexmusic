// RexMusic 的播放进程：用系统自带的 AVPlayer 放一个地址（http、https 或本地文件），没有界面。
// 窗格插件不能留一个一直连着管道的子进程，所以这里自己转到后台，和插件之间用一个目录里的三个文件说话：
//   q/      插件往里放命令，一个文件一条 JSON：{"seq":数字,"ts":秒,"op":"play|pause|resume|seek|volume|stop|quit", ...}，文件名是序号
//   status  这里写的一行 JSON：现在在放什么、放到哪了。每半秒写一次，有变化立刻写
//   alive   插件隔几秒碰一下。超过 20 秒没人碰，说明插件不在了，这里自己退出，不留一个没人管的进程
// 用法：engine --dir 目录        转到后台后立刻返回
//       engine --dir 目录 --fg   留在前台，调试用
//       engine --qr 文字         不放歌，只把文字编成二维码打出来
import AVFoundation
import CoreImage
import Foundation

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
if CommandLine.arguments.count == 3 && CommandLine.arguments[1] == "--qr" {
  exit(printCode(CommandLine.arguments[2]) ? 0 : 1)
}

var dir = ""
var foreground = false
var child = false
var args = Array(CommandLine.arguments.dropFirst())
while !args.isEmpty {
  let a = args.removeFirst()
  if a == "--dir", !args.isEmpty { dir = args.removeFirst() }
  else if a == "--fg" { foreground = true }
  else if a == "--child" { child = true }
}
if dir.isEmpty {
  FileHandle.standardError.write("usage: engine --dir DIR [--fg]\n".data(using: .utf8)!)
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
  let argv = [CommandLine.arguments[0], "--dir", dir, "--child"]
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

func now() -> Double { return Date().timeIntervalSince1970 }

func writeStatus(force: Bool = false) {
  var pos = player.currentTime().seconds
  if !pos.isFinite || pos < 0 { pos = 0 }
  var dur = player.currentItem?.duration.seconds ?? 0
  if !dur.isFinite || dur < 0 { dur = 0 }
  let body: [String: Any] = [
    "seq": lastSeq, "state": state, "id": trackId, "pos": (pos * 10).rounded() / 10, "dur": (dur * 10).rounded() / 10,
    "volume": Double(player.volume), "error": problem, "pid": Int(getpid()),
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

func fail(_ message: String) {
  state = "error"
  problem = message
  wanted = false
  writeStatus(force: true)
}

func handle(_ c: [String: Any]) {
  let op = c["op"] as? String ?? ""
  switch op {
  case "play":
    guard let text = c["url"] as? String, let url = URL(string: text) else { return fail("bad address") }
    trackId = c["id"] as? String ?? ""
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
      player.seek(to: CMTime(seconds: max(0, pos), preferredTimescale: 1000), toleranceBefore: .zero, toleranceAfter: .zero)
      if state == "ended" { state = wanted ? "playing" : "paused" }
    }
  case "volume":
    if let v = c["volume"] as? Double { player.volume = Float(max(0, min(1, v))) }
  case "stop":
    wanted = false
    player.pause()
    player.replaceCurrentItem(with: nil)
    trackId = ""
    state = "idle"
    problem = ""
  case "quit":
    writeStatus(force: true)
    exit(0)
  default:
    break
  }
  writeStatus(force: true)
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
  // 插件不在了就退出。刚起来的头 20 秒不查，等插件来得及碰 alive
  if ticks % 20 == 0 && Date().timeIntervalSince(started) > 20 {
    let attrs = try? FileManager.default.attributesOfItem(atPath: dir + "/alive")
    let seen = (attrs?[.modificationDate] as? Date) ?? Date.distantPast
    if Date().timeIntervalSince(seen) > 20 { exit(0) }
  }
}
writeStatus(force: true)
RunLoop.main.run()
