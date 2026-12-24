import 'package:dwo_desktop/features/shell/model/chat_models.dart';
import 'package:dwo_desktop/features/shell/state/chat_history_budget.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'shared budget drops background and old offscreen rows before either pane',
    () {
      final budget = ChatHistoryBudget();
      ShellChatTurn turn(String id, int bytes) {
        final turn = ShellChatTurn(id: id);
        budget.record(turn, bytes);
        return turn;
      }

      const mib = 1024 * 1024;
      final history = budget.trim(
        {
          'left': {
            'screen': turn('left', 3 * mib),
            'old': turn('old', 2 * mib),
          },
          'right': {
            'screen': turn('right', 3 * mib),
            'new': turn('new', 2 * mib),
          },
          'background': {'cached': turn('cached', mib)},
        },
        isVisible: (id) => id != 'background',
        viewport: {
          'left': {'screen'},
          'right': {'screen'},
        },
      );
      expect(history.keys, ['left', 'right']);
      expect(history['left']!.keys, ['screen']);
      expect(history['right']!.keys, ['screen', 'new']);
      expect(budget.viewportOverBudget, isFalse);
    },
  );
}
