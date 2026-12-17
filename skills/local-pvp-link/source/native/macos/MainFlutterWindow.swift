import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  private var netChannel: FlutterMethodChannel?

  /// Tắt App Nap suốt đời app: cửa sổ bị che hay ở nền thì macOS hạ nhịp hẹn giờ, trận giao hữu (Bluetooth, Wi-Fi)
  /// trễ ảnh và rớt nhịp giữ kết nối. Giữ tham chiếu mạnh: thả ra là hoạt động kết thúc.
  private static let noNap = ProcessInfo.processInfo.beginActivity(
    options: [.userInitiated, .latencyCritical], reason: "One Blade friendly duel: steady timers for the match link")

  override func awakeFromNib() {
    _ = MainFlutterWindow.noNap
    let flutterViewController = FlutterViewController()
    // Cửa sổ dọc cỡ điện thoại để thử game trên máy Mac.
    var windowFrame = self.frame
    windowFrame.size = NSSize(width: 390, height: 844)
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)

    // Kênh mạng của sảnh: mở mục Bluetooth trong Quyền riêng tư & Bảo mật (quyền Bluetooth bị từ chối).
    let channel = FlutterMethodChannel(
      name: "one_blade/net", binaryMessenger: flutterViewController.engine.binaryMessenger)
    channel.setMethodCallHandler { call, result in
      guard call.method == "openSettings" else { return result(FlutterMethodNotImplemented) }
      let pane = "x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth"
      if let url = URL(string: pane) { NSWorkspace.shared.open(url) }
      result(nil)
    }
    netChannel = channel

    super.awakeFromNib()
  }
}
