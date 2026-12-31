// ── transactions_screen.dart ──────────────────────────────
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show PostgrestException;
import '../models/models.dart';
import '../models/tx_filter.dart';
import '../models/expense_payment_totals.dart';
import '../services/db.dart';
import '../theme.dart';
import '../utils/amount_input.dart';
import '../widgets/tx_search.dart';
import '../widgets/widgets.dart';
import '../widgets/category_picker.dart';
import '../widgets/share_sheet.dart';
import 'tx_form_sheet.dart';
import 'tx_action_sheet.dart';

class TransactionsScreen extends StatefulWidget {
  const TransactionsScreen({super.key});
  @override
  State<TransactionsScreen> createState() => TransactionsScreenState();
}

class TransactionsScreenState extends State<TransactionsScreen> {
  void load() { _load(); }
  int _year = DateTime.now().year, _month = DateTime.now().month;
  List<Transaction> _txs = [];
  TxFilter _filter = const TxFilter();
  bool _loading = true;
  String? _loadWarning;
  int _loadRevision = 0;

  @override
  void initState() { super.initState(); _load(); }

  Future<void> _load() async {
    final revision = ++_loadRevision;
    final year = _year, month = _month;
    setState(() { _loading = true; _loadWarning = null; });
    try {
      final recurringAvailable = await DB.materializeFixed(year, month);
      final txs = await DB.getTransactions(year, month);
      if (!mounted || revision != _loadRevision) return;
      setState(() {
        _txs = txs;
        _loading = false;
        _loadWarning = recurringAvailable ? null : 'Os fixos deste mês podem estar incompletos.';
      });
    } catch (_) {
      if (!mounted || revision != _loadRevision) return;
      setState(() {
        _txs = [];
        _loading = false;
        _loadWarning = 'Não foi possível carregar os lançamentos.';
      });
    }
  }
  void _prev() { setState(() { if (_month==1){_year--;_month=12;}else _month--; }); _load(); }
  void _next() { setState(() { if (_month==12){_year++;_month=1;}else _month++; }); _load(); }
  void _today(){ final n=DateTime.now(); setState((){_year=n.year;_month=n.month;}); _load(); }

  Future<void> _openForm(String type) async {
    final ok = await showModalBottomSheet<bool>(
        context: context, isScrollControlled: true,
        builder: (_) => TxFormSheet(type: type, year: _year, month: _month));
    if (ok == true) _load();
  }

  Future<void> _onTap(Transaction tx) async {
    final ok = await showModalBottomSheet<bool>(
        context: context, isScrollControlled: true,
        isDismissible: false, enableDrag: false,
        builder: (_) => TxActionSheet(tx: tx, year: _year, month: _month));
    if (ok == true) _load();
  }

  @override
  Widget build(BuildContext context) {
    final found = _filter.apply(_txs);
    return Scaffold(
        body: Column(children: [
      MonthNav(year: _year, month: _month, onPrev: _prev, onNext: _next, onToday: _today),
      if (_loadWarning != null) ListTile(
        leading: const Icon(Icons.warning_amber_rounded), title: Text(_loadWarning!),
        trailing: TextButton(onPressed: _load, child: const Text('Tentar novamente')),
      ),
      if (!_loading && (_loadWarning == null || _txs.isNotEmpty))
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
          child: ExpensePaymentSummary(totals: ExpensePaymentTotals.fromTransactions(_txs)),
        ),
      if (!_loading && _txs.isNotEmpty)
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
          child: TxSearchBar(
            filter: _filter, all: _txs, found: found,
            onChanged: (f) => setState(() => _filter = f)),
        ),
      Expanded(
        child: _loading
          ? Center(child: CircularProgressIndicator(color: kPurple))
          : _txs.isEmpty
            ? const EmptyState(icon: Icons.receipt_long_outlined, message: 'Nenhum lancamento neste mes')
            : RefreshIndicator(
                onRefresh: _load, color: kPurple,
                child: ListView.builder(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 140),
                  itemCount: found.isEmpty ? 1 : found.length,
                  itemBuilder: (_, i) => found.isEmpty
                      ? TxSearchEmpty(onClear: () => setState(() => _filter = const TxFilter()))
                      : TxTile(tx: found[i], onTap: () => _onTap(found[i])),
                ),
              ),
      ),
    ]),
    floatingActionButton: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        FloatingActionButton(
          heroTag: 'fab_inc',
          backgroundColor: kGreen,
          onPressed: () => _openForm('income'),
          child: const Icon(Icons.arrow_upward, color: Colors.white),
        ),
        const SizedBox(height: 10),
        FloatingActionButton(
          heroTag: 'fab_exp',
          backgroundColor: kRed,
          onPressed: () => _openForm('expense'),
          child: const Icon(Icons.arrow_downward, color: Colors.white),
        ),
      ],
    ),
  );
  }
}



