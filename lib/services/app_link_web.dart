// ignore_for_file: avoid_web_libraries_in_flutter
import 'dart:js' as js;

/// Aba pedida pelo toque em uma notificação; vale uma vez.
/// As funções JS ficam em .github/web/app_link.js.
String? takePendingTab() {
  final tab = js.context['pendingTab'];
  js.context['pendingTab'] = null;
  return tab is String ? tab : null;
}

void onOpenTab(void Function()? listener) =>
    js.context['onOpenTab'] = listener == null ? null : js.allowInterop(listener);

void closeNotifications(String tag) {
  try {
    js.context.callMethod('closeNotifications', [tag]);
  } catch (_) {}
}
