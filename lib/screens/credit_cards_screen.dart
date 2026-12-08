import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:intl/intl.dart';
import '../models/models.dart';
import '../services/db.dart';
import '../theme.dart';
import 'tx_action_sheet.dart';

// ─────────────────────────────────────────────────────────────
// CreditCardsScreen — lista de cartões cadastrados
// ─────────────────────────────────────────────────────────────

class CreditCardsScreen extends StatefulWidget {
  const CreditCardsScreen({super.key});
  @override
  State<CreditCardsScreen> createState() => CreditCardsScreenState();
}

// Período do resumo de cartões
enum _CardPeriod { currentMonth, custom, all }

class CreditCardsScreenState extends State<CreditCardsScreen> {
  List<CreditCard> _cards = [];
  bool _loading = true;
  bool _showArchived = false;
  ({double paid, double open, double upcoming})? _totals;

  // Período selecionado
  _CardPeriod _period = _CardPeriod.currentMonth;
  DateTime? _customFrom;
  DateTime? _customTo;

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    if (!mounted) return;
    setState(() => _loading = true);
    final now = DateTime.now();
    try {
      Future<dynamic> totalsFuture;
      switch (_period) {
        case _CardPeriod.currentMonth:
          totalsFuture = DB.getCardsTotals(year: now.year, month: now.month);
          break;
        case _CardPeriod.all:
          totalsFuture = DB.getCardsTotals();
          break;
        case _CardPeriod.custom:
          if (_customFrom != null && _customTo != null) {
            totalsFuture = DB.getCardsTotals(
              dateFrom: _customFrom!.toIso8601String().substring(0, 10),
              dateTo: _customTo!.toIso8601String().substring(0, 10),
            );
          } else {
            totalsFuture = DB.getCardsTotals(year: now.year, month: now.month);
          }
          break;
      }
      final results = await Future.wait([
        DB.getCreditCards(includeArchived: _showArchived),
        totalsFuture,
      ]);
      if (mounted) setState(() {
        _cards  = results[0] as List<CreditCard>;
        _totals = results[1] as ({double paid, double open, double upcoming});
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _pickCustomRange() async {
    final now = DateTime.now();
    final from = await showDatePicker(
      context: context,
      initialDate: _customFrom ?? DateTime(now.year, now.month, 1),
      firstDate: DateTime(2020),
      lastDate: DateTime(2030, 12, 31),
      helpText: 'Data inicial',
      builder: (c, child) => Theme(
        data: Theme.of(c).copyWith(
            colorScheme: const ColorScheme.dark(primary: kPurple, surface: kSurface)),
        child: child!),
    );
    if (from == null || !mounted) return;
    final to = await showDatePicker(
      context: context,
      initialDate: _customTo ?? DateTime(now.year, now.month + 1, 0),
      firstDate: from,
      lastDate: DateTime(2030, 12, 31),
      helpText: 'Data final',
      builder: (c, child) => Theme(
        data: Theme.of(c).copyWith(
            colorScheme: const ColorScheme.dark(primary: kPurple, surface: kSurface)),
        child: child!),
    );
    if (to == null || !mounted) return;
    setState(() {
      _customFrom = from;
      _customTo   = to;
      _period     = _CardPeriod.custom;
    });
    load();
  }

  Future<void> _openForm([CreditCard? card]) async {
    final saved = await showModalBottomSheet<bool>(
      context: context, isScrollControlled: true,
      backgroundColor: kSurface,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (_) => _CardFormSheet(card: card),
    );
    if (saved == true) load();
  }

  Future<void> _archive(CreditCard card) async {
    final action = card.archived ? 'desarquivar' : 'arquivar';
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: kSurface,
        title: Text('${card.archived ? 'Desarquivar' : 'Arquivar'} cartão?'),
        content: Text(
          card.archived
              ? 'O cartão voltará a aparecer nos formulários.'
              : 'O cartão não aparecerá mais nos formulários. '
                'Os lançamentos vinculados são preservados.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancelar')),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(action[0].toUpperCase() + action.substring(1),
                style: TextStyle(color: card.archived ? kGreen : kRed)),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      await DB.archiveCreditCard(card.id, archived: !card.archived);
      load();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Não foi possível alterar o cartão.')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: kBg,
      appBar: AppBar(
        backgroundColor: kBg,
        title: const Text('Cartões', style: TextStyle(fontWeight: FontWeight.w700)),
        actions: [
          IconButton(
            icon: Icon(_showArchived ? Icons.visibility_off_outlined : Icons.archive_outlined,
                color: kMuted, size: 20),
            tooltip: _showArchived ? 'Ocultar arquivados' : 'Mostrar arquivados',
            onPressed: () {
              setState(() => _showArchived = !_showArchived);
              load();
            },
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator(color: kPurple))
          : _cards.isEmpty
              ? _EmptyCards(onAdd: _openForm)
              : CustomScrollView(slivers: [
                  // ── Resumo com seletor de período ──
                  if (_totals != null) SliverToBoxAdapter(
                    child: _CardsSummary(
                      totals: _totals!,
                      period: _period,
                      customFrom: _customFrom,
                      customTo: _customTo,
                      onPeriodChanged: (p) {
                        if (p == _CardPeriod.custom) {
                          _pickCustomRange();
                        } else {
                          setState(() => _period = p);
                          load();
                        }
                      },
                    ),
                  ),
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(12, 4, 12, 80),
                    sliver: SliverList(delegate: SliverChildBuilderDelegate(
                      (_, i) => _CardTile(
                        card: _cards[i],
                        onTap: () => Navigator.of(context).push(MaterialPageRoute(
                            builder: (_) => CardDetailScreen(card: _cards[i]))),
                        onEdit: () => _openForm(_cards[i]),
                        onArchive: () => _archive(_cards[i]),
                      ),
                      childCount: _cards.length,
                    )),
                  ),
                ]),
      floatingActionButton: FloatingActionButton(
        onPressed: _openForm,
        backgroundColor: kPurple,
        child: const Icon(Icons.add, color: Colors.white),
      ),
    );
  }
}

// ── Resumo com seletor de período ────────────────────────────

class _CardsSummary extends StatelessWidget {
  final ({double paid, double open, double upcoming}) totals;
  final _CardPeriod period;
  final DateTime? customFrom;
  final DateTime? customTo;
  final void Function(_CardPeriod) onPeriodChanged;

  const _CardsSummary({
    required this.totals,
    required this.period,
    required this.onPeriodChanged,
    this.customFrom,
    this.customTo,
  });

  String get _periodLabel {
    final months = ['Jan','Fev','Mar','Abr','Mai','Jun',
                    'Jul','Ago','Set','Out','Nov','Dez'];
    switch (period) {
      case _CardPeriod.currentMonth:
        final now = DateTime.now();
        return '${months[now.month - 1]}/${now.year}';
      case _CardPeriod.all:
        return 'Tudo';
      case _CardPeriod.custom:
        if (customFrom != null && customTo != null) {
          final f = '${customFrom!.day.toString().padLeft(2,'0')}/${customFrom!.month.toString().padLeft(2,'0')}';
          final t = '${customTo!.day.toString().padLeft(2,'0')}/${customTo!.month.toString().padLeft(2,'0')}/${customTo!.year}';
          return '$f – $t';
        }
        return 'Personalizado';
    }
  }

  @override
  Widget build(BuildContext context) {
    final fmt = NumberFormat.currency(locale: 'pt_BR', symbol: 'R\$');

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        // Linha título + seletor
        Row(children: [
          Text('Resumo · $_periodLabel',
              style: const TextStyle(fontSize: 13, color: kMuted,
                  fontWeight: FontWeight.w600, letterSpacing: 0.4)),
          const Spacer(),
          // Chips de período
          _PeriodChip(
            label: 'Mês',
            selected: period == _CardPeriod.currentMonth,
            onTap: () => onPeriodChanged(_CardPeriod.currentMonth),
          ),
          const SizedBox(width: 6),
          _PeriodChip(
            label: 'Período',
            selected: period == _CardPeriod.custom,
            onTap: () => onPeriodChanged(_CardPeriod.custom),
            icon: Icons.date_range_outlined,
          ),
          const SizedBox(width: 6),
          _PeriodChip(
            label: 'Tudo',
            selected: period == _CardPeriod.all,
            onTap: () => onPeriodChanged(_CardPeriod.all),
          ),
        ]),
        const SizedBox(height: 10),
        Row(children: [
          Expanded(child: _SummaryChip(
            label: 'Pago',
            amount: totals.paid,
            color: kGreen,
            icon: Icons.check_circle_outline,
            fmt: fmt,
          )),
          const SizedBox(width: 8),
          Expanded(child: _SummaryChip(
            label: 'Em aberto',
            amount: totals.open,
            color: kRed,
            icon: Icons.error_outline,
            fmt: fmt,
          )),
          const SizedBox(width: 8),
          Expanded(child: _SummaryChip(
            label: 'A vencer',
            amount: totals.upcoming,
            color: kOrange,
            icon: Icons.schedule_outlined,
            fmt: fmt,
          )),
        ]),
        const SizedBox(height: 8),
        const Divider(height: 1),
      ]),
    );
  }
}

