import Cocoa
import FlutterMacOS

/// `NSVisualEffectView` subclass that opts the full content area out of
/// macOS WindowServer's automatic titlebar dragging under `.fullSizeContentView`.
///
/// Without `_opaqueRectForWindowMoveWhenInTitlebar`, AppKit ignores
/// `mouseDownCanMoveWindow = false` in the top ~28pt titlebar strip and lets
/// WindowServer move the window simultaneously while Flutter handles a tab drag.
/// Returning `bounds` matches Chromium (`BridgedContentView`), Firefox
/// (`nsCocoaWindow`), Zed (`gpui_macos`), iTerm2, and WebKit, while keeping
/// `NSWindow.isMovable = true` so Window-menu tiling stays enabled and blank
/// titlebar areas continue to drag smoothly via `window.performDrag(with:)`.
private final class GlassVisualEffectView: NSVisualEffectView {
  override var mouseDownCanMoveWindow: Bool { false }

  @objc(_opaqueRectForWindowMoveWhenInTitlebar)
  func _opaqueRectForWindowMoveWhenInTitlebar() -> NSRect {
    bounds
  }
}

/// Wraps `FlutterViewController` inside a standard `NSVisualEffectView` parent
/// container so macOS behind-window vibrancy composites cleanly beneath
/// Flutter's Metal/Impeller surface while keeping `children` discoverable by
/// plugins such as `desktop_drop`.
private final class GlassContainerViewController: NSViewController {
  let flutterViewController: FlutterViewController
  let visualEffectView: GlassVisualEffectView

  init(flutterViewController: FlutterViewController) {
    self.flutterViewController = flutterViewController
    let effect = GlassVisualEffectView()
    effect.autoresizingMask = [.width, .height]
    effect.blendingMode = .behindWindow
    effect.material = .sidebar
    effect.state = .followsWindowActiveState
    self.visualEffectView = effect
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func loadView() {
    self.view = visualEffectView
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    addChild(flutterViewController)
    flutterViewController.view.frame = visualEffectView.bounds
    flutterViewController.view.autoresizingMask = [.width, .height]
    visualEffectView.addSubview(flutterViewController.view)
  }
}

class MainFlutterWindow: NSWindow {
  private static let customTitlebarHeight: CGFloat = 40.0
  private static let trafficLightsStartX: CGFloat = 14.0
  private static let trafficLightsSpacing: CGFloat = 20.0

  private var glassChannel: FlutterMethodChannel?
  private var pathPickerChannel: FlutterMethodChannel?
  private var glassContainer: GlassContainerViewController?
  private var isPickingPaths = false

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let container = GlassContainerViewController(flutterViewController: flutterViewController)
    self.glassContainer = container

    let windowFrame = self.frame
    self.contentViewController = container
    self.setFrame(windowFrame, display: true)
    self.isMovableByWindowBackground = false

    RegisterGeneratedPlugins(registry: flutterViewController)
    glassChannel = FlutterMethodChannel(
      name: "com.dwoagent.desktop/window_glass",
      binaryMessenger: flutterViewController.engine.binaryMessenger)
    glassChannel?.setMethodCallHandler { [weak self] call, result in
      guard call.method == "apply" else {
        result(FlutterMethodNotImplemented)
        return
      }
      let dark = (call.arguments as? [String: Any])?["dark"] as? Bool ?? false
      result(self?.applyWindowGlass(dark: dark) ?? false)
    }

    pathPickerChannel = FlutterMethodChannel(
      name: "dwo/path_picker",
      binaryMessenger: flutterViewController.engine.binaryMessenger)
    pathPickerChannel?.setMethodCallHandler { [weak self] call, result in
      guard call.method == "pickPaths" else {
        result(FlutterMethodNotImplemented)
        return
      }
      guard let self = self else {
        result(nil)
        return
      }
      self.pickPaths(arguments: call.arguments as? [String: Any], result: result)
    }

