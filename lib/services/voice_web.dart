// ignore_for_file: avoid_web_libraries_in_flutter
import 'dart:async';
import 'dart:js' as js;
import 'dart:typed_data';
import 'voice_clip.dart';

/// As funções JS ficam em .github/web/voice.js.
class Voice {
  static const canPlay = true;

  static bool get canRecord {
    try {
      return js.context.callMethod('voiceCanRecord') == true;
    } catch (_) {
      return false;
    }
  }

  static Future<void> start(void Function() onEnded) {
    final done = Completer<void>();
    js.context.callMethod('voiceStart', [
      js.allowInterop(() { if (!done.isCompleted) done.complete(); }),
      js.allowInterop((Object? error) {
        if (!done.isCompleted) done.completeError(VoiceException(switch ('$error') {
          'NotAllowedError' || 'SecurityError' =>
            'O app está sem acesso ao microfone. Libere nos ajustes do celular e tente de novo.',
          'NotFoundError' => 'Nenhum microfone encontrado.',
          _ => 'Não foi possível gravar agora. Tente de novo.',
        }));
      }),
      js.allowInterop(onEnded),
    ]);
    return done.future;
  }

  static Future<VoiceClip> stop() {
    final done = Completer<VoiceClip>();
    js.context.callMethod('voiceStop', [
      js.allowInterop((Object? bytes, Object? mime, Object? ms) {
        if (!done.isCompleted) done.complete(VoiceClip(bytes as Uint8List, '$mime', (ms as num).toInt()));
      }),
      js.allowInterop((Object? _) {
        if (!done.isCompleted) done.completeError(const VoiceException('Não foi possível concluir a gravação.'));
      }),
    ]);
    return done.future;
  }

  static void cancel() => js.context.callMethod('voiceCancel');

  /// Chamar no próprio toque, antes de baixar o áudio.
  static void prime() => js.context.callMethod('voicePrime');

  static void play(Uint8List bytes, String mime, int fromMs, void Function(String state, int ms) on) =>
      js.context.callMethod('voicePlay', [bytes, mime, fromMs,
        js.allowInterop((Object? state, Object? ms) => on('$state', (ms as num).toInt()))]);

  static void pause() => js.context.callMethod('voicePause');
}