class _SummaryChip extends StatelessWidget {
  final String label;
  final double amount;
  final Color color;
  final IconData icon;
  final NumberFormat fmt;
  const _SummaryChip({required this.label, required this.amount,
      required this.color, required this.icon, required this.fmt});

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 10),
    decoration: BoxDecoration(
      color: color.withOpacity(0.08),
      borderRadius: BorderRadius.circular(10),
      border: Border.all(color: color.withOpacity(0.25)),
    ),
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Icon(icon, size: 13, color: color),
        const SizedBox(width: 4),
        Text(label, style: TextStyle(fontSize: 11, color: color,
            fontWeight: FontWeight.w600)),
      ]),
      const SizedBox(height: 4),
      Text(fmt.format(amount),
          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
          overflow: TextOverflow.ellipsis),
    ]),
  );
}

class _PeriodChip extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;
  final IconData? icon;
  const _PeriodChip({required this.label, required this.selected,
      required this.onTap, this.icon});

  @override
  Widget build(BuildContext context) => GestureDetector(
    onTap: onTap,
    child: AnimatedContainer(
      duration: const Duration(milliseconds: 150),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: selected ? kPurple : kPurple.withOpacity(0.08),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
            color: selected ? kPurple : kPurple.withOpacity(0.25)),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        if (icon != null) ...[
          Icon(icon, size: 11,
              color: selected ? Colors.white : kPurple),
          const SizedBox(width: 3),
        ],
        Text(label, style: TextStyle(
            fontSize: 11, fontWeight: FontWeight.w600,
            color: selected ? Colors.white : kPurple)),
      ]),
    ),
  );
}

// ── Tile de um cartão ─────────────────────────────────────────

class _CardTile extends StatelessWidget {
  final CreditCard card;
  final VoidCallback onTap, onEdit, onArchive;
  const _CardTile({required this.card, required this.onTap,
      required this.onEdit, required this.onArchive});

