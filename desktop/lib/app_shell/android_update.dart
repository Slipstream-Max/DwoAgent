import 'dart:io';

import 'package:flutter/services.dart';

/// The host resolves a basename in its private updates directory. The channel
/// never accepts arbitrary filesystem paths, URIs or installation targets.
abstract final class AndroidUpdate {
  static const channel = MethodChannel('com.dwoagent.mobile/updates');

  static Future<String?> installedVersion() async {
    try {
      return await channel.invokeMethod<String>('versionName');
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  static Future<bool> unmetered() async {
    try {
      return await channel.invokeMethod<bool>('unmetered') == true;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  static Future<void> verify(File apk) async {
    if (await channel.invokeMethod<bool>('verify', apk.uri.pathSegments.last) !=
        true) {
      throw const FormatException('Invalid Android update package.');
    }
  }

  static Future<bool> install(File apk) async =>
      await channel.invokeMethod<bool>('install', apk.uri.pathSegments.last) ==
      true;
}
