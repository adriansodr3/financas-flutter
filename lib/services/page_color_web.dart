// ignore_for_file: avoid_web_libraries_in_flutter
import 'dart:js' as js;

String _hex(int color) =>
    '#${(color & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';

/// Pinta a página atrás do app, que o iOS usa no topo da tela, e guarda as
/// cores para a próxima abertura. As funções ficam em .github/web/head.html.
void setPageColors({required int bg, required int accent, required int text}) {
  try {
    js.context.callMethod('setAppColors', [
      js.JsObject.jsify({'bg': _hex(bg), 'accent': _hex(accent), 'text': _hex(text)}),
    ]);
  } catch (_) {}
}

/// Encerra a animação de abertura; chamadas repetidas não fazem nada.
void hideSplash() {
  try {
    js.context.callMethod('hideSplash');
  } catch (_) {}
}
