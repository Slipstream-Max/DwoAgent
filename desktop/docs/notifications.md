# 桌面系统通知

Windows / macOS / Linux / Android / iOS 五端共用一条链路，底层统一接入
`flutter_local_notifications`。

```
daemon session.notified
  └─ DwoNotificationHost        监听 daemonEventsProvider（app_shell 里常驻）
       └─ NotificationDispatcher   类型开关 / 窗口焦点 / 重放窗口 / 去重 / 提示音
            └─ NotificationPresenter   flutter_local_notifications → 平台原生
```

代码位置：

| 层 | 文件 |
| --- | --- |
| 接线 | `lib/features/notifications/dwo_notification_host.dart` |
| 判定 | `lib/features/notifications/notification_dispatch.dart` |
| 投放 | `lib/features/notifications/notification_presenter.dart` |
| 声音 | `lib/features/notifications/sound.dart` |
| 偏好 | `lib/features/notifications/model/notification_models.dart`、`state/notification_prefs.dart` |
| 插件 | `flutter_local_notifications`（`pubspec.yaml` 依赖） |

## 什么时候弹

1. **类型开关**（设置 → 通知，存在本地 `settings` JSON）
   - `completed` / `failed` → 「会话完成通知」
   - `permission` → 「Permission 通知」
   - `questionnaire` → 「问卷通知」
   - 未知 `kind` → 不弹（避免后端加类型时前端误报）
2. **三档**：`从不` / `未聚焦` / `一直`；`未聚焦` 用 `windowFocusProvider`
   （`window_manager` 的 focus / blur 事件）判断。
3. **重放窗口**：`at` 早于 2 分钟的事件不弹。断线重连会补发历史事件，
   不设这条会在重连时一次性弹出一串旧通知。
4. **去重**：`会话 + 类型 + 时间` 视为同一条，容量 200（FIFO 淘汰）。
5. **参数**：没有 `sessionId` 的（点了也不知道回哪个会话）不弹。

## 声音

提示音由**前端**播一次（`sound.dart`）：Windows 走 `MessageBeep`，
macOS / Linux 走 `SystemSound.play(SystemSoundType.alert)`。

因此系统通知一律禁用系统默认提示音，否则就是双重提示音：

| 平台 | 静音落地方式 |
| --- | --- |
| Windows | `flutter_local_notifications_windows`（WinRT Toast FFI）静音配置 |
| Linux | `LinuxInitializationSettings(defaultSuppressSound: true)`（纯 Dart D-Bus） |
| macOS / iOS | `DarwinInitializationSettings(requestSoundPermission: false)` + `presentSound: false` |
| Android | `AndroidNotificationDetails(playSound: false)` |

于是「通知声音：关」= 真的不响；「开」= 只响一次。

## 平台矩阵

| 能力 | Windows | macOS | Linux |
| --- | --- | --- | --- |
| 后端 | WinRT Toast（Dart FFI） | `UNUserNotificationCenter` | freedesktop D-Bus（纯 Dart） |
| 需要额外依赖 | 无 | 无 | 运行需要 notification daemon（构建无需 `libnotify-dev`） |
| 点击回跳 | `onDidReceiveNotificationResponse` | `onDidReceiveNotificationResponse` | `onDidReceiveNotificationResponse` |

## 构建与运行

- **Linux 构建**：无需 `libnotify-dev`（`flutter_local_notifications_linux` 直接走 D-Bus）。
- **Linux 运行**：需要 notification daemon（GNOME Shell / KDE Plasma / dunst / mako 都带）。

## 失败与降级

| 情况 | 表现 |
| --- | --- |
| 平台不支持（web 等） | `NotificationOutcome.unsupported`，只响提示音 |
| Linux 没有 notification daemon | 原生返回错误 → `PlatformException` → `failed` + `debugPrint`，只响提示音 |
| 插件未注册（`MissingPluginException`） | 同上 |
| 提示音播放失败 | 只记日志，通知照发 |

调用方拿到的 `NotificationOutcome` 只用于日志；用户侧不会被弹窗打断。

## 已知限制

- 部分 Linux 通知守护进程会忽略 `suppress-sound`；这种环境下「声音：关」仍可能响一次系统音。
- 前端只保留最近 24 条通知回调映射（`_maxTrackedTapHandlers = 24`），避免长会话里回调表无限增长。
- 通知不落地：应用退出后点通知不会再唤起会话。

## 验证

- 单测（不需要桌面环境，不会发真实通知）：

  ```bash
  flutter test test/notifications_test.dart
  ```

- 真机：在设置里把「会话完成通知」设成「一直」，跑一个会结束的回合，确认
  ①通知只响一次 ②点击回到该会话 ③关掉「通知声音」后完全不响。
