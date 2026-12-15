import 'package:flutter/services.dart';

class Media3PlaybackBridge {
  static const _methods = MethodChannel('com.tamga.play/media3_playback');

  Future<Duration?> seekableDuration(int playerId) async {
    final value = await _methods.invokeMethod<Object?>(
      'getSeekableDuration',
      {'playerId': playerId},
    );
    if (value == null) return null;
    if (value is! int || value <= 0) {
      throw const FormatException('Invalid Media3 seekable duration');
    }
    return Duration(milliseconds: value);
  }
}
