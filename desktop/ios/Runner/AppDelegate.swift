import Darwin
import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    LiveActivityBridge.shared.install(on: engineBridge.applicationRegistrar.messenger())
    let downloads = FlutterMethodChannel(
      name: "com.dwoagent.mobile/downloads",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    downloads.setMethodCallHandler(DownloadExport().handle)
    let pairing = FlutterMethodChannel(
      name: "com.dwoagent.mobile/pairing",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    pairing.setMethodCallHandler { call, result in
      guard call.method == "deviceInfo" else {
        result(FlutterMethodNotImplemented)
        return
      }
      let device = UIDevice.current
      result(["name": device.name, "model": Self.hardwareModel() ?? device.model])
    }
  }

  private static func hardwareModel() -> String? {
    var system = utsname()
    guard uname(&system) == 0 else { return nil }
    let model = withUnsafeBytes(of: &system.machine) {
      String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self)
    }
    // Skip simulator architectures such as arm64 and x86_64.
    return model.hasPrefix("iPhone") || model.hasPrefix("iPad") ? model : nil
  }
}

private final class DownloadExport: NSObject, UIDocumentPickerDelegate,
  UIAdaptivePresentationControllerDelegate {
  private var pending: FlutterResult?
  private var staging: URL?
  private weak var picker: UIDocumentPickerViewController?

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard call.method == "save" else {
      result(FlutterMethodNotImplemented)
      return
    }
    guard pending == nil else {
      result(FlutterError(code: "save_busy", message: "Another document is being saved", details: nil))
      return
    }
    guard let args = call.arguments as? [String: Any],
          let path = args["path"] as? String, let name = args["name"] as? String,
          !name.isEmpty, !name.contains("/"), name != ".", name != ".." else {
      result(FlutterError(code: "save_invalid", message: "Invalid download", details: nil))
      return
    }
    pending = result
    DispatchQueue.global(qos: .userInitiated).async {
      let files = FileManager.default
      let file = URL(fileURLWithPath: path).resolvingSymlinksInPath()
      let caches = files.urls(for: .cachesDirectory, in: .userDomainMask)
      let roots = caches + [files.temporaryDirectory]
      guard roots.contains(where: { file.path.hasPrefix($0.resolvingSymlinksInPath().path + "/") }),
            files.isReadableFile(atPath: file.path) else {
        DispatchQueue.main.async { self.fail() }
        return
      }
      // The picker derives the suggested name from the file URL. Prefer a
      // hard link if the caller used a temporary name, even for large files.
      if file.lastPathComponent == name {
        DispatchQueue.main.async { self.present(file) }
        return
      }
      let folder = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      let export = folder.appendingPathComponent(name)
      do {
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        do {
          try files.linkItem(at: file, to: export)
        } catch {
          try files.copyItem(at: file, to: export)
        }
        DispatchQueue.main.async {
          self.staging = folder
          self.present(export)
        }
      } catch {
        try? files.removeItem(at: folder)
        DispatchQueue.main.async { self.fail() }
      }
    }
  }

  private func present(_ file: URL) {
    let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
      .first { $0.activationState == .foregroundActive }
    guard var presenter = scene?.keyWindow?.rootViewController else { return fail() }
    while let next = presenter.presentedViewController { presenter = next }
    guard !presenter.isBeingDismissed, presenter.viewIfLoaded?.window != nil else { return fail() }
    let controller = UIDocumentPickerViewController(forExporting: [file], asCopy: true)
    picker = controller
    controller.delegate = self
    controller.presentationController?.delegate = self
    presenter.present(controller, animated: true)
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    guard controller === picker else { return }
    if urls.isEmpty { fail() } else { finish(true) }
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    if controller === picker { finish(false) }
  }

  func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
    if presentationController.presentedViewController === picker { finish(false) }
  }

  private func fail() {
    finish(FlutterError(code: "save_failed", message: "Cannot export document", details: nil))
  }

  private func finish(_ value: Any) {
    let reply = pending
    pending = nil
    picker = nil
    if let folder = staging {
      staging = nil
      DispatchQueue.global(qos: .utility).async { try? FileManager.default.removeItem(at: folder) }
    }
    reply?(value)
  }
}
