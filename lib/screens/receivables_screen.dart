import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import '../models/models.dart';
import '../services/db.dart';
import '../theme.dart';
// CategorySelector está em widgets/category_picker.dart (nome do arquivo é diferente do widget)
import '../widgets/category_picker.dart' show CategorySelector;

// ─────────────────────────────────────────────────────────────
// ReceivablesScreen — A receber e a pagar
// ─────────────────────────────────────────────────────────────

class ReceivablesScreen extends StatefulWidget {
  const ReceivablesScreen({super.key});
  @override
  State<ReceivablesScreen> createState() => ReceivablesScreenState();
}

class ReceivablesScreenState extends State<ReceivablesScreen> {
  List<Receivable> _all = [];
  bool _loading = true;

  // filtros
  String? _filterType;   // null = todos | 'income' | 'expense'
  String _filterStatus = 'open'; // 'open' | 'settled'

  // ── API ─────────────────────────────────────────────────

  Future<void> load() async {
    if (!mounted) return;
    setState(() => _loading = true);
    try {
      final data = await DB.getReceivables();
      if (mounted) setState(() { _all = data; _loading = false; });
    } catch (e) {
      if (mounted) {
        setState(() => _loading = false);
        _snack('Erro ao carregar: $e', isError: true);
      }
    }
  }

  @override
  void initState() {
    super.initState();
    load();
  }

  // ── Filtro aplicado ──────────────────────────────────────

  List<Receivable> get _filtered {
    return _all.where((r) {
      if (_filterType != null && r.type != _filterType) return false;
      if (r.status != _filterStatus) return false;
      return true;
    }).toList();
  }

  // Totais somente dos itens em aberto (independente do filtro de tipo)
  double get _totalOpenIncome =>
      _all.where((r) => r.isOpen && r.isIncome).fold(0, (s, r) => s + r.amount);
  double get _totalOpenExpense =>
      _all.where((r) => r.isOpen && r.isExpense).fold(0, (s, r) => s + r.amount);

  // ── UI helpers ────────────────────────────────────────────

