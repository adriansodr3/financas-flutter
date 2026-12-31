import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';

import '../lib/models/fixed_totals.dart';
import '../lib/models/models.dart';
import '../lib/widgets/widgets.dart';

CreditCard card(int closing, int billing) => CreditCard(
    id: 'c', userId: 'u', name: 'X', billingDay: billing, closingDay: closing,
    archived: false, createdAt: '');

FixedExpense fixed(String cat, double amount, {String type = 'expense'}) => FixedExpense(
    id: cat, userId: 'u', type: type, amount: amount, description: cat,
    validFrom: '2027-01-01', categoryName: cat);

void main() {
  setUpAll(() async => initializeDateFormatting('pt_BR'));

  test('vencimento depois do fechamento no mesmo mês', () {
    final c = card(5, 12);
    expect(c.suggestBillingDate(DateTime(2027, 1, 4)), '2027-01-12');
    expect(c.suggestBillingDate(DateTime(2027, 1, 5)), '2027-02-12');
    expect(c.suggestBillingDate(DateTime(2026, 12, 31)), '2027-01-12');
  });

  test('vencimento antes do fechamento cai no mês seguinte', () {
    final c = card(23, 1);
    expect(c.suggestBillingDate(DateTime(2026, 12, 9)), '2027-01-01');
    expect(c.suggestBillingDate(DateTime(2026, 12, 23)), '2027-02-01');
  });

  test('parcelamento lê o cartão das parcelas e sugere o dia de vencimento', () {
    Installment inst(String start, List txs) => Installment.fromMap({
      'id': 'i', 'user_id': 'u', 'description': 'd', 'total_amount': 20,
      'installment_amount': 10, 'total_parcelas': 2, 'start_date': start,
      'transactions': txs,
    });
    final linked = inst('2027-01-08', [
      {'credit_card_id': null, 'credit_cards': null},
      {'credit_card_id': 'c', 'credit_cards': {'name': 'Inter'}},
    ]);
    expect(linked.creditCardId, 'c');
    expect(linked.creditCardName, 'Inter');
    final today = DateTime(2026, 12, 31, 15);
    expect(linked.startDateForCard(card(5, 12), today), '2027-01-08');

    final loose = inst('2027-01-08', []);
    expect(loose.creditCardId, isNull);
    expect(loose.startDateForCard(card(5, 12), today), '2027-01-12');
    expect(loose.startDateForCard(null, today), '2027-01-08');
    // Já começou, ou o novo dia já passou: não mexe na agenda.
    expect(loose.startDateForCard(card(5, 12), DateTime(2027, 1, 9)), '2027-01-08');
    expect(loose.startDateForCard(card(23, 1), DateTime(2027, 1, 5)), '2027-01-08');
  });

  testWidgets('mostra o cartão em lançamento manual, fixo e parcela', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 580));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    Transaction tx({bool isFixed = false, String? inst}) => Transaction(
        id: 'x', userId: 'u', type: 'expense', amount: 10, description: 'Compra',
        date: '2027-01-13', isPaid: false, isFixed: isFixed, installmentId: inst,
        installmentNumber: inst == null ? null : 1,
        creditCardId: 'c', creditCardName: 'Mercado Pago');
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Column(children: [
      for (final t in [tx(), tx(isFixed: true), tx(inst: 'i')]) TxTile(tx: t, onTap: () {}),
    ]))));
    expect(find.text('💳 Mercado Pago'), findsNWidgets(3));
    expect(tester.takeException(), isNull);
  });

  testWidgets('soma fixos por tipo e categoria', (tester) async {
    final totals = FixedTotals.from([
      fixed('Assinaturas', 71.9), fixed('Assinaturas', 40.9), fixed('Casa', 1000),
      fixed('Salário', 5325.03, type: 'income'),
    ]);
    expect(totals.expenses, 1112.8);
    expect(totals.income, 5325.03);
    expect(totals.expenseCategories.map((c) => c.name), ['Casa', 'Assinaturas']);
    expect(totals.expenseCategories.last.total, 112.8);

    await tester.binding.setSurfaceSize(const Size(320, 580));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: FixedTotalsCard(totals: totals))));
    expect(find.text('Despesas'), findsOneWidget);
    expect(find.text('Receitas'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
