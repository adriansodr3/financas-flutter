import 'package:flutter_test/flutter_test.dart';

import '../lib/models/models.dart';
import '../lib/screens/dashboard_screen.dart';
import '../lib/services/db.dart';

Transaction transaction(
  String id,
  String type,
  double amount,
  String date, {
  bool isFixed = false,
  String? categoryId,
  String? categoryName,
}) => Transaction(
  id: id,
  userId: 'synthetic',
  type: type,
  amount: amount,
  date: date,
  isFixed: isFixed,
  categoryId: categoryId,
  categoryName: categoryName,
);

void main() {
  test('includes a signed prior-month balance', () {
    final totals = DashboardMonthTotals.fromTransactions(
      [transaction('salary', 'income', 50, '2026-12-02')],
      previousBalance: -100,
      now: DateTime(2026, 12, 4),
    );
    expect(totals.balance, -50);
  });

  test('counts fixed expenses for the visible month and separates future dates', () {
    final totals = DashboardMonthTotals.fromTransactions([
      transaction('spent', 'expense', 100, '2026-12-02'),
      transaction('today', 'expense', 15, '2026-12-04'),
      transaction('fixed', 'expense', 40, '2026-12-08', isFixed: true),
      transaction('installment', 'expense', 75, '2026-12-12'),
      transaction('salary', 'income', 25, '2026-12-12', isFixed: true),
    ], previousBalance: 0, now: DateTime(2026, 12, 4, 21));
    expect(totals.expense, 230);
    expect(totals.fixedExpense, 40);
    expect(totals.futureExpense, 115);
  });

  test('preserves category identity when names match display fallback', () {
    final summary = DB.summarizeTransactionsByCategory([
      transaction('uncategorized', 'expense', 10, '2026-12-02'),
      transaction('categorized', 'expense', 20, '2026-12-03',
        categoryId: 'custom', categoryName: 'Sem categoria'),
    ]);
    expect(summary.map((entry) => entry['category_id']), ['custom', null]);
    expect(summary.map((entry) => entry['total']), [20.0, 10.0]);
  });
}
