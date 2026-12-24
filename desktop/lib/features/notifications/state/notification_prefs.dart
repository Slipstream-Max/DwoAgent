import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../storage/storage_providers.dart';
import '../model/notification_models.dart';

/// 桌面通知偏好，存在本地 `settings` JSON 里（跟字号同一层）。
class NotificationPrefsController
    extends AsyncNotifier<NotificationPreferences> {
  @override
  Future<NotificationPreferences> build() async {
    final raw = await ref
        .read(settingsRepositoryProvider)
        .readNotificationSettings();
    return NotificationPreferences.fromJson(raw);
  }

  Future<void> _save(NotificationPreferences next) async {
    state = AsyncData(next);
    try {
      await ref
          .read(settingsRepositoryProvider)
          .writeNotificationSettings(next.toJson());
    } catch (_) {
      // 本地存储不可用时仍让本次会话内生效（下次启动回到旧值）。
    }
  }

  Future<void> setAutomation(NotificationTrigger trigger) async {
    if (state.isLoading) await future;
    if (!ref.mounted) return;
    final current = state.asData?.value;
    if (current == null || current.automation == trigger) return;
    await _save(current.copyWith(automation: trigger));
  }

  Future<void> setTrackedTopic(
    String host,
    String? sessionId, {
    String? ifCurrent,
  }) async {
    if (state.isLoading) await future;
    if (!ref.mounted) return;
    final current = state.asData?.value;
    if (current == null ||
        (ifCurrent != null && current.trackedTopics[host] != ifCurrent)) {
      return;
    }
    final topics = {...current.trackedTopics};
    if (sessionId == null) {
      if (topics.remove(host) == null) return;
    } else {
      topics[host] = sessionId;
    }
    await _save(
      current.copyWith(
        trackedTopics: topics,
        liveUpdates: sessionId != null || current.liveUpdates,
      ),
    );
  }

  Future<void> setBackgroundConnection(bool enabled) async {
    if (state.isLoading) await future;
    if (!ref.mounted) return;
    final current = state.requireValue;
    await _save(current.copyWith(backgroundConnection: enabled));
  }

  Future<void> setCompleted(NotificationTrigger trigger) async {
    if (state.isLoading) await future;
    if (!ref.mounted) return;
    final current = state.asData?.value;
    if (current == null || current.completed == trigger) return;
    await _save(current.copyWith(completed: trigger));
  }

  Future<void> setPermission(NotificationTrigger trigger) async {
    if (state.isLoading) await future;
    if (!ref.mounted) return;
    final current = state.asData?.value;
    if (current == null || current.permission == trigger) return;
    await _save(current.copyWith(permission: trigger));
  }

  Future<void> setQuestionnaire(NotificationTrigger trigger) async {
    if (state.isLoading) await future;
    if (!ref.mounted) return;
    final current = state.asData?.value;
    if (current == null || current.questionnaire == trigger) return;
    await _save(current.copyWith(questionnaire: trigger));
  }

  Future<void> setSound(bool enabled) async {
    if (state.isLoading) await future;
    if (!ref.mounted) return;
    final current = state.asData?.value;
    if (current == null || current.sound == enabled) return;
    await _save(current.copyWith(sound: enabled));
  }

  Future<void> setLiveUpdates(bool enabled) async {
    if (state.isLoading) await future;
    if (!ref.mounted) return;
    final current = state.asData?.value;
    if (current == null || current.liveUpdates == enabled) return;
    await _save(current.copyWith(liveUpdates: enabled));
  }
}

final notificationPrefsProvider =
    AsyncNotifierProvider<NotificationPrefsController, NotificationPreferences>(
      NotificationPrefsController.new,
    );