  @override
  Widget build(BuildContext context) {
    return Card(
      color: kCard,
      margin: const EdgeInsets.symmetric(vertical: 4),
      child: ListTile(
        onTap: onTap,
        leading: Container(
          width: 42, height: 42,
          decoration: BoxDecoration(
            color: (card.archived ? kMuted : kPurple).withOpacity(0.15),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Icon(Icons.credit_card,
              color: card.archived ? kMuted : kPurple, size: 22),
        ),
        title: Text(card.name,
            style: TextStyle(
                fontWeight: FontWeight.w600,
                color: card.archived ? kMuted : null)),
        subtitle: Text('Fecha dia ${card.closingDay}  •  Vence dia ${card.billingDay}',
            style: const TextStyle(fontSize: 12, color: kMuted)),
        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
          if (card.archived)
            const Padding(
              padding: EdgeInsets.only(right: 4),
              child: Text('Arquivado', style: TextStyle(fontSize: 11, color: kMuted)),
            ),
          PopupMenuButton<String>(
            color: kCard,
            icon: const Icon(Icons.more_vert, color: kMuted, size: 20),
            onSelected: (v) {
              if (v == 'edit') onEdit();
              if (v == 'archive') onArchive();
            },
            itemBuilder: (_) => [
              const PopupMenuItem(value: 'edit', child: Text('Editar')),
              PopupMenuItem(
                value: 'archive',
                child: Text(card.archived ? 'Desarquivar' : 'Arquivar',
                    style: TextStyle(color: card.archived ? kGreen : kRed)),
              ),
            ],
          ),
        ]),
      ),
    );
  }
}

class _EmptyCards extends StatelessWidget {
  final VoidCallback onAdd;
  const _EmptyCards({required this.onAdd});
  @override
  Widget build(BuildContext context) => Center(
    child: Column(mainAxisSize: MainAxisSize.min, children: [
      const Icon(Icons.credit_card_off_outlined, size: 56, color: kMuted),
      const SizedBox(height: 12),
      const Text('Nenhum cartão cadastrado', style: TextStyle(color: kMuted, fontSize: 15)),
      const SizedBox(height: 20),
      ElevatedButton.icon(
        onPressed: onAdd,
        icon: const Icon(Icons.add),
        label: const Text('Adicionar cartão'),
        style: ElevatedButton.styleFrom(backgroundColor: kPurple),
      ),
    ]),
  );
}

// ─────────────────────────────────────────────────────────────
// _CardFormSheet — formulário de criação/edição de cartão
// ─────────────────────────────────────────────────────────────

class _CardFormSheet extends StatefulWidget {
  final CreditCard? card;
  const _CardFormSheet({this.card});
  @override
  State<_CardFormSheet> createState() => _CardFormSheetState();
}

class _CardFormSheetState extends State<_CardFormSheet> {
  final _nameCtrl    = TextEditingController();
  final _billingCtrl = TextEditingController();
  final _closingCtrl = TextEditingController();
  bool _loading = false;

  bool get _isEdit => widget.card != null;

  @override
  void initState() {
    super.initState();
    if (_isEdit) {
      _nameCtrl.text    = widget.card!.name;
      _billingCtrl.text = widget.card!.billingDay.toString();
      _closingCtrl.text = widget.card!.closingDay.toString();
    }
  }

  @override
  void dispose() {
    _nameCtrl.dispose(); _billingCtrl.dispose(); _closingCtrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final name       = _nameCtrl.text.trim();
    final billingDay = int.tryParse(_billingCtrl.text.trim());
    final closingDay = int.tryParse(_closingCtrl.text.trim());
    if (name.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Informe o nome do cartão.')));
      return;
    }
    if (billingDay == null || billingDay < 1 || billingDay > 31) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Informe o dia de vencimento (1 a 31).')));
      return;
    }
    if (closingDay == null || closingDay < 1 || closingDay > 31) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Informe o dia de fechamento (1 a 31).')));
      return;
    }
    setState(() => _loading = true);
    try {
      if (_isEdit) {
        await DB.updateCreditCard(
            id: widget.card!.id, name: name,
            billingDay: billingDay, closingDay: closingDay);
      } else {
        await DB.createCreditCard(
            name: name, billingDay: billingDay, closingDay: closingDay);
      }
      if (mounted) Navigator.pop(context, true);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Não foi possível salvar o cartão.')));
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(24, 20, 24, 40),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Container(width: 4, height: 28,
                decoration: BoxDecoration(color: kPurple, borderRadius: BorderRadius.circular(2))),
            const SizedBox(width: 10),
            Text(_isEdit ? 'Editar cartão' : 'Novo cartão',
                style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
          ]),
          const SizedBox(height: 20),
          TextField(
            controller: _nameCtrl,
            textCapitalization: TextCapitalization.words,
            decoration: const InputDecoration(
              labelText: 'Nome do cartão',
              hintText: 'Ex.: Nubank, Inter Visa…',
            ),
          ),
          const SizedBox(height: 12),
          Row(children: [
            Expanded(
              child: TextField(
                controller: _closingCtrl,
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                decoration: const InputDecoration(
                  labelText: 'Fechamento',
                  hintText: '1 a 31',
                  helperText: 'Último dia do ciclo.',
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: TextField(
                controller: _billingCtrl,
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                decoration: const InputDecoration(
                  labelText: 'Vencimento',
                  hintText: '1 a 31',
                  helperText: 'Dia do pagamento.',
                ),
              ),
            ),
          ]),
          const SizedBox(height: 20),
          SizedBox(
            width: double.infinity,
            child: ElevatedButton(
              onPressed: _loading ? null : _save,
              style: ElevatedButton.styleFrom(backgroundColor: kPurple),
              child: _loading
                  ? const SizedBox(width: 20, height: 20,
                      child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2))
                  : Text(_isEdit ? 'Salvar alterações' : 'Adicionar cartão',
                      style: const TextStyle(fontSize: 15)),
            ),
          ),
        ]),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────
// CardDetailScreen — histórico de um cartão com filtros e gráficos
// ─────────────────────────────────────────────────────────────

enum _StatusFilter { all, overdue, upcoming, paid, noStatus }

class CardDetailScreen extends StatefulWidget {
  final CreditCard card;
  const CardDetailScreen({super.key, required this.card});
  @override
  State<CardDetailScreen> createState() => _CardDetailScreenState();
}

