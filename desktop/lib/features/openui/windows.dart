import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app_shell/window_link.dart';
import '../../storage/settings_repository.dart';
import '../../storage/storage_providers.dart';
import '../settings/model/settings_models.dart';
import '../settings/state/language_controller.dart';
import '../settings/state/settings_controller.dart';
import '../shell/state/chat_runtime.dart';
import '../theme/state/theme_controller.dart';
import 'book.dart';
import 'session.dart';
import 'window_binding.dart';

final _windowStyle = Provider(
  (ref) => (
    mode: ref.watch(themeControllerProvider).value ?? DwoThemeMode.system,
    language: ref.watch(languageControllerProvider).value?.name ?? 'zh',
    size:
        ref.watch(
          settingsControllerProvider.select((s) => s.value?.uiFontSize),
        ) ??
        SettingsSnapshot.defaultUiFontSize,
  ),
);

final openUiWindowsProvider = Provider((ref) {
  final windows = OpenUiWindows(ref.container);
  ref.onDispose(windows.dispose);
  return windows;
});

/// The lifetime belongs to the view and its original host, not the tab that
/// opened it. Tapping the same command again brings back the existing window.
class OpenUiWindows {
  OpenUiWindows(this.container, {this.launch = DwoWindowLink.launch});
  final ProviderContainer container;
  final Future<DwoWindowLink> Function() launch;
  final _windows = <String, _OwnedWindow>{};

  void open(String owner, OpenUiBook book, SessionViewEntry entry) {
    final key = 'viewWindow.${book.key}.${entry.id}';
    final existing = _windows[key];
    if (existing != null) {
      existing.focus();
      return;
    }
    final window = _OwnedWindow(
      container,
      book,
      entry,
      key,
      () => _windows.remove(key),
      (saved) => open(owner, book, saved),
    );
    _windows[key] = window;
    unawaited(window.open(owner, launch));
  }

  void dispose() {
    for (final w in _windows.values.toList()) {
      w.close();
    }
  }
}

class _OwnedWindow {
  _OwnedWindow(
    this.container,
    this.book,
    this.entry,
    this.key,
    this.remove,
    this.openSaved,
  );
  final ProviderContainer container;
  final OpenUiBook book;
  SessionViewEntry entry;
  final void Function(SessionViewEntry) openSaved;
  int _generation = 0;
  bool _visible = false;
  String? _lastTitle, _lastSave;
  final String key;
  final void Function() remove;
  final _subscriptions = <ProviderSubscription<Object?>>[];
  DwoWindowLink? _link;
  void Function()? _releaseSession;
  OpenUiWindowBinding? _binding;
  bool _closed = false, _ready = false, _attached = false;
  Timer? _startup;

  void focus() => _link?.send({'type': 'focus'});

  String? get _save {
    if (entry.isPage) return null;
    if (book.savedFor(entry) != null) return 'saved';
    if (!book.canSave) return null;
    return book.saving(entry) ? 'saving' : 'save';
  }

  WindowMessage _initial() => {
    'type': 'openui',
    'title': _lastTitle = entry.title,
    'source': entry.source,
    'state': _binding!.snapshot(),
    'save': _lastSave = _save,
    if (_generation > 0) 'generation': _generation,
  };

  void _checkOwner() {
    if (_closed) return;
    final next = book[entry.id];
    if (next == null || (next != entry && !next.isPage)) {
      close();
      return;
    }
    final link = _link;
    if (entry != next) {
      _binding?.dispose();
      book.detach(entry);
      entry = next;
      final doc = book.attach(entry);
      if (link != null) {
        _generation++;
        final binding = _binding = OpenUiWindowBinding(doc, link.send);
        if (_visible) doc.show(binding, true);
        link.send({'type': 'replace', 'content': _initial()});
      }
      return;
    }
    if (link == null) return;
    if (_lastTitle != entry.title) {
      link.send({'type': 'title', 'title': _lastTitle = entry.title});
    }
    if (_lastSave != _save) {
      link.send({'type': 'saveState', 'value': _lastSave = _save});
    }
  }

  WindowMessage _style() {
    final style = container.read(_windowStyle);
    return {
      'theme': style.mode.name,
      'language': style.language,
      'fontSize': style.size,
    };
  }

  Future<void> open(
    String owner,
    Future<DwoWindowLink> Function() launch,
  ) async {
    try {
      final live = container.listen(liveUiBookProvider(owner), (_, next) {
        if (next != book) close();
      });
      _subscriptions.add(live);
      if (live.read() != book || book[entry.id] != entry) {
        close();
        return;
      }
      _releaseSession = container
          .read(chatRuntimeProvider.notifier)
          .retainWindowSession(owner);
      book.addListener(_checkOwner);
      _attached = true;
      book.attach(entry);
      final bounds = await container.read(storageProvider).read(key);
      if (_closed) return;
      final link = await launch();
      if (_closed) {
        link.close();
        return;
      }
      _link = link;
      _binding = OpenUiWindowBinding(entry.document!, link.send);
      _startup = Timer(const Duration(seconds: 20), _failed);
      link.messages.listen(
        _receive,
        onDone: () {
          if (_ready) {
            close();
          } else {
            _failed();
          }
        },
        onError: (Object _) => _failed(),
      );
      link.send({..._initial(), 'style': _style(), 'bounds': bounds});
      _subscriptions.add(
        container.listen(_windowStyle, (_, _) {
          if (!_closed) link.send({'type': 'style', 'style': _style()});
        }),
      );
    } catch (_) {
      _failed();
    }
  }

  Future<void> _receive(WindowMessage message) async {
    if (_closed) return;
    try {
      switch (message['type']) {
        case 'ready':
          _ready = true;
          _startup?.cancel();
        case 'bounds':
          final bounds = message['value'];
          if (bounds is List &&
              bounds.length == 4 &&
              bounds.every((v) => v is num && v.isFinite)) {
            await container.read(storageProvider).write(key, bounds);
          }
        case 'visible':
          _visible = message['value'] == true;
          await _binding?.receive(message);
        case 'save':
          if (!entry.isPage) {
            final saved = book.savedFor(entry);
            if (saved == null) {
              await book.savePage(entry);
            } else {
              openSaved(saved);
            }
          }
        default:
          // An old form's in-flight keystroke must not target a replacement.
          if ((message['generation'] ?? 0) != _generation) return;
          await _binding?.receive(message);
      }
    } catch (_) {
      if (!_closed && message['type'] != 'submit') book.notify('生成 UI 操作失败');
    }
  }

  void _failed() {
    if (_closed) return;
    book.notify('独立窗口打开失败');
    close();
  }

  void close() {
    if (_closed) return;
    _closed = true;
    remove();
    _startup?.cancel();
    book.removeListener(_checkOwner);
    _link?.close();
    _binding?.dispose();
    _releaseSession?.call();
    if (_attached) book.detach(entry);
    for (final subscription in _subscriptions) {
      subscription.close();
    }
  }
}
