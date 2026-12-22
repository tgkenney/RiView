import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate {
  // Record, the Gallery and Export (RecorderBridge.swift); kept for the app's lifetime
  private var recorderBridge: RecorderBridge?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    GeneratedPluginRegistrant.register(with: self)

    // wake lock: toggle idle timer via platform channel
    let controller = window?.rootViewController as! FlutterViewController
    recorderBridge = RecorderBridge(messenger: controller.binaryMessenger)
    let channel = FlutterMethodChannel(
      name: "org.dragonpilot.opview/wake_lock",
      binaryMessenger: controller.binaryMessenger)
    channel.setMethodCallHandler { (call, result) in
      if call.method == "setKeepScreenOn" {
        let enabled = (call.arguments as? Bool) ?? true
        UIApplication.shared.isIdleTimerDisabled = enabled
        result(nil)
      } else {
        result(FlutterMethodNotImplemented)
      }
    }

    // start with screen on (matches Android FLAG_KEEP_SCREEN_ON in onCreate)
    UIApplication.shared.isIdleTimerDisabled = true

    // Settings > Display's brightness: the app's own while RiView is in front, the phone's
    // setting on Auto and in the background. The other system calls (APK updates, PiP) are
    // Android-only and stay unimplemented
    let system = FlutterMethodChannel(
      name: "org.dragonpilot.opview/system",
      binaryMessenger: controller.binaryMessenger)
    let screen = controller.view.window?.windowScene?.screen ?? UIScreen.main
    let brightness = BrightnessControl(screen: screen)
    system.setMethodCallHandler { (call, result) in
      if call.method == "setBrightness" {
        let value = (call.arguments as? Double) ?? -1.0
        brightness.set(value < 0 ? nil : CGFloat(min(max(value, 0.0), 1.0)))
        result(nil)
      } else {
        result(FlutterMethodNotImplemented)
      }
    }

    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }
}

/// UIScreen.brightness for Settings > Display: nil is Auto (the phone's own brightness)
final class BrightnessControl {
  private let screen: UIScreen
  private let original: CGFloat
  private var own: CGFloat?

  init(screen: UIScreen) {
    self.screen = screen
    self.original = screen.brightness
    let center = NotificationCenter.default
    center.addObserver(self, selector: #selector(willResignActive), name: UIApplication.willResignActiveNotification, object: nil)
    center.addObserver(self, selector: #selector(didBecomeActive), name: UIApplication.didBecomeActiveNotification, object: nil)
  }

  func set(_ value: CGFloat?) {
    own = value
    apply()
  }

  @objc private func willResignActive() {
    screen.brightness = original
  }

  @objc private func didBecomeActive() {
    apply()
  }

  private func apply() {
    screen.brightness = own ?? original
  }
}
