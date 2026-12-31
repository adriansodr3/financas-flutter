import 'package:flutter/material.dart';
import '../models/models.dart';
import '../models/tx_filter.dart';
import '../theme.dart';
import 'widgets.dart';

/// Campo de busca com filtros rápidos para a lista de lançamentos do mês.
class TxSearchBar extends StatefulWidget {
  final TxFilter filter;
  final List<Transaction> all, found;
  final ValueChanged<TxFilter> onChanged;
  const TxSearchBar({
    super.key, required this.filter, required this.all,
    required this.found, required this.onChanged,
  });

  @override
  State<TxSearchBar> createState() => _TxSearchBarState();
}

class _TxSearchBarState extends State<TxSearchBar> {
  late final _ctrl = TextEditingController(text: widget.filter.query);
  final _focus = FocusNode();
  late bool _showChips = widget.filter.hasChips;

  @override
  void initState() {
    super.initState();
    _focus.addListener(_onFocus);
  }

  @override
  void didUpdateWidget(TxSearchBar old) {
    super.didUpdateWidget(old);
    if (widget.filter.query != _ctrl.text) _ctrl.text = widget.filter.query;
  }

  @override
  void dispose() {
    _focus.dispose();
    _ctrl.dispose();
    super.dispose();
  }

  /// Sobe o campo para o topo: sem isso o teclado cobriria os resultados.
  void _onFocus() {
    setState(() {});
    if (!_focus.hasFocus) return;
    Future.delayed(const Duration(milliseconds: 350), () {
      if (mounted && _focus.hasFocus && Scrollable.maybeOf(context) != null) {
        Scrollable.ensureVisible(context, duration: const Duration(milliseconds: 200));
      }
    });
  }

  Widget _chip(String label, bool selected, VoidCallback onTap) => Padding(
    padding: const EdgeInsets.only(right: 8),
    child: FilterChip(
      label: Text(label, style: TextStyle(fontSize: 12, color: selected ? Colors.white : kText)),
      selected: selected, showCheckmark: false,
      backgroundColor: kCard, selectedColor: kPurple,
      side: BorderSide(color: selected ? kPurple : kBorder),
      shape: const StadiumBorder(),
      onSelected: (_) => onTap(),
    ),
  );

  List<Widget> _chips() {
    final filter = widget.filter;
    // Só o que existe no mês, mais o que já estiver marcado.
    final cards = <String, String>{
      for (final tx in widget.all)
        if (tx.creditCardId != null) tx.creditCardId!: tx.creditCardName ?? 'Cartão',
    };
    final names = cards.entries.toList()..sort((a, b) => a.value.compareTo(b.value));
    return [
      for (final tag in TxTag.values)
        if (filter.tags.contains(tag) || widget.all.any(tag.matches))
          _chip(tag.label, filter.tags.contains(tag),
              () => widget.onChanged(filter.toggleTag(tag))),
      for (final card in names)
        _chip('💳 ${card.value}', filter.cardIds.contains(card.key),
            () => widget.onChanged(filter.toggleCard(card.key))),
      for (final id in filter.cardIds.where((id) => !cards.containsKey(id)))
        _chip('💳 Cartão sem uso no mês', true, () => widget.onChanged(filter.toggleCard(id))),
    ];
  }

  String get _summary {
    var income = 0, expense = 0;
    for (final tx in widget.found) {
      final cents = (tx.amount * 100).round();
      tx.isExpense ? expense += cents : income += cents;
    }
    final count = widget.found.length;
    return [
      '$count de ${widget.all.length} lançamentos',
      if (expense > 0) 'saídas ${fmtCurrency(expense / 100)}',
      if (income > 0) 'entradas ${fmtCurrency(income / 100)}',
    ].join('  •  ');
  }

  @override
  Widget build(BuildContext context) {
    final filter = widget.filter;
    final radius = BorderRadius.circular(14);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      TextField(
        controller: _ctrl,
        focusNode: _focus,
        textInputAction: TextInputAction.search,
        autocorrect: false,
        style: TextStyle(fontSize: 15, color: kText),
        onChanged: (value) => widget.onChanged(widget.filter.withQuery(value)),
        onTapOutside: (_) => _focus.unfocus(),
        decoration: InputDecoration(
          hintText: 'Descrição, cartão, categoria, valor…',
          hintStyle: TextStyle(fontSize: 14, color: kMuted),
          isDense: true,
          contentPadding: const EdgeInsets.symmetric(vertical: 14),
          prefixIcon: Icon(Icons.search_rounded, size: 22, color: _focus.hasFocus ? kPurple : kMuted),
          suffixIcon: Row(mainAxisSize: MainAxisSize.min, children: [
            if (filter.query.isNotEmpty)
              IconButton(
                tooltip: 'Limpar texto', visualDensity: VisualDensity.compact,
                icon: Icon(Icons.close_rounded, size: 20, color: kMuted),
                onPressed: () => widget.onChanged(filter.withQuery(''))),
            IconButton(
              tooltip: _showChips ? 'Ocultar filtros' : 'Mostrar filtros',
              icon: Badge(
                isLabelVisible: filter.hasChips, backgroundColor: kPurple,
                label: Text('${filter.tags.length + filter.cardIds.length}'),
                child: Icon(Icons.tune_rounded, size: 20,
                    color: _showChips || filter.hasChips ? kPurple : kMuted)),
              onPressed: () => setState(() => _showChips = !_showChips)),
            const SizedBox(width: 4),
          ]),
          enabledBorder: OutlineInputBorder(borderRadius: radius, borderSide: BorderSide(color: kBorder)),
          focusedBorder: OutlineInputBorder(borderRadius: radius, borderSide: BorderSide(color: kPurple, width: 1.5)),
        ),
      ),
      if (_showChips)
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.only(top: 8),
          child: Row(children: _chips())),
      if (filter.isActive)
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
          child: Text(_summary, style: TextStyle(fontSize: 12, color: kTextDim))),
      const SizedBox(height: 10),
    ]);
  }
}

/// Aviso de busca sem resultado, com saída direta.
class TxSearchEmpty extends StatelessWidget {
  final VoidCallback onClear;
  const TxSearchEmpty({super.key, required this.onClear});

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 24),
    child: Column(mainAxisSize: MainAxisSize.min, children: [
      Icon(Icons.search_off_rounded, size: 40, color: kMuted),
      const SizedBox(height: 8),
      Text('Nenhum lançamento deste mês combina com a busca.',
          textAlign: TextAlign.center, style: TextStyle(color: kMuted)),
      TextButton(onPressed: onClear, child: const Text('Limpar busca')),
    ]),
  );
}
