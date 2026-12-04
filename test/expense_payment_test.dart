import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';

import '../lib/models/expense_payment_totals.dart';
import '../lib/models/models.dart';
import '../lib/screens/tx_action_sheet.dart';
import '../lib/widgets/widgets.dart';

Transaction tx(String id, double amount, {bool? paid, String type = 'expense'}) =>
    Transaction(id: id, userId: 'teste', type: type, amount: amount,
        description: id, date: '2026-12-01', isPaid: paid);

void main() {
  setUpAll(() async => initializeDateFormatting('pt_BR'));
  test('sums only expenses in cents and separates unknown from pending', () {
    final totals = ExpensePaymentTotals.fromTransactions([
      tx('luz', 10.1, paid: true),
      tx('água', 0.2, paid: true),
      tx('aluguel', 20, paid: false),
      tx('antiga', 50),
      tx('salário', 900, type: 'income'),
    ]);
    expect(totals.paid, 10.3);
    expect(totals.pending, 20);
    expect(totals.unclassified, 50);
    expect(totals.unclassifiedCount, 1);
  });

  test('maps all three database statuses and hides status on income', () {
    final map = <String, dynamic>{
      'id': 'x', 'user_id': 'teste', 'type': 'expense',
      'amount': 10, 'date': '2026-12-01',
    };
    expect(Transaction.fromMap(map).paymentLabel, 'Sem status');
    expect(Transaction.fromMap({...map, 'is_paid': false}).paymentLabel, 'A pagar');
    expect(Transaction.fromMap({...map, 'is_paid': true}).paymentLabel, 'Pago');
    expect(Transaction.fromMap({...map, 'type': 'income'}).paymentLabel, isNull);
  });

  testWidgets('shows totals and legacy amount on a narrow screen', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 580));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: ExpensePaymentSummary(
      totals: ExpensePaymentTotals.fromTransactions([
        tx('paga', 12.5, paid: true), tx('pendente', 20, paid: false), tx('antiga', 30),
      ]),
    ))));
    expect(find.text('PAGO NO MÊS'), findsOneWidget);
    expect(find.text('A PAGAR NO MÊS'), findsOneWidget);
    expect(find.textContaining('30,00 em despesas antigas'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  Future<void> open(WidgetTester tester, Transaction transaction,
      Future<void> Function(String, bool) save, List<bool?> results) async {
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Builder(builder: (context) =>
      TextButton(onPressed: () async {
        results.add(await showModalBottomSheet<bool>(
          context: context, isScrollControlled: true,
          builder: (_) => TxActionSheet(
            tx: transaction, year: 2026, month: 12, savePayment: save,
          ),
        ));
      }, child: const Text('Abrir')),
    ))));
    await tester.tap(find.text('Abrir'));
    await tester.pumpAndSettle();
  }

  testWidgets('marks a pending expense paid and asks the screen to reload', (tester) async {
    final results = <bool?>[], changes = <String>[];
    await open(tester, tx('luz', 25, paid: false),
        (id, paid) async { changes.add('$id:$paid'); }, results);
    await tester.tap(find.text('Marcar como pago'));
    await tester.pumpAndSettle();
    expect(changes, ['luz:true']);
    expect(results, [true]);
  });

  testWidgets('reopens a paid expense', (tester) async {
    final results = <bool?>[], changes = <bool>[];
    await open(tester, tx('luz', 25, paid: true),
        (_, paid) async { changes.add(paid); }, results);
    await tester.tap(find.text('Marcar como a pagar'));
    await tester.pumpAndSettle();
    expect(changes, [false]);
    expect(results, [true]);
  });

  testWidgets('legacy expense allows either classification; save failure stays open', (tester) async {
    final results = <bool?>[];
    await open(tester, tx('luz', 25), (_, __) async { throw StateError('offline'); }, results);
    expect(find.text('Marcar como pago'), findsOneWidget);
    await tester.tap(find.text('Marcar como a pagar'));
    await tester.pumpAndSettle();
    expect(find.text('Não foi possível salvar. Tente novamente.'), findsOneWidget);
    expect(results, isEmpty);
  });

  testWidgets('income has no payment action', (tester) async {
    await open(tester, tx('salário', 25, type: 'income'), (_, __) async {}, []);
    expect(find.text('Marcar como pago'), findsNothing);
    expect(find.text('Marcar como a pagar'), findsNothing);
  });
}