class _CardDetailScreenState extends State<CardDetailScreen> {
  List<Transaction> _all = [];
  bool _loading = true;
  int? _filterYear;
  int? _filterMonth;
  // Período personalizado (quando não-null, tem prioridade sobre year/month)
  String? _filterDateFrom;
  String? _filterDateTo;

  // Filtros extras
  _StatusFilter _statusFilter = _StatusFilter.all;
  String? _categoryFilter; // categoryId ou null = todos
  bool _showCharts = false; // expansão da seção de gráficos

  static final _months = [
    'Janeiro','Fevereiro','Março','Abril','Maio','Junho',
    'Julho','Agosto','Setembro','Outubro','Novembro','Dezembro',
  ];

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _filterYear  = now.year;
    _filterMonth = now.month;
    _load();
  }

  Future<void> _load() async {
    if (!mounted) return;
    setState(() => _loading = true);
    try {
      final txs = await DB.getCardTransactions(
        widget.card.id,
        year:       _filterDateFrom == null ? _filterYear  : null,
        month:      _filterDateFrom == null ? _filterMonth : null,
        dateFrom:   _filterDateFrom,
        dateTo:     _filterDateTo,
      );
      if (mounted) setState(() { _all = txs; _loading = false; });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _openTxDetail(Transaction tx) async {
    final reloaded = await showModalBottomSheet<bool>(
      context: context, isScrollControlled: true,
      backgroundColor: kSurface,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (_) => TxActionSheet(
        tx: tx,
        year: _filterYear ?? DateTime.now().year,
        month: _filterMonth ?? DateTime.now().month,
      ),
    );
    if (reloaded == true && mounted) _load();
  }

  void _pickMonth() async {
    final now = DateTime.now();
    // ── estado local do diálogo ──
    int    tempYear   = _filterYear  ?? now.year;
    int    tempMonth  = _filterMonth ?? now.month;
    // período personalizado
    DateTime tempFrom = _filterDateFrom != null
        ? (DateTime.tryParse(_filterDateFrom!) ?? DateTime(now.year, now.month, 1))
        : DateTime(now.year, now.month, 1);
    DateTime tempTo   = _filterDateTo != null
        ? (DateTime.tryParse(_filterDateTo!) ?? now)
        : now;
    bool useRange = _filterDateFrom != null; // qual aba está ativa

    // Helpers de data
    String _iso(DateTime d) =>
        '${d.year}-${d.month.toString().padLeft(2,'0')}-${d.day.toString().padLeft(2,'0')}';
    String _fmt(DateTime d) =>
        '${d.day.toString().padLeft(2,'0')}/${d.month.toString().padLeft(2,'0')}/${d.year}';

    await showDialog(
      context: context,
      builder: (_) => StatefulBuilder(builder: (ctx, setSt) {
        return AlertDialog(
          backgroundColor: kSurface,
          title: Row(children: [
            _ModeTab(label: 'Mês',    active: !useRange, onTap: () => setSt(()=> useRange = false)),
            const SizedBox(width: 8),
            _ModeTab(label: 'Período', active: useRange,  onTap: () => setSt(()=> useRange = true)),
          ]),
          content: useRange
              // ── Aba Período personalizado ──
              ? Column(mainAxisSize: MainAxisSize.min, children: [
                  _DatePickRow(
                    label: 'De',
                    value: _fmt(tempFrom),
                    onTap: () async {
                      final picked = await showDatePicker(
                        context: ctx,
                        initialDate: tempFrom,
                        firstDate: DateTime(2020),
                        lastDate: DateTime(2030),
                        builder: (c, child) => Theme(
                          data: Theme.of(c).copyWith(
                            colorScheme: const ColorScheme.dark(primary: kPurple)),
                          child: child!),
                      );
                      if (picked != null) setSt(() => tempFrom = picked);
                    },
                  ),
                  const SizedBox(height: 10),
                  _DatePickRow(
                    label: 'Até',
                    value: _fmt(tempTo),
                    onTap: () async {
                      final picked = await showDatePicker(
                        context: ctx,
                        initialDate: tempTo,
                        firstDate: DateTime(2020),
                        lastDate: DateTime(2030),
                        builder: (c, child) => Theme(
                          data: Theme.of(c).copyWith(
                            colorScheme: const ColorScheme.dark(primary: kPurple)),
                          child: child!),
                      );
                      if (picked != null) setSt(() => tempTo = picked);
                    },
                  ),
                ])
              // ── Aba Mês específico ──
              : Column(mainAxisSize: MainAxisSize.min, children: [
                  Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                    IconButton(
                      icon: const Icon(Icons.chevron_left),
                      onPressed: () => setSt(() {
                        if (tempMonth == 1) { tempMonth = 12; tempYear--; }
                        else tempMonth--;
                      }),
                    ),
                    Text('${_months[tempMonth - 1]} $tempYear',
                        style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
                    IconButton(
                      icon: const Icon(Icons.chevron_right),
                      onPressed: () => setSt(() {
                        if (tempMonth == 12) { tempMonth = 1; tempYear++; }
                        else tempMonth++;
                      }),
                    ),
                  ]),
                ]),
          actions: [
            TextButton(
              onPressed: () {
                Navigator.pop(ctx);
                setState(() {
                  _filterYear = null; _filterMonth = null;
                  _filterDateFrom = null; _filterDateTo = null;
                });
                _load();
              },
              child: const Text('Ver tudo', style: TextStyle(color: kMuted)),
            ),
            TextButton(
              onPressed: () {
                Navigator.pop(ctx);
                if (useRange) {
                  setState(() {
                    _filterDateFrom = _iso(tempFrom);
                    _filterDateTo   = _iso(tempTo);
                    _filterYear = null; _filterMonth = null;
                  });
                } else {
                  setState(() {
                    _filterYear = tempYear; _filterMonth = tempMonth;
                    _filterDateFrom = null; _filterDateTo = null;
                  });
                }
                _load();
              },
              child: const Text('Aplicar', style: TextStyle(color: kPurple)),
            ),
          ],
        );
      }),
    );
  }

  // ── Agrupamento de status ─────────────────────────────────
  _Groups _group(List<Transaction> txs) {
    final today    = DateTime.now();
    final todayOnly = DateTime(today.year, today.month, today.day);
    final paid = <Transaction>[], overdue = <Transaction>[],
          upcoming = <Transaction>[], noStatus = <Transaction>[];
    for (final tx in txs) {
      if (tx.isPaid == true) {
        paid.add(tx);
      } else if (tx.isPaid == false) {
        final d = DateTime.tryParse(tx.date);
        if (d != null && DateTime(d.year, d.month, d.day).isAfter(todayOnly)) {
          upcoming.add(tx);
        } else {
          overdue.add(tx);
        }
      } else {
        noStatus.add(tx);
      }
    }
    return _Groups(paid: paid, overdue: overdue, upcoming: upcoming, noStatus: noStatus);
  }

  // ── Filtragem combinada ───────────────────────────────────
  List<Transaction> get _filtered {
    var list = _all;
    // filtro de categoria
    if (_categoryFilter != null) {
      list = list.where((tx) => tx.categoryId == _categoryFilter).toList();
    }
    // filtro de status
    final today    = DateTime.now();
    final todayOnly = DateTime(today.year, today.month, today.day);
    switch (_statusFilter) {
      case _StatusFilter.paid:
        list = list.where((tx) => tx.isPaid == true).toList();
      case _StatusFilter.overdue:
        list = list.where((tx) {
          if (tx.isPaid != false) return false;
          final d = DateTime.tryParse(tx.date);
          return d == null || !DateTime(d.year, d.month, d.day).isAfter(todayOnly);
        }).toList();
      case _StatusFilter.upcoming:
        list = list.where((tx) {
          if (tx.isPaid != false) return false;
          final d = DateTime.tryParse(tx.date);
          return d != null && DateTime(d.year, d.month, d.day).isAfter(todayOnly);
        }).toList();
      case _StatusFilter.noStatus:
        list = list.where((tx) => tx.isPaid == null).toList();
      case _StatusFilter.all:
        break;
    }
    return list;
  }

  // ── Categorias disponíveis nos dados ─────────────────────
  List<({String id, String name, String icon})> get _availableCategories {
    final seen = <String>{};
    final result = <({String id, String name, String icon})>[];
    for (final tx in _all) {
      if (tx.categoryId != null && !seen.contains(tx.categoryId)) {
        seen.add(tx.categoryId!);
        result.add((
          id: tx.categoryId!,
          name: tx.categoryName ?? tx.categoryId!,
          icon: tx.categoryIcon ?? '',
        ));
      }
    }
    return result;
  }

  // ── Dados para gráfico de pizza (por categoria) ───────────
  Map<String, double> get _categoryTotals {
    final map = <String, double>{};
    for (final tx in _all) {
      final key = tx.categoryName ?? 'Sem categoria';
      map[key] = (map[key] ?? 0) + tx.amount;
    }
    return Map.fromEntries(
        map.entries.toList()..sort((a, b) => b.value.compareTo(a.value)));
  }

  String _fmtDate(String iso) {
    final d = DateTime.tryParse(iso);
    if (d == null) return iso;
    return '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}/${d.year}';
  }

  String get _periodLabel {
    if (_filterDateFrom != null && _filterDateTo != null) {
      return '${_fmtDate(_filterDateFrom!)} – ${_fmtDate(_filterDateTo!)}';
    }
    if (_filterYear == null || _filterMonth == null) return 'Todo o histórico';
    return '${_months[_filterMonth! - 1]} $_filterYear';
  }

  @override
  Widget build(BuildContext context) {
    final fmt    = NumberFormat.currency(locale: 'pt_BR', symbol: 'R\$');
    final groups = _group(_all);
    final shown  = _filtered;
    final total  = _all.fold(0.0, (s, tx) => s + tx.amount);

    return Scaffold(
      backgroundColor: kBg,
      appBar: AppBar(
        backgroundColor: kBg,
        title: Text(widget.card.name,
            style: const TextStyle(fontWeight: FontWeight.w700)),
        actions: [
          TextButton.icon(
            onPressed: _pickMonth,
            icon: const Icon(Icons.calendar_today_outlined, size: 16, color: kPurple),
            label: Text(_periodLabel,
                style: const TextStyle(color: kPurple, fontSize: 13)),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator(color: kPurple))
          : _all.isEmpty
              ? const Center(
                  child: Text('Nenhum lançamento neste período.',
                      style: TextStyle(color: kMuted)))
              : ListView(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
                  children: [
                    // ── Resumo de status ──
                    Card(
                      color: kCard,
                      margin: const EdgeInsets.only(bottom: 8),
                      child: Padding(
                        padding: const EdgeInsets.all(14),
                        child: Row(children: [
                          Expanded(child: _SummaryTile(
                            label: 'Pago',
                            amount: groups.paid.fold(0.0, (s, t) => s + t.amount),
                            color: kGreen,
                          )),
                          Container(width: 1, height: 36, color: kBorder),
                          Expanded(child: _SummaryTile(
                            label: 'Em aberto',
                            amount: groups.overdue.fold(0.0, (s, t) => s + t.amount),
                            color: kRed,
                          )),
                          Container(width: 1, height: 36, color: kBorder),
                          Expanded(child: _SummaryTile(
                            label: 'A vencer',
                            amount: groups.upcoming.fold(0.0, (s, t) => s + t.amount),
                            color: kOrange,
                          )),
                        ]),
                      ),
                    ),

                    // ── Seção de gráficos (expansível) ──
                    Card(
                      color: kCard,
                      margin: const EdgeInsets.only(bottom: 8),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(12),
                        onTap: () => setState(() => _showCharts = !_showCharts),
                        child: Column(children: [
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                            child: Row(children: [
                              const Icon(Icons.bar_chart_outlined, color: kPurple, size: 18),
                              const SizedBox(width: 8),
                              const Expanded(child: Text('Gráficos',
                                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600))),
                              Icon(
                                _showCharts ? Icons.expand_less : Icons.expand_more,
                                color: kMuted, size: 20),
                            ]),
                          ),
                          if (_showCharts)
                            _ChartsView(
                              categoryTotals: _categoryTotals,
                              groups: groups,
                              fmt: fmt,
                            ),
                        ]),
                      ),
                    ),

                    // ── Filtro de status (chips) ──
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Row(children: [
                        _StatusChip(label: 'Todos',      active: _statusFilter == _StatusFilter.all,      onTap: () => setState(() => _statusFilter = _StatusFilter.all)),
                        _StatusChip(label: 'A vencer',   active: _statusFilter == _StatusFilter.upcoming,  color: kOrange, onTap: () => setState(() => _statusFilter = _StatusFilter.upcoming)),
                        _StatusChip(label: 'Vencido',    active: _statusFilter == _StatusFilter.overdue,   color: kRed,    onTap: () => setState(() => _statusFilter = _StatusFilter.overdue)),
                        _StatusChip(label: 'Pago',       active: _statusFilter == _StatusFilter.paid,      color: kGreen,  onTap: () => setState(() => _statusFilter = _StatusFilter.paid)),
                        _StatusChip(label: 'Sem status', active: _statusFilter == _StatusFilter.noStatus,  color: kMuted,  onTap: () => setState(() => _statusFilter = _StatusFilter.noStatus)),
                      ]),
                    ),

                    // ── Filtro de categoria ──
                    if (_availableCategories.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: Row(children: [
                            _CatChip(label: 'Todas', icon: '', active: _categoryFilter == null,
                                onTap: () => setState(() => _categoryFilter = null)),
                            ..._availableCategories.map((c) => _CatChip(
                              label: c.name, icon: c.icon,
                              active: _categoryFilter == c.id,
                              onTap: () => setState(() =>
                                  _categoryFilter = _categoryFilter == c.id ? null : c.id),
                            )),
                          ]),
                        ),
                      ),

                    // ── Lista filtrada por grupo ──
                    if (shown.isEmpty)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 24),
                        child: Center(child: Text('Nenhum lançamento neste filtro.',
                            style: TextStyle(color: kMuted))),
                      )
                    else ..._buildGroupedList(shown, fmt),

                    // ── Total geral ──
                    Padding(
                      padding: const EdgeInsets.only(top: 16),
                      child: Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                        const Text('Total do período: ',
                            style: TextStyle(color: kMuted, fontSize: 13)),
                        Text(fmt.format(total),
                            style: const TextStyle(fontWeight: FontWeight.w700, color: kRed)),
                      ]),
                    ),
                  ],
                ),
    );
  }

  List<Widget> _buildGroupedList(List<Transaction> shown, NumberFormat fmt) {
    final today    = DateTime.now();
    final todayOnly = DateTime(today.year, today.month, today.day);
    final paid = <Transaction>[], overdue = <Transaction>[],
          upcoming = <Transaction>[], noStatus = <Transaction>[];
    for (final tx in shown) {
      if (tx.isPaid == true) {
        paid.add(tx);
      } else if (tx.isPaid == false) {
        final d = DateTime.tryParse(tx.date);
        if (d != null && DateTime(d.year, d.month, d.day).isAfter(todayOnly)) {
          upcoming.add(tx);
        } else {
          overdue.add(tx);
        }
      } else {
        noStatus.add(tx);
      }
    }
    return [
      if (overdue.isNotEmpty) ...[
        _GroupHeader('Em aberto / Vencido', kRed, overdue.length),
        ...overdue.map((tx) => _TxCard(tx: tx, overdue: true, onTap: () => _openTxDetail(tx))),
      ],
      if (upcoming.isNotEmpty) ...[
        _GroupHeader('A vencer', kOrange, upcoming.length),
        ...upcoming.map((tx) => _TxCard(tx: tx, onTap: () => _openTxDetail(tx))),
      ],
      if (paid.isNotEmpty) ...[
        _GroupHeader('Pago', kGreen, paid.length),
        ...paid.map((tx) => _TxCard(tx: tx, onTap: () => _openTxDetail(tx))),
      ],
      if (noStatus.isNotEmpty) ...[
        _GroupHeader('Sem status', kMuted, noStatus.length),
        ...noStatus.map((tx) => _TxCard(tx: tx, onTap: () => _openTxDetail(tx))),
      ],
    ];
  }
}