  void _snack(String msg, {bool isError = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(msg),
      backgroundColor: isError ? kRed : null,
    ));
  }

  // ── Ações ─────────────────────────────────────────────────

  Future<void> _openForm({Receivable? item}) async {
    final saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _ReceivableForm(item: item),
    );
    if (saved == true) load();
  }

  Future<void> _delete(Receivable item) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Excluir item'),
        content: Text('Remover "${item.description}"?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancelar')),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text('Excluir', style: TextStyle(color: kRed)),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      await DB.deleteReceivable(item.id);
      _snack('Item removido');
      load();
    } catch (e) {
      _snack('Erro: $e', isError: true);
    }
  }

  Future<void> _settle(Receivable item) async {
    final label = item.isIncome ? 'recebido' : 'pago';

    final confirmed = await showDialog<DateTime>(
      context: context,
      builder: (ctx) => _SettleDialog(
        item: item,
        label: label,
        initialDate: DateTime.now(),
      ),
    );
    if (confirmed == null || !mounted) return;

    final dateStr = DateFormat('yyyy-MM-dd').format(confirmed);
    try {
      await DB.settleReceivable(item.id, dateStr);
      _snack('Marcado como $label');
      load();
    } catch (e) {
      _snack('Erro ao baixar: $e', isError: true);
    }
  }

  Future<void> _unsettle(Receivable item) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Desfazer baixa'),
        content: Text(
          'O lançamento de ${fmtCurrency(item.amount)} '
          '${item.actualDate != null ? "em ${fmtDate(item.actualDate!)}" : ""} '
          'será removido e o item voltará para Em aberto.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancelar')),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text('Desfazer', style: TextStyle(color: kOrange)),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;

    try {
      final result = await DB.unsettleReceivable(item.id);
      if (result == 'tx_modified') {
        if (!mounted) return;
        await showDialog(
          context: context,
          builder: (_) => AlertDialog(
            title: const Text('Lançamento modificado'),
            content: const Text(
              'O lançamento vinculado foi editado ou recebeu um comprovante após a baixa.\n\n'
              'Para desfazer: vá em Lançamentos, remova o lançamento '
              'manualmente e depois volte aqui para desfazer a baixa.',
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(context), child: const Text('Entendido')),
            ],
          ),
        );
        return;
      }
      _snack('Baixa desfeita');
      load();
    } catch (e) {
      _snack('Erro: $e', isError: true);
    }
  }

  // ── Build ─────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final filtered = _filtered;

    return Scaffold(
      appBar: AppBar(
        title: const Text('A receber e a pagar', style: TextStyle(fontSize: 16)),
      ),
      floatingActionButton: FloatingActionButton(
        onPressed: () => _openForm(),
        backgroundColor: kPurple,
        foregroundColor: Colors.white,
        child: const Icon(Icons.add),
      ),
      body: Column(
        children: [
          // ── Filtros ─────────────────────────────────────
          _FiltersRow(
            filterType: _filterType,
            filterStatus: _filterStatus,
            onTypeChanged: (v) => setState(() => _filterType = v),
            onStatusChanged: (v) => setState(() => _filterStatus = v),
          ),

          // ── Totais em aberto ────────────────────────────
          if (_filterStatus == 'open' && !_loading)
            _TotalsRow(
              totalIncome: _totalOpenIncome,
              totalExpense: _totalOpenExpense,
            ),

          // ── Lista ───────────────────────────────────────
          Expanded(
            child: _loading
                ? Center(child: CircularProgressIndicator(color: kPurple))
                : filtered.isEmpty
                    ? _EmptyState(status: _filterStatus)
                    : RefreshIndicator(
                        onRefresh: load,
                        color: kPurple,
                        child: ListView.separated(
                          padding: const EdgeInsets.fromLTRB(12, 8, 12, 96),
                          itemCount: filtered.length,
                          separatorBuilder: (_, __) => const SizedBox(height: 8),
                          itemBuilder: (_, i) => _ReceivableCard(
                            item: filtered[i],
                            onEdit:    () => _openForm(item: filtered[i]),
                            onDelete:  () => _delete(filtered[i]),
                            onSettle:  () => _settle(filtered[i]),
                            onUnsettle:() => _unsettle(filtered[i]),
                          ),
                        ),
                      ),
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────
// Widgets internos
// ─────────────────────────────────────────────────────────────

class _FiltersRow extends StatelessWidget {
  final String? filterType;
  final String filterStatus;
  final ValueChanged<String?> onTypeChanged;
  final ValueChanged<String> onStatusChanged;

  const _FiltersRow({
    required this.filterType,
    required this.filterStatus,
    required this.onTypeChanged,
    required this.onStatusChanged,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Tipo
          Wrap(
            spacing: 8,
            children: [
              _Chip(label: 'Todos', selected: filterType == null,
                  color: kPurple, onTap: () => onTypeChanged(null)),
              _Chip(label: 'A receber', selected: filterType == 'income',
                  color: kGreen, onTap: () => onTypeChanged('income')),
              _Chip(label: 'A pagar', selected: filterType == 'expense',
                  color: kRed, onTap: () => onTypeChanged('expense')),
            ],
          ),
          const SizedBox(height: 8),
          // Status
          Wrap(
            spacing: 8,
            children: [
              _Chip(label: 'Em aberto', selected: filterStatus == 'open',
                  color: kPurple, onTap: () => onStatusChanged('open')),
              _Chip(label: 'Concluído', selected: filterStatus == 'settled',
                  color: kMuted, onTap: () => onStatusChanged('settled')),
            ],
          ),
        ],
      ),
    );
  }
}

class _Chip extends StatelessWidget {
  final String label;
  final bool selected;
  final Color color;
  final VoidCallback onTap;
  const _Chip({required this.label, required this.selected, required this.color, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: selected ? color.withOpacity(0.18) : Colors.transparent,
          border: Border.all(color: selected ? color : kBorder),
          borderRadius: BorderRadius.circular(20),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 13,
            color: selected ? color : kMuted,
            fontWeight: selected ? FontWeight.w600 : FontWeight.normal,
          ),
        ),
      ),
    );
  }
}

class _TotalsRow extends StatelessWidget {
  final double totalIncome;
  final double totalExpense;
  const _TotalsRow({required this.totalIncome, required this.totalExpense});

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: kCard,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: kBorder),
      ),
      child: Row(
        children: [
          Expanded(child: _TotalTile(label: 'A receber', amount: totalIncome, color: kGreen)),
          Container(width: 1, height: 32, color: kBorder),
          Expanded(child: _TotalTile(label: 'A pagar', amount: totalExpense, color: kRed)),
        ],
      ),
    );
  }
}

class _TotalTile extends StatelessWidget {
  final String label;
  final double amount;
  final Color color;
  const _TotalTile({required this.label, required this.amount, required this.color});

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Text(label, style: TextStyle(fontSize: 11, color: kMuted)),
        const SizedBox(height: 2),
        Text(fmtCurrency(amount),
            style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold, color: color)),
      ],
    );
  }
}

class _EmptyState extends StatelessWidget {
  final String status;
  const _EmptyState({required this.status});
  @override
  Widget build(BuildContext context) => Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(status == 'open' ? Icons.inbox_outlined : Icons.check_circle_outline,
              color: kMuted, size: 48),
          const SizedBox(height: 12),
          Text(
            status == 'open'
                ? 'Nenhum item em aberto'
                : 'Nenhum item concluído',
            style: TextStyle(color: kMuted),
          ),
        ]),
      );
}

