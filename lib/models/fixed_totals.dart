import 'models.dart';

class FixedCategoryTotal {
  final String name;
  final double total;
  const FixedCategoryTotal(this.name, this.total);
}

/// Totais mensais dos fixos, separados por tipo e somados em centavos.
class FixedTotals {
  final double expenses;
  final double income;
  final List<FixedCategoryTotal> expenseCategories;
  final List<FixedCategoryTotal> incomeCategories;

  const FixedTotals({
    required this.expenses,
    required this.income,
    required this.expenseCategories,
    required this.incomeCategories,
  });

  factory FixedTotals.from(Iterable<FixedExpense> items) {
    final expense = <String, int>{}, income = <String, int>{};
    for (final f in items) {
      final group = f.type == 'income' ? income : expense;
      final name = f.categoryName ?? 'Sem categoria';
      group[name] = (group[name] ?? 0) + (f.amount * 100).round();
    }
    double sum(Map<String, int> g) => g.values.fold<int>(0, (a, b) => a + b) / 100;
    List<FixedCategoryTotal> sorted(Map<String, int> g) =>
        g.entries.map((e) => FixedCategoryTotal(e.key, e.value / 100)).toList()
          ..sort((a, b) => b.total.compareTo(a.total));
    return FixedTotals(
      expenses: sum(expense),
      income: sum(income),
      expenseCategories: sorted(expense),
      incomeCategories: sorted(income),
    );
  }
}
