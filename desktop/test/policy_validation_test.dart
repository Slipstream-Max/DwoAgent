import 'package:dwo_desktop/features/shell/data/project_repository.dart';
import 'package:dwo_desktop/features/tasks/model/task_models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'removed and unknown policy values cannot silently enable full access',
    () {
      for (final policy in ['watch', 'watchmode', 'unknown']) {
        expect(
          () =>
              ProjectSession.fromList({'sessionId': 'test', 'policy': policy}),
          throwsFormatException,
        );
        expect(() => TaskPolicy.parse(policy), throwsFormatException);
      }
      expect(TaskPolicy.parse('confirm'), TaskPolicy.confirm);
      expect(TaskPolicy.parse('full_access'), TaskPolicy.fullAccess);
      expect(TaskPolicy.parse(''), isNull); // Optional schedule inheritance.
    },
  );
}