    let center = NotificationCenter.default
    center.addObserver(
      self,
      selector: #selector(handleWindowLayoutChange(_:)),
      name: NSWindow.didResizeNotification,
      object: self)
    center.addObserver(
      self,
      selector: #selector(handleWindowLayoutChange(_:)),
      name: NSWindow.didEndLiveResizeNotification,
      object: self)
    center.addObserver(
      self,
      selector: #selector(handleWindowLayoutChange(_:)),
      name: NSWindow.didExitFullScreenNotification,
      object: self)

    super.awakeFromNib()
    positionTrafficLights()
  }

  deinit {
    NotificationCenter.default.removeObserver(self)
  }

  override func layoutIfNeeded() {
    super.layoutIfNeeded()
    positionTrafficLights()
  }

  @objc private func handleWindowLayoutChange(_ notification: Notification) {
    positionTrafficLights()
  }

  /// Vertically align native macOS traffic lights with Flutter's 40pt titlebar
  /// while staying inside NSTitlebarView's bounds (no clipping, no NSToolbar
  /// click interception over Flutter titlebar widgets).
  private func positionTrafficLights() {
    guard !styleMask.contains(.fullScreen) else { return }
    let buttonTypes: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
    let targetCenterFromTop = Self.customTitlebarHeight / 2.0
    for (index, buttonType) in buttonTypes.enumerated() {
      guard let button = standardWindowButton(buttonType),
            let container = button.superview else { continue }
      let containerHeight = container.bounds.height
      let buttonHeight = button.frame.height
      guard containerHeight > 0, buttonHeight > 0 else { continue }
      let rawY: CGFloat
      if container.isFlipped {
        rawY = targetCenterFromTop - buttonHeight / 2.0
      } else {
        rawY = containerHeight - targetCenterFromTop - buttonHeight / 2.0
      }
      let maxY = max(0.0, containerHeight - buttonHeight)
      let clampedY = min(maxY, max(0.0, rawY.rounded()))
      let targetOrigin = NSPoint(
        x: Self.trafficLightsStartX + CGFloat(index) * Self.trafficLightsSpacing,
        y: clampedY)
      if abs(button.frame.origin.x - targetOrigin.x) > 0.5 ||
          abs(button.frame.origin.y - targetOrigin.y) > 0.5 {
        button.setFrameOrigin(targetOrigin)
      }
    }
  }

  private func applyWindowGlass(dark: Bool) -> Bool {
    guard let container = glassContainer else { return false }
    let controller = container.flutterViewController
    let flutterView = controller.view
    isOpaque = false
    backgroundColor = .clear
    isMovableByWindowBackground = false
    controller.backgroundColor = .clear
    flutterView.wantsLayer = true
    flutterView.layer?.isOpaque = false
    // AppKit supplies the solid material when Reduce Transparency is enabled.
    let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    self.appearance = appearance
    container.visualEffectView.appearance = appearance
    positionTrafficLights()
    return true
  }

  /// Native file-or-folder picker backed by `NSOpenPanel`, which supports
  /// selecting files and directories together when `folders` is enabled.
  private func pickPaths(arguments: [String: Any]?, result: @escaping FlutterResult) {
    guard !isPickingPaths else {
      result([])
      return
    }
    isPickingPaths = true

    let title = arguments?["title"] as? String
    let allowFolders = arguments?["folders"] as? Bool ?? true

    let panel = NSOpenPanel()
    panel.canChooseFiles = true
    panel.canChooseDirectories = allowFolders
    panel.allowsMultipleSelection = true
    panel.canCreateDirectories = false
    panel.resolvesAliases = true
    if let title = title, !title.isEmpty {
      panel.title = title
      panel.message = title
    }

    let finish: (NSApplication.ModalResponse) -> Void = { [weak self] response in
      self?.isPickingPaths = false
      guard response == .OK else {
        result(nil)
        return
      }
      let paths: [String] = panel.urls.compactMap { url in
        url.isFileURL && !url.path.isEmpty ? url.path : nil
      }
      result(paths)
    }

    if isVisible {
      panel.beginSheetModal(for: self, completionHandler: finish)
    } else {
      panel.begin(completionHandler: finish)
    }
  }
}