// ─────────────────────────────────────────────────────────────
// Card individual
// ─────────────────────────────────────────────────────────────

String _periodLabel(String period) => switch (period) {
  'monthly'    => 'Mensal',
  'quarterly'  => 'Trimestral',
  'semiannual' => 'Semestral',
  'annual'     => 'Anual',
  _            => period,
};

String _recurrenceBadgeLabel(Receivable item) {
  final base = _periodLabel(item.recurrencePeriod!);
  if (item.recurrenceEndType == 'occurrences' && item.recurrenceMaxOccurrences != null) {
    return '$base · ${item.recurrenceOccurrenceIndex}/${item.recurrenceMaxOccurrences}';
  }
  if (item.recurrenceEndType == 'until_date' && item.recurrenceEndDate != null) {
    final d = DateTime.tryParse(item.recurrenceEndDate!);
    if (d != null) {
      return '$base · até ${d.day.toString().padLeft(2,'0')}/${d.month.toString().padLeft(2,'0')}/${d.year}';
    }
  }
  return base;
}

class _ReceivableCard extends StatelessWidget {
  final Receivable item;
  final VoidCallback onEdit;
  final VoidCallback onDelete;
  final VoidCallback onSettle;
  final VoidCallback onUnsettle;

  const _ReceivableCard({
    required this.item,
    required this.onEdit,
    required this.onDelete,
    required this.onSettle,
    required this.onUnsettle,
  });

  @override
  Widget build(BuildContext context) {
    final isIncome  = item.isIncome;
    final typeColor = isIncome ? kGreen : kRed;
    final isOverdue = item.isOverdue;

    return Container(
      decoration: BoxDecoration(
        color: kCard,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: isOverdue ? kRed.withOpacity(0.5) : kBorder,
          width: isOverdue ? 1.5 : 1,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // ── Linha 1: tipo badge + descrição + valor ──
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Tipo badge
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: typeColor.withOpacity(0.12),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: typeColor.withOpacity(0.3)),
                  ),
                  child: Text(
                    isIncome ? 'A receber' : 'A pagar',
                    style: TextStyle(fontSize: 11, color: typeColor, fontWeight: FontWeight.w600),
                  ),
                ),
                const SizedBox(width: 8),
                // Status badge (concluído)
                if (item.isSettled)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: kMuted.withOpacity(0.1),
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: kMuted.withOpacity(0.3)),
                    ),
                    child: Text('Concluído',
                        style: TextStyle(fontSize: 11, color: kMuted, fontWeight: FontWeight.w600)),
                  ),
                // Vencido badge
                if (isOverdue) ...[
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: kRed.withOpacity(0.12),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: const Text('Vencido',
                        style: TextStyle(fontSize: 11, color: kRed, fontWeight: FontWeight.w600)),
                  ),
                ],
                // Recorrência badge
                if (item.isRecurring && item.recurrencePeriod != null) ...[
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: kPurple.withOpacity(0.12),
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: kPurple.withOpacity(0.3)),
                    ),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      Icon(Icons.repeat, size: 11, color: kPurple),
                      const SizedBox(width: 3),
                      Text(
                        _recurrenceBadgeLabel(item),
                        style: TextStyle(fontSize: 11, color: kPurple, fontWeight: FontWeight.w600),
                      ),
                    ]),
                  ),
                ],
                const Spacer(),
                // Valor
                Text(
                  fmtCurrency(item.amount),
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                    color: typeColor,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),

            // ── Linha 2: descrição ───────────────────────
            Text(
              item.description,
              style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: kText),
            ),

            // ── Linha 3: pessoa ──────────────────────────
            if (item.personName?.isNotEmpty == true) ...[
              const SizedBox(height: 4),
              Row(children: [
                Icon(Icons.person_outline, size: 14, color: kMuted),
                const SizedBox(width: 4),
                Text(item.personName!,
                    style: TextStyle(fontSize: 12, color: kMuted)),
              ]),
            ],

            // ── Linha 4: categoria ───────────────────────
            if (item.categoryName?.isNotEmpty == true) ...[
              const SizedBox(height: 4),
              Row(children: [
                Icon(Icons.label_outline, size: 14, color: kMuted),
                const SizedBox(width: 4),
                Text(item.categoryName!,
                    style: TextStyle(fontSize: 12, color: kMuted)),
              ]),
            ],

            const SizedBox(height: 8),

            // ── Linha 5: datas ───────────────────────────
            Row(
              children: [
                Icon(Icons.calendar_today_outlined, size: 14, color: kMuted),
                const SizedBox(width: 4),
                Text(
                  'Previsto: ${fmtDate(item.dueDate)}',
                  style: TextStyle(
                    fontSize: 12,
                    color: isOverdue ? kRed : kMuted,
                    fontWeight: isOverdue ? FontWeight.w600 : FontWeight.normal,
                  ),
                ),
                if (item.actualDate != null) ...[
                  const SizedBox(width: 12),
                  const Icon(Icons.check_circle_outline, size: 14, color: kGreen),
                  const SizedBox(width: 4),
                  Text('Real: ${fmtDate(item.actualDate!)}',
                      style: const TextStyle(fontSize: 12, color: kGreen)),
                ],
              ],
            ),
            const SizedBox(height: 10),

            // ── Linha 6: ações ───────────────────────────
            const Divider(height: 1),
            const SizedBox(height: 8),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                if (item.isOpen) ...[
                  _ActionBtn(
                    icon: Icons.edit_outlined,
                    label: 'Editar',
                    color: kMuted,
                    onTap: onEdit,
                  ),
                  const SizedBox(width: 8),
                  _ActionBtn(
                    icon: Icons.delete_outline,
                    label: 'Excluir',
                    color: kRed,
                    onTap: onDelete,
                  ),
                  const Spacer(),
                  _ActionBtn(
                    icon: isIncome ? Icons.arrow_downward : Icons.arrow_upward,
                    label: isIncome ? 'Marcar recebido' : 'Marcar pago',
                    color: typeColor,
                    filled: true,
                    onTap: onSettle,
                  ),
                ],
                if (item.isSettled)
                  _ActionBtn(
                    icon: Icons.undo,
                    label: 'Desfazer baixa',
                    color: kOrange,
                    onTap: onUnsettle,
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _ActionBtn extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;
  final bool filled;
  final VoidCallback onTap;

  const _ActionBtn({
    required this.icon,
    required this.label,
    required this.color,
    required this.onTap,
    this.filled = false,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: filled
            ? BoxDecoration(
                color: color,
                borderRadius: BorderRadius.circular(8),
              )
            : null,
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 16, color: filled ? Colors.white : color),
          const SizedBox(width: 4),
          Text(
            label,
            style: TextStyle(
              fontSize: 12,
              color: filled ? Colors.white : color,
              fontWeight: FontWeight.w600,
            ),
          ),
        ]),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────
