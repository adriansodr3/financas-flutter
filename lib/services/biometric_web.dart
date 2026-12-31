// ignore_for_file: avoid_web_libraries_in_flutter
import 'dart:async';
import 'dart:convert';
import 'dart:js' as js;
import 'biometric_error.dart';

/// Face ID ou digital pelo navegador (WebAuthn). O rosto e a digital nunca saem
/// do aparelho: ele só libera um segredo depois de reconhecer a pessoa.
/// As funções JS ficam em .github/web/biometric.js.
class Biometric {
  static Future<bool> available() async {
    final done = Completer<bool>();
    try {
      js.context.callMethod('bioAvailable', [
        js.allowInterop((Object? ok) { if (!done.isCompleted) done.complete(ok == true); }),
      ]);
    } catch (_) {
      return false;
    }
    return done.future.timeout(const Duration(seconds: 5), onTimeout: () => false);
  }

  /// Sem esperas antes da chamada: o iOS exige que ela parta de um toque.
  static Future<({String id, List<int>? secret})> create(String name, List<int> salt) =>
      _call('bioCreate', [name, base64Encode(salt)])
          .then((r) => (id: r.$1, secret: r.$2.isEmpty ? null : base64Decode(r.$2)));

  static Future<List<int>> unlock(String id, List<int> salt) =>
      _call('bioUnlock', [id, base64Encode(salt)]).then((r) => base64Decode(r.$2));

  static Future<(String, String)> _call(String method, List<Object> args) {
    final done = Completer<(String, String)>();
    try {
      js.context.callMethod(method, [
        ...args,
        js.allowInterop((Object? id, Object? secret) {
          if (!done.isCompleted) done.complete((id as String, secret as String));
        }),
        js.allowInterop((Object? error) {
          if (!done.isCompleted) done.completeError(_error('$error'));
        }),
      ]);
    } catch (_) {
      if (!done.isCompleted) done.completeError(_error('unsupported'));
    }
    return done.future;
  }

  static BiometricException _error(String name) => switch (name) {
        'unsupported' || 'NotSupportedError' => const BiometricException(
            'Este aparelho ou navegador ainda não permite proteger as conversas com '
            'Face ID ou biometria. A senha continua valendo.', unsupported: true),
        'NotAllowedError' || 'AbortError' =>
          const BiometricException('O reconhecimento foi cancelado ou não funcionou.'),
        _ => const BiometricException('Não foi possível usar o Face ID ou a biometria agora.'),
      };
}
