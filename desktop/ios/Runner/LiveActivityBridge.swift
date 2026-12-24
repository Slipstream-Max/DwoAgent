import ActivityKit
import Flutter
import UIKit

/// One local activity per connected inbox. A link can only navigate to the
/// matching topic. Never put a host, approval capability or message in a URL.
final class LiveActivityBridge {
  static let shared = LiveActivityBridge()
  private let routeKey = "dwo.live.route"
  private var channel: FlutterMethodChannel?
  private var ready = false
  private var pending: String?

  func install(on messenger: FlutterBinaryMessenger) {
    ready = false
    let bridge = FlutterMethodChannel(name: "com.dwoagent.mobile/live_updates", binaryMessenger: messenger)
    channel = bridge
    bridge.setMethodCallHandler { [weak self] call, result in
      guard let self else { return result(FlutterMethodNotImplemented) }
      switch call.method {
      case "takePendingTap":
        self.ready = true
        result(self.pending)
        self.pending = nil
      case "openSettings":
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return result(false) }
        UIApplication.shared.open(url, options: [:]) { result($0) }
      case "status":
        var supported = false
        var allowed = false
        if #available(iOS 16.2, *) {
          supported = true
          allowed = ActivityAuthorizationInfo().areActivitiesEnabled
        }
        result(["vendor": "ios", "promotionSupported": supported, "allowed": allowed])
      case "publish", "cancel":
        guard #available(iOS 16.2, *) else { return result(call.method == "cancel") }
        Task { @MainActor in
          if call.method == "cancel" {
            for item in Activity<DwoActivityAttributes>.activities {
              await item.end(nil, dismissalPolicy: .immediate)
            }
            UserDefaults.standard.removeObject(forKey: self.routeKey)
            result(true)
          } else {
            result(await self.publish(call.arguments as? [String: Any] ?? [:]))
          }
        }
      default: result(FlutterMethodNotImplemented)
      }
    }
  }

  @discardableResult
  func open(_ url: URL) -> Bool {
    guard url.scheme == "dwoagent-live" else { return false }
    guard let route = UserDefaults.standard.dictionary(forKey: routeKey) as? [String: String],
          let token = route["token"], let payload = route["payload"],
          url.absoluteString == "dwoagent-live://topic/" + token else { return true }
    if ready { channel?.invokeMethod("tap", arguments: payload) } else { pending = payload }
    return true
  }

  @available(iOS 16.2, *)
  @MainActor private func publish(_ args: [String: Any]) async -> Bool {
    guard ActivityAuthorizationInfo().areActivitiesEnabled,
          let payload = args["payload"] as? String, let title = args["title"] as? String,
          let body = args["body"] as? String, let count = args["shortText"] as? String,
          let running = Int(count), let timeout = args["timeoutMs"] as? Int else { return false }
    let saved = UserDefaults.standard.dictionary(forKey: routeKey) as? [String: String]
    let token = (saved?["payload"] == payload ? saved?["token"] : nil) ?? UUID().uuidString
    let state = DwoActivityAttributes.ContentState(
      running: running, title: title, body: body, done: args["progress"] as? Int,
      total: args["max"] as? Int, finished: args["finished"] as? Bool ?? false,
      english: args["english"] as? Bool ?? false, token: token)
    let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(Double(timeout) / 1000))
    if let item = Activity<DwoActivityAttributes>.activities.first {
      await item.update(content)
    } else {
      guard UIApplication.shared.applicationState == .active else { return false }
      do {
        _ = try Activity.request(attributes: DwoActivityAttributes(), content: content, pushType: nil)
      } catch { return false }
    }
    UserDefaults.standard.set(["token": token, "payload": payload], forKey: routeKey)
    return true
  }
}
