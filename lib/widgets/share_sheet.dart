import 'package:flutter/material.dart';
import '../models/models.dart';
import '../models/social.dart';
import '../screens/friends_screen.dart' show FriendAvatar, notice;
import '../screens/shared_screen.dart' show shareIcon;
import '../services/db.dart';
import '../services/social.dart';
import '../theme.dart';
import 'widgets.dart';

/// Escolhe um amigo e compartilha um item já definido.
Future<void> shareWithFriend(BuildContext context, {required String kind, required String ref, required String title}) async {
  final friend = await showModalBottomSheet<Friend>(context: context, isScrollControlled: true,
    builder: (_) => const _FriendPicker());
  if (friend != null && context.mounted) await _confirmAndShare(context, friend, kind, title, ref: ref);
}

/// Na página do amigo: escolhe o que compartilhar com ele.
Future<bool> pickAndShare(BuildContext context, Friend friend) async {
  final kind = await showModalBottomSheet<String>(context: context, isScrollControlled: true, builder: (ctx) => SafeArea(
    child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
      const Padding(padding: EdgeInsets.all(16),
        child: Text('O que compartilhar?', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700))),
      for (final k in const ['transaction', 'installment', 'fixed', 'card', 'receivable', 'report'])
        ListTile(leading: Icon(shareIcon(k), color: kPurple), title: Text(shareKindLabel(k)),
          onTap: () => Navigator.pop(ctx, k)),
      const SizedBox(height: 8),
    ]))));
  if (kind == null || !context.mounted) return false;
  if (kind != 'report') {
    final item = await Navigator.push<({String id, String title})>(context,
      MaterialPageRoute(builder: (_) => _ItemPicker(kind: kind)));
    if (item == null || !context.mounted) return false;
    return _confirmAndShare(context, friend, kind, item.title, ref: item.id);
  }
  final month = await showModalBottomSheet<(DateTime?,)>(context: context, builder: (_) => const _ReportPeriod());
  if (month == null || !context.mounted) return false;
  return _confirmAndShare(context, friend, kind, shareKindLabel(kind), month: month.$1);
}

Future<bool> _confirmAndShare(BuildContext context, Friend friend, String kind, String title,
    {String? ref, DateTime? month}) async {
  final ok = await confirmSheet(context,
    title: 'Compartilhar "$title"',
    body: '${friend.title} vai ver ${shareScope(kind, month: month)}. '
        'É só visualização e acompanha as mudanças. Você pode parar quando quiser.',
    confirmLabel: 'Compartilhar', confirmColor: kPurple);
  if (ok != true) return false;
  try {
    await Social.share(friend.id, kind, ref: ref, month: month);
    if (context.mounted) notice(context, 'Compartilhado com ${friend.title}.');
    return true;
  } catch (e) {
    if (context.mounted) notice(context, socialError(e, 'Não foi possível compartilhar. Tente novamente.'));
    return false;
  }
}

class _FriendPicker extends StatefulWidget {
  const _FriendPicker();
  @override
  State<_FriendPicker> createState() => _FriendPickerState();
}

class _FriendPickerState extends State<_FriendPicker> {
  late final _friends = Social.overview().then((l) => l.where((f) => f.isFriend).toList());

  @override
  Widget build(BuildContext context) => SafeArea(child: ConstrainedBox(
    constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.7),
    child: Column(mainAxisSize: MainAxisSize.min, children: [
      const Padding(padding: EdgeInsets.all(16),
        child: Text('Compartilhar com', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700))),
      Flexible(child: FutureBuilder<List<Friend>>(future: _friends, builder: (context, snap) {
        if (snap.hasError) return _message('Não foi possível carregar seus amigos. Tente novamente.');
        if (!snap.hasData) return Padding(padding: const EdgeInsets.all(24), child: CircularProgressIndicator(color: kPurple));
        if (snap.data!.isEmpty) return _message('Você ainda não tem amigos no app. Adicione um na aba Amigos.');
        return ListView(shrinkWrap: true, children: [
          for (final f in snap.data!) ListTile(leading: FriendAvatar(f, size: 38), title: Text(f.title),
            onTap: () => Navigator.pop(context, f)),
        ]);
      })),
      const SizedBox(height: 12),
    ])));

  Widget _message(String text) => Padding(padding: const EdgeInsets.fromLTRB(24, 8, 24, 32),
    child: Text(text, textAlign: TextAlign.center, style: TextStyle(color: kMuted)));
}

