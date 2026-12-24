import 'package:flutter/widgets.dart';

/// 渠道的种类 —— 就是后端那四个 adapter（`crates/dwo-channels` 的 `ChannelKind`）。
///
/// 顺序照后端枚举 / 配置的顺序，`channel.list` 回来的也是这个顺序。
enum ChannelKind {
  weixin('weixin', '微信', 'assets/images/channel-wechat.svg'),
  telegram('telegram', 'Telegram', 'assets/images/channel-telegram.svg'),
  // 飞书只有官方的彩色位图（他们没出单色 SVG），这颗按 alpha 染成单色。
  // 那只鸟横向长、笔画细，同样的方框里看着比别家小一档，放大 15% 补回来。
  feishu('feishu', '飞书', 'assets/images/channel-feishu.png', glyphScale: 1.2),
  qq('qq', 'QQ', 'assets/images/channel-qq.svg'),
  discord('discord', 'Discord', 'assets/images/channel-discord.svg'),
  wecom('wecom', '企业微信', 'assets/images/channel-wecom.svg');

  const ChannelKind(this.id, this.label, this.glyph, {this.glyphScale = 1});

  /// 方法名里那段（`channel.<id>.enable`、`channel.<id>.unbind`），
  /// 也是 `ChannelSummary.name`。
  final String id;

  /// 卡片 / 详情上那行名字（稿子 `微信` / `Telegram` / `飞书` / `QQ`）。
  final String label;

  /// 图标块里那颗**各家的品牌标**（单色 SVG，`stroke="currentColor"`）。
  ///
  /// 之前用的是语义最近的 lucide（对话泡 / 纸飞机 / 鸟 / 方块），看着不像；
  /// 现在换成真正的品牌图形：微信双气泡 / QQ 企鹅 / 飞书那只鸟 / Telegram 纸飞机。
  /// 颜色由 `ChannelGlyph` 按主题给，SVG 自己不带色。
  final String glyph;

  /// 图标的视觉尺寸系数：各家标的留白不一样，同一档字号下得单独配平。
  final double glyphScale;

  /// 快照 / 方法名里的名字 → 枚举；认不出就是 null。
  static ChannelKind? parse(String id) {
    for (final kind in values) {
      if (kind.id == id) return kind;
    }
    return null;
  }
}

/// 独立的渠道账号。id 是随机存储标识，userId 是绑定的接收者身份。
/// 每个账号通过聊天中的 /new、/use 选择会话，桌面端只读展示。
@immutable
class ChannelAccount {
  const ChannelAccount({
    required this.id,
    required this.userId,
    this.displayName,
    this.selectedSessionId,
    this.enabled = true,
    this.notify = false,
  });

  final String id;
  final String userId;
  final String? displayName;
  final String? selectedSessionId;

  /// 该绑定账号的独立启停开关；渠道下只要有任意账号启用即激活该渠道。
  final bool enabled;

  /// 跨会话主动推送：其他会话完成 / 需要批准 / 提问时通知本账号。
  final bool notify;

  String get label => displayName ?? userId;

  ChannelAccount withDisplayName(String? name) => ChannelAccount(
    id: id,
    userId: userId,
    displayName: name,
    selectedSessionId: selectedSessionId,
    enabled: enabled,
    notify: notify,
  );

  ChannelAccount withEnabled(bool value) => ChannelAccount(
    id: id,
    userId: userId,
    displayName: displayName,
    selectedSessionId: selectedSessionId,
    enabled: value,
    notify: notify,
  );

  ChannelAccount withNotify(bool value) => ChannelAccount(
    id: id,
    userId: userId,
    displayName: displayName,
    selectedSessionId: selectedSessionId,
    enabled: enabled,
    notify: value,
  );

  factory ChannelAccount.fromWire(Map<String, Object?> value) => ChannelAccount(
    id: value['id'] as String,
    userId: value['user_id'] as String,
    displayName: value['display_name'] as String?,
    selectedSessionId: value['selected_session_id'] as String?,
    enabled: value['enabled'] != false,
    notify: value['notify'] == true,
  );
}

