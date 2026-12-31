import 'package:flutter/material.dart';
import '../models/models.dart';
import '../services/db.dart';
import '../services/receipt_picker.dart';
import '../theme.dart';
import '../utils/amount_input.dart';
import '../widgets/category_picker.dart';
import '../widgets/receipts.dart';
import 'credit_cards_screen.dart';

class TxFormSheet extends StatefulWidget {
  final String type;
  final int year, month;
  final Transaction? tx;
  const TxFormSheet({super.key, required this.type, required this.year, required this.month, this.tx});
  @override
  State<TxFormSheet> createState() => _TxFormSheetState();
}

class _TxFormSheetState extends State<TxFormSheet> {
  final _amtCtrl      = TextEditingController();
  final _descCtrl     = TextEditingController();
  final _dateCtrl     = TextEditingController(); // vencimento da fatura / data do lançamento
  final _purchaseCtrl = TextEditingController(); // data real da compra (cartão)
  String? _categoryId;
  bool _loading = false;
  PickedReceipt? _receipt; // só em despesa nova; nas já lançadas fica no detalhe
  String? _receiptError;

  // ── Cartão ───────────────────────────────────────────────
  bool _isCreditCard = false;
  String? _creditCardId;
  List<CreditCard> _cards = [];
  bool _loadingCards = false;
  CreditCard? get _selectedCard =>
      _cards.where((c) => c.id == _creditCardId).firstOrNull;

  bool get _isEdit => widget.tx != null;
  bool get _isExpense => widget.type == 'expense';

  @override
  void initState() {
    super.initState();
    if (_isEdit) {
      final tx = widget.tx!;
      _amtCtrl.text  = tx.amount.toStringAsFixed(2);
      _descCtrl.text = tx.description ?? '';
      _dateCtrl.text = tx.date;
      _categoryId    = tx.categoryId;
      if (tx.creditCardId != null) {
        _isCreditCard   = true;
        _creditCardId   = tx.creditCardId;
        _purchaseCtrl.text = tx.purchaseDate ?? '';
      }
    } else {
      _dateCtrl.text = '${widget.year}-${widget.month.toString().padLeft(2,'0')}-01';
    }
    if (_isExpense) _loadCards();
  }

  @override
  void dispose() {
    _amtCtrl.dispose(); _descCtrl.dispose();
    _dateCtrl.dispose(); _purchaseCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadCards() async {
    setState(() => _loadingCards = true);
    try {
      final cards = await DB.getCreditCards();
      if (mounted) setState(() { _cards = cards; _loadingCards = false; });
    } catch (_) {
      if (mounted) setState(() => _loadingCards = false);
    }
  }

  Future<void> _pickDate(TextEditingController ctrl, {String? label}) async {
    final initial = DateTime.tryParse(ctrl.text) ?? DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(2020),
      lastDate: DateTime(2035),
      helpText: label,
      builder: (ctx, child) => Theme(
        data: Theme.of(ctx).copyWith(
          colorScheme: ColorScheme.dark(primary: kPurple, surface: kSurface)),
        child: child!,
      ),
    );
    if (picked != null && mounted) {
      final iso = '${picked.year}-${picked.month.toString().padLeft(2,'0')}-${picked.day.toString().padLeft(2,'0')}';
      ctrl.text = iso;
      // Se mudou data de compra, recalcula sugestão de vencimento
      if (ctrl == _purchaseCtrl && _selectedCard != null) {
        _applySuggestedBillingDate(picked);
      }
    }
  }

  void _applySuggestedBillingDate(DateTime purchaseDate) {
    final card = _selectedCard;
    if (card == null) return;
    setState(() {
      _dateCtrl.text = card.suggestBillingDate(purchaseDate);
    });
  }

  void _onCreditCardToggle(bool val) {
    setState(() {
      _isCreditCard = val;
      if (!val) {
        _creditCardId = null;
        _purchaseCtrl.clear();
      } else if (_cards.isEmpty) {
        // sem cartões cadastrados — abre cadastro
        _promptCreateCard();
      }
    });
  }

  void _onCardSelected(String? cardId) {
    setState(() => _creditCardId = cardId);
    // Recalcula sugestão se já há data de compra
    if (cardId != null && _purchaseCtrl.text.isNotEmpty) {
      final d = DateTime.tryParse(_purchaseCtrl.text);
      if (d != null) {
        final card = _cards.where((c) => c.id == cardId).firstOrNull;
        if (card != null) setState(() => _dateCtrl.text = card.suggestBillingDate(d));
      }
    }
  }