class _ReportPeriod extends StatefulWidget {
  const _ReportPeriod();
  @override
  State<_ReportPeriod> createState() => _ReportPeriodState();
}

class _ReportPeriodState extends State<_ReportPeriod> {
  var _month = DateTime(DateTime.now().year, DateTime.now().month);

  void _go(int n) => setState(() => _month = DateTime(_month.year, _month.month + n));

  @override
  Widget build(BuildContext context) => SafeArea(child: Padding(
    padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
    child: Column(mainAxisSize: MainAxisSize.min, children: [
      const Text('Relatório completo', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
      const SizedBox(height: 8),
      MonthNav(year: _month.year, month: _month.month, onPrev: () => _go(-1), onNext: () => _go(1)),
      const SizedBox(height: 8),
      SizedBox(width: double.infinity, child: ElevatedButton(
        onPressed: () => Navigator.pop(context, (_month,)), child: const Text('Só este mês'))),
      const SizedBox(height: 8),
      SizedBox(width: double.infinity, child: OutlinedButton(
        onPressed: () => Navigator.pop(context, (null,)),
        style: OutlinedButton.styleFrom(side: BorderSide(color: kBorder), foregroundColor: kText,
          padding: const EdgeInsets.symmetric(vertical: 14)),
        child: const Text('Todos os meses'))),
    ]),
  ));
}

class _ItemPicker extends StatefulWidget {
  final String kind;
  const _ItemPicker({required this.kind});
  @override
  State<_ItemPicker> createState() => _ItemPickerState();
}

class _ItemPickerState extends State<_ItemPicker> {
  var _month = DateTime(DateTime.now().year, DateTime.now().month);
  late var _items = _load();

  Future<List<({String id, String title, String subtitle})>> _load() async => switch (widget.kind) {
    'transaction' => [
      for (final t in await DB.getTransactions(_month.year, _month.month))
        (id: t.id, title: t.description ?? 'Lançamento', subtitle: '${fmtDate(t.date)}  •  ${fmtCurrency(t.amount)}')],
    'installment' => [
      for (final i in await DB.getInstallments())
        (id: i.id, title: i.description, subtitle: '${i.totalParcelas}x de ${fmtCurrency(i.installmentAmount)}')],
    'fixed' => [
      for (final f in await DB.getActiveFixed())
        (id: f.id, title: f.description, subtitle: '${fmtCurrency(f.amount)}/mês')],
    'card' => [
      for (final c in await DB.getCreditCards())
        (id: c.id, title: c.name, subtitle: 'Vence no dia ${c.billingDay}')],
    _ => [
      for (final r in await DB.getReceivables())
        (id: r.id, title: r.description,
          subtitle: '${r.type == 'income' ? 'A receber' : 'A pagar'}  •  ${fmtDate(r.dueDate)}  •  ${fmtCurrency(r.amount)}')],
  };

  void _reload([int months = 0]) => setState(() {
    _month = DateTime(_month.year, _month.month + months);
    _items = _load();
  });

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text('Compartilhar: ${shareKindLabel(widget.kind).toLowerCase()}', style: const TextStyle(fontSize: 16)),
      bottom: PreferredSize(preferredSize: const Size.fromHeight(1), child: Divider(height: 1, color: kBorder))),
    body: SafeArea(child: Column(children: [
      if (widget.kind == 'transaction')
        MonthNav(year: _month.year, month: _month.month, onPrev: () => _reload(-1), onNext: () => _reload(1)),
      Expanded(child: FutureBuilder(future: _items, builder: (context, snap) {
        if (snap.connectionState != ConnectionState.done) {
          return Center(child: CircularProgressIndicator(color: kPurple));
        }
        if (snap.hasError) {
          return Center(child: TextButton(onPressed: _reload,
            child: const Text('Não foi possível carregar. Tentar novamente')));
        }
        final items = snap.data!;
        if (items.isEmpty) return const EmptyState(icon: Icons.inbox_outlined, message: 'Nada para compartilhar aqui.');
        return ListView.builder(padding: const EdgeInsets.fromLTRB(12, 8, 12, 24), itemCount: items.length,
          itemBuilder: (_, i) => Card(margin: const EdgeInsets.symmetric(vertical: 3), child: ListTile(
            leading: Icon(shareIcon(widget.kind), color: kPurple),
            title: Text(items[i].title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 14)),
            subtitle: Text(items[i].subtitle, style: TextStyle(fontSize: 12, color: kMuted)),
            onTap: () => Navigator.pop(context, (id: items[i].id, title: items[i].title)))));
      })),
    ])),
  );
}