class _Groups {
  final List<Transaction> paid, overdue, upcoming, noStatus;
  const _Groups({required this.paid, required this.overdue,
      required this.upcoming, required this.noStatus});
}

// ── Chip de status ────────────────────────────────────────────
class _StatusChip extends StatelessWidget {
  final String label;
  final bool active;
  final Color color;
  final VoidCallback onTap;
  const _StatusChip({
    required this.label, required this.active,
    required this.onTap, this.color = kPurple,
  });
  @override
  Widget build(BuildContext context) => GestureDetector(
    onTap: onTap,
    child: Container(
      margin: const EdgeInsets.only(right: 6),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: active ? color.withOpacity(0.18) : kCard,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: active ? color.withOpacity(0.5) : kBorder),
      ),
      child: Text(label,
          style: TextStyle(fontSize: 12,
              color: active ? color : kMuted,
              fontWeight: active ? FontWeight.w600 : FontWeight.normal)),
    ),
  );
}

// ── Chip de categoria ─────────────────────────────────────────
class _CatChip extends StatelessWidget {
  final String label, icon;
  final bool active;
  final VoidCallback onTap;
  const _CatChip({required this.label, required this.icon,
      required this.active, required this.onTap});
  @override
  Widget build(BuildContext context) => GestureDetector(
    onTap: onTap,
    child: Container(
      margin: const EdgeInsets.only(right: 6),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: active ? kPurple.withOpacity(0.15) : kCard,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: active ? kPurple.withOpacity(0.4) : kBorder),
      ),
      child: Text(label,
          style: TextStyle(fontSize: 11,
              color: active ? kPurple : kMuted,
              fontWeight: active ? FontWeight.w600 : FontWeight.normal)),
    ),
  );
}

