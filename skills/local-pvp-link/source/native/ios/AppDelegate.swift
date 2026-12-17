import CommonCrypto
import Flutter
import GameKit
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var perfChannel: FlutterMethodChannel?
  private var netChannel: FlutterMethodChannel?
  private var packChannel: FlutterMethodChannel?
  private var gameCenter: GameCenterBridge?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "PerfProbe") {
      registerPerfProbe(registrar.messenger())
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "NetPlatform") {
      registerNet(registrar.messenger())
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "PackCipher") {
      registerPack(registrar.messenger())
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "GameCenter") {
      gameCenter = GameCenterBridge(registrar.messenger())
    }
  }

  // Kênh mạng của sảnh: mở trang One Blade trong Cài đặt (quyền Bluetooth bị từ chối, iPhone chỉ hỏi một lần).
  private func registerNet(_ messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "one_blade/net", binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      guard call.method == "openSettings" else { return result(FlutterMethodNotImplemented) }
      guard let url = URL(string: UIApplication.openSettingsURLString) else { return result(nil) }
      UIApplication.shared.open(url) { _ in result(nil) }
    }
    netChannel = channel
  }

  // Kênh giải mã gói ảnh miền xa (`lib/app/pack_cipher.dart`): AES-256-CTR bằng CommonCrypto của iOS, để app chỉ
  // dùng mã hoá có sẵn trong hệ điều hành (khai Export Compliance: ITSAppUsesNonExemptEncryption = NO).
  private func registerPack(_ messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "one_blade/pack", binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      guard call.method == "decrypt", let a = call.arguments as? [String: Any],
        let from = a["from"] as? String, let to = a["to"] as? String,
        let key = (a["key"] as? FlutterStandardTypedData)?.data
      else { return result(FlutterMethodNotImplemented) }
      DispatchQueue.global(qos: .utility).async {
        let err = PackCipher.decrypt(from: from, to: to, key: key)
        DispatchQueue.main.async {
          result(err == nil ? nil : FlutterError(code: "decrypt", message: err, details: nil))
        }
      }
    }
    packChannel = channel
  }

  // Kênh đo tạm cho lớp đo hiệu năng: mức nhiệt máy và tổng thời gian CPU của app.
  private func registerPerfProbe(_ messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "one_blade/perf", binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      guard call.method == "sample" else { return result(FlutterMethodNotImplemented) }
      var u = rusage()
      getrusage(RUSAGE_SELF, &u)
      let cpu = Double(u.ru_utime.tv_sec) + Double(u.ru_utime.tv_usec) / 1e6
        + Double(u.ru_stime.tv_sec) + Double(u.ru_stime.tv_usec) / 1e6
      result(["thermal": ProcessInfo.processInfo.thermalState.rawValue, "cpu": cpu])
    }
    perfChannel = channel
  }
}

/// Giải mã tệp gói: 16 byte IV đầu tệp, phần sau là zip mã hoá AES-256-CTR (`tool/pack_realms.py`); đọc ghi từng khúc
/// 1 MB. Trả về lời lỗi, nil khi xong.
enum PackCipher {
  static func decrypt(from: String, to: String, key: Data) -> String? {
    guard key.count == kCCKeySizeAES256 else { return "key size \(key.count)" }
    guard let src = FileHandle(forReadingAtPath: from) else { return "open \(from)" }
    defer { src.closeFile() }
    FileManager.default.createFile(atPath: to, contents: nil)
    guard let dst = FileHandle(forWritingAtPath: to) else { return "open \(to)" }
    defer { dst.closeFile() }
    let iv = src.readData(ofLength: kCCBlockSizeAES128)
    guard iv.count == kCCBlockSizeAES128 else { return "short file" }
    var ref: CCCryptorRef?
    let made = iv.withUnsafeBytes { ivp in
      key.withUnsafeBytes { kp in
        CCCryptorCreateWithMode(
          CCOperation(kCCDecrypt), CCMode(kCCModeCTR), CCAlgorithm(kCCAlgorithmAES), CCPadding(ccNoPadding),
          ivp.baseAddress, kp.baseAddress, key.count, nil, 0, 0, CCModeOptions(kCCModeOptionCTR_BE), &ref)
      }
    }
    guard made == kCCSuccess, let cryptor = ref else { return "cryptor \(made)" }
    defer { CCCryptorRelease(cryptor) }
    while true {
      let chunk = src.readData(ofLength: 1 << 20)
      if chunk.isEmpty { break }
      var out = Data(count: chunk.count)
      var moved = 0
      let st = out.withUnsafeMutableBytes { op in
        chunk.withUnsafeBytes { ip in
          CCCryptorUpdate(cryptor, ip.baseAddress, chunk.count, op.baseAddress, chunk.count, &moved)
        }
      }
      guard st == kCCSuccess else { return "update \(st)" }
      dst.write(out.prefix(moved))
    }
    return nil
  }
}