// Diálogo de confirmação de baixa (com seleção de data real)
// ─────────────────────────────────────────────────────────────

class _SettleDialog extends StatefulWidget {
  final Receivable item;
  final String label;
  final DateTime initialDate;

  const _SettleDialog({
    required this.item,
    required this.label,
    required this.initialDate,
  });

  @override
  State<_SettleDialog> createState() => _SettleDialogState();
}

class _SettleDialogState extends State<_SettleDialog> {
  late DateTime _selected;

  @override
  void initState() {
    super.initState();
    _selected = widget.initialDate;
  }

  Future<void> _pickDate() async {
    final d = await showDatePicker(
      context: context,
      initialDate: _selected,
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
    );
    if (d != null) setState(() => _selected = d);
  }

  @override
  Widget build(BuildContext context) {
    final fmt = DateFormat('dd/MM/yyyy');
    final isIncome = widget.item.isIncome;
    final typeColor = isIncome ? kGreen : kRed;

    return AlertDialog(
      title: Text(isIncome ? 'Marcar como recebido' : 'Marcar como pago'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(widget.item.description,
              style: const TextStyle(fontWeight: FontWeight.w600)),
          Text(fmtCurrency(widget.item.amount),
              style: TextStyle(color: typeColor, fontSize: 18, fontWeight: FontWeight.bold)),
          const SizedBox(height: 16),
          Text('Data real:', style: TextStyle(color: kMuted, fontSize: 13)),
          const SizedBox(height: 6),
          GestureDetector(
            onTap: _pickDate,
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              decoration: BoxDecoration(
                color: kCard,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: kBorder),
              ),
              child: Row(children: [
                Icon(Icons.calendar_today, size: 18, color: kMuted),
                const SizedBox(width: 10),
                Text(fmt.format(_selected),
                    style: TextStyle(fontSize: 15, color: kText)),
              ]),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            'A data prevista (${fmtDate(widget.item.dueDate)}) '
            'será preservada no histórico.',
            style: TextStyle(fontSize: 11, color: kMuted),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, null),
          child: const Text('Cancelar'),
        ),
        ElevatedButton(
          onPressed: () => Navigator.pop(context, _selected),
          child: Text(isIncome ? 'Confirmar recebimento' : 'Confirmar pagamento'),
        ),
      ],
    );
  }
}

