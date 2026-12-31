import 'package:flutter/material.dart';
import '../theme.dart';
import '../models/models.dart';
import '../models/expense_payment_totals.dart';
import '../models/fixed_totals.dart';

// ── Summary Card ──────────────────────────────────────────

class SummaryCard extends StatelessWidget {
  final String label;
  final double value;
  final Color color;
  const SummaryCard({
    super.key,
    required this.label,
    required this.value,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 80,
      child: Card(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(label,
                  style: TextStyle(fontSize: 9, color: kMuted, letterSpacing: 0.6),
                  maxLines: 1, overflow: TextOverflow.ellipsis),
              const SizedBox(height: 4),
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(
                  fmtCurrency(value),
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: color),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class ExpensePaymentSummary extends StatelessWidget {
  final ExpensePaymentTotals totals;
  const ExpensePaymentSummary({super.key, required this.totals});

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Row(children: [
        Expanded(child: SummaryCard(label: 'PAGO NO MÊS', value: totals.paid, color: kGreen)),
        const SizedBox(width: 8),
        Expanded(child: SummaryCard(label: 'A PAGAR NO MÊS', value: totals.pending, color: kOrange)),
      ]),
      if (totals.unclassifiedCount > 0)
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 4, 4, 0),
          child: Text(
            '${fmtCurrency(totals.unclassified)} em despesas antigas sem status. Toque em uma para classificar.',
            style: TextStyle(fontSize: 12, color: kMuted),
          ),
        ),
    ],
  );
}

// ── Totais dos fixos ──────────────────────────────────────

class FixedTotalsCard extends StatelessWidget {
  final FixedTotals totals;
  const FixedTotalsCard({super.key, required this.totals});

  Widget _row(String label, double value, TextStyle style, {Color? valueColor}) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 3),
    child: Row(children: [
      Expanded(child: Text(label, style: style, maxLines: 1, overflow: TextOverflow.ellipsis)),
      const SizedBox(width: 12),
      Text(fmtCurrency(value), style: style.copyWith(color: valueColor)),
    ]),
  );

  List<Widget> _group(String label, double total, List<FixedCategoryTotal> cats, Color color) => [
    _row(label, total,
        TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: kText), valueColor: color),
    for (final c in cats)
      Padding(
        padding: const EdgeInsets.only(left: 10),
        child: _row(c.name, c.total, TextStyle(fontSize: 12, color: kTextDim)),
      ),
  ];

  @override
  Widget build(BuildContext context) => Card(
    margin: const EdgeInsets.only(top: 3, bottom: 10),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('TOTAL DE FIXOS POR MÊS',
            style: TextStyle(fontSize: 10, color: kMuted, letterSpacing: 0.6)),
        const SizedBox(height: 6),
        if (totals.expenseCategories.isNotEmpty)
          ..._group('Despesas', totals.expenses, totals.expenseCategories, kRed),
        if (totals.expenseCategories.isNotEmpty && totals.incomeCategories.isNotEmpty)
          Divider(height: 16, color: kBorder),
        if (totals.incomeCategories.isNotEmpty)
          ..._group('Receitas', totals.income, totals.incomeCategories, kGreen),
      ]),
    ),
  );
}

// ── Transaction Tile ──────────────────────────────────────

class TxTile extends StatelessWidget {
  final Transaction tx;
  final VoidCallback onTap;
  const TxTile({super.key, required this.tx, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final isInc = tx.type == 'income';
    final color = isInc ? kGreen : kRed;
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 3),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Row(
            children: [
              Container(
                width: 3, height: 40,
                decoration: BoxDecoration(
                  color: color,
                  borderRadius: BorderRadius.circular(2)),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${tx.description ?? "—"}${tx.badge}',
                      style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w500,
                          ),
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${fmtDate(tx.date)}  •  ${tx.categoryName ?? "—"}'
                      '${tx.receiptCount > 0 ? "  •  📎" : ""}',
                      style: TextStyle(fontSize: 11, color: kMuted),
                    ),
                    if (tx.cardLabel != null) ...[
                      const SizedBox(height: 2),
                      Text(tx.cardLabel!,
                        maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 11, color: kTextDim)),
                    ],
                    if (tx.paymentLabel != null) ...[
                      const SizedBox(height: 2),
                      Text(tx.paymentLabel!, style: TextStyle(
                        fontSize: 11,
                        color: tx.isPaid == true ? kGreen : tx.isPaid == false ? kOrange : kMuted,
                      )),
                    ],
                  ],
                ),
              ),
              Text(
                fmtCurrency(tx.amount),
                style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: color),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ── Month Navigator ───────────────────────────────────────

