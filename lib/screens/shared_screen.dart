import 'package:flutter/material.dart';
import '../models/models.dart';
import '../models/social.dart';
import '../services/social.dart';
import '../theme.dart';
import '../widgets/share_sheet.dart';
import '../widgets/widgets.dart';
import 'friends_screen.dart' show FriendsGate, notice;

IconData shareIcon(String kind) => const {
      'transaction': Icons.receipt_long_outlined,
      'installment': Icons.view_week_outlined,
      'fixed': Icons.push_pin_outlined,
      'card': Icons.credit_card_outlined,
      'receivable': Icons.swap_horiz,
      'report': Icons.bar_chart_outlined,
    }[kind] ?? Icons.description_outlined;

/// O que você e um amigo compartilharam um com o outro.
class FriendSharesScreen extends StatefulWidget {
  final Friend friend;
  const FriendSharesScreen({super.key, required this.friend});
  @override
  State<FriendSharesScreen> createState() => _FriendSharesScreenState();
}

class _FriendSharesScreenState extends State<FriendSharesScreen> {
  List<SharedItem>? _items;
  bool _failed = false;

  @override
  void initState() { super.initState(); _load(); }

  Future<void> _load() async {
    try {
      final items = await Social.shares(widget.friend.id);
      if (mounted) setState(() { _items = items; _failed = false; });
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  Future<void> _remove(SharedItem item) async {
    final ok = await confirmSheet(context,
      title: item.mine ? 'Parar de compartilhar' : 'Remover da lista',
      body: item.mine ? '${widget.friend.title} deixa de ver "${item.title}" na hora.'
          : '"${item.title}" sai da sua lista.',
      confirmLabel: item.mine ? 'Parar' : 'Remover');
    if (ok != true) return;
    try {
      await Social.unshare(item.id);
    } catch (_) {
      if (mounted) notice(context, 'Não foi possível concluir. Tente novamente.');
    }
    if (mounted) _load();
  }

  Widget _tile(SharedItem item) => Card(margin: const EdgeInsets.symmetric(vertical: 3), child: ListTile(
    leading: Icon(shareIcon(item.kind), color: kPurple),
    title: Text(item.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 14)),
    subtitle: Text(item.subtitle, style: TextStyle(fontSize: 12, color: kMuted)),
    trailing: IconButton(onPressed: () => _remove(item), tooltip: item.mine ? 'Parar de compartilhar' : 'Remover',
      icon: Icon(Icons.close, color: kMuted, size: 20)),
    onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => SharedViewScreen(item: item))),
  ));

  Widget _body(BuildContext context) {
    final items = _items;
    if (items == null) {
      return Center(child: _failed
          ? TextButton(onPressed: _load, child: const Text('Não foi possível carregar. Tentar novamente'))
          : CircularProgressIndicator(color: kPurple));
    }
    final mine = items.where((i) => i.mine).toList(), theirs = items.where((i) => !i.mine).toList();
    if (items.isEmpty) {
      return const EmptyState(icon: Icons.folder_shared_outlined,
        message: 'Nada compartilhado ainda.\nToque em Compartilhar para escolher algo.');
    }
    return RefreshIndicator(onRefresh: _load, color: kPurple, child: ListView(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 88), children: [
        if (theirs.isNotEmpty) ...[SectionHeader('Compartilhado com você'), ...theirs.map(_tile)],
        if (mine.isNotEmpty) ...[SectionHeader('${widget.friend.title} pode ver'), ...mine.map(_tile)],
      ]));
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text('Compartilhados com ${widget.friend.title}', style: const TextStyle(fontSize: 16)),
      bottom: PreferredSize(preferredSize: const Size.fromHeight(1), child: Divider(height: 1, color: kBorder))),
    body: SafeArea(child: FriendsGate(builder: _body)),
    floatingActionButton: FloatingActionButton.extended(
      backgroundColor: kPurple, icon: const Icon(Icons.add), label: const Text('Compartilhar'),
      onPressed: () async {
        if (await pickAndShare(context, widget.friend) && mounted) _load();
      }),
  );
}