// ─────────────────────────────────────────────────────────────
// Formulário de criação / edição
// ─────────────────────────────────────────────────────────────

class _ReceivableForm extends StatefulWidget {
  final Receivable? item; // null = criar novo
  const _ReceivableForm({this.item});

  @override
  State<_ReceivableForm> createState() => _ReceivableFormState();
}

class _ReceivableFormState extends State<_ReceivableForm> {
  final _formKey = GlobalKey<FormState>();

  late String _type; // 'income' | 'expense'
  final _amountCtrl  = TextEditingController();
  final _descCtrl    = TextEditingController();
  final _personCtrl  = TextEditingController();
  DateTime? _dueDate;
  String? _categoryId;
  bool _saving = false;

  // Recorrência
  bool   _isRecurring      = false;
  String _recurrencePeriod = 'monthly';
  int    _recurrenceDueDay = 1;
  // Duração da recorrência
  String    _recurrenceEndType    = 'forever';
  DateTime? _recurrenceEndDate;
  final _occurrencesCtrl = TextEditingController(text: '12');

  @override
  void initState() {
    super.initState();
    final item = widget.item;
    _type = item?.type ?? 'income';
    if (item != null) {
      _amountCtrl.text = item.amount.toStringAsFixed(2).replaceAll('.', ',');
      _descCtrl.text   = item.description;
      _personCtrl.text = item.personName ?? '';
      _dueDate = DateTime.tryParse(item.dueDate);
      _categoryId = item.categoryId;
      _isRecurring         = item.isRecurring;
      _recurrencePeriod    = item.recurrencePeriod ?? 'monthly';
      _recurrenceDueDay    = item.recurrenceDueDay ?? 1;
      _recurrenceEndType   = item.recurrenceEndType;
      _recurrenceEndDate   = item.recurrenceEndDate != null
          ? DateTime.tryParse(item.recurrenceEndDate!)
          : null;
      if (item.recurrenceMaxOccurrences != null) {
        _occurrencesCtrl.text = item.recurrenceMaxOccurrences.toString();
      }
    } else {
      // Pré-preenche dia de vencimento com hoje
      _recurrenceDueDay = DateTime.now().day;
    }
  }

  @override
  void dispose() {
    _amountCtrl.dispose();
    _descCtrl.dispose();
    _personCtrl.dispose();
    _occurrencesCtrl.dispose();
    super.dispose();
  }

  /// Calcula a data do próximo vencimento para o dia escolhido
  DateTime _nextDueDate(int day) {
    final now = DateTime.now();
    // Último dia do mês corrente
    final lastDay = DateTime(now.year, now.month + 1, 0).day;
    final clampedDay = day.clamp(1, lastDay);
    final candidate = DateTime(now.year, now.month, clampedDay);
    if (!candidate.isBefore(now)) return candidate;
    // Já passou: vai para o próximo mês
    final nextMonth = DateTime(now.year, now.month + 1, 1);
    final lastDayNext = DateTime(now.year, now.month + 2, 0).day;
    return DateTime(nextMonth.year, nextMonth.month, day.clamp(1, lastDayNext));
  }

  Future<void> _pickDate() async {
    final d = await showDatePicker(
      context: context,
      initialDate: _dueDate ?? DateTime.now(),
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
    );
    if (d != null) setState(() => _dueDate = d);
  }

