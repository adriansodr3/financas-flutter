import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../models/fixed_totals.dart';
import '../models/models.dart';
import '../services/db.dart';
import '../services/push_service.dart';
import '../theme.dart';
import '../utils/amount_input.dart';
import '../widgets/widgets.dart';
import '../widgets/category_picker.dart';

class FixedScreen extends StatefulWidget {
  const FixedScreen({super.key});
  @override
  State<FixedScreen> createState() => FixedScreenState();
}

class FixedScreenState extends State<FixedScreen> {
  List<FixedExpense> _all = [];
  static const _allCategories = Object();
  String? _filterCat; // null = todos
  bool _loading = true;
  bool _notifEnabled = false;
  bool _notifLoading = false;
  int _year = DateTime.now().year, _month = DateTime.now().month;

  List<FixedExpense> get _filtered =>
      _filterCat == null ? _all : _all.where((f) => (f.categoryName ?? '—') == _filterCat).toList();

  List<String> get _catOptions =>
      _all.map((f) => f.categoryName ?? '—').toSet().toList()..sort();

  @override
  void initState() {
    super.initState();
    load();
    if (kIsWeb) _checkNotifStatus();
  }

  Future<void> _checkNotifStatus() async {
    try {
      final endpoint = await PushService.currentEndpoint();
      final has = endpoint != null && await DB.hasPushSubscription(endpoint: endpoint);
      if (mounted) setState(() => _notifEnabled = has);
    } catch (_) {
      if (mounted) setState(() => _notifEnabled = false);
    }
  }

