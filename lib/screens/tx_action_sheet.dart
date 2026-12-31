import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../models/models.dart';
import '../services/db.dart';
import '../theme.dart';
import '../widgets/receipts.dart';
import '../widgets/share_sheet.dart';
import '../widgets/widgets.dart';
import 'tx_form_sheet.dart';

class TxActionSheet extends StatefulWidget {
  final Transaction tx;
  final int year, month;
  final Future<void> Function(String id, bool paid) savePayment;
  const TxActionSheet({
    super.key, required this.tx, required this.year, required this.month,
    this.savePayment = DB.setTransactionPaid,
  });

  @override
  State<TxActionSheet> createState() => _TxActionSheetState();
}

class _TxActionSheetState extends State<TxActionSheet> {
  bool _savingPayment = false;
  String? _paymentError;
  bool _receiptsChanged = false;

  Future<void> _setPaid(bool paid) async {
    if (_savingPayment) return;
    setState(() { _savingPayment = true; _paymentError = null; });
    try {
      await widget.savePayment(widget.tx.id, paid);
      if (mounted) Navigator.pop(context, true);
    } catch (_) {
      if (mounted) setState(() {
        _savingPayment = false;
        _paymentError = 'Não foi possível salvar. Tente novamente.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final tx = widget.tx;
    final year = widget.year, month = widget.month;
    final isInc   = tx.type == 'income';
    final isFixed = tx.isFixed;
    final isInst  = tx.installmentId != null;
    final color   = isInc ? kGreen : kRed;
    final now     = DateTime.now();
    final txDate  = DateTime.tryParse(tx.date);
    final isFuture = txDate != null && txDate.isAfter(DateTime(now.year, now.month, now.day));

    return PopScope(
      canPop: !_savingPayment,
      child: SafeArea(child: SingleChildScrollView(child: Padding(
      padding: const EdgeInsets.fromLTRB(24, 20, 24, 40),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Container(width: 4, height: 40, decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(2))),
          const SizedBox(width: 12),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${tx.description ?? "—"}${tx.badge}', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
            Text('${fmtDate(tx.date)}  •  ${tx.categoryName ?? "—"}', style: TextStyle(fontSize: 12, color: kMuted)),
            if (tx.cardLabel != null)
              Text(tx.cardLabel!, style: TextStyle(fontSize: 12, color: kTextDim)),
          ])),
          Text(fmtCurrency(tx.amount), style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: color)),
        ]),
        if (isFixed || isInst) ...[
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: (isFixed ? kOrange : kPurple).withOpacity(0.1),
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: (isFixed ? kOrange : kPurple).withOpacity(0.3))),
            child: Text(isFixed ? 'Lancamento fixo' : 'Parcela ${tx.installmentNumber}x',
                style: TextStyle(fontSize: 11, color: isFixed ? kOrange : kPurple)),
          ),
        ],
        const SizedBox(height: 20),

        if (tx.isExpense) ...[
          SizedBox(width: double.infinity, child: ElevatedButton.icon(
            onPressed: _savingPayment ? null : () => _setPaid(tx.isPaid != true),
            icon: Icon(tx.isPaid == true ? Icons.undo : Icons.check_circle_outline),
            label: Text(tx.isPaid == true ? 'Marcar como a pagar' : 'Marcar como pago'),
            style: ElevatedButton.styleFrom(backgroundColor: kGreen),
          )),
          if (tx.isPaid == null)
            SizedBox(width: double.infinity, child: OutlinedButton(
              onPressed: _savingPayment ? null : () => _setPaid(false),
              child: const Text('Marcar como a pagar'),
            )),
          if (_savingPayment) const LinearProgressIndicator(),
          if (_paymentError != null)
            Text(_paymentError!, style: const TextStyle(color: kRed), semanticsLabel: _paymentError),
          const SizedBox(height: 8),
        ],

        if (tx.isExpense) ...[
          const SizedBox(height: 8),
          ReceiptsSection(transactionId: tx.id, onChanged: () => _receiptsChanged = true),
          const SizedBox(height: 16),
        ],

        // Botão Editar
        if (!isInst) SizedBox(width: double.infinity, child: OutlinedButton.icon(
          onPressed: _savingPayment ? null : () async {
            final ok = await showModalBottomSheet<bool>(
              context: context,
              isScrollControlled: true,
              builder: (_) => TxFormSheet(type: tx.type, year: year, month: month, tx: tx),
            );
            if (ok == true && context.mounted) Navigator.pop(context, true);
          },
          icon: const Icon(Icons.edit_outlined),
          label: Text(isFixed ? 'Editar (somente este mes)' : 'Editar'),
          style: OutlinedButton.styleFrom(side: BorderSide(color: kPurple), foregroundColor: kPurple, padding: EdgeInsets.symmetric(vertical: 12)),
        )),
        if (!isInst) const SizedBox(height: 8),

        // Botão Adiantar para mês atual
        if (isFuture) ...[
          SizedBox(width: double.infinity, child: OutlinedButton.icon(
            onPressed: _savingPayment ? null : () async {
              final today = DateFormat('yyyy-MM-dd').format(DateTime.now());
              final ok = await confirmSheet(context,
                title: 'Adiantar lançamento',
                body: 'Mover "${tx.description}" para hoje (${fmtDate(today)})?',
                confirmLabel: 'Adiantar',
                confirmColor: kOrange);
              if (ok == true && context.mounted) {
                try {
                  await DB.advanceTransaction(
                    txId: tx.id,
                    newDate: today,
                    fixedExpenseId: isFixed ? tx.fixedExpenseId : null,
                    originalDate: tx.date,
                  );
                  if (context.mounted) Navigator.pop(context, true);
                } catch (_) {
                  if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('Não foi possível adiantar o lançamento.')),
                  );
                }
              }
            },
            icon: const Icon(Icons.fast_forward_outlined),
            label: const Text('Adiantar para hoje'),
            style: OutlinedButton.styleFrom(side: const BorderSide(color: kOrange), foregroundColor: kOrange, padding: const EdgeInsets.symmetric(vertical: 12)),
          )),
          const SizedBox(height: 8),
        ],

        SizedBox(width: double.infinity, child: OutlinedButton.icon(
          onPressed: _savingPayment ? null : () {
            // Fecha antes: o aviso do resultado ficaria escondido atrás desta folha.
            final nav = Navigator.of(context);
            nav.pop(_receiptsChanged ? true : null);
            shareWithFriend(nav.context, kind: 'transaction', ref: tx.id, title: tx.description ?? 'Lançamento');
          },
          icon: const Icon(Icons.group_outlined),
          label: const Text('Compartilhar com amigo'),
          style: OutlinedButton.styleFrom(side: BorderSide(color: kBorder), foregroundColor: kText,
            padding: const EdgeInsets.symmetric(vertical: 12)),
        )),
        const SizedBox(height: 8),

        // Botão Excluir
        SizedBox(width: double.infinity, child: ElevatedButton.icon(
          onPressed: _savingPayment ? null : () async {
            final label = isFixed ? 'Excluir lancamento fixo de ${month.toString().padLeft(2,"0")}/$year?'
                : isInst ? 'Excluir esta parcela?' : 'Excluir este lancamento?';
            final ok = await confirmSheet(context, title: 'Excluir', 
                body: tx.isExpense ? '$label\nOs comprovantes anexados também serão apagados.' : label,
                confirmLabel: 'Excluir');
            if (ok == true && context.mounted) {
              try {
                if (isFixed && tx.fixedExpenseId != null) {
                  await DB.deleteFixedMonth(tx.id, tx.fixedExpenseId!, year, month);
                } else {
                  await DB.deleteTransaction(tx.id);
                }
                if (context.mounted) Navigator.pop(context, true);
              } catch (_) {
                if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('Não foi possível excluir o lançamento.')),
                );
              }
            }
          },
          icon: const Icon(Icons.delete_outline),
          label: const Text('Excluir'),
          style: ElevatedButton.styleFrom(backgroundColor: kRed, padding: const EdgeInsets.symmetric(vertical: 12)),
        )),
        const SizedBox(height: 8),
        SizedBox(width: double.infinity, child: TextButton(
          onPressed: _savingPayment ? null : () => Navigator.pop(context, _receiptsChanged ? true : null),
          child: Text('Fechar', style: TextStyle(color: kMuted)))),
      ]),
    ))));
  }
}