@immutable
class ChannelEntry {
  const ChannelEntry({
    required this.kind,
    this.connected = false,
    this.credentialsConfigured = false,
    this.config = const ChannelConfig(),
    this.accounts = const [],
  });

  final ChannelKind kind;

  /// 只要该渠道下有任意绑定账号处于启用态，该渠道即为激活态。
  bool get enabled => accounts.any((account) => account.enabled);

  /// 至少有一个已绑定账号；不表示每个账号的网络连接都在线。
  final bool connected;

  /// 后端回报该渠道所需凭证是否已配置（C11）。
  final bool credentialsConfigured;

  /// 这条渠道的共享设置（回放轮数 / 输出模式 / 流式 / 代理）。
  final ChannelConfig config;
  final List<ChannelAccount> accounts;

  factory ChannelEntry.fromWire(
    Map<String, Object?> value,
    ChannelConfig config,
  ) {
    final accounts = [
      for (final account in value['accounts'] as List? ?? const [])
        ChannelAccount.fromWire(Map<String, Object?>.from(account as Map)),
    ];
    return ChannelEntry(
      kind:
          ChannelKind.parse(value['name'] as String) ??
          (throw const FormatException('未知渠道')),
      connected: value['connected'] == true || accounts.isNotEmpty,
      credentialsConfigured: value['credentialsConfigured'] == true,
      config: config,
      accounts: accounts,
    );
  }

  ChannelEntry copyWith({
    bool? connected,
    bool? credentialsConfigured,
    ChannelConfig? config,
    List<ChannelAccount>? accounts,
  }) => ChannelEntry(
    kind: kind,
    connected: connected ?? (accounts != null ? accounts.isNotEmpty : this.connected),
    credentialsConfigured: credentialsConfigured ?? this.credentialsConfigured,
    config: config ?? this.config,
    accounts: accounts ?? this.accounts,
  );
}

/// 回放轮数上限：后端每家 `validate()` 都是「> 10 就报错」。
const channelReplayTurnsMax = 10;

/// 回答什么时候发出去 —— 后端每家的 `outputMode`。
///
/// 微信只能用 [last]：平台对同一用户有 10 条/60 秒的发送限流，多段回答一起发会撞线。
/// 设置里也只给微信这一档；后端对微信固定按 `last` 处理。
enum ChannelOutputMode {
  last('last', '最终回答'),
  immediate('immediate', '逐步回答');

  const ChannelOutputMode(this.wire, this.label);

  /// profile 里的值（`channel.<id>.config.outputMode`）。
  final String wire;

  /// 设置里那颗选项的名字。
  final String label;

  /// 认不出的值（旧 profile 没写这一项）按 `last` 处理。
  static ChannelOutputMode parse(Object? value) {
    for (final mode in values) {
      if (mode.wire == value) return mode;
    }
    return ChannelOutputMode.last;
  }

  /// 这家渠道能选的模式：微信只支持最终回答，其余两家都给。
  static List<ChannelOutputMode> forKind(ChannelKind kind) =>
      kind == ChannelKind.weixin ? const [ChannelOutputMode.last] : values;
}

/// daemon 对「渠道凭据还没设置」用的错误标记（`load_telegram_token` 的
/// `token is not set`、`load_feishu_credentials` 的 `are not set`）。
///
/// 绑定向导拿它分流到对应步骤；对 controller 来说这是**向导的正常起点**，
/// 不弹错误 toast（2026-10 反馈：第一次打开飞书向导就飘红字）。
const channelCredentialsMissingMarker = 'not set';

/// 一条渠道的设置 —— 后端每家的 `*ChannelConfig`（`deny_unknown_fields`，字段名
/// 是 camelCase）：
///
/// | | 字段 |
/// | --- | --- |
/// | 微信 | `enabled` `replayTurns` |
/// | QQ | `enabled` `replayTurns` `outputMode` |
/// | Telegram | `enabled` `replayTurns` `outputMode` `tgProxy?` |
/// | 飞书 | `enabled` `replayTurns` `outputMode` |
///
/// 微信也有 `outputMode`，但后端只接受 `last`。`mediaInput` / `markdownFilter` /
/// `platform` 后端那一侧已经删了（`deny_unknown_fields` 会直接拒掉），别再往回写。
///
/// 读写都是 `channel.<id>.config`：不带 `config` 参数是读，带了是**整条**写回
/// （`deny_unknown_fields` + 一整套 `validate`，少写一个字段会被拒）。
@immutable
class ChannelConfig {
  const ChannelConfig({
    this.replayTurns = 5,
    this.outputMode = ChannelOutputMode.last,
    this.streaming = false,
    this.tgProxy,
    this.discordProxy,
  });

