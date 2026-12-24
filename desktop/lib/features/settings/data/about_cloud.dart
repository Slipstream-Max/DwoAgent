import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart' show kReleaseMode;

import '../../../storage/app_paths.dart';
import 'diagnostic_slice.dart';

enum CloudStatus {
  idle,
  checking,
  unconfigured,
  invalidEndpoint,
  failed,
  noRelease,
  current,
  update,
  unknownVersion,
}

class UpdateResult {
  const UpdateResult(
    this.status, {
    this.version,
    this.download,
    this.sha256,
    this.size,
  });
  final CloudStatus status;
  final String? version;
  final Uri? download;
  final String? sha256;
  final int? size;
}

String randomLocalId() {
  final random = Random.secure();
  return List.generate(
    16,
    (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
}

bool isOpaqueId(Object? value) =>
    value is String && RegExp(r'^[a-f0-9]{32}$').hasMatch(value);

bool isAllowedCloudHttpHost(Uri uri) =>
    const {'localhost', '127.0.0.1', '::1'}.contains(uri.host) ||
    (uri.host == 'www.dwo-ai.com' && uri.port == 5580);

Uri? safeCloudUri(String value, {bool endpoint = false}) {
  if (value.contains(RegExp(r'[\x00-\x20\x7f\\]'))) return null;
  final uri = Uri.tryParse(value);
  if (uri == null ||
      !uri.hasAuthority ||
      uri.host.isEmpty ||
      uri.authority.contains('@')) {
    return null;
  }
  if (endpoint && (uri.hasFragment || uri.hasQuery)) return null;
  if (uri.scheme == 'https' ||
      (uri.scheme == 'http' && isAllowedCloudHttpHost(uri))) {
    return uri;
  }
  return null;
}

class AboutCloud {
  AboutCloud({
    required this.updateEndpoint,
    required this.diagnosticsEndpoint,
    required this.productVersion,
    required this.platform,
    required this.arch,
  });

  factory AboutCloud.installed() => AboutCloud(
    updateEndpoint:
        Platform.environment['DWO_UPDATE_ENDPOINT'] ??
        (Platform.isAndroid && kReleaseMode
            ? const String.fromEnvironment(
                'DWO_UPDATE_ENDPOINT',
                defaultValue:
                    'http://www.dwo-ai.com:5580/api/v1/releases/latest',
              )
            : const String.fromEnvironment('DWO_UPDATE_ENDPOINT')),
    diagnosticsEndpoint:
        Platform.environment['DWO_DIAGNOSTICS_ENDPOINT'] ??
        const String.fromEnvironment('DWO_DIAGNOSTICS_ENDPOINT'),
    productVersion: AppPaths.current?.productVersion,
    platform: Platform.operatingSystem,
    arch: switch (Abi.current()) {
      Abi.androidArm64 ||
      Abi.windowsArm64 ||
      Abi.macosArm64 ||
      Abi.linuxArm64 => 'arm64',
      Abi.windowsX64 || Abi.macosX64 || Abi.linuxX64 => 'x64',
      _ => null,
    },
  );

  final String updateEndpoint;
  final String diagnosticsEndpoint;
  final String? productVersion;
  final String platform;
  final String? arch;

  bool get isAndroid => platform == 'android';
  bool get _supportedArch => isAndroid ? arch == 'arm64' : arch != null;
  bool get canCheck =>
      _supportedArch && safeCloudUri(updateEndpoint, endpoint: true) != null;
  bool get canSendDiagnostics =>
      safeCloudUri(diagnosticsEndpoint, endpoint: true) != null;

  Future<UpdateResult> check({String? installationId}) async {
    if (updateEndpoint.isEmpty) {
      return const UpdateResult(CloudStatus.unconfigured);
    }
    final uri = safeCloudUri(updateEndpoint, endpoint: true);
    if (uri == null) return const UpdateResult(CloudStatus.invalidEndpoint);
    if (!_supportedArch) return const UpdateResult(CloudStatus.failed);
    try {
      final result = await _request(
        'GET',
        uri.replace(
          queryParameters: {
            'platform': platform,
            'arch': arch,
            'channel': 'stable',
          },
        ),
        headers: {
          if (!isAndroid && isOpaqueId(installationId))
            'X-Dwo-Installation-Id': installationId!,
          if (!isAndroid &&
              isOpaqueId(installationId) &&
              productVersion != null)
            'X-Dwo-Installed-Version': productVersion!,
        },
      );
      // Distinguish a genuine unpublished release from a misconfigured route.
      final body = result.body;
      if (result.status == 404 && body?['error'] == 'release not found') {
        return const UpdateResult(CloudStatus.noRelease);
      }
      if (result.status != 200 || body == null) {
        return const UpdateResult(CloudStatus.failed);
      }
      final version = AppPaths.parseProductVersion(body['version']);
      final url = body['download_url'];
      final download = url is String ? safeCloudUri(url) : null;
      final checksum = body['sha256'];
      final size = body['size'];
      if (version == null ||
          version != body['version'] ||
          download == null ||
          body['platform'] != platform ||
          body['arch'] != arch ||
          body['channel'] != 'stable') {
        return const UpdateResult(CloudStatus.failed);
      }
      // A release record may only select the matching APK at our update
      // origin. A checksum from the same server is not proof of authorship:
      // Android also verifies the installed signer and build number.
      if (isAndroid &&
          (download !=
                  uri.resolve(
                    '/releases/DwoAgent-$version-android-arm64.apk',
                  ) ||
              checksum is! String ||
              !RegExp(r'^[a-fA-F0-9]{64}$').hasMatch(checksum) ||
              size is! int ||
              size <= 0 ||
              size > maxAndroidUpdateBytes)) {
        return const UpdateResult(CloudStatus.failed);
      }
      final current = productVersion;
      if (current == null) {
        return UpdateResult(
          CloudStatus.unknownVersion,
          version: version,
          download: download,
          sha256:
              checksum is String &&
                  RegExp(r'^[a-fA-F0-9]{64}$').hasMatch(checksum)
              ? checksum.toLowerCase()
              : null,
          size: size is int && size > 0 ? size : null,
        );
      }
      final installed = current.split('.').map(int.parse).toList();
      final offered = version.split('.').map(int.parse).toList();
      for (var i = 0; i < 3; i++) {
        if (offered[i] > installed[i]) {
          return UpdateResult(
            CloudStatus.update,
            version: version,
            download: download,
            sha256:
                checksum is String &&
                    RegExp(r'^[a-fA-F0-9]{64}$').hasMatch(checksum)
                ? checksum.toLowerCase()
                : null,
            size: size is int && size > 0 ? size : null,
          );
        }
        if (offered[i] < installed[i]) break;
      }
      return UpdateResult(CloudStatus.current, version: version);
    } catch (_) {
      return const UpdateResult(CloudStatus.failed);
    }
  }

  Future<bool> sendDiagnostic(DiagnosticSlice slice, String reportId) async {
    final uri = safeCloudUri(diagnosticsEndpoint, endpoint: true);
    if (uri == null || !isOpaqueId(reportId)) return false;
    final bytes = utf8.encode(jsonEncode(slice.report(reportId)));
    if (bytes.length > diagnosticMaxBodyBytes) return false;
    try {
      final response = await _request('POST', uri, body: bytes);
      return response.status == 202 && response.body?['accepted'] == true;
    } catch (_) {
      return false;
    }
  }

  Future<({int status, Map<String, Object?>? body})> _request(
    String method,
    Uri uri, {
    Map<String, String> headers = const {},
    List<int>? body,
  }) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 5);
    if (uri.scheme == 'http') client.findProxy = (_) => 'DIRECT';
    try {
      return await (() async {
        final request = await client.openUrl(method, uri);
        // Never forward an installation ID or diagnostic payload to another
        // origin.
        request.followRedirects = false;
        headers.forEach(request.headers.set);
        if (body != null) {
          request.headers.contentType = ContentType.json;
          request.contentLength = body.length;
          request.add(body);
        }
        final response = await request.close();
        final bytes = <int>[];
        await for (final chunk in response) {
          if (bytes.length + chunk.length > 16384) {
            throw const FormatException('response too large');
          }
          bytes.addAll(chunk);
        }
        Map<String, Object?>? decoded;
        try {
          final json = jsonDecode(utf8.decode(bytes));
          if (json is Map<String, Object?>) decoded = json;
        } on FormatException {
          // Unrecognized response, including HTML error pages.
        }
        return (status: response.statusCode, body: decoded);
      })().timeout(const Duration(seconds: 8));
    } finally {
      client.close(force: true);
    }
  }
}

const maxAndroidUpdateBytes = 256 * 1024 * 1024;
