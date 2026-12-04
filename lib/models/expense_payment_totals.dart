import 'models.dart';

class ExpensePaymentTotals {
  final double paid;
  final double pending;
  final double unclassified;
  final int unclassifiedCount;

  const ExpensePaymentTotals({
    required this.paid,
    required this.pending,
    required this.unclassified,
    required this.unclassifiedCount,
  });

  factory ExpensePaymentTotals.fromTransactions(Iterable<Transaction> transactions) {
    var paid = 0, pending = 0, unclassified = 0, unclassifiedCount = 0;
    for (final tx in transactions.where((tx) => tx.isExpense)) {
      final cents = (tx.amount * 100).round();
      if (tx.isPaid == true) {
        paid += cents;
      } else if (tx.isPaid == false) {
        pending += cents;
      } else {
        unclassified += cents;
        unclassifiedCount++;
      }
    }
    return ExpensePaymentTotals(
      paid: paid / 100,
      pending: pending / 100,
      unclassified: unclassified / 100,
      unclassifiedCount: unclassifiedCount,
    );
  }
}