/// Visualização de um item compartilhado: dados atuais, sem nenhuma edição.
class SharedViewScreen extends StatefulWidget {
  final SharedItem item;
  const SharedViewScreen({super.key, required this.item});
  @override
  State<SharedViewScreen> createState() => _SharedViewScreenState();
}

class _SharedViewScreenState extends State<SharedViewScreen> {
  Map<String, dynamic>? _data;
  String? _error;
  DateTime? _month;
  bool _loading = true;

  @override
  void initState() { super.initState(); _load(); }

  Future<void> _load() async {
    final month = _month;
    setState(() { _loading = true; _error = null; });
    try {
      final data = await Social.view(widget.item.id, month: month);
      if (!mounted || month != _month) return;
      setState(() {
        _data = data;
        _loading = false;
        if (data['month'] != null) _month = DateTime.parse(data['month'] as String);
      });
    } catch (e) {
      if (mounted && month == _month) setState(() {
        _data = null;
        _loading = false;
        _error = socialError(e, 'Não foi possível carregar. Tente novamente.');
      });
    }
  }

  void _go(int months) {
    final m = _month ?? DateTime.now();
    _month = DateTime(m.year, m.month + months);
    _load();
  }

  static double _num(dynamic v) => (v as num?)?.toDouble() ?? 0;