  /// 回放轮数：把会话最近几轮带进渠道上下文（0~10）。
  final int replayTurns;

  /// 回答什么时候发：`last` 只发最终回答，`immediate` 每段回答就发。
  final ChannelOutputMode outputMode;
  final bool streaming;

  /// Telegram 的 HTTP 代理（`tgProxy`）：空 = 直连；给了必须是
  /// `http://` / `https://` 开头，后端会校验。
  final String? tgProxy;
  final String? discordProxy;

  String? proxyFor(ChannelKind kind) =>
      kind == ChannelKind.discord ? discordProxy : tgProxy;

  ChannelConfig withProxy(ChannelKind kind, String value) =>
      kind == ChannelKind.discord
      ? copyWith(discordProxy: value, clearDiscordProxy: value.isEmpty)
      : copyWith(tgProxy: value, clearProxy: value.isEmpty);

  factory ChannelConfig.fromWire(Map<String, Object?> value) => ChannelConfig(
    replayTurns: value['replayTurns'] as int? ?? 0,
    outputMode: ChannelOutputMode.parse(value['outputMode']),
    streaming: value['streaming'] == true,
    tgProxy: value['tgProxy'] as String?,
    discordProxy: value['discordProxy'] as String?,
  );

  Map<String, Object?> toWire(ChannelKind kind) => {
    'replayTurns': replayTurns,
    'outputMode': outputMode.wire,
    if (kind != ChannelKind.weixin) 'streaming': streaming,
    if (kind == ChannelKind.telegram) ...{'tgProxy': tgProxy},
    if (kind == ChannelKind.discord) 'discordProxy': discordProxy,
  };

  /// `回放轮数` 那行给的那几档（后端卡在 10 以内）。
  static const replayChoices = [0, 1, 3, 5, 10];

  ChannelConfig copyWith({
    int? replayTurns,
    ChannelOutputMode? outputMode,
    bool? streaming,
    String? tgProxy,
    bool clearProxy = false,
    String? discordProxy,
    bool clearDiscordProxy = false,
  }) => ChannelConfig(
    replayTurns: replayTurns ?? this.replayTurns,
    outputMode: outputMode ?? this.outputMode,
    streaming: streaming ?? this.streaming,
    tgProxy: clearProxy ? null : (tgProxy ?? this.tgProxy),
    discordProxy: clearDiscordProxy
        ? null
        : (discordProxy ?? this.discordProxy),
  );
}

/// 绑定方式 —— 后端 `begin` 回的东西就两种：
///
/// - `qrcode`：给一张二维码（微信 `WeixinLoginStart.qrcode`、QQ `QqBindStart.qrcode`），
///   用对应客户端扫；
/// - `message`：给一串口令（Telegram `TelegramBindStart.code` +
///   `bot_username`、飞书 `FeishuBindStart.code`），
///   在客户端里把这串口令**发给机器人**。
enum ChannelBindMethod {
  qrcode('扫码绑定'),
  message('发消息绑定');

  const ChannelBindMethod(this.label);

  final String label;
}

/// 绑定进度 —— 后端那几种 `*BindProgress` 摊平成一个枚举：
///
/// 微信 `waiting / scanned / confirmed / expired / need_verify_code / failed`，
/// 另外三家是 `waiting / confirmed / expired`（飞书 / QQ 还带 `failed`）。
enum ChannelBindStatus {
  waiting('等待中'),
  scanned('已扫码'),
  needVerifyCode('需要验证码'),
  confirmed('已绑定'),
  expired('已过期'),
  failed('失败');

  const ChannelBindStatus(this.label);

  final String label;

  /// 还能往下走的（不是终态）。
  bool get active =>
      this == waiting || this == scanned || this == needVerifyCode;
}

