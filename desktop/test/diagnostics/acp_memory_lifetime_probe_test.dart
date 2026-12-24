import 'package:flutter_test/flutter_test.dart';

import '../../tool/acp_memory_lifetime.dart' as probe;

void main() {
  test(
    'disposed ACP client retained heap',
    probe.main,
    skip: !const bool.fromEnvironment('DWO_MEMORY_PROBE'),
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
