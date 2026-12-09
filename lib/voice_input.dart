import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:speech_to_text/speech_recognition_error.dart';
import 'package:speech_to_text/speech_to_text.dart';

import 'engine/voice.dart';

/// Keeps the speech recognizer running while voice mode is on, starting a new
/// listen session whenever the platform ends one (after a pause, a timeout or
/// a recognition error), and reports the words heard in the current session.
class VoiceInput {
  final SpeechToText _stt = SpeechToText();
  bool _initialized = false;
  Timer? _restart;
  int _session = 0;
  int _hardErrors = 0;

  /// Whether the user has voice mode turned on.
  bool enabled = false;

  /// Called with everything heard so far in a session; [session] increases
  /// each time a new one starts.
  final void Function(int session, String words) onWords;

  /// Called when listening starts or stops, to refresh the UI.
  final VoidCallback onChange;

  /// Called if voice mode had to be turned off, with a reason to show.
  final void Function(String message) onGiveUp;

  VoiceInput({required this.onWords, required this.onChange, required this.onGiveUp});

  static bool get supported =>
      kIsWeb ||
      const [TargetPlatform.android, TargetPlatform.iOS, TargetPlatform.macOS].contains(defaultTargetPlatform);

  bool get listening => _stt.isListening;

  /// Turns voice mode on, asking for permission the first time. Returns false
  /// if speech recognition isn't available.
  Future<bool> enable() async {
    if (!_initialized) {
      try {
        _initialized = await _stt.initialize(onStatus: _onStatus, onError: _onError);
      } catch (_) {
        _initialized = false;
      }
    }
    if (!_initialized) return false;
    enabled = true;
    _hardErrors = 0;
    _start();
    return true;
  }

  void disable() {
    enabled = false;
    _restart?.cancel();
    if (_initialized) _stt.cancel();
    onChange();
  }

  void dispose() {
    _restart?.cancel();
    enabled = false;
    if (_initialized) _stt.cancel();
  }

  void _start() {
    if (!enabled || _stt.isListening) return;
    final session = ++_session;
    _stt.listen(
      onResult: (r) {
        if (session != _session) return;
        _hardErrors = 0;
        onWords(session, r.recognizedWords);
      },
      listenOptions: SpeechListenOptions(
        partialResults: true,
        cancelOnError: false,
        listenMode: ListenMode.dictation,
        pauseFor: const Duration(seconds: 5),
        listenFor: const Duration(minutes: 1),
        contextualPhrases: voicePhrases,
      ),
    );
    onChange();
  }

  void _scheduleRestart(Duration delay) {
    _restart?.cancel();
    if (!enabled) return;
    _restart = Timer(delay, _start);
  }

  void _onStatus(String status) {
    onChange();
    if (status == SpeechToText.doneStatus || status == SpeechToText.notListeningStatus) {
      _scheduleRestart(Duration(milliseconds: _hardErrors > 0 ? 2000 : 300));
    }
  }

  void _onError(SpeechRecognitionError error) {
    final msg = error.errorMsg;
    // Silence and unrecognized speech are routine; anything else repeating
    // (no permission, no recognizer, no network) means give up.
    const routine = ['error_no_match', 'error_speech_timeout', 'no-speech', 'aborted', 'error_busy'];
    if (routine.contains(msg)) {
      _scheduleRestart(const Duration(milliseconds: 300));
      return;
    }
    final denied = msg.contains('permission') || msg == 'not-allowed';
    if (denied || ++_hardErrors >= 3) {
      disable();
      onGiveUp(denied ? 'Microphone permission is needed for voice mode' : 'Speech recognition stopped working');
      return;
    }
    _scheduleRestart(const Duration(seconds: 2));
  }
}
