import 'dart:async';
import 'dart:convert';

import 'package:dwo_desktop/app_shell/window_link.dart';

WindowMessage windowWire(WindowMessage value) =>
    jsonDecode(jsonEncode(value)) as WindowMessage;

class FakeWindowLink implements DwoWindowLink {
  final log = <WindowMessage>[];
  final incoming = StreamController<WindowMessage>();
  @override
  Stream<WindowMessage> get messages => incoming.stream;
  @override
  void send(WindowMessage message) => log.add(windowWire(message));
  @override
  void close() {
    if (!incoming.isClosed) unawaited(incoming.close());
  }
}
