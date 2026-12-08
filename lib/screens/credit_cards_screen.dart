import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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

class CreditCardsScreenState extends State<CreditCardsScreen> {
  List<CreditCard> _cards = [];
  bool _loading = true;
  bool _showArchived = false;

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    if (!mounted) return;
    setState(() => _loading = true);
    try {
      final cards = await DB.getCreditCards(includeArchived: _showArchived);
      if (mounted) setState(() { _cards = cards; _loading = false; });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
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
              : ListView.builder(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 80),
                  itemCount: _cards.length,
                  itemBuilder: (_, i) => _CardTile(
                    card: _cards[i],
                    onTap: () => Navigator.of(context).push(MaterialPageRoute(
                        builder: (_) => CardDetailScreen(card: _cards[i]))),
                    onEdit: () => _openForm(_cards[i]),
                    onArchive: () => _archive(_cards[i]),
                  ),
                ),
      floatingActionButton: FloatingActionButton(
        onPressed: _openForm,
        backgroundColor: kPurple,
        child: const Icon(Icons.add, color: Colors.white),
      ),
    );
  }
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
        subtitle: Text('Vence todo dia ${card.billingDay}',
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
  final _nameCtrl = TextEditingController();
  final _dayCtrl  = TextEditingController();
  bool _loading = false;

  bool get _isEdit => widget.card != null;

  @override
  void initState() {
    super.initState();
    if (_isEdit) {
      _nameCtrl.text = widget.card!.name;
      _dayCtrl.text  = widget.card!.billingDay.toString();
    }
  }

  @override
  void dispose() {
    _nameCtrl.dispose(); _dayCtrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final name = _nameCtrl.text.trim();
    final day  = int.tryParse(_dayCtrl.text.trim());
    if (name.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Informe o nome do cartão.')));
      return;
    }
    if (day == null || day < 1 || day > 31) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Informe o dia de vencimento (1 a 31).')));
      return;
    }
    setState(() => _loading = true);
    try {
      if (_isEdit) {
        await DB.updateCreditCard(id: widget.card!.id, name: name, billingDay: day);
      } else {
        await DB.createCreditCard(name: name, billingDay: day);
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
          TextField(
            controller: _dayCtrl,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            decoration: const InputDecoration(
              labelText: 'Dia de vencimento mensal',
              hintText: '1 a 31',
              helperText: 'Meses sem esse dia usam o último dia do mês.',
            ),
          ),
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
// CardDetailScreen — histórico de um cartão
// ─────────────────────────────────────────────────────────────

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
        year: _filterYear,
        month: _filterMonth,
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
    // Mostra um seletor simples de ano/mês
    final now = DateTime.now();
    int tempYear  = _filterYear  ?? now.year;
    int tempMonth = _filterMonth ?? now.month;

    await showDialog(
      context: context,
      builder: (_) => StatefulBuilder(builder: (ctx, setSt) {
        return AlertDialog(
          backgroundColor: kSurface,
          title: const Text('Filtrar por mês'),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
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
                setState(() { _filterYear = null; _filterMonth = null; });
                _load();
              },
              child: const Text('Ver tudo', style: TextStyle(color: kMuted)),
            ),
            TextButton(
              onPressed: () {
                Navigator.pop(ctx);
                setState(() { _filterYear = tempYear; _filterMonth = tempMonth; });
                _load();
              },
              child: const Text('Aplicar', style: TextStyle(color: kPurple)),
            ),
          ],
        );
      }),
    );
  }

  // Agrupa em 4 grupos
  _Groups _group(List<Transaction> txs) {
    final today = DateTime.now();
    final todayOnly = DateTime(today.year, today.month, today.day);

    final paid      = <Transaction>[];
    final overdue   = <Transaction>[];
    final upcoming  = <Transaction>[];
    final noStatus  = <Transaction>[];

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

  String get _periodLabel {
    if (_filterYear == null || _filterMonth == null) return 'Todo o histórico';
    return '${_months[_filterMonth! - 1]} $_filterYear';
  }

  @override
  Widget build(BuildContext context) {
    final fmt     = NumberFormat.currency(locale: 'pt_BR', symbol: 'R\$');
    final groups  = _group(_all);
    final total   = _all.fold(0.0, (s, tx) => s + tx.amount);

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
              : ListView(padding: const EdgeInsets.fromLTRB(12, 8, 12, 24), children: [
                  // ── Resumo ──
                  Card(
                    color: kCard,
                    margin: const EdgeInsets.only(bottom: 12),
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Row(children: [
                        Expanded(child: _SummaryTile(
                          label: 'Pago',
                          amount: groups.paid.fold(0.0, (s, t) => s + t.amount),
                          color: kGreen,
                        )),
                        Container(width: 1, height: 40, color: kBorder),
                        Expanded(child: _SummaryTile(
                          label: 'Em aberto',
                          amount: groups.overdue.fold(0.0, (s, t) => s + t.amount),
                          color: kRed,
                        )),
                        Container(width: 1, height: 40, color: kBorder),
                        Expanded(child: _SummaryTile(
                          label: 'A vencer',
                          amount: groups.upcoming.fold(0.0, (s, t) => s + t.amount),
                          color: kOrange,
                        )),
                      ]),
                    ),
                  ),
                  if (groups.noStatus.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Text(
                        '${groups.noStatus.length} lançamento(s) sem status '
                        '• ${fmt.format(groups.noStatus.fold(0.0, (s, t) => s + t.amount))}',
                        style: const TextStyle(fontSize: 11, color: kMuted),
                        textAlign: TextAlign.center,
                      ),
                    ),

                  // ── Grupos ──
                  if (groups.overdue.isNotEmpty) ...[
                    _GroupHeader('Em aberto / Vencido', kRed, groups.overdue.length),
                    ...groups.overdue.map((tx) => _TxCard(tx: tx, overdue: true, onTap: () => _openTxDetail(tx))),
                  ],
                  if (groups.upcoming.isNotEmpty) ...[
                    _GroupHeader('A vencer', kOrange, groups.upcoming.length),
                    ...groups.upcoming.map((tx) => _TxCard(tx: tx, onTap: () => _openTxDetail(tx))),
                  ],
                  if (groups.paid.isNotEmpty) ...[
                    _GroupHeader('Pago', kGreen, groups.paid.length),
                    ...groups.paid.map((tx) => _TxCard(tx: tx, onTap: () => _openTxDetail(tx))),
                  ],
                  if (groups.noStatus.isNotEmpty) ...[
                    _GroupHeader('Sem status', kMuted, groups.noStatus.length),
                    ...groups.noStatus.map((tx) => _TxCard(tx: tx, onTap: () => _openTxDetail(tx))),
                  ],

                  // Total
                  Padding(
                    padding: const EdgeInsets.only(top: 16),
                    child: Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                      Text('Total: ', style: const TextStyle(color: kMuted, fontSize: 13)),
                      Text(fmt.format(total),
                          style: const TextStyle(fontWeight: FontWeight.w700, color: kRed)),
                    ]),
                  ),
                ]),
    );
  }
}

class _Groups {
  final List<Transaction> paid, overdue, upcoming, noStatus;
  const _Groups({required this.paid, required this.overdue,
      required this.upcoming, required this.noStatus});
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
