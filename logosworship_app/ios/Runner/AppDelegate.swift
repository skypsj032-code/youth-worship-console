import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    GeneratedPluginRegistrant.register(with: self)
    if let controller = window?.rootViewController as? FlutterViewController {
      let storage = FlutterMethodChannel(
        name: "logosworship/storage", binaryMessenger: controller.binaryMessenger)
      storage.setMethodCallHandler { call, result in
        guard call.method == "directory" else {
          result(FlutterMethodNotImplemented)
          return
        }
        result(FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
          .first?.appendingPathComponent("LogosWorship", isDirectory: true).path)
      }
    }
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }
}
