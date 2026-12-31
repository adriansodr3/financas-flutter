// ignore_for_file: avoid_web_libraries_in_flutter
import 'dart:async';
import 'dart:js' as js;

/// Gerencia Web Push Notifications para a PWA.
class PushService {
  static const _vapidPublicKey =
      String.fromEnvironment('VAPID_PUBLIC_KEY', defaultValue: '');

  /// Retorna a inscrição deste navegador, sem pedir permissão.
  static Future<String?> currentEndpoint() =>
      _readEndpoint('getPushSubscriptionEndpoint');

  /// Inscreve este aparelho. Sem permissão definida, o pedido do sistema abre
  /// no primeiro toque no app (exigência do iOS); por isso não há tempo limite.
  /// Retorna endpoint, p256dh e auth, ou null se não houver suporte ou permissão.
  static Future<Map<String, String>?> autoSubscribe() {
    final completer = Completer<Map<String, String>?>();
    void finish(Map<String, String>? value) {
      if (!completer.isCompleted) completer.complete(value);
    }

    if (_vapidPublicKey.isEmpty) return Future.value(null);
    try {
      js.context.callMethod('autoSubscribeToPush', [
        _vapidPublicKey,
        js.allowInterop((result) {
          try {
            final r = result as js.JsObject;
            finish({
              'endpoint': r['endpoint'] as String,
              'p256dh': r['p256dh'] as String,
              'auth': r['auth'] as String,
            });
          } catch (_) {
            finish(null);
          }
        }),
        js.allowInterop((Object? _) => finish(null)),
      ]);
    } catch (_) {
      finish(null);
    }
    return completer.future;
  }

  /// Cancela a inscrição do dispositivo. Retorna o endpoint removido ou null.
  static Future<String?> unsubscribe() => _readEndpoint('unsubscribeFromPush');

  static Future<String?> _readEndpoint(String method) async {
    final completer = Completer<String?>();
    try {
      js.context.callMethod(method, [
        js.allowInterop((Object? value) {
          if (!completer.isCompleted) {
            completer
                .complete(value is String && value.isNotEmpty ? value : null);
          }
        }),
      ]);
    } catch (_) {
      return null;
    }
    return completer.future.timeout(
      const Duration(seconds: 10),
      onTimeout: () => null,
    );
  }
}
