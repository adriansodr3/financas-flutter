// ignore_for_file: avoid_web_libraries_in_flutter
import 'dart:js' as js;

/// Pinta a página atrás do app, que o iOS usa no topo da tela, e guarda a cor
/// para a próxima abertura. A função fica no index.html (ver build.yml).
void setPageColor(int rgb) {
  final hex = '#${(rgb & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';
  try {
    js.context.callMethod('setAppBackground', [hex]);
  } catch (_) {}
}