  Widget _row(String label, String? value, {Color? color}) => value == null || value.isEmpty
      ? const SizedBox.shrink()
      : Padding(padding: const EdgeInsets.symmetric(vertical: 7), child: Row(children: [
          Text(label, style: TextStyle(fontSize: 13, color: kMuted)),
          const SizedBox(width: 16),
          Expanded(child: Text(value, textAlign: TextAlign.right,
            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: color ?? kText))),
        ]));

  Widget _details(Map<String, dynamic> d) {
    final income = d['type'] == 'income';
    final date = d['date'] as String?;
    return Card(child: Padding(padding: const EdgeInsets.all(16), child: Column(children: [
      if (d['kind'] == 'installment') ...[
        _row('Total', fmtCurrency(_num(d['total']))),
        _row('Parcelas', '${d['count']}x de ${fmtCurrency(_num(d['amount']))}'),
        if (d['closed'] == true) _row('Situação', 'Encerrado'),
      ] else if (d['kind'] == 'card') ...[
        _row('Fecha no dia', '${d['closing_day']}'),
        _row('Vence no dia', '${d['billing_day']}'),
      ] else
        _row(d['kind'] == 'fixed' ? 'Valor por mês' : 'Valor', fmtCurrency(_num(d['amount'])),
          color: income ? kGreen : kRed),
      if (d['kind'] == 'receivable') ...[
        _row('Tipo', income ? 'A receber' : 'A pagar'),
        _row('Situação', d['settled'] == true ? 'Concluído' : 'Em aberto',
          color: d['settled'] == true ? kGreen : kOrange),
        _row('Pessoa', d['person'] as String?),
      ],
      if (d['kind'] == 'fixed') ...[
        _row('Tipo', income ? 'Receita' : 'Despesa'),
        if (d['due_day'] != null) _row('Vence no dia', '${d['due_day']}'),
        _row('Situação', d['active'] == true ? 'Ativo' : 'Desativado'),
      ],
      if (date != null) _row(d['kind'] == 'receivable' ? 'Vencimento' : 'Data', fmtDate(date)),
      if (d['kind'] == 'transaction' && !income && d['is_paid'] != null)
        _row('Situação', d['is_paid'] == true ? 'Pago' : 'A pagar', color: d['is_paid'] == true ? kGreen : kOrange),
      _row('Categoria', d['category'] as String?),
      _row('Cartão', d['card'] as String?),
    ])));
  }

  Widget _item(Map t) {
    final income = t['type'] == 'income';
    final details = [
      fmtDate(t['date'] as String),
      if (t['category'] != null) t['category'],
      if (t['card'] != null) t['card'],
      if (!income && t['is_paid'] != null) t['is_paid'] == true ? 'Pago' : 'A pagar',
    ].join('  •  ');
    return Card(margin: const EdgeInsets.symmetric(vertical: 3), child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Row(children: [
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(t['description'] as String, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500)),
          const SizedBox(height: 2),
          Text(details, style: TextStyle(fontSize: 11, color: kMuted)),
        ])),
        const SizedBox(width: 12),
        Text(fmtCurrency(_num(t['amount'])),
          style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: income ? kGreen : kRed)),
      ]),
    ));
  }

  List<Widget> _report(List<Map> items) {
    double sum(String type) => items.where((t) => t['type'] == type).fold(0.0, (s, t) => s + _num(t['amount']));
    final income = sum('income'), expense = sum('expense');
    final byCategory = <String, double>{};
    for (final t in items.where((t) => t['type'] == 'expense')) {
      byCategory.update(t['category'] as String? ?? 'Sem categoria', (v) => v + _num(t['amount']),
          ifAbsent: () => _num(t['amount']));
    }
    final categories = byCategory.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
    return [
      Row(children: [
        Expanded(child: SummaryCard(label: 'RECEITAS', value: income, color: kGreen)),
        const SizedBox(width: 8),
        Expanded(child: SummaryCard(label: 'DESPESAS', value: expense, color: kRed)),
      ]),
      const SizedBox(height: 8),
      SizedBox(width: double.infinity,
        child: SummaryCard(label: 'SALDO DO MÊS', value: income - expense, color: income >= expense ? kGreen : kRed)),
      if (categories.isNotEmpty) ...[
        const SectionHeader('Despesas por categoria'),
        Card(child: Padding(padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8), child: Column(
          children: [for (final c in categories) _row(c.key, fmtCurrency(c.value))]))),
      ],
    ];
  }

  Widget _body(BuildContext context) {
    final d = _data;
    final items = [for (final t in (d?['items'] as List?) ?? const []) t as Map];
    final navigable = d?['navigable'] == true;
    final monthly = widget.item.kind == 'card' || widget.item.kind == 'report';
    return Column(children: [
      if (monthly && _month != null)
        navigable || (d == null && widget.item.month == null)
          ? MonthNav(year: _month!.year, month: _month!.month, onPrev: () => _go(-1), onNext: () => _go(1))
          : Padding(padding: const EdgeInsets.all(14), child: Text(monthLabel(_month!),
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600))),
      Expanded(child: _loading
        ? Center(child: CircularProgressIndicator(color: kPurple))
        : d == null
          ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Column(mainAxisSize: MainAxisSize.min, children: [
              EmptyState(icon: Icons.visibility_off_outlined, message: _error ?? ''),
              TextButton(onPressed: _load, child: const Text('Tentar novamente')),
            ])))
          : RefreshIndicator(onRefresh: _load, color: kPurple, child: ListView(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 32), children: [
                if (d['kind'] == 'report') ..._report(items) else _details(d),
                if (d['kind'] == 'card') ...[
                  const SizedBox(height: 8),
                  SummaryCard(label: 'TOTAL DO MÊS', color: kRed,
                    value: items.fold(0.0, (s, t) => s + _num(t['amount']) * (t['type'] == 'income' ? -1 : 1))),
                ],
                if (d['items'] != null) ...[
                  SectionHeader(d['kind'] == 'installment' ? 'Parcelas' : 'Lançamentos'),
                  if (items.isEmpty) Padding(padding: const EdgeInsets.all(24),
                    child: Text('Nada neste período.', textAlign: TextAlign.center, style: TextStyle(color: kMuted))),
                  ...(d['kind'] == 'installment' ? items.reversed : items).map(_item),
                ],
              ]))),
    ]);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(widget.item.title, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 16)),
        Text(widget.item.mine ? 'Como seu amigo vê' : 'De ${_data?['owner'] ?? '…'}  •  somente leitura',
          style: TextStyle(fontSize: 11, color: kMuted)),
      ]),
      bottom: PreferredSize(preferredSize: const Size.fromHeight(1), child: Divider(height: 1, color: kBorder))),
    body: SafeArea(child: FriendsGate(builder: _body)),
  );
}
