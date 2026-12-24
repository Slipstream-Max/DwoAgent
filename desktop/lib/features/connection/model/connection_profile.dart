import 'package:dwo_rpc/dwo_rpc.dart';
import 'package:flutter/foundation.dart';

/// 连接类型。本机走用户私有 IPC，远程走 WebSocket。
enum ConnectionKind { local, remote }

/// 连接状态（运行时态，不持久化）。
enum ConnectionStatus {
  /// 还没测过 / 未知。
  unknown,

  /// 正在握手。
  testing,

  /// 管理通道握手成功。
  online,

  /// 连不上。
  offline,
}

/// 本机连接的展示地址，与实际连接使用同一个平台端点解析器。
String get kLocalPipeAddress => DwoEndpoint.tryLocalEndpoint() ?? '';

/// 一个 DwoAgent 宿主接入点。
///
/// 地址只存 base（如 `ws://192.168.1.22:7878`），一条连接承载管理和聊天；
/// Token 通过 Authorization 请求头发送，不放进地址。
@immutable
class ConnectionProfile {
  const ConnectionProfile({
    required this.id,
    required this.name,
    this.address,
    this.kind = ConnectionKind.remote,
    this.isDefault = false,
    this.disabled = false,
    this.lastConnectedAt,
    this.pairingHostId,
    this.alternateAddresses = const [],
    this.lanPin,
  });

  /// 本机连接：永远存在、不可删除、不需要 token。
  const ConnectionProfile.local({
    this.id = 'local',
    this.name = '本机',
    this.isDefault = true,
    this.disabled = false,
    this.lastConnectedAt,
  }) : address = null,
       pairingHostId = null,
       alternateAddresses = const [],
       lanPin = null,
       kind = ConnectionKind.local;

  final String id;
  final String name;

  /// base 地址；本机为 null。
  final String? address;
  final String? pairingHostId;
  final List<String> alternateAddresses;
  final String? lanPin;

  final ConnectionKind kind;
  final bool isDefault;

  /// 设计稿里 `opacity .45` 的那条（停用 / 不可用）。
  final bool disabled;

  final DateTime? lastConnectedAt;

  bool get isLocal => kind == ConnectionKind.local;

  /// 列表与卡片上显示的地址文案。
  String get displayAddress => isLocal ? kLocalPipeAddress : (address ?? '');

  /// A single WebSocket endpoint carries both management and ACP v2.
  Uri? get endpoint {
    if (isLocal || address == null || address!.isEmpty) return null;
    return Uri.tryParse(address!);
  }

  Iterable<Uri> get endpoints sync* {
    if (endpoint case final primary?) yield primary;
    for (final address in alternateAddresses) {
      if (Uri.tryParse(address) case final uri?) yield uri;
    }
  }

  ConnectionProfile copyWith({
    String? name,
    String? address,
    bool? isDefault,
    bool? disabled,
    DateTime? lastConnectedAt,
    String? pairingHostId,
    List<String>? alternateAddresses,
    String? lanPin,
  }) => ConnectionProfile(
    id: id,
    name: name ?? this.name,
    address: address ?? this.address,
    pairingHostId: pairingHostId ?? this.pairingHostId,
    alternateAddresses: alternateAddresses ?? this.alternateAddresses,
    lanPin: lanPin ?? this.lanPin,
    kind: kind,
    isDefault: isDefault ?? this.isDefault,
    disabled: disabled ?? this.disabled,
    lastConnectedAt: lastConnectedAt ?? this.lastConnectedAt,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'address': address,
    if (pairingHostId != null) 'pairingHostId': pairingHostId,
    if (alternateAddresses.isNotEmpty) 'alternateAddresses': alternateAddresses,
    if (lanPin != null) 'lanPin': lanPin,
    'kind': kind.name,
    'default': isDefault,
    'disabled': disabled,
    'lastConnectedAt': lastConnectedAt?.toIso8601String(),
  };

  factory ConnectionProfile.fromJson(Map<String, Object?> json) =>
      ConnectionProfile(
        id: json['id']! as String,
        name: json['name']! as String,
        address: json['address'] as String?,
        pairingHostId: json['pairingHostId'] as String?,
        lanPin: json['lanPin'] as String?,
        alternateAddresses:
            (json['alternateAddresses'] as List?)?.whereType<String>().toList(
              growable: false,
            ) ??
            const [],
        kind: ConnectionKind.values.firstWhere(
          (kind) => kind.name == json['kind'],
          orElse: () => ConnectionKind.remote,
        ),
        isDefault: json['default'] == true,
        disabled: json['disabled'] == true,
        lastConnectedAt: switch (json['lastConnectedAt']) {
          final String value => DateTime.tryParse(value),
          _ => null,
        },
      );
}