/// 一次绑定：`channel.<id>.begin` 起一个，`channel.<id>.poll` 一次一次推。
///
/// `poll` 的入参是 `{ binding_id, verify_code? }`（微信出现 `need_verify_code`
/// 之后要带上验证码再 poll）。
@immutable
class ChannelBindSession {
  const ChannelBindSession({
    required this.kind,
    required this.bindingId,
    required this.method,
    this.status = ChannelBindStatus.waiting,
    this.verified = false,
    this.qrcode,
    this.code,
    this.botUsername,
    this.message,
  });

  final ChannelKind kind;
  final String bindingId;
  final ChannelBindMethod method;
  final ChannelBindStatus status;

  /// 微信那一步的验证码**交过了**（`poll` 带过 `verify_code`）—— 下一拍就是
  /// `confirmed`，不用再走一遍扫码那条路。
  final bool verified;

  /// 扫码那条：二维码内容。
  final String? qrcode;

  /// 发消息那条：要让用户发给机器人的口令。
  final String? code;

  /// Telegram 那条：机器人用户名（提示文案里要用）。
  final String? botUsername;

  /// `failed` 时后端给的原因。
  final String? message;

  ChannelBindSession copyWith({
    ChannelBindStatus? status,
    bool? verified,
    String? message,
  }) => ChannelBindSession(
    kind: kind,
    bindingId: bindingId,
    method: method,
    status: status ?? this.status,
    verified: verified ?? this.verified,
    qrcode: qrcode,
    code: code,
    botUsername: botUsername,
    message: message ?? this.message,
  );
}

/// 各渠道绑定时的 mock 载荷（真值是 Host 那边 `begin` 回来的）。
const channelMockBinds =
    <
      ChannelKind,
      ({String bindingId, String? qrcode, String? code, String? botUsername})
    >{
      ChannelKind.weixin: (
        bindingId: 'wx-login-4f1c9a2b',
        qrcode:
            'https://login.weixin.qq.com/l/4f1c9a2b7d3e5f60a1b2c3d4e5f60718',
        code: null,
        botUsername: null,
      ),
      ChannelKind.qq: (
        bindingId: 'qq-bind-9a7c1f2e',
        // 比微信那条短一截 —— 两条的二维码模块数因此不同，尺寸对齐那条
        // 回归测试（channels_page_test）拿它俩当反例。
        qrcode: 'https://q.qq.com/b/9a7c1f2e4b6d',
        code: null,
        botUsername: null,
      ),
      ChannelKind.telegram: (
        bindingId: 'tg-bind-8f2c41a7',
        qrcode: null,
        code: 'DWO-7F3K',
        botUsername: 'dwo_agent_bot',
      ),
      ChannelKind.feishu: (
        bindingId: 'fs-bind-3d9177b0',
        qrcode: null,
        code: 'FS-3D91-77B0',
        botUsername: null,
      ),
      ChannelKind.discord: (
        bindingId: 'discord-bind',
        qrcode: null,
        code: '4529db4715e2',
        botUsername: 'dwo_agent',
      ),
      ChannelKind.wecom: (
        bindingId: 'wecom-bind',
        qrcode: 'https://work.weixin.qq.com/ai/qc/example',
        code: 'ff3ba39605f1',
        botUsername: null,
      ),
    };

/// 界面测试用的「绑定失败注入」：fixture 模式下 `beginBind` 先看这里 ——
/// 有值就直接落 `failed`，消息原样交给调用方（Telegram 向导据此分流到
/// 第 1 / 第 2 步）。生产路径永远不走这儿。
final channelMockBindFailures = <ChannelKind, String>{};

/// 这条渠道用什么方式绑（后端 `begin` 回二维码还是口令）。
const channelBindMethods = <ChannelKind, ChannelBindMethod>{
  ChannelKind.weixin: ChannelBindMethod.qrcode,
  ChannelKind.qq: ChannelBindMethod.qrcode,
  ChannelKind.telegram: ChannelBindMethod.message,
  ChannelKind.feishu: ChannelBindMethod.message,
  ChannelKind.discord: ChannelBindMethod.message,
  ChannelKind.wecom: ChannelBindMethod.qrcode,
};