  Future<void> _promptCreateCard() async {
    if (!mounted) return;
    final go = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: kSurface,
        title: const Text('Nenhum cartão cadastrado'),
        content: const Text('Deseja cadastrar um cartão agora?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancelar')),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text('Cadastrar', style: TextStyle(color: kPurple)),
          ),
        ],
      ),
    );
    if (go == true && mounted) {
      Navigator.pop(context); // fecha o formulário de transação
      await Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => const CreditCardsScreen()));
    }
  }

  Future<void> _save() async {
    final amt = parsePositiveAmount(_amtCtrl.text);
    if (amt == null) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Informe um valor positivo válido, como 1.234,56.')));
      return;
    }
    if (_isCreditCard && _creditCardId == null) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Selecione o cartão utilizado.')));
      return;
    }
    setState(() => _loading = true);
    try {
      final purchaseDate = _isCreditCard && _purchaseCtrl.text.isNotEmpty
          ? _purchaseCtrl.text.trim() : null;
      final creditCardId = _isCreditCard ? _creditCardId : null;

      if (_isEdit) {
        final tx = widget.tx!;
        if (tx.isFixed && tx.fixedExpenseId != null) {
          await DB.editFixedMonth(
            txId: tx.id, fixedExpenseId: tx.fixedExpenseId!,
            year: widget.year, month: widget.month,
            amount: amt, description: _descCtrl.text.trim(),
            date: _dateCtrl.text.trim(), categoryId: _categoryId, type: widget.type);
        } else {
          await DB.updateTransaction(
            id: tx.id, amount: amt, description: _descCtrl.text.trim(),
            date: _dateCtrl.text.trim(), categoryId: _categoryId,
            creditCardId: creditCardId,
            purchaseDate: purchaseDate,
          );
        }
      } else {
        // Despesa comum → pago por padrão; crédito → a pagar por padrão
        final bool? defaultPaid = _isExpense
            ? (_isCreditCard ? false : true)
            : null; // receitas não têm status padrão
        final id = await DB.createTransaction(
          type: widget.type, amount: amt,
          description: _descCtrl.text.trim(),
          date: _dateCtrl.text.trim(), categoryId: _categoryId,
          creditCardId: creditCardId,
          purchaseDate: purchaseDate,
          isPaid: defaultPaid,
        );
        final receipt = _receipt;
        if (receipt != null) {
          // A despesa já está salva: falha aqui não pode fazer lançar de novo.
          try {
            await DB.uploadReceipt(id, receipt);
          } catch (e) {
            final reason = e is ReceiptException ? e.message : 'Sem resposta do servidor.';
            if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(
              duration: const Duration(seconds: 8),
              content: Text('Despesa salva, mas o comprovante não foi anexado. $reason '
                  'Toque na despesa para tentar de novo.')));
          }
        }
      }
      if (mounted) Navigator.pop(context, true);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Não foi possível salvar. Nenhuma confirmação foi recebida.'),
        ));
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final isInc = widget.type == 'income';
    final color = isInc ? kGreen : kRed;
    final title = _isEdit
        ? 'Editar${widget.tx!.isFixed ? " (este mês)" : ""}'
        : isInc ? 'Nova Entrada' : 'Nova Despesa';

    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(24, 20, 24, 40),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Container(width: 4, height: 28,
              decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(2))),
            const SizedBox(width: 10),
            Text(title, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
          ]),
          const SizedBox(height: 20),
          TextField(
            controller: _amtCtrl,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(
              labelText: 'Valor',
              prefixText: 'R\$ ',
              prefixStyle: TextStyle(color: color, fontWeight: FontWeight.w600)),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _descCtrl,
            decoration: const InputDecoration(labelText: 'Descricao'),
          ),
          const SizedBox(height: 12),

          // ── Toggle cartão de crédito (somente despesas) ──
          if (_isExpense) ...[
            InkWell(
              onTap: _loadingCards ? null : () => _onCreditCardToggle(!_isCreditCard),
              borderRadius: BorderRadius.circular(10),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: _isCreditCard ? kPurple.withOpacity(0.12) : kCard,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                      color: _isCreditCard ? kPurple.withOpacity(0.4) : kBorder),
                ),
                child: Row(children: [
                  Icon(Icons.credit_card,
                      size: 18, color: _isCreditCard ? kPurple : kMuted),
                  const SizedBox(width: 10),
                  const Expanded(child: Text('Cartão de crédito',
                      style: TextStyle(fontSize: 14))),
                  if (_loadingCards)
                    SizedBox(width: 16, height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2, color: kPurple))
                  else
                    Switch(
                      value: _isCreditCard,
                      activeColor: kPurple,
                      onChanged: _loadingCards ? null : _onCreditCardToggle,
                    ),
                ]),
              ),
            ),
            const SizedBox(height: 12),

            // ── Seletor de cartão + data da compra ──
            if (_isCreditCard) ...[
              if (_cards.isEmpty)
                Padding(
                  padding: EdgeInsets.only(bottom: 8),
                  child: Text('Nenhum cartão disponível. Cadastre um em Cartões.',
                      style: TextStyle(color: kMuted, fontSize: 12)),
                )
              else ...[
                DropdownButtonFormField<String>(
                  value: _creditCardId,
                  dropdownColor: kCard,
                  decoration: InputDecoration(
                    labelText: 'Cartão utilizado',
                    prefixIcon: Icon(Icons.credit_card_outlined, color: kMuted, size: 18),
                  ),
                  items: _cards.map((c) => DropdownMenuItem(
                      value: c.id,
                      child: Text(c.name))).toList(),
                  onChanged: _onCardSelected,
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _purchaseCtrl,
                  readOnly: true,
                  onTap: () => _pickDate(_purchaseCtrl, label: 'Data da compra'),
                  decoration: InputDecoration(
                    labelText: 'Data da compra',
                    hintText: 'Opcional',
                    prefixIcon: Icon(Icons.shopping_bag_outlined, color: kMuted, size: 18),
                    suffixIcon: Icon(Icons.edit_calendar_outlined, color: kMuted, size: 18),
                  ),
                ),
                const SizedBox(height: 4),
                // Aviso de que a sugestão foi calculada
                if (_purchaseCtrl.text.isNotEmpty && _selectedCard != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4, left: 2),
                    child: Text(
                      'Vencimento sugerido com base no dia ${_selectedCard!.billingDay} do cartão. '
                      'Você pode ajustar abaixo.',
                      style: TextStyle(fontSize: 11, color: kMuted),
                    ),
                  ),
              ],
              const SizedBox(height: 8),
            ],
          ],

          // ── Data do lançamento / vencimento da fatura ──
          TextField(
            controller: _dateCtrl,
            readOnly: true,
            onTap: () => _pickDate(_dateCtrl,
                label: _isCreditCard ? 'Vencimento da fatura' : 'Data'),
            decoration: InputDecoration(
              labelText: _isCreditCard ? 'Vencimento da fatura' : 'Data',
              hintText: _isCreditCard
                  ? 'Define em qual mês entra nos relatórios' : null,
              prefixIcon: Icon(Icons.calendar_today_outlined, color: kMuted, size: 18),
              suffixIcon: Icon(Icons.edit_calendar_outlined, color: kMuted, size: 18),
            ),
          ),
          if (_isCreditCard)
            Padding(
              padding: EdgeInsets.only(top: 3, left: 2, bottom: 4),
              child: Text(
                'Esta data define em qual mês a despesa aparece no painel e no saldo.',
                style: TextStyle(fontSize: 11, color: kMuted),
              ),
            ),
          const SizedBox(height: 16),
          CategorySelector(
            type: widget.type,
            onChanged: (c) => _categoryId = c?.id,
            initialId: widget.tx?.categoryId,
            autoSelectFirst: !_isEdit,
          ),
          if (_isExpense && !_isEdit) ...[
            const SizedBox(height: 16),
            Text('Comprovante (opcional)', style: TextStyle(fontSize: 12, color: kMuted)),
            const SizedBox(height: 6),
            if (_receipt == null)
              ReceiptPickButtons(
                enabled: !_loading,
                onPicked: (file) {
                  if (mounted) setState(() { _receipt = file; _receiptError = null; });
                },
                onError: (message) {
                  if (mounted) setState(() => _receiptError = message);
                },
              )
            else
              ListTile(
                dense: true, contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.attach_file, color: kPurple),
                title: Text(_receipt!.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                trailing: IconButton(
                  tooltip: 'Remover comprovante',
                  icon: const Icon(Icons.close, size: 20),
                  onPressed: _loading ? null : () => setState(() => _receipt = null)),
              ),
            if (_receiptError != null)
              Text(_receiptError!, style: const TextStyle(color: kRed, fontSize: 12)),
          ],
          const SizedBox(height: 20),
          SizedBox(
            width: double.infinity,
            child: ElevatedButton(
              onPressed: _loading ? null : _save,
              style: ElevatedButton.styleFrom(backgroundColor: color),
              child: _loading
                  ? const SizedBox(width: 20, height: 20,
                      child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2))
                  : Text(_isEdit ? 'Salvar alteracoes' : 'Lancar',
                      style: const TextStyle(fontSize: 15)),
            ),
          ),
        ]),
      ),
    );
  }
}
