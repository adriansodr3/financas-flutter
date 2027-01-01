import 'dart:typed_data';
import 'voice_clip.dart';

/// Áudio só na versão aberta pelo navegador.
class Voice {
  static const canPlay = false;
  static bool get canRecord => false;
  static Future<void> start(void Function() onEnded) async =>
      throw const VoiceException('Este aparelho não grava áudio pelo app.');
  static Future<VoiceClip> stop() async => throw const VoiceException('Nenhuma gravação em andamento.');
  static void cancel() {}
  static void prime() {}
  static void play(Uint8List bytes, String mime, int fromMs, void Function(String state, int ms) on) => on('error', 0);
  static void pause() {}
}