// ── Aba de modo no diálogo de período ─────────────────────────
class _ModeTab extends StatelessWidget {
  final String label;
  final bool active;
  final VoidCallback onTap;
  const _ModeTab({required this.label, required this.active, required this.onTap});
  @override
  Widget build(BuildContext context) => GestureDetector(
    onTap: onTap,
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      decoration: BoxDecoration(
        color: active ? kPurple.withOpacity(0.18) : Colors.transparent,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: active ? kPurple.withOpacity(0.5) : kBorder),
      ),
      child: Text(label,
          style: TextStyle(
              fontSize: 13, color: active ? kPurple : kMuted,
              fontWeight: active ? FontWeight.w700 : FontWeight.normal)),
    ),
  );
}

// ── Linha de seleção de data ───────────────────────────────────
class _DatePickRow extends StatelessWidget {
  final String label, value;
  final VoidCallback onTap;
  const _DatePickRow({required this.label, required this.value, required this.onTap});
  @override
  Widget build(BuildContext context) => InkWell(
    onTap: onTap,
    borderRadius: BorderRadius.circular(8),
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: kCard, borderRadius: BorderRadius.circular(8),
        border: Border.all(color: kBorder),
      ),
      child: Row(children: [
        Text(label, style: const TextStyle(color: kMuted, fontSize: 13)),
        const SizedBox(width: 10),
        Expanded(child: Text(value,
            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14))),
        const Icon(Icons.calendar_today_outlined, size: 16, color: kMuted),
      ]),
    ),
  );
}