class MonthNav extends StatelessWidget {
  final int year;
  final int month;
  final VoidCallback onPrev;
  final VoidCallback onNext;
  final VoidCallback? onToday;

  const MonthNav({
    super.key,
    required this.year,
    required this.month,
    required this.onPrev,
    required this.onNext,
    this.onToday,
  });

  static const _months = [
    '', 'Janeiro', 'Fevereiro', 'Marco', 'Abril',
    'Maio', 'Junho', 'Julho', 'Agosto',
    'Setembro', 'Outubro', 'Novembro', 'Dezembro',
  ];

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Row(
        children: [
          IconButton(icon: const Icon(Icons.chevron_left), onPressed: onPrev),
          Expanded(
            child: Text(
              '${_months[month]} $year',
              textAlign: TextAlign.center,
              style: const TextStyle(
                  fontSize: 16, fontWeight: FontWeight.w600),
            ),
          ),
          if (onToday != null)
            IconButton(
                icon: const Icon(Icons.calendar_today_outlined, size: 18),
                onPressed: onToday),
          IconButton(icon: const Icon(Icons.chevron_right), onPressed: onNext),
        ],
      ),
    );
  }
}

// ── Section Header ────────────────────────────────────────

class SectionHeader extends StatelessWidget {
  final String text;
  const SectionHeader(this.text, {super.key});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(0, 12, 0, 4),
      child: Text(
        text.toUpperCase(),
        style: TextStyle(
            fontSize: 11, color: kMuted, letterSpacing: 1.2,
            fontWeight: FontWeight.w600),
      ),
    );
  }
}

// ── Confirm Bottom Sheet ──────────────────────────────────

Future<bool?> confirmSheet(
  BuildContext context, {
  required String title,
  required String body,
  String confirmLabel = 'Confirmar',
  Color confirmColor = kRed,
}) {
  return showModalBottomSheet<bool>(
    context: context,
    builder: (_) => Padding(
      padding: const EdgeInsets.fromLTRB(24, 24, 24, 40),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title,
              style: const TextStyle(
                  fontSize: 18, fontWeight: FontWeight.w700)),
          const SizedBox(height: 8),
          Text(body, style: TextStyle(color: kMuted)),
          const SizedBox(height: 24),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: () => Navigator.pop(context, false),
                  style: OutlinedButton.styleFrom(
                    side: BorderSide(color: kBorder),
                    foregroundColor: kText,
                  ),
                  child: const Text('Cancelar'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: ElevatedButton(
                  onPressed: () => Navigator.pop(context, true),
                  style: ElevatedButton.styleFrom(backgroundColor: confirmColor),
                  child: Text(confirmLabel),
                ),
              ),
            ],
          ),
        ],
      ),
    ),
  );
}

// ── Loading Overlay ───────────────────────────────────────

class LoadingOverlay extends StatelessWidget {
  final bool loading;
  final Widget child;
  const LoadingOverlay({
    super.key,
    required this.loading,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        child,
        if (loading)
          ColoredBox(
            color: Colors.black45,
            child: Center(
              child: CircularProgressIndicator(color: kPurple),
            ),
          ),
      ],
    );
  }
}

// ── Empty State ───────────────────────────────────────────

class EmptyState extends StatelessWidget {
  final IconData icon;
  final String message;
  const EmptyState({super.key, required this.icon, required this.message});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 56, color: kMuted),
          const SizedBox(height: 12),
          Text(message,
              style: TextStyle(color: kMuted, fontSize: 14),
              textAlign: TextAlign.center),
        ],
      ),
    );
  }
}