class InstallmentsScreen extends StatefulWidget {
  const InstallmentsScreen({super.key});
  @override
  State<InstallmentsScreen> createState() => InstallmentsScreenState();
}

class InstallmentsScreenState extends State<InstallmentsScreen> {
  void load() { _load(); }
  List<Installment> _items = [];
  bool _loading = true;
  final _busyInstallmentIds = <String>{};

  @override
  void initState() { super.initState(); _load(); }

  Future<void> _load() async {
    if (!mounted) return;
    setState(() => _loading = true);
    try {
      final items = await DB.getInstallments();
      if (mounted) setState(() => _items = items);
    } catch (_) {
      if (mounted) _notice('Não foi possível carregar os parcelamentos. Tente novamente.');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _notice(String text) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  String _saveError(Object error, String fallback) {
    if (error is PostgrestException) {
      for (final message in [
        'A data ou quantidade não pode alterar parcelas passadas ou adiantadas',
        'A nova agenda não pode criar parcelas no passado',
        'A extensão do parcelamento não pode criar parcelas no passado',
        'A data ou quantidade não pode alterar parcelas pagas',
        'O valor pendente mudou; atualize e confirme novamente',
      ]) {
        if (error.message == message) return '$message.';
      }
    }
    return fallback;
  }

  Future<void> _settle(Installment inst) async {
    if (_busyInstallmentIds.contains(inst.id)) return;
    setState(() => _busyInstallmentIds.add(inst.id));
    try {
      final today = DateTime.now().toIso8601String().split('T').first;
      final pp = await DB.getInstallmentPaidPending(inst.id);
      if (!mounted) return;
      final pending = pp['pending']!;
      if (pending <= 0) {
        _notice('Não há parcelas pendentes para quitar.');
        return;
      }
      final ok = await confirmSheet(
        context, title: 'Quitar "${inst.description}"',
        body: 'Lançar ${fmtCurrency(pending)} hoje pelas parcelas em aberto de hoje em diante? As anteriores ou já pagas ficam no histórico.',
        confirmLabel: 'Quitar', confirmColor: kGreen,
      );
      if (ok != true || !mounted) return;
      final settled = await DB.settleInstallment(inst, expectedAmount: pending, confirmedDate: today);
      if (!mounted) return;
      _notice('"${inst.description}" quitado: ${fmtCurrency(settled)}.');
      await _load();
    } catch (e) {
      if (mounted) _notice(_saveError(e, 'Não foi possível quitar. Atualize e tente novamente.'));
    } finally {
      if (mounted) setState(() => _busyInstallmentIds.remove(inst.id));
    }
  }

  Future<void> _cancel(Installment inst) async {
    if (_busyInstallmentIds.contains(inst.id)) return;
    setState(() => _busyInstallmentIds.add(inst.id));
    try {
      final ok = await confirmSheet(context,
        title: 'Cancelar "${inst.description}"',
        body: 'Remove apenas as parcelas em aberto de hoje em diante. As anteriores ou já pagas ficam no histórico.',
        confirmLabel: 'Cancelar pendentes');
      if (ok != true || !mounted) return;
      await DB.cancelInstallment(inst.id);
      if (mounted) await _load();
    } catch (_) {
      if (mounted) _notice('Não foi possível cancelar. Atualize e tente novamente.');
    } finally {
      if (mounted) setState(() => _busyInstallmentIds.remove(inst.id));
    }
  }

  Future<void> _editInstallment(Installment inst) async {
    Category? initialCategory;
    try {
      if (inst.categoryId != null) {
        for (final c in await DB.getCategories(type: 'expense')) {
          if (c.id == inst.categoryId) {
            initialCategory = c;
            break;
          }
        }
      }
    } catch (_) {
      if (mounted) _notice('Não foi possível carregar as categorias. Tente novamente.');
      return;
    }
    List<CreditCard> cards;
    try {
      // Arquivado só aparece se já for o cartão deste parcelamento.
      cards = (await DB.getCreditCards(includeArchived: true))
          .where((c) => !c.archived || c.id == inst.creditCardId).toList();
    } catch (_) {
      if (mounted) _notice('Não foi possível carregar os cartões. Tente novamente.');
      return;
    }
    if (!mounted) return;
    String? selCardId = inst.creditCardId;
    final descCtrl = TextEditingController(text: inst.description);
    final amtCtrl  = TextEditingController(text: inst.installmentAmount.toStringAsFixed(2));
    final parcCtrl = TextEditingController(text: inst.totalParcelas.toString());
    Category? selCat = initialCategory;
    String dateStr = inst.startDate;
    bool saving = false;
    String? formError;

    await showModalBottomSheet(
      context: context, isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setSt) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.of(ctx).viewInsets.bottom),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 20, 24, 40),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Editar Parcelamento',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
            const SizedBox(height: 4),
            Text('Altera as parcelas pendentes sem reescrever as passadas ou adiantadas. '
                'O cartão vale para todas.',
                style: TextStyle(fontSize: 12, color: kMuted)),
            const SizedBox(height: 16),
            TextField(controller: descCtrl, decoration: const InputDecoration(labelText: 'Descricao')),
            const SizedBox(height: 12),
            Row(children: [
              Expanded(child: TextField(
                controller: amtCtrl,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(labelText: 'Valor parcela', prefixText: 'R\$ '))),
              const SizedBox(width: 12),
              Expanded(child: TextField(
                controller: parcCtrl,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'Nº parcelas'))),
            ]),
            if (cards.isNotEmpty) ...[
              const SizedBox(height: 12),
              DropdownButtonFormField<String?>(
                value: selCardId,
                decoration: const InputDecoration(
                  labelText: 'Cartão de crédito (opcional)',
                  prefixIcon: Icon(Icons.credit_card_outlined, size: 18),
                ),
                dropdownColor: kSurface,
                items: [
                  const DropdownMenuItem<String?>(value: null, child: Text('Nenhum')),
                  ...cards.map((c) => DropdownMenuItem<String?>(value: c.id, child: Text(c.name))),
                ],
                onChanged: (id) => setSt(() {
                  selCardId = id;
                  dateStr = inst.startDateForCard(
                      cards.where((c) => c.id == id).firstOrNull, DateTime.now());
                }),
              ),
            ],
            const SizedBox(height: 12),
            GestureDetector(
              onTap: () async {
                final picked = await showDatePicker(
                  context: ctx,
                  initialDate: DateTime.tryParse(dateStr) ?? DateTime.now(),
                  firstDate: DateTime(2020), lastDate: DateTime(2035),
                  builder: (c, child) => Theme(
                    data: Theme.of(c).copyWith(colorScheme: ColorScheme.dark(primary: kPurple, surface: kSurface)),
                    child: child!));
                if (picked != null && ctx.mounted) setSt(() => dateStr = '${picked.year}-${picked.month.toString().padLeft(2, "0")}-${picked.day.toString().padLeft(2, "0")}');
              },
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
                decoration: BoxDecoration(
                  border: Border.all(color: kBorder),
                  borderRadius: BorderRadius.circular(10)),
                child: Row(children: [
                  Icon(Icons.calendar_today_outlined, color: kMuted, size: 18),
                  const SizedBox(width: 10),
                  Text('Inicio: $dateStr'),
                ]),
              ),
            ),
            const SizedBox(height: 16),
            CategorySelector(type: 'expense', initial: initialCategory,
              autoSelectFirst: false, onChanged: (c) => selCat = c),
            const SizedBox(height: 20),
            if (formError != null) Padding(padding: const EdgeInsets.only(bottom: 8),
              child: Text(formError!, style: const TextStyle(color: kRed))),
            SizedBox(width: double.infinity, child: ElevatedButton(
              onPressed: saving ? null : () async {
                final amt = parsePositiveAmount(amtCtrl.text);
                final nPar = int.tryParse(parcCtrl.text.trim());
                final desc = descCtrl.text.trim();
                if (amt == null || nPar == null || nPar < 1 || nPar > 120 || desc.isEmpty) {
                  setSt(() => formError = 'Informe uma descrição, valor positivo e de 1 a 120 parcelas.');
                  return;
                }
                setSt(() { saving = true; formError = null; });
                try {
                  await DB.updateInstallmentFull(
                    instId: inst.id, description: desc, newAmount: amt, newParcelas: nPar,
                    startDate: dateStr, categoryId: selCat?.id ?? inst.categoryId,
                    creditCardId: selCardId,
                  );
                  if (ctx.mounted) Navigator.pop(ctx);
                  if (mounted) await _load();
                } catch (e) {
                  if (ctx.mounted) setSt(() {
                    saving = false;
                    formError = _saveError(e, 'Não foi possível salvar o parcelamento. Tente novamente.');
                  });
                }
              },
              child: Text(saving ? 'Salvando…' : 'Salvar'),
            )),
          ]),
        ),
      )),
    );
  }


  Future<void> _addInstallment() async {
    Category? selCat;
    CreditCard? selCard;
    List<CreditCard> availableCards = [];
    bool saving = false;
    String? formError;
    try { availableCards = await DB.getCreditCards(); } catch (_) {}
    final descCtrl  = TextEditingController();
    final instCtrl  = TextEditingController();
    final parcCtrl  = TextEditingController();
    final _now = DateTime.now();
    // dateCtrl = vencimento da 1ª parcela (pré-preenchido pelo cartão ou manual)
    final dateCtrl  = TextEditingController(text: '${_now.year}-${_now.month.toString().padLeft(2,"0")}-${_now.day.toString().padLeft(2,"0")}');

    final ok = await showModalBottomSheet<bool>(
      context: context, isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setSt) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.of(ctx).viewInsets.bottom),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24,20,24,40),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Novo Parcelamento', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
            const SizedBox(height: 16),
            TextField(controller: descCtrl, decoration: const InputDecoration(labelText: 'Descrição (ex: Notebook)')),
            const SizedBox(height: 12),
            Row(children: [
              Expanded(child: TextField(controller: instCtrl,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(labelText: 'Valor da parcela', prefixText: 'R\$ '))),
              const SizedBox(width: 12),
              Expanded(child: TextField(controller: parcCtrl,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'Parcelas'))),
            ]),
            const SizedBox(height: 12),
            // ── Cartão de crédito ──
            if (availableCards.isNotEmpty) ...[
              DropdownButtonFormField<CreditCard?>(
                value: selCard,
                decoration: const InputDecoration(
                  labelText: 'Cartão de crédito (opcional)',
                  prefixIcon: Icon(Icons.credit_card_outlined, size: 18),
                ),
                dropdownColor: kSurface,
                items: [
                  const DropdownMenuItem(value: null, child: Text('Nenhum')),
                  ...availableCards.map((c) => DropdownMenuItem(value: c, child: Text(c.name))),
                ],
                onChanged: (c) => setSt(() {
                  selCard = c;
                  // Pré-preenche o vencimento da 1ª parcela com base em hoje
                  if (c != null) {
                    dateCtrl.text = c.suggestBillingDate(DateTime.now());
                  }
                }),
              ),
              const SizedBox(height: 12),
            ],
            // Vencimento da 1ª parcela (editável mesmo com cartão)
            TextField(
              controller: dateCtrl,
              readOnly: true,
              onTap: () async {
                final initial = DateTime.tryParse(dateCtrl.text) ?? DateTime.now();
                final picked = await showDatePicker(
                  context: ctx,
                  initialDate: initial,
                  firstDate: DateTime(2020),
                  lastDate: DateTime(2035),
                  builder: (c, child) => Theme(
                    data: Theme.of(c).copyWith(colorScheme: ColorScheme.dark(primary: kPurple, surface: kSurface)),
                    child: child!),
                );
                if (picked != null && ctx.mounted) {
                  setSt(() { dateCtrl.text = '${picked.year}-${picked.month.toString().padLeft(2, "0")}-${picked.day.toString().padLeft(2, "0")}'; });
                }
              },
              decoration: InputDecoration(
                labelText: selCard != null ? 'Vencimento da 1ª parcela' : 'Início',
                prefixIcon: Icon(Icons.calendar_today_outlined, color: kMuted),
                suffixIcon: Icon(Icons.edit_calendar_outlined, color: kMuted),
              ),
            ),
            const SizedBox(height: 12),
            CategorySelector(
              type: 'expense',
              onChanged: (c) { selCat = c; },
            ),
            const SizedBox(height: 16),
            if (formError != null) Padding(padding: const EdgeInsets.only(bottom: 8),
              child: Text(formError!, style: const TextStyle(color: kRed))),
            SizedBox(width: double.infinity, child: ElevatedButton(
              onPressed: saving ? null : () async {
                final inst = parsePositiveAmount(instCtrl.text);
                final n = int.tryParse(parcCtrl.text.trim());
                final desc = descCtrl.text.trim();
                if (inst == null || n == null || n < 1 || n > 120 || desc.isEmpty) {
                  setSt(() => formError = 'Informe uma descrição, valor positivo e de 1 a 120 parcelas.');
                  return;
                }
                // startDate = data do campo (vencimento da 1ª parcela)
                // calculado pelo cartão ou ajustado manualmente
                final startDate = dateCtrl.text.trim();
                setSt(() { saving = true; formError = null; });
                try {
                  await DB.createInstallment(
                    description: desc, totalAmount: inst * n, nParcelas: n,
                    startDate: startDate, categoryId: selCat?.id,
                    creditCardId: selCard?.id,
                  );
                  if (ctx.mounted) Navigator.pop(ctx, true);
                } catch (_) {
                  if (ctx.mounted) setSt(() {
                    saving = false;
                    formError = 'Não foi possível criar o parcelamento. Tente novamente.';
                  });
                }
              },
              child: Text(saving ? 'Salvando…' : 'Lançar'),
            )),
          ]),
        ),
      )),
    );
    if (ok == true) _load();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Parcelamentos', style: TextStyle(fontSize: 16)), elevation: 0,
      bottom: PreferredSize(preferredSize: Size.fromHeight(1), child: Divider(height: 1, color: kBorder))),
    body: _loading
      ? Center(child: CircularProgressIndicator(color: kPurple))
      : _items.isEmpty
        ? const EmptyState(icon: Icons.credit_card_outlined, message: 'Nenhum parcelamento')
        : RefreshIndicator(
            onRefresh: _load, color: kPurple,
            child: ListView.builder(
              padding: const EdgeInsets.fromLTRB(12,8,12,80),
              itemCount: _items.length,
              itemBuilder: (_, i) {
                final inst = _items[i];
                return FutureBuilder<Map<String,double>>(
                  future: DB.getInstallmentPaidPending(inst.id),
                  builder: (_, snap) {
                    final busy = _busyInstallmentIds.contains(inst.id);
                    final paid = snap.data?['paid'];
                    final pending = snap.data?['pending'];
                    return Card(
                      margin: const EdgeInsets.symmetric(vertical: 4),
                      child: Padding(
                        padding: const EdgeInsets.all(14),
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Row(children: [
                            Expanded(child: Text(inst.description,
                                style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600))),
                            Text(inst.categoryName ?? '', style: TextStyle(fontSize: 11, color: kMuted)),
                            IconButton(
                              tooltip: 'Compartilhar com amigo', visualDensity: VisualDensity.compact,
                              icon: Icon(Icons.group_outlined, size: 20, color: kMuted),
                              onPressed: () => shareWithFriend(context,
                                kind: 'installment', ref: inst.id, title: inst.description)),
                          ]),
                          const SizedBox(height: 4),
                          Text('${fmtCurrency(inst.totalAmount)} • ${inst.totalParcelas}x de ${fmtCurrency(inst.installmentAmount)}',
                              style: TextStyle(fontSize: 12, color: kMuted)),
                          if (inst.creditCardId != null) ...[
                            const SizedBox(height: 2),
                            Text('💳 ${inst.creditCardName ?? "Cartão"}',
                                style: TextStyle(fontSize: 12, color: kTextDim)),
                          ],
                          const SizedBox(height: 8),
                          if (snap.hasError)
                            const Text('Não foi possível carregar as parcelas.', style: TextStyle(color: kRed))
                          else if (paid != null && pending != null)
                            Row(children: [
                              Expanded(child: _miniCard('Anteriores', paid, kGreen)),
                              Expanded(child: _miniCard('Em aberto a partir de hoje', pending, kOrange)),
                            ])
                          else
                            const LinearProgressIndicator(),
                          const SizedBox(height: 10),
                          Row(children: [
                            Expanded(child: OutlinedButton(
                              onPressed: busy || pending == null || pending <= 0 ? null : () => _settle(inst),
                              style: OutlinedButton.styleFrom(side: const BorderSide(color: kGreen), foregroundColor: kGreen),
                              child: const Text('Quitar'),
                            )),
                            const SizedBox(width: 8),
                            Expanded(child: OutlinedButton(
                              onPressed: busy ? null : () => _editInstallment(inst),
                              style: OutlinedButton.styleFrom(side: BorderSide(color: kPurple), foregroundColor: kPurple),
                              child: const Text('Editar'),
                            )),
                            const SizedBox(width: 8),
                            Expanded(child: OutlinedButton(
                              onPressed: busy ? null : () => _cancel(inst),
                              style: OutlinedButton.styleFrom(side: const BorderSide(color: kRed), foregroundColor: kRed),
                              child: const Text('Cancelar'),
                            )),
                          ]),
                        ]),
                      ),
                    );
                  },
                );
              },
            ),
          ),
    floatingActionButton: FloatingActionButton(
      backgroundColor: kPurple,
      onPressed: _addInstallment,
      child: const Icon(Icons.add),
    ),
  );

  Widget _miniCard(String label, double val, Color color) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
    decoration: BoxDecoration(
      color: color.withOpacity(0.08),
      borderRadius: BorderRadius.circular(8),
      border: Border.all(color: color.withOpacity(0.3)),
    ),
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(label, style: TextStyle(fontSize: 10, color: kMuted)),
      Text(fmtCurrency(val), style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: color)),
    ]),
  );
}