// ─────────────────────────────────────────────────────────────
// _ChartsView — gráficos do cartão
// ─────────────────────────────────────────────────────────────

class _ChartsView extends StatefulWidget {
  final Map<String, double> categoryTotals;
  final _Groups groups;
  final NumberFormat fmt;
  const _ChartsView({
    required this.categoryTotals,
    required this.groups,
    required this.fmt,
  });
  @override
  State<_ChartsView> createState() => _ChartsViewState();
}

class _ChartsViewState extends State<_ChartsView> {
  int? _touchedIndex;

  // Paleta de cores cíclica para categorias
  static const _palette = [
    kPurple, kGreen, kOrange, Color(0xFF06B6D4), Color(0xFFF472B6),
    Color(0xFFF59E0B), Color(0xFF10B981), Color(0xFF8B5CF6), Color(0xFFEF4444),
    Color(0xFF3B82F6),
  ];

  @override
  Widget build(BuildContext context) {
    final fmt    = widget.fmt;
    final totals = widget.categoryTotals;
    final grand  = totals.values.fold(0.0, (s, v) => s + v);

    return Padding(
      padding: const EdgeInsets.fromLTRB(0, 4, 0, 8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        // ── Gráfico de pizza — por categoria ─────────────
        if (totals.isNotEmpty) ...[
          const Padding(
            padding: EdgeInsets.only(bottom: 8),
            child: Text('Por categoria',
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
          ),
          Card(
            color: kCard,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(children: [
                SizedBox(
                  height: 200,
                  child: PieChart(
                    PieChartData(
                      pieTouchData: PieTouchData(
                        touchCallback: (evt, resp) {
                          setState(() {
                            _touchedIndex = resp?.touchedSection?.touchedSectionIndex;
                          });
                        },
                      ),
                      sectionsSpace: 2,
                      centerSpaceRadius: 44,
                      sections: totals.entries.toList().asMap().entries.map((e) {
                        final idx   = e.key;
                        final entry = e.value;
                        final pct   = grand > 0 ? (entry.value / grand * 100) : 0.0;
                        final isTouched = idx == _touchedIndex;
                        return PieChartSectionData(
                          color: _palette[idx % _palette.length],
                          value: entry.value,
                          title: isTouched ? '${pct.toStringAsFixed(1)}%' : '',
                          radius: isTouched ? 68 : 56,
                          titleStyle: const TextStyle(
                              fontSize: 11, fontWeight: FontWeight.w700,
                              color: Colors.white),
                        );
                      }).toList(),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                // Legenda
                ...totals.entries.toList().asMap().entries.map((e) {
                  final idx   = e.key;
                  final entry = e.value;
                  final pct   = grand > 0 ? entry.value / grand * 100 : 0.0;
                  return Padding(
                    padding: const EdgeInsets.symmetric(vertical: 3),
                    child: Row(children: [
                      Container(
                        width: 10, height: 10,
                        decoration: BoxDecoration(
                          color: _palette[idx % _palette.length],
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(child: Text(entry.key,
                          style: const TextStyle(fontSize: 12))),
                      Text('${pct.toStringAsFixed(1)}%',
                          style: const TextStyle(fontSize: 11, color: kMuted)),
                      const SizedBox(width: 8),
                      Text(fmt.format(entry.value),
                          style: const TextStyle(
                              fontSize: 12, fontWeight: FontWeight.w600)),
                    ]),
                  );
                }),
              ]),
            ),
          ),
          const SizedBox(height: 16),
        ],

        // ── Gráfico de barras — status ────────────────────
        Card(
          color: kCard,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('Distribuição por status',
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
              const SizedBox(height: 16),
              SizedBox(
                height: 160,
                child: BarChart(
                  BarChartData(
                    alignment: BarChartAlignment.spaceAround,
                    maxY: [
                      widget.groups.paid.fold(0.0, (s, t) => s + t.amount),
                      widget.groups.overdue.fold(0.0, (s, t) => s + t.amount),
                      widget.groups.upcoming.fold(0.0, (s, t) => s + t.amount),
                    ].fold(0.0, (a, b) => a > b ? a : b) * 1.2 + 1,
                    barTouchData: BarTouchData(
                      touchTooltipData: BarTouchTooltipData(
                        getTooltipItem: (group, gi, rod, ri) => BarTooltipItem(
                          fmt.format(rod.toY),
                          const TextStyle(color: Colors.white, fontSize: 11),
                        ),
                      ),
                    ),
                    titlesData: FlTitlesData(
                      leftTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                      topTitles:  const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                      rightTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                      bottomTitles: AxisTitles(sideTitles: SideTitles(
                        showTitles: true,
                        getTitlesWidget: (val, _) {
                          const labels = ['Pago', 'Vencido', 'A vencer'];
                          if (val.toInt() < labels.length) {
                            return Padding(
                              padding: const EdgeInsets.only(top: 4),
                              child: Text(labels[val.toInt()],
                                  style: const TextStyle(fontSize: 10, color: kMuted)),
                            );
                          }
                          return const SizedBox.shrink();
                        },
                      )),
                    ),
                    gridData: const FlGridData(show: false),
                    borderData: FlBorderData(show: false),
                    barGroups: [
                      BarChartGroupData(x: 0, barRods: [BarChartRodData(
                        toY: widget.groups.paid.fold(0.0, (s, t) => s + t.amount),
                        color: kGreen, width: 32, borderRadius: BorderRadius.circular(4))]),
                      BarChartGroupData(x: 1, barRods: [BarChartRodData(
                        toY: widget.groups.overdue.fold(0.0, (s, t) => s + t.amount),
                        color: kRed, width: 32, borderRadius: BorderRadius.circular(4))]),
                      BarChartGroupData(x: 2, barRods: [BarChartRodData(
                        toY: widget.groups.upcoming.fold(0.0, (s, t) => s + t.amount),
                        color: kOrange, width: 32, borderRadius: BorderRadius.circular(4))]),
                    ],
                  ),
                ),
              ),
            ]),
          ),
        ),
      ]),
    );
  }
}

class _SummaryTile extends StatelessWidget {
  final String label;
  final double amount;
  final Color color;
  const _SummaryTile({required this.label, required this.amount, required this.color});

  @override
  Widget build(BuildContext context) {
    final fmt = NumberFormat.currency(locale: 'pt_BR', symbol: 'R\$');
    return Column(children: [
      Text(label, style: const TextStyle(fontSize: 11, color: kMuted)),
      const SizedBox(height: 4),
      Text(fmt.format(amount),
          style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: color)),
    ]);
  }
}

class _GroupHeader extends StatelessWidget {
  final String label;
  final Color color;
  final int count;
  const _GroupHeader(this.label, this.color, this.count);
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 12, 4, 6),
    child: Row(children: [
      Container(width: 3, height: 14, color: color,
          margin: const EdgeInsets.only(right: 8)),
      Text(label,
          style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700,
              color: color, letterSpacing: 0.4)),
      const SizedBox(width: 6),
      Text('($count)',
          style: const TextStyle(fontSize: 11, color: kMuted)),
    ]),
  );
}

