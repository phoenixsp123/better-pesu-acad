import 'dart:io';

import 'package:flutter/services.dart';

class SpeechService {
  static const MethodChannel _channel = MethodChannel('com.betterpesu/speech');

  bool _isListening = false;
  bool get isListening => _isListening;

  void Function(String text)? _onPartial;

  SpeechService() {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'onResult' && call.arguments is Map) {
        final args = call.arguments as Map;
        final txt = (args['text'] ?? '').toString();
        if (txt.isNotEmpty) {
          _onPartial?.call(txt);
        }
      }
    });
  }

  /// Toggles voice dictation cleanly:
  /// - Android opens the system SpeechRecognizer activity and returns the final transcript.
  /// - iOS starts SFSpeechRecognizer streaming (triggering [onPartial] live), and on the
  ///   second tap stops listening and returns the final transcript.
  Future<String?> toggleDictation({
    required void Function(String partial) onPartial,
    required void Function(bool listening) onStateChanged,
  }) async {
    if (Platform.isAndroid) {
      if (_isListening) return null;
      _isListening = true;
      onStateChanged(true);
      try {
        final text = await _channel.invokeMethod<String>('listenOnce');
        return (text ?? '').trim();
      } on PlatformException catch (e) {
        throw StateError(e.message ?? 'Speech recognition unavailable.');
      } finally {
        _isListening = false;
        onStateChanged(false);
      }
    }

    if (Platform.isIOS) {
      if (_isListening) {
        try {
          final text = await _channel.invokeMethod<String>('stopListening');
          return (text ?? '').trim();
        } finally {
          _onPartial = null;
          _isListening = false;
          onStateChanged(false);
        }
      } else {
        _onPartial = onPartial;
        try {
          final started = await _channel.invokeMethod<bool>('startListening');
          if (started == true) {
            _isListening = true;
            onStateChanged(true);
          }
          return null;
        } on PlatformException catch (e) {
          _onPartial = null;
          _isListening = false;
          onStateChanged(false);
          throw StateError(e.message ?? 'Speech permission denied.');
        }
      }
    }

    throw StateError('Voice input is only supported on iOS and Android devices.');
  }

  Future<void> cancel() async {
    _onPartial = null;
    if (_isListening) {
      _isListening = false;
      try {
        await _channel.invokeMethod('cancelListening');
      } catch (_) {}
    }
  }
}
