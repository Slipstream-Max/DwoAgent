import 'dart:async';

import 'package:dwo_speech/dwo_speech.dart';
import 'package:flutter/foundation.dart';

class FakeSpeech extends LocalSpeech {
  FakeSpeech({this.installed = true});
  bool installed;
  int checks = 0;
  int downloads = 0;
  FakeTake? take;
  @override
  ModelPhase get phase => installed ? ModelPhase.ready : ModelPhase.missing;
  @override
  Future<void> check() async {
    checks++;
  }

  @override
  Future<void> download() async {
    downloads++;
    installed = true;
    notifyListeners();
  }

  @override
  Future<void> remove() async {
    installed = false;
    notifyListeners();
  }

  @override
  FakeTake start() => take = FakeTake();
}

class FakeTake extends ChangeNotifier implements Dictation {
  final _text = Completer<String>();
  String transcript = 'GitHub Actions';
  @override
  DictationPhase phase = DictationPhase.listening;
  @override
  bool cancelled = false;
  @override
  bool hasSpeech = true;
  @override
  SpeechError? error;
  @override
  Duration get elapsed => const Duration(seconds: 8);
  @override
  List<double> get levels => [.1, .7, .9, .4, .8, .2];
  @override
  Future<String> get result => _text.future;
  @override
  void finish() {
    if (_text.isCompleted) return;
    phase = DictationPhase.finishing;
    _text.complete(transcript);
  }

  @override
  void cancel() {
    cancelled = true;
    finish();
  }
}
