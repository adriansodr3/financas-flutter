import 'models.dart';

enum TxTag {
  unpaid('A pagar'), paid('Pagos'),
  fixed('Fixos'), installment('Parcelas'), receipt('Com comprovante');

  final String label;
  const TxTag(this.label);

  bool matches(Transaction tx) => switch (this) {
        TxTag.unpaid => tx.isExpense && tx.isPaid != true,
        TxTag.paid => tx.isExpense && tx.isPaid == true,
        TxTag.fixed => tx.isFixed,
        TxTag.installment => tx.installmentId != null,
        TxTag.receipt => tx.receiptCount > 0,
      };
}

/// Minúsculas e sem acento, para "cafe" encontrar "Café".
String foldText(String text) {
  const from = 'áàâãäéèêëíìîïóòôõöúùûüçñ';
  const to = 'aaaaaeeeeiiiiooooouuuucn';
  final out = StringBuffer();
  for (final char in text.toLowerCase().split('')) {
    final i = from.indexOf(char);
    out.write(i < 0 ? char : to[i]);
  }
  return out.toString();
}

/// Busca e filtros rápidos aplicados aos lançamentos do mês aberto.
class TxFilter {
  final String query;
  final Set<TxTag> tags;
  final Set<String> cardIds;
  const TxFilter({this.query = '', this.tags = const {}, this.cardIds = const {}});

  bool get hasChips => tags.isNotEmpty || cardIds.isNotEmpty;
  bool get isActive => query.trim().isNotEmpty || hasChips;

  TxFilter withQuery(String value) =>
      TxFilter(query: value, tags: tags, cardIds: cardIds);
  TxFilter toggleTag(TxTag tag) =>
      TxFilter(query: query, tags: _toggle(tags, tag), cardIds: cardIds);
  TxFilter toggleCard(String id) =>
      TxFilter(query: query, tags: tags, cardIds: _toggle(cardIds, id));

  static Set<T> _toggle<T>(Set<T> set, T value) =>
      set.contains(value) ? ({...set}..remove(value)) : {...set, value};

  List<Transaction> apply(List<Transaction> txs) {
    if (!isActive) return txs;
    final terms = foldText(query).split(RegExp(r'\s+'))
        .where((t) => t.isNotEmpty && t != r'r$').toList();
    return txs.where((tx) => _matchesChips(tx) && _matchesText(tx, terms)).toList();
  }

  /// Opções do mesmo grupo se somam (este OU aquele cartão); grupos se combinam.
  bool _matchesChips(Transaction tx) {
    const groups = [
      {TxTag.unpaid, TxTag.paid}, {TxTag.fixed, TxTag.installment}, {TxTag.receipt},
    ];
    for (final group in groups) {
      final chosen = tags.intersection(group);
      if (chosen.isNotEmpty && !chosen.any((tag) => tag.matches(tx))) return false;
    }
    return cardIds.isEmpty || cardIds.contains(tx.creditCardId);
  }

  /// Todas as palavras precisam aparecer, em qualquer campo e ordem.
  static bool _matchesText(Transaction tx, List<String> terms) {
    if (terms.isEmpty) return true;
    final text = foldText([
      tx.description ?? '', tx.categoryName ?? 'Sem categoria', tx.creditCardName ?? '',
    ].join('\n'));
    final kinds = [
      tx.isExpense ? 'despesa' : 'receita', tx.isExpense ? 'saida' : 'entrada',
      if (tx.isFixed) 'fixo', if (tx.installmentId != null) 'parcela',
      if (tx.isCreditCard) 'cartao',
    ];
    return terms.every((term) =>
        text.contains(term) ||
        (term.length >= 3 && kinds.any((kind) => kind.startsWith(term))) ||
        _matchesAmount(tx.amount, term) ||
        _matchesDate(tx.date, term));
  }

  /// "1648", "1.648,3" e "1648.34" encontram R$ 1.648,34; "48" não.
  static bool _matchesAmount(double amount, String term) {
    var number = term.startsWith(r'r$') ? term.substring(2) : term;
    if (!RegExp(r'^\d[\d.,]*$').hasMatch(number)) return false;
    if (!number.contains(',')) {
      number = number.replaceFirstMapped(RegExp(r'\.(\d{1,2})$'), (m) => ',${m[1]}');
    }
    return amount.toStringAsFixed(2).replaceAll('.', ',')
        .startsWith(number.replaceAll('.', ''));
  }

  /// Datas exigem a barra ("13/" ou "13/01"), para número puro valer como valor.
  static bool _matchesDate(String iso, String term) {
    if (!RegExp(r'^\d{1,2}/[\d/]*$').hasMatch(term)) return false;
    final parts = iso.split('-');
    if (parts.length != 3) return false;
    final typed = term.split('/');
    final day = int.parse(parts[2]), month = int.parse(parts[1]);
    if (int.parse(typed[0]) != day) return false;
    if (typed.length > 1 && typed[1].isNotEmpty) {
      final complete = typed.length > 2 || typed[1].length == 2;
      if (complete ? int.parse(typed[1]) != month
          : !('$month'.startsWith(typed[1]) || parts[1].startsWith(typed[1]))) return false;
    }
    return typed.length < 3 || typed[2].isEmpty ||
        parts[0].startsWith(typed[2]) || parts[0].substring(2) == typed[2];
  }
}
