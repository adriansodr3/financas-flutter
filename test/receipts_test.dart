import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';

import '../lib/models/models.dart';
import '../lib/screens/tx_action_sheet.dart';
import '../lib/services/receipt_picker.dart';
import '../lib/widgets/widgets.dart';

final jpg = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0]);
final png = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
final pdf = Uint8List.fromList('%PDF-1.7'.codeUnits);

Matcher refused(String text) => throwsA(
    isA<ReceiptException>().having((e) => e.message, 'message', contains(text)));

void main() {
  setUpAll(() async => initializeDateFormatting('pt_BR'));

  test('aceita só extensão permitida que combine com o conteúdo', () {
    expect(checkReceipt('pix.PDF', pdf).name, 'pix.PDF');
    expect(checkReceipt('foto.jpeg', jpg).name, 'foto.jpeg');
    expect(() => checkReceipt('virus.exe', pdf), refused('Formato'));
    expect(() => checkReceipt('nota.pdf.exe', pdf), refused('Formato'));
    expect(() => checkReceipt('nota', pdf), refused('Formato'));
    expect(() => checkReceipt('nota.pdf', Uint8List.fromList('MZ'.codeUnits)), refused('não corresponde'));
    expect(() => checkReceipt('nota.png', jpg), refused('não corresponde'));
    final big = Uint8List(maxReceiptBytes + 1)..setAll(0, pdf);
    expect(() => checkReceipt('a.pdf', big), refused('5 MB'));
  });

  test('corrige o nome de foto regravada, mas não disfarça PDF', () {
    expect(checkReceipt('IMG_1.HEIC', png, reencoded: true).name, 'IMG_1.png');
    expect(checkReceipt('scaled_a.b.jpg', jpg, reencoded: true).name, 'a.b.jpg');
    expect(() => checkReceipt('IMG_1.HEIC', pdf, reencoded: true), refused('Formato'));
  });

  Transaction tx(String type, {int receipts = 0}) => Transaction.fromMap({
        'id': 't', 'user_id': 'u', 'type': type, 'amount': 10, 'date': '2026-12-31',
        'description': 'Luz', 'receipts': List.filled(receipts, {'id': 'r'}),
      });

  testWidgets('lista mostra o clipe só quando há comprovante', (tester) async {
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Column(children: [
      TxTile(tx: tx('expense', receipts: 2), onTap: () {}),
      TxTile(tx: tx('expense'), onTap: () {}),
    ]))));
    expect(find.textContaining('📎'), findsOneWidget);
  });

  testWidgets('despesa oferece comprovante em tela estreita; receita não', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    for (final type in ['expense', 'income']) {
      await tester.pumpWidget(MaterialApp(home: Scaffold(
          body: TxActionSheet(key: ValueKey(type), tx: tx(type), year: 2026, month: 12))));
      await tester.pump();
      final expected = type == 'expense' ? findsOneWidget : findsNothing;
      expect(find.text('COMPROVANTES'), expected);
      expect(find.text('Câmera'), expected);
      expect(find.text('PDF'), expected);
      expect(tester.takeException(), isNull);
    }
  });
}
