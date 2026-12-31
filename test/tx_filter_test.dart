import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';

import '../lib/models/models.dart';
import '../lib/models/tx_filter.dart';
import '../lib/widgets/tx_search.dart';
import '../lib/widgets/widgets.dart';

Transaction tx(String id, double amount, {String type = 'expense', String? cat, String? card,
        bool? paid = false, bool isFixed = false, String? inst, int receipts = 0, String date = '2027-01-13'}) =>
    Transaction(id: id, userId: 'u', type: type, amount: amount, description: id, date: date,
        isPaid: type == 'expense' ? paid : null, isFixed: isFixed, installmentId: inst,
        categoryName: cat, creditCardId: card, creditCardName: card, receiptCount: receipts);

final all = [
  tx('Café da manhã', 70, cat: 'Alimentação', paid: true, receipts: 1),
  tx('Netflix', 71.90, cat: 'Assinaturas', card: 'Mercado Pago', isFixed: true),
  tx('Parcela Ifood (1/2)', 171.72, cat: 'Alimentacao', card: 'Mercado Pago', inst: 'i'),
  tx('Pix no Crédito', 48, card: 'NuBank', date: '2027-01-11'),
  tx('Salário', 5325.03, type: 'income', cat: 'Salario', date: '2027-01-01'),
];

List<String> search(String q) => TxFilter(query: q).apply(all).map((t) => t.id).toList();

void main() {
  setUpAll(() async => initializeDateFormatting('pt_BR'));

  test('texto: descrição, categoria e cartão, sem acento nem ordem', () {
    expect(search(''), hasLength(5));
    expect(search('   '), hasLength(5));
    expect(search('CAFE'), ['Café da manhã']);
    expect(search('alimentaçao'), ['Café da manhã', 'Parcela Ifood (1/2)']);
    expect(search('nubank'), ['Pix no Crédito']);
    expect(search('ifood mercado'), ['Parcela Ifood (1/2)']);
    expect(search('netflix nubank'), isEmpty);
    expect(search('sem categoria'), ['Pix no Crédito']);
  });

  test('tipo de lançamento', () {
    expect(search('receita'), ['Salário']);
    expect(search('fixo'), ['Netflix']);
    expect(search('parcela'), ['Parcela Ifood (1/2)']);
  });

  test('valor em qualquer formato', () {
    expect(search('5325'), ['Salário']);
    expect(search('5.325,03'), ['Salário']);
    expect(search('5325.03'), ['Salário']);
    expect(search(r'R$ 71,9'), ['Netflix']);
    expect(search(r'r$48'), ['Pix no Crédito']);
    expect(search('72'), isEmpty); // não casa com o meio de 171,72
  });

  test('data só com barra', () {
    expect(search('11/'), ['Pix no Crédito']);
    expect(search('11/1'), ['Pix no Crédito']);
    expect(search('1/01/2027'), ['Salário']);
    expect(search('13/02'), isEmpty);
    expect(search('13/01/27'), hasLength(3));
    expect(search('/'), ['Parcela Ifood (1/2)']);
    expect(search('99/99/99//'), isEmpty);
  });

  test('filtros: soma no grupo, combina entre grupos e com o texto', () {
    List<String> ids(TxFilter f) => f.apply(all).map((t) => t.id).toList();
    const none = TxFilter();
    expect(ids(none.toggleTag(TxTag.paid)), ['Café da manhã']); // não traz Mercado Pago
    expect(ids(none.toggleTag(TxTag.unpaid)), isNot(contains('Salário')));
    final both = none.toggleTag(TxTag.fixed).toggleTag(TxTag.installment);
    expect(ids(both), ['Netflix', 'Parcela Ifood (1/2)']);
    expect(ids(both.withQuery('171')), ['Parcela Ifood (1/2)']);
    expect(ids(none.toggleCard('NuBank').toggleCard('Mercado Pago')), hasLength(3));
    expect(none.toggleTag(TxTag.paid).toggleTag(TxTag.paid).isActive, isFalse);
  });

  testWidgets('digitar, filtrar e limpar em tela estreita', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    var filter = const TxFilter();
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: StatefulBuilder(builder: (_, setState) {
      final found = filter.apply(all);
      void change(TxFilter f) => setState(() => filter = f);
      return ListView(children: [
        TxSearchBar(filter: filter, all: all, found: found, onChanged: change),
        if (found.isEmpty) TxSearchEmpty(onClear: () => change(const TxFilter())),
        for (final t in found) TxTile(tx: t, onTap: () {}),
      ]);
    }))));
    await tester.enterText(find.byType(TextField), 'mercado');
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(TxTile), findsNWidgets(2));
    expect(find.textContaining('2 de 5 lançamentos'), findsOneWidget);

    await tester.tap(find.byTooltip('Mostrar filtros'));
    await tester.pump();
    await tester.tap(find.text('Pagos'));
    await tester.pump();
    expect(find.byType(TxTile), findsNothing);

    await tester.tap(find.text('Limpar busca'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, '');
    expect(find.textContaining('de 5 lançamentos'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