/// Kênh Game Center (`lib/app/game_center.dart`): đăng nhập, gửi thành tựu (id → phần trăm 0..100), gửi điểm bảng xếp
/// hạng (id → điểm), mở bảng Game Center của app.
final class GameCenterBridge: NSObject, GKGameCenterControllerDelegate {
  private let channel: FlutterMethodChannel
  private var pendingAuth: FlutterResult?

  init(_ messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "one_blade/gamecenter", binaryMessenger: messenger)
    super.init()
    channel.setMethodCallHandler { [weak self] call, result in self?.handle(call, result) }
  }

  private var player: GKLocalPlayer { GKLocalPlayer.local }

  private func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    switch call.method {
    case "auth": auth(result)
    case "achievements":
      guard player.isAuthenticated, let m = call.arguments as? [String: Int] else { return result(false) }
      let list = m.map { id, pct -> GKAchievement in
        let a = GKAchievement(identifier: id)
        a.percentComplete = Double(min(max(pct, 0), 100))
        a.showsCompletionBanner = true
        return a
      }
      GKAchievement.report(list) { err in
        if let err { NSLog("GameCenter achievements: \(err)") }
        DispatchQueue.main.async { result(err == nil) }
      }
    case "scores":
      guard player.isAuthenticated, let m = call.arguments as? [String: Int] else { return result(false) }
      let group = DispatchGroup()
      var ok = true
      for (id, v) in m {
        group.enter()
        GKLeaderboard.submitScore(v, context: 0, player: player, leaderboardIDs: [id]) { err in
          if let err { NSLog("GameCenter score \(id): \(err)"); ok = false }
          group.leave()
        }
      }
      group.notify(queue: .main) { result(ok) }
    case "dashboard":
      guard player.isAuthenticated, let top = Self.topController() else { return result(nil) }
      let vc = GKGameCenterViewController(state: .dashboard)
      vc.gameCenterDelegate = self
      top.present(vc, animated: true)
      result(nil)
    default: result(FlutterMethodNotImplemented)
    }
  }

  /// Gắn bộ đăng nhập một lần. GameKit gọi lại nhiều lần (mở app, người chơi đăng nhập trong Cài đặt rồi quay lại):
  /// lần đầu trả cho `auth`, các lần sau báo Dart qua `authed`.
  private func auth(_ result: @escaping FlutterResult) {
    if pendingAuth != nil || player.authenticateHandler != nil { return result(player.isAuthenticated) }
    pendingAuth = result
    player.authenticateHandler = { [weak self] vc, err in
      guard let self else { return }
      if let vc {
        Self.topController()?.present(vc, animated: true)
        return
      }
      if let err { NSLog("GameCenter auth: \(err)") }
      let on = self.player.isAuthenticated
      if let r = self.pendingAuth {
        self.pendingAuth = nil
        r(on)
      } else {
        self.channel.invokeMethod("authed", arguments: on)
      }
    }
  }

  func gameCenterViewControllerDidFinish(_ vc: GKGameCenterViewController) {
    vc.dismiss(animated: true)
  }

  private static func topController() -> UIViewController? {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    let window = scenes.flatMap { $0.windows }.first { $0.isKeyWindow } ?? scenes.first?.windows.first
    var top = window?.rootViewController
    while let next = top?.presentedViewController { top = next }
    return top
  }
}
