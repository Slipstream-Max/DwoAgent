/// 桌面提醒的触发条件。参照主题分段控件那套三档。
enum NotificationTrigger {
  never('never'),
  unfocused('unfocused'),
  always('always');

  const NotificationTrigger(this.wire);

  final String wire;

  static NotificationTrigger parse(Object? value) {
    for (final trigger in values) {
      if (trigger.wire == value) return trigger;
    }
    return NotificationTrigger.unfocused;
  }
}

class NotificationPreferences {
  const NotificationPreferences({
    this.automation = NotificationTrigger.unfocused,
    this.trackedTopics = const {},
    this.backgroundConnection = false,
    this.completed = NotificationTrigger.unfocused,
    this.permission = NotificationTrigger.unfocused,
    this.questionnaire = NotificationTrigger.unfocused,
    this.sound = true,
    this.liveUpdates = true,
  });

  final NotificationTrigger completed;
  final NotificationTrigger automation;
  final Map<String, String> trackedTopics;
  final bool backgroundConnection;
  final NotificationTrigger permission;
  final NotificationTrigger questionnaire;
  final bool sound;
  final bool liveUpdates;

  factory NotificationPreferences.fromJson(Map<String, Object?> json) =>
      NotificationPreferences(
        automation: NotificationTrigger.parse(json['automation']),
        backgroundConnection: json['backgroundConnection'] == true,
        trackedTopics: {
          if (json['trackedTopics'] case final Map entries)
            for (final entry in entries.entries)
              if (entry.key is String &&
                  entry.value is String &&
                  (entry.value as String).isNotEmpty)
                entry.key as String: entry.value as String,
        },
        completed: NotificationTrigger.parse(json['completed']),
        permission: NotificationTrigger.parse(json['permission']),
        questionnaire: NotificationTrigger.parse(json['questionnaire']),
        // 兼容旧版存下来的 `off` / `classic` / `soft` 等字符串。
        sound: json['sound'] != false && json['sound'] != 'off',
        liveUpdates: json['liveUpdates'] != false,
      );

  Map<String, Object?> toJson() => {
    'automation': automation.wire,
    'trackedTopics': trackedTopics,
    'backgroundConnection': backgroundConnection,
    'completed': completed.wire,
    'permission': permission.wire,
    'questionnaire': questionnaire.wire,
    'sound': sound,
    'liveUpdates': liveUpdates,
  };

  NotificationPreferences copyWith({
    NotificationTrigger? automation,
    Map<String, String>? trackedTopics,
    bool? backgroundConnection,
    NotificationTrigger? completed,
    NotificationTrigger? permission,
    NotificationTrigger? questionnaire,
    bool? sound,
    bool? liveUpdates,
  }) => NotificationPreferences(
    automation: automation ?? this.automation,
    trackedTopics: trackedTopics ?? this.trackedTopics,
    backgroundConnection: backgroundConnection ?? this.backgroundConnection,
    completed: completed ?? this.completed,
    permission: permission ?? this.permission,
    questionnaire: questionnaire ?? this.questionnaire,
    sound: sound ?? this.sound,
    liveUpdates: liveUpdates ?? this.liveUpdates,
  );
}