class _TxCard extends StatelessWidget {
  final Transaction tx;
  final bool overdue;
  final VoidCallback onTap;
  const _TxCard({required this.tx, this.overdue = false, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final fmt     = NumberFormat.currency(locale: 'pt_BR', symbol: 'R\$');
    final dateStr = _fmtDate(tx.date);
    final purStr  = tx.purchaseDate != null ? _fmtDate(tx.purchaseDate!) : null;

    return Card(
      color: overdue ? kRed.withOpacity(0.07) : kCard,
      margin: const EdgeInsets.symmetric(vertical: 3),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Row(children: [
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(tx.description ?? '—',
                  style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                  maxLines: 1, overflow: TextOverflow.ellipsis),
              const SizedBox(height: 2),
              Row(children: [
                if (purStr != null) ...[
                  const Icon(Icons.shopping_bag_outlined, size: 11, color: kMuted),
                  const SizedBox(width: 3),
                  Text('compra $purStr', style: const TextStyle(fontSize: 11, color: kMuted)),
                  const SizedBox(width: 8),
                ],
                const Icon(Icons.event_outlined, size: 11, color: kMuted),
                const SizedBox(width: 3),
                Text('venc. $dateStr', style: TextStyle(
                    fontSize: 11,
                    color: overdue ? kRed : kMuted,
                    fontWeight: overdue ? FontWeight.w600 : null)),
              ]),
              if (tx.categoryName != null)
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text('${tx.categoryIcon ?? ''} ${tx.categoryName}',
                      style: const TextStyle(fontSize: 11, color: kMuted)),
                ),
            ])),
            Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
              Text(fmt.format(tx.amount),
                  style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: kRed)),
              const SizedBox(height: 4),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: _statusColor(tx).withOpacity(0.12),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(tx.paymentLabel ?? 'Sem status',
                    style: TextStyle(fontSize: 10, color: _statusColor(tx), fontWeight: FontWeight.w600)),
              ),
            ]),
          ]),
        ),
      ),
    );
  }

  Color _statusColor(Transaction tx) {
    if (tx.isPaid == true) return kGreen;
    if (tx.isPaid == false) return overdue ? kRed : kOrange;
    return kMuted;
  }

  String _fmtDate(String iso) {
    final d = DateTime.tryParse(iso);
    if (d == null) return iso;
    return '${d.day.toString().padLeft(2,'0')}/${d.month.toString().padLeft(2,'0')}/${d.year}';
  }
}