  double? _parseAmount(String raw) {
    final clean = raw.replaceAll(RegExp(r'[^\d,.]'), '').replaceAll(',', '.');
    return double.tryParse(clean);
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    if (_dueDate == null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Informe a data prevista')));
      return;
    }
    if (_saving) return;
    setState(() => _saving = true);

    final amount  = _parseAmount(_amountCtrl.text)!;
    final desc    = _descCtrl.text.trim();
    final person  = _personCtrl.text.trim().isEmpty ? null : _personCtrl.text.trim();
    final dateStr = DateFormat('yyyy-MM-dd').format(_dueDate!);

    try {
      final endDateStr = (_isRecurring && _recurrenceEndType == 'until_date' && _recurrenceEndDate != null)
          ? DateFormat('yyyy-MM-dd').format(_recurrenceEndDate!)
          : null;
      final maxOcc = (_isRecurring && _recurrenceEndType == 'occurrences')
          ? int.tryParse(_occurrencesCtrl.text)
          : null;

      if (widget.item == null) {
        await DB.createReceivable(
          type:                      _type,
          amount:                    amount,
          description:               desc,
          dueDate:                   dateStr,
          personName:                person,
          categoryId:                _categoryId,
          isRecurring:               _isRecurring,
          recurrencePeriod:          _isRecurring ? _recurrencePeriod : null,
          recurrenceDueDay:          _isRecurring ? _recurrenceDueDay : null,
          recurrenceEndType:         _isRecurring ? _recurrenceEndType : 'forever',
          recurrenceEndDate:         endDateStr,
          recurrenceMaxOccurrences:  maxOcc,
        );
      } else {
        await DB.updateReceivable(
          id:                        widget.item!.id,
          type:                      _type,
          amount:                    amount,
          description:               desc,
          dueDate:                   dateStr,
          personName:                person,
          categoryId:                _categoryId,
          isRecurring:               _isRecurring,
          recurrencePeriod:          _isRecurring ? _recurrencePeriod : null,
          recurrenceDueDay:          _isRecurring ? _recurrenceDueDay : null,
          recurrenceEndType:         _isRecurring ? _recurrenceEndType : 'forever',
          recurrenceEndDate:         endDateStr,
          recurrenceMaxOccurrences:  maxOcc,
        );
      }
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() => _saving = false);
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Erro: $e'), backgroundColor: kRed));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final isEditing = widget.item != null;
    final fmt = DateFormat('dd/MM/yyyy');

    return Padding(
      padding: EdgeInsets.only(
        left: 20, right: 20, top: 20,
        bottom: MediaQuery.of(context).viewInsets.bottom + 24,
      ),
      child: Form(
        key: _formKey,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Título
              Row(
                children: [
                  Expanded(
                    child: Text(
                      isEditing ? 'Editar item' : 'Novo item',
                      style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                    ),
                  ),
                  IconButton(
                    icon: Icon(Icons.close, color: kMuted),
                    onPressed: () => Navigator.pop(context, false),
                  ),
                ],
              ),
              const SizedBox(height: 16),

              // Tipo toggle
              Row(children: [
                Text('Tipo:', style: TextStyle(color: kMuted, fontSize: 13)),
                const SizedBox(width: 12),
                _TypeToggleBtn(
                  label: 'A receber',
                  selected: _type == 'income',
                  color: kGreen,
                  onTap: () => setState(() { _type = 'income'; _categoryId = null; }),
                ),
                const SizedBox(width: 8),
                _TypeToggleBtn(
                  label: 'A pagar',
                  selected: _type == 'expense',
                  color: kRed,
                  onTap: () => setState(() { _type = 'expense'; _categoryId = null; }),
                ),
              ]),
              const SizedBox(height: 14),

              // Valor
              TextFormField(
                controller: _amountCtrl,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[\d,.]'))],
                decoration: InputDecoration(
                  labelText: 'Valor (R\$)',
                  prefixIcon: Icon(Icons.attach_money, color: kMuted),
                ),
                validator: (v) {
                  if (v == null || v.isEmpty) return 'Informe o valor';
                  if (_parseAmount(v) == null || _parseAmount(v)! <= 0) return 'Valor inválido';
                  return null;
                },
              ),
              const SizedBox(height: 12),

              // Descrição
              TextFormField(
                controller: _descCtrl,
                decoration: InputDecoration(
                  labelText: 'Descrição',
                  prefixIcon: Icon(Icons.notes, color: kMuted),
                ),
                validator: (v) =>
                    (v == null || v.trim().isEmpty) ? 'Informe a descrição' : null,
              ),
              const SizedBox(height: 12),

              // Nome da pessoa/empresa
              TextFormField(
                controller: _personCtrl,
                decoration: InputDecoration(
                  labelText: 'Pessoa ou empresa (opcional)',
                  prefixIcon: Icon(Icons.person_outline, color: kMuted),
                ),
              ),
              const SizedBox(height: 12),

              // Data prevista
              GestureDetector(
                onTap: _pickDate,
                child: InputDecorator(
                  decoration: InputDecoration(
                    labelText: 'Data prevista',
                    prefixIcon: Icon(Icons.calendar_today_outlined, color: kMuted),
                  ),
                  child: Text(
                    _dueDate != null ? fmt.format(_dueDate!) : 'Selecionar data',
                    style: TextStyle(
                      color: _dueDate != null ? kText : kMuted,
                      fontSize: 15,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 12),

              // Categoria (opcional)
              CategorySelector(
                type: _type,
                initialId: _categoryId,
                autoSelectFirst: false,
                onChanged: (cat) => setState(() => _categoryId = cat?.id),
              ),
              const SizedBox(height: 16),

              // ── Recorrência ──────────────────────────────
              Container(
                decoration: BoxDecoration(
                  color: kSurface,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: _isRecurring ? kPurple.withOpacity(0.4) : kBorder),
                ),
                child: Column(
                  children: [
                    // Toggle principal
                    SwitchListTile(
                      dense: true,
                      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
                      title: Row(children: [
                        Icon(Icons.repeat, size: 16, color: _isRecurring ? kPurple : kMuted),
                        const SizedBox(width: 8),
                        Text('Recorrente',
                            style: TextStyle(
                              fontSize: 14,
                              color: _isRecurring ? kText : kMuted,
                              fontWeight: _isRecurring ? FontWeight.w600 : FontWeight.normal,
                            )),
                      ]),
                      value: _isRecurring,
                      activeColor: kPurple,
                      onChanged: (v) {
                        setState(() {
                          _isRecurring = v;
                          // Ao ativar, ajusta data prevista para o próximo vencimento
                          if (v) _dueDate = _nextDueDate(_recurrenceDueDay);
                        });
                      },
                    ),

                    // Campos extras (animados)
                    AnimatedCrossFade(
                      duration: const Duration(milliseconds: 200),
                      crossFadeState: _isRecurring
                          ? CrossFadeState.showSecond
                          : CrossFadeState.showFirst,
                      firstChild: const SizedBox.shrink(),
                      secondChild: Padding(
                        padding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            // Período
                            Text('Periodicidade',
                                style: TextStyle(fontSize: 12, color: kMuted)),
                            const SizedBox(height: 8),
                            Wrap(spacing: 8, children: [
                              for (final p in [
                                ('monthly',    'Mensal'),
                                ('quarterly',  'Trimestral'),
                                ('semiannual', 'Semestral'),
                                ('annual',     'Anual'),
                              ])
                                GestureDetector(
                                  onTap: () => setState(() => _recurrencePeriod = p.$1),
                                  child: AnimatedContainer(
                                    duration: const Duration(milliseconds: 150),
                                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                                    decoration: BoxDecoration(
                                      color: _recurrencePeriod == p.$1
                                          ? kPurple.withOpacity(0.18)
                                          : Colors.transparent,
                                      border: Border.all(
                                        color: _recurrencePeriod == p.$1
                                            ? kPurple.withOpacity(0.6)
                                            : kBorder,
                                      ),
                                      borderRadius: BorderRadius.circular(8),
                                    ),
                                    child: Text(p.$2,
                                        style: TextStyle(
                                          fontSize: 13,
                                          color: _recurrencePeriod == p.$1 ? kPurple : kMuted,
                                          fontWeight: _recurrencePeriod == p.$1
                                              ? FontWeight.w600
                                              : FontWeight.normal,
                                        )),
                                  ),
                                ),
                            ]),
                            const SizedBox(height: 14),

                            // Dia de vencimento
                            Text('Dia de vencimento',
                                style: TextStyle(fontSize: 12, color: kMuted)),
                            const SizedBox(height: 8),
                            Row(children: [
                              // Botão –
                              _DayStepBtn(
                                icon: Icons.remove,
                                onTap: () {
                                  if (_recurrenceDueDay > 1) {
                                    setState(() {
                                      _recurrenceDueDay--;
                                      if (_isRecurring) _dueDate = _nextDueDate(_recurrenceDueDay);
                                    });
                                  }
                                },
                              ),
                              const SizedBox(width: 10),
                              // Display do dia
                              Expanded(
                                child: Container(
                                  padding: const EdgeInsets.symmetric(vertical: 10),
                                  decoration: BoxDecoration(
                                    color: kCard,
                                    borderRadius: BorderRadius.circular(8),
                                    border: Border.all(color: kBorder),
                                  ),
                                  child: Center(
                                    child: Text(
                                      'Dia $_recurrenceDueDay',
                                      style: TextStyle(
                                        fontSize: 15,
                                        fontWeight: FontWeight.w700,
                                        color: kText,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 10),
                              // Botão +
                              _DayStepBtn(
                                icon: Icons.add,
                                onTap: () {
                                  if (_recurrenceDueDay < 31) {
                                    setState(() {
                                      _recurrenceDueDay++;
                                      if (_isRecurring) _dueDate = _nextDueDate(_recurrenceDueDay);
                                    });
                                  }
                                },
                              ),
                            ]),
                            const SizedBox(height: 14),

                            // ── Duração da recorrência ──────
                            Text('Duração',
                                style: TextStyle(fontSize: 12, color: kMuted)),
                            const SizedBox(height: 8),
                            // Chips de tipo de fim
                            Wrap(spacing: 8, children: [
                              for (final e in [
                                ('forever',     'Indefinido',   Icons.all_inclusive),
                                ('until_date',  'Até uma data', Icons.event_outlined),
                                ('occurrences', 'N vezes',      Icons.repeat_one),
                              ])
                                GestureDetector(
                                  onTap: () => setState(() => _recurrenceEndType = e.$1),
                                  child: AnimatedContainer(
                                    duration: const Duration(milliseconds: 150),
                                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                    decoration: BoxDecoration(
                                      color: _recurrenceEndType == e.$1
                                          ? kPurple.withOpacity(0.18)
                                          : Colors.transparent,
                                      border: Border.all(
                                        color: _recurrenceEndType == e.$1
                                            ? kPurple.withOpacity(0.6)
                                            : kBorder,
                                      ),
                                      borderRadius: BorderRadius.circular(8),
                                    ),
                                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                                      Icon(e.$3, size: 13,
                                          color: _recurrenceEndType == e.$1 ? kPurple : kMuted),
                                      const SizedBox(width: 5),
                                      Text(e.$2,
                                          style: TextStyle(
                                            fontSize: 12,
                                            color: _recurrenceEndType == e.$1 ? kPurple : kMuted,
                                            fontWeight: _recurrenceEndType == e.$1
                                                ? FontWeight.w600
                                                : FontWeight.normal,
                                          )),
                                    ]),
                                  ),
                                ),
                            ]),
                            // Campo extra conforme tipo
                            if (_recurrenceEndType == 'until_date') ...[
                              const SizedBox(height: 10),
                              GestureDetector(
                                onTap: () async {
                                  final d = await showDatePicker(
                                    context: context,
                                    initialDate: _recurrenceEndDate ??
                                        DateTime.now().add(const Duration(days: 365)),
                                    firstDate: DateTime.now(),
                                    lastDate: DateTime(2100),
                                  );
                                  if (d != null) setState(() => _recurrenceEndDate = d);
                                },
                                child: InputDecorator(
                                  decoration: InputDecoration(
                                    labelText: 'Encerrar em',
                                    prefixIcon: Icon(Icons.event_outlined, color: kMuted),
                                    isDense: true,
                                  ),
                                  child: Text(
                                    _recurrenceEndDate != null
                                        ? DateFormat('dd/MM/yyyy').format(_recurrenceEndDate!)
                                        : 'Selecionar data',
                                    style: TextStyle(
                                      color: _recurrenceEndDate != null ? kText : kMuted,
                                      fontSize: 15,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                            if (_recurrenceEndType == 'occurrences') ...[
                              const SizedBox(height: 10),
                              TextFormField(
                                controller: _occurrencesCtrl,
                                keyboardType: TextInputType.number,
                                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                                decoration: InputDecoration(
                                  labelText: 'Número de ocorrências',
                                  prefixIcon: Icon(Icons.repeat_one, color: kMuted),
                                  isDense: true,
                                ),
                                validator: (v) {
                                  if (_recurrenceEndType != 'occurrences') return null;
                                  final n = int.tryParse(v ?? '');
                                  if (n == null || n < 1) return 'Informe pelo menos 1';
                                  return null;
                                },
                              ),
                            ],
                            const SizedBox(height: 8),
                            // Info: próximo vencimento calculado
                            if (_dueDate != null)
                              Row(children: [
                                Icon(Icons.info_outline, size: 13, color: kPurple),
                                const SizedBox(width: 4),
                                Text(
                                  'Próximo vencimento: ${DateFormat('dd/MM/yyyy').format(_dueDate!)}',
                                  style: TextStyle(fontSize: 12, color: kPurple),
                                ),
                              ]),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 20),

              // Botão salvar
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  onPressed: _saving ? null : _save,
                  child: _saving
                      ? const SizedBox(
                          width: 20, height: 20,
                          child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2))
                      : Text(isEditing ? 'Salvar alterações' : 'Adicionar'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TypeToggleBtn extends StatelessWidget {
  final String label;
  final bool selected;
  final Color color;
  final VoidCallback onTap;
  const _TypeToggleBtn({required this.label, required this.selected, required this.color, required this.onTap});

  @override
  Widget build(BuildContext context) => GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          decoration: BoxDecoration(
            color: selected ? color.withOpacity(0.15) : Colors.transparent,
            border: Border.all(color: selected ? color : kBorder),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Text(
            label,
            style: TextStyle(
              color: selected ? color : kMuted,
              fontWeight: selected ? FontWeight.w700 : FontWeight.normal,
              fontSize: 13,
            ),
          ),
        ),
      );
}

// ── Botão de incremento/decremento do dia ─────────────────────
class _DayStepBtn extends StatelessWidget {
  final IconData icon;
  final VoidCallback onTap;
  const _DayStepBtn({required this.icon, required this.onTap});

  @override
  Widget build(BuildContext context) => GestureDetector(
        onTap: onTap,
        child: Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            color: kCard,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: kBorder),
          ),
          child: Icon(icon, size: 18, color: kPurple),
        ),
      );
}
