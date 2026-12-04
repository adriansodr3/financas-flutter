/// Web Push is unavailable outside the browser.
class PushService {
  static String get permissionState => 'unsupported';

  static Future<String?> currentEndpoint() async => null;

  static Future<Map<String, String>?> subscribe() async => null;

  static Future<String?> unsubscribe() async => null;
}
