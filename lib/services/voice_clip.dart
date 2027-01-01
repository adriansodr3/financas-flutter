import 'dart:typed_data';

class VoiceClip {
  final Uint8List bytes;
  final String mime;
  final int ms;
  const VoiceClip(this.bytes, this.mime, this.ms);
}

/// Aviso em português que pode ser mostrado como está.
class VoiceException implements Exception {
  final String message;
  const VoiceException(this.message);
  @override
  String toString() => message;
}
