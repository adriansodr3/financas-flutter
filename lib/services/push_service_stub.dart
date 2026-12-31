/// Web Push is unavailable outside the browser.
class PushService {
  static Future<String?> currentEndpoint() async => null;

  static Future<Map<String, String>?> autoSubscribe() async => null;

  static Future<String?> unsubscribe() async => null;
}