  Future<void> _toggleNotifications() async {
    if (_notifLoading) return;
    setState(() => _notifLoading = true);
    try {
      if (_notifEnabled) {
        // Desativar
        final endpoint = await PushService.unsubscribe();
        if (endpoint != null) await DB.deletePushSubscription(endpoint);
        if (mounted) setState(() => _notifEnabled = false);
      } else {
        // Ativar
        final sub = await PushService.subscribe();
        if (sub != null) {
          await DB.savePushSubscription(
            endpoint: sub['endpoint']!,
            p256dh: sub['p256dh']!,
            auth: sub['auth']!,
          );
          if (mounted) setState(() => _notifEnabled = true);
        } else if (PushService.permissionState == 'denied') {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
              content: Text('Permissão de notificação bloqueada. Habilite nas configurações do navegador.'),
              duration: Duration(seconds: 4),
            ));
          }
        }
      }
    } finally {
      if (mounted) setState(() => _notifLoading = false);
    }
  }

  Future<void> load() async {
    setState(() => _loading = true);
    try {
      final items = await DB.getActiveFixed();
      if (mounted) setState(() {
        _all = items;
        if (!_catOptions.contains(_filterCat)) _filterCat = null;
      });
    } catch (_) {
      if (mounted) _showError('Não foi possível carregar os fixos. Tente novamente.');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _showError(String message) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  int? _daysUntilDue(FixedExpense fixed) {
    final dueDay = fixed.dueDay;
    if (dueDay == null) return null;
    final now = DateTime.now();
    final start = DateTime.tryParse(fixed.validFrom);
    final month = start != null &&
        DateTime(start.year, start.month).isAfter(DateTime(now.year, now.month))
      ? start
      : now;
    final lastDay = DateTime.utc(month.year, month.month + 1, 0).day;
    final day = dueDay.clamp(1, lastDay).toInt();
    return DateTime.utc(month.year, month.month, day)
        .difference(DateTime.utc(now.year, now.month, now.day)).inDays;
  }

  Future<Category?> _existingCategory(String type, String? id) async {
    if (id == null) return null;
    for (final category in await DB.getCategories(type: type)) {
      if (category.id == id) return category;
    }
    return null;
  }

  Future<void> _deactivateForward(FixedExpense f) async {
    final ok = await confirmSheet(context,
      title: 'Desativar "${f.description}"',
      body: 'Remove este fixo do mês atual em diante.\nMeses anteriores permanecem intactos.',
      confirmLabel: 'Desativar');
    if (ok == true) {
      try {
        await DB.deactivateFixedForward(fixedId: f.id, fromYear: _year, fromMonth: _month);
        if (mounted) await load();
      } catch (_) {
        if (mounted) _showError('Não foi possível desativar o fixo. Atualize e tente novamente.');
      }
    }
  }

  Future<void> _editFixed(FixedExpense f) async {
    Category? initialCategory;
    try {
      initialCategory = await _existingCategory(f.type, f.categoryId);
    } catch (_) {
      if (mounted) _showError('Não foi possível carregar as categorias. Tente novamente.');
      return;
    }
    if (!mounted) return;
    final descCtrl  = TextEditingController(text: f.description);
    final amtCtrl   = TextEditingController(text: f.amount.toStringAsFixed(2));
    final dueDayCtrl= TextEditingController(text: f.dueDay?.toString() ?? '');
    Category? selCat = initialCategory;
    String? selCardId = f.creditCardId;
    List<CreditCard> cards = [];
    if (f.type == 'expense') {
      // Inclui arquivados para não perder o vínculo atual; só ele aparece na lista.
      try {
        cards = (await DB.getCreditCards(includeArchived: true))
            .where((c) => !c.archived || c.id == f.creditCardId).toList();
      } catch (_) {
        if (mounted) _showError('Não foi possível carregar os cartões. Tente novamente.');
        return;
      }
      if (!mounted) return;
    }
    bool saving = false;
    String? formError;

    await showModalBottomSheet(
      context: context, isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setSt) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.of(ctx).viewInsets.bottom),
        child: SingleChildScrollView(padding: const EdgeInsets.fromLTRB(24,20,24,40), child: Column(
          mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Editar Fixo', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
          const SizedBox(height: 4),
          Text('Novos valores aplicam do mês atual em diante.', style: TextStyle(fontSize: 12, color: kMuted)),
          const SizedBox(height: 16),
          TextField(controller: descCtrl, decoration: const InputDecoration(labelText: 'Descricao')),
          const SizedBox(height: 12),
          Row(children: [
            Expanded(child: TextField(controller: amtCtrl,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(labelText: 'Novo valor', prefixText: 'R\$ '))),
            const SizedBox(width: 12),
            SizedBox(width: 110, child: TextField(controller: dueDayCtrl,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                labelText: 'Vence dia',
                hintText: '1–31',
                prefixIcon: Icon(Icons.notifications_outlined, size: 18),
              ))),
          ]),
          const SizedBox(height: 16),
          CategorySelector(type: f.type, initial: initialCategory,
            autoSelectFirst: false, onChanged: (c) => selCat = c),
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
                for (final c in cards) {
                  if (c.id == id) dueDayCtrl.text = c.billingDay.toString();
                }
              }),
            ),
          ],
          const SizedBox(height: 20),
          if (formError != null) Padding(padding: const EdgeInsets.only(bottom: 8),
            child: Text(formError!, style: const TextStyle(color: kRed))),
          SizedBox(width: double.infinity, child: ElevatedButton(
            onPressed: saving ? null : () async {
              final amt = parsePositiveAmount(amtCtrl.text);
              final desc = descCtrl.text.trim();
              final rawDay = dueDayCtrl.text.trim();
              final dd = int.tryParse(rawDay);
              if (amt == null || desc.isEmpty || (rawDay.isNotEmpty && (dd == null || dd < 1 || dd > 31))) {
                setSt(() => formError = 'Informe uma descrição, valor positivo e, se quiser, um dia de 1 a 31.');
                return;
              }
              setSt(() { saving = true; formError = null; });
              try {
                await DB.editFixedForward(
                  fixedId: f.id, amount: amt, description: desc,
                  categoryId: selCat?.id ?? f.categoryId,
                  fromYear: _year, fromMonth: _month, dueDay: dd,
                  creditCardId: selCardId,
                );
                if (ctx.mounted) Navigator.pop(ctx);
                if (mounted) await load();
              } catch (_) {
                if (ctx.mounted) setSt(() {
                  saving = false;
                  formError = 'Não foi possível salvar o fixo. Atualize e tente novamente.';
                });
              }
            },
            child: Text(saving ? 'Salvando…' : 'Salvar'),
          )),
        ])))));
  }

  Future<void> _addFixed() async {
    String selType = 'expense';
    int categoryRevision = 0;
    Category? selCat;
    CreditCard? selCard;
    List<CreditCard> availableCards = [];
    bool saving = false;
    String? formError;

    // Carrega cartões disponíveis
    try { availableCards = await DB.getCreditCards(); } catch (_) {}

    void setType(StateSetter setSt, String type) {
      if (type == selType) return;
      setSt(() {
        selType = type;
        selCat = null;
        selCard = null;
        categoryRevision++;
      });
    }

    final descCtrl    = TextEditingController();
    final amtCtrl     = TextEditingController();
    final dueDayCtrl  = TextEditingController();
    String dateStr = '${DateTime.now().year}-${DateTime.now().month.toString().padLeft(2,'0')}-01';

    await showModalBottomSheet(
      context: context, isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setSt) {
        final pickerRevision = categoryRevision;
        return Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.of(ctx).viewInsets.bottom),
        child: SingleChildScrollView(padding: const EdgeInsets.fromLTRB(24,20,24,40), child: Column(
          mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Novo Fixo', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
          const SizedBox(height: 16),
          // Tipo
          Row(children: [
            Expanded(child: GestureDetector(
              onTap: () => setType(setSt, 'expense'),
              child: AnimatedContainer(duration: const Duration(milliseconds: 150), padding: const EdgeInsets.symmetric(vertical: 10),
                decoration: BoxDecoration(color: selType=='expense'?kRed.withOpacity(0.15):kCard, borderRadius: BorderRadius.circular(10), border: Border.all(color: selType=='expense'?kRed:kBorder)),
                child: Text('Despesa', textAlign: TextAlign.center, style: TextStyle(color: selType=='expense'?kRed:kMuted, fontWeight: FontWeight.w600))))),
            const SizedBox(width: 8),
            Expanded(child: GestureDetector(
              onTap: () => setType(setSt, 'income'),
              child: AnimatedContainer(duration: const Duration(milliseconds: 150), padding: const EdgeInsets.symmetric(vertical: 10),
                decoration: BoxDecoration(color: selType=='income'?kGreen.withOpacity(0.15):kCard, borderRadius: BorderRadius.circular(10), border: Border.all(color: selType=='income'?kGreen:kBorder)),
                child: Text('Entrada', textAlign: TextAlign.center, style: TextStyle(color: selType=='income'?kGreen:kMuted, fontWeight: FontWeight.w600))))),
          ]),
          const SizedBox(height: 12),
          TextField(controller: descCtrl, decoration: const InputDecoration(labelText: 'Descricao (ex: Aluguel)')),
          const SizedBox(height: 12),
          Row(children: [
            Expanded(child: TextField(controller: amtCtrl,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(labelText: 'Valor mensal', prefixText: 'R\$ '))),
            const SizedBox(width: 12),
            SizedBox(width: 110, child: TextField(controller: dueDayCtrl,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                labelText: 'Vence dia',
                hintText: '1–31',
                prefixIcon: Icon(Icons.notifications_outlined, size: 18),
              ))),
          ]),
          const SizedBox(height: 12),
          // Data início
          GestureDetector(
            onTap: () async {
              final picked = await showDatePicker(context: ctx,
                initialDate: DateTime.tryParse(dateStr) ?? DateTime.now(),
                firstDate: DateTime(2020), lastDate: DateTime(2035),
                builder: (c, child) => Theme(data: Theme.of(c).copyWith(colorScheme: ColorScheme.dark(primary: kPurple, surface: kSurface)), child: child!));
              if (picked != null && ctx.mounted) setSt(() => dateStr = '${picked.year}-${picked.month.toString().padLeft(2,'0')}-01');
            },
            child: Container(padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
              decoration: BoxDecoration(color: kCard, borderRadius: BorderRadius.circular(10), border: Border.all(color: kBorder)),
              child: Row(children: [
                Icon(Icons.calendar_today_outlined, color: kMuted, size: 18), SizedBox(width: 10),
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('Valido a partir de', style: TextStyle(fontSize: 11, color: kMuted)),
                  Text(DateFormat('MM/yyyy').format(DateTime.parse(dateStr)), style: const TextStyle()),
                ]),
              ])),
          ),
          const SizedBox(height: 16),
          CategorySelector(
            key: ValueKey(pickerRevision),
            type: selType,
            onChanged: (category) {
              if (pickerRevision == categoryRevision) selCat = category;
            },
          ),
          // ── Cartão de crédito (apenas despesas) ──
          if (selType == 'expense' && availableCards.isNotEmpty) ...[
            const SizedBox(height: 12),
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
                // Preenche automaticamente o dia de vencimento do cartão
                if (c != null) {
                  dueDayCtrl.text = c.billingDay.toString();
                }
              }),
            ),
          ],
          const SizedBox(height: 20),
          if (formError != null) Padding(padding: const EdgeInsets.only(bottom: 8),
            child: Text(formError!, style: const TextStyle(color: kRed))),
          SizedBox(width: double.infinity, child: ElevatedButton(
            onPressed: saving ? null : () async {
              final amt = parsePositiveAmount(amtCtrl.text);
              final desc = descCtrl.text.trim();
              final rawDay = dueDayCtrl.text.trim();
              final dd = int.tryParse(rawDay);
              if (amt == null || desc.isEmpty || (rawDay.isNotEmpty && (dd == null || dd < 1 || dd > 31))) {
                setSt(() => formError = 'Informe uma descrição, valor positivo e, se quiser, um dia de 1 a 31.');
                return;
              }
              setSt(() { saving = true; formError = null; });
              try {
                await DB.createFixed(
                  type: selType, amount: amt, description: desc,
                  categoryId: selCat?.type == selType ? selCat?.id : null,
                  validFrom: dateStr, dueDay: dd,
                  creditCardId: selCard?.id,
                );
                if (ctx.mounted) Navigator.pop(ctx);
                if (mounted) await load();
              } catch (e) {
                if (ctx.mounted) setSt(() {
                  saving = false;
                  final msg = e.toString();
                  if (msg.contains('incompatível')) {
                    formError = 'Categoria incompatível com o tipo selecionado.';
                  } else if (msg.contains('inválido') || msg.contains('inválidos')) {
                    formError = 'Dados inválidos. Verifique o valor e a descrição.';
                  } else {
                    formError = 'Não foi possível criar o fixo. ($e)';
                  }
                });
              }
            },
            child: Text(saving ? 'Salvando…' : 'Salvar'),
          )),
        ])));
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cats = _catOptions;
    return Scaffold(
            appBar: AppBar(elevation: 0,
        title: const Text('Gastos e Receitas Fixos', style: TextStyle(fontSize: 16)),
        actions: [
          // Toggle de notificações de vencimento
          if (kIsWeb)
            _notifLoading
              ? Padding(
                  padding: EdgeInsets.symmetric(horizontal: 14),
                  child: SizedBox(width: 18, height: 18,
                    child: CircularProgressIndicator(color: kMuted, strokeWidth: 2)))
              : IconButton(
                  tooltip: _notifEnabled ? 'Notificações ativas' : 'Ativar notificações de vencimento',
                  icon: Icon(
                    _notifEnabled ? Icons.notifications_active : Icons.notifications_none,
                    color: _notifEnabled ? kPurple : kMuted,
                  ),
                  onPressed: _toggleNotifications,
                ),
          // Filtro por categoria
          if (cats.isNotEmpty) PopupMenuButton<Object>(
            icon: Icon(Icons.filter_list, color: _filterCat != null ? kPurple : kMuted),
            color: kSurface,
            onSelected: (v) => setState(() => _filterCat = v == _allCategories ? null : v as String),
            itemBuilder: (_) => [
              PopupMenuItem(value: _allCategories, child: Text('Todos', style: TextStyle(color: _filterCat==null?kPurple:kText))),
              ...cats.map((c) => PopupMenuItem(value: c, child: Text(c, style: TextStyle(color: _filterCat==c?kPurple:kText)))),
            ],
          ),
        ],
        bottom: PreferredSize(preferredSize: Size.fromHeight(1), child: Divider(height: 1, color: kBorder)),
      ),
      body: Column(children: [
        if (_filterCat != null)
          Container(color: kPurple.withOpacity(0.1), padding: EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            child: Row(children: [
              Icon(Icons.filter_alt, color: kPurple, size: 16),
              const SizedBox(width: 6),
              Expanded(child: Text('Filtro: $_filterCat', style: TextStyle(color: kPurple, fontSize: 12))),
              GestureDetector(onTap: () => setState(() => _filterCat = null),
                  child: Icon(Icons.close, color: kPurple, size: 16)),
            ])),
        Expanded(child: _loading
          ? Center(child: CircularProgressIndicator(color: kPurple))
          : _filtered.isEmpty
            ? const EmptyState(icon: Icons.push_pin_outlined, message: 'Nenhum fixo cadastrado')
            : RefreshIndicator(onRefresh: load, color: kPurple, child: ListView.builder(
                padding: const EdgeInsets.fromLTRB(12,8,12,80),
                itemCount: _filtered.length + 1,
                itemBuilder: (_, i) {
                  // O card mostra sempre todos os fixos, mesmo com filtro ativo.
                  if (i == 0) return FixedTotalsCard(totals: FixedTotals.from(_all));
                  final f = _filtered[i - 1];
                  final isInc = f.type=='income';
                  final color = isInc ? kGreen : kRed;
                  final days = _daysUntilDue(f);
                  final dueBadgeColor = days == null ? null
                      : days < 0  ? kRed
                      : days <= 3 ? kRed
                      : days <= 7 ? kOrange
                      : kGreen;
                  final dueBadgeText = days == null ? null
                      : days < 0  ? 'Venceu há ${(-days)} dia${(-days)==1?"":"s"}'
                      : days == 0 ? 'Vence hoje!'
                      : days == 1 ? 'Vence amanhã'
                      : 'Vence em $days dias';
                  return Card(
                    margin: const EdgeInsets.symmetric(vertical: 3),
                    shape: dueBadgeColor != null && dueBadgeColor != kGreen
                      ? RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                          side: BorderSide(color: dueBadgeColor.withOpacity(0.5), width: 1.5))
                      : null,
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      ListTile(
                        leading: Container(width: 40, height: 40,
                          decoration: BoxDecoration(color: color.withOpacity(0.12), shape: BoxShape.circle),
                          child: Icon(isInc ? Icons.arrow_upward : Icons.arrow_downward, color: color, size: 18)),
                        title: Text(f.description, style: const TextStyle(fontSize: 14)),
                        subtitle: Text(
                          '${f.categoryName ?? "—"}  •  ${fmtCurrency(f.amount)}/mes'
                          '${f.dueDay != null ? "  •  dia ${f.dueDay}" : ""}'
                          '${f.creditCardId != null ? "\n💳 ${f.creditCardName ?? "Cartão"}" : ""}',
                          style: TextStyle(fontSize: 12, color: kMuted)),
                        trailing: PopupMenuButton<String>(
                          icon: Icon(Icons.more_vert, color: kMuted),
                          color: kSurface,
                          onSelected: (v) { if(v=='edit') _editFixed(f); else _deactivateForward(f); },
                          itemBuilder: (_) => [
                            PopupMenuItem(value: 'edit', child: Row(children: [Icon(Icons.edit_outlined, color: kPurple, size: 18), SizedBox(width: 8), Text('Editar', style: TextStyle())])),
                            const PopupMenuItem(value: 'del',  child: Row(children: [Icon(Icons.delete_outline, color: kRed, size: 18), SizedBox(width: 8), Text('Desativar', style: TextStyle(color: kRed))])),
                          ],
                        ),
                      ),
                      if (dueBadgeText != null)
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.fromLTRB(14, 0, 14, 10),
                          child: Row(children: [
                            Icon(dueBadgeColor == kGreen
                                ? Icons.check_circle_outline
                                : Icons.alarm_outlined,
                              color: dueBadgeColor, size: 14),
                            const SizedBox(width: 5),
                            Text(dueBadgeText,
                              style: TextStyle(fontSize: 11, color: dueBadgeColor, fontWeight: FontWeight.w600)),
                          ]),
                        ),
                    ]),
                  );
                },
              )),
        ),
      ]),
      floatingActionButton: FloatingActionButton(backgroundColor: kPurple, onPressed: _addFixed, child: Icon(Icons.add)),
    );
  }
}
