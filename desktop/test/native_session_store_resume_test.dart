import 'package:dwo_desktop/daemon/native_session_store.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  AcpReducer idleCancelled(String sessionId) {
    final reducer = AcpReducer();
    reducer.apply(sessionId, {
      'sessionUpdate': 'state_update',
      'state': 'idle',
      'stopReason': 'cancelled',
    });
    return reducer;
  }

  test('accepted resume flips the session to running with the turn id', () {
    final reducer = idleCancelled('s1');

    final applied = applyResumeState(reducer, 's1', {
      'accepted': true,
      'status': 'resumed',
      'turnId': 'turn-1',
    });

    expect(applied, isTrue);
    final view = reducer.session('s1');
    expect(view.state, 'running');
    expect(view.activeTurnId, 'turn-1');
    expect(view.stopReason, '');
  });

  test('already_running and cancelling are also running', () {
    for (final status in ['already_running', 'cancelling']) {
      final reducer = idleCancelled('s1');
      final applied = applyResumeState(reducer, 's1', {
        'accepted': false,
        'status': status,
        'turnId': 'turn-1',
      });
      expect(applied, isTrue, reason: status);
      expect(reducer.session('s1').state, 'running', reason: status);
    }
  });

  test('a rejected resume leaves the idle state untouched', () {
    final reducer = idleCancelled('s1');

    final applied = applyResumeState(reducer, 's1', {
      'accepted': false,
      'status': 'idle',
    });

    expect(applied, isFalse);
    expect(reducer.session('s1').state, 'idle');
    expect(reducer.session('s1').stopReason, 'cancelled');
  });
}
