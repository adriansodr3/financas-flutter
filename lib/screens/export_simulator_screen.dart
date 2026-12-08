import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import '../models/models.dart';
import '../services/db.dart';
import '../theme.dart';
import '../utils/amount_input.dart';

// ─────────────────────────────────────────────────────────────
// Exportar Relatório em PDF
// ─────────────────────────────────────────────────────────────

Future<void> showExportSheet(BuildContext context) async {
  await showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    backgroundColor: kSurface,
    shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
    builder: (ctx) => const _ExportSheet(),
  );
}

class _ExportSheet extends StatefulWidget {
  const _ExportSheet();
  @override
  State<_ExportSheet> createState() => _ExportSheetState();
}

class _ExportSheetState extends State<_ExportSheet> {
  // Seções selecionadas
  final Set<String> _sections = {'transactions', 'fixed', 'installments'};

  // Período
  DateTime _from = DateTime(DateTime.now().year, DateTime.now().month, 1);
  DateTime _to   = DateTime(DateTime.now().year, DateTime.now().month + 1, 0);

  bool _generating = false;
  String? _error;

  static const _sectionLabels = {
    'transactions':  'Lançamentos (entradas e saídas)',
    'fixed':         'Despesas / receitas fixas',
    'installments':  'Parcelamentos',
  };

  String _fmtDate(DateTime d) =>
      '${d.day.toString().padLeft(2,'0')}/${d.month.toString().padLeft(2,'0')}/${d.year}';

  Future<void> _pickDate({required bool isFrom}) async {
    final initial = isFrom ? _from : _to;
    final first   = DateTime(2020);
    final last    = DateTime(2030, 12, 31);
    final picked  = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: first,
      lastDate: last,
      builder: (c, child) => Theme(
        data: Theme.of(c).copyWith(
            colorScheme: ColorScheme.dark(primary: kPurple, surface: kSurface)),
        child: child!),
    );
    if (picked == null || !mounted) return;
    setState(() {
      if (isFrom) {
        _from = picked;
        if (_to.isBefore(_from)) _to = _from;
      } else {
        _to = picked;
        if (_from.isAfter(_to)) _from = _to;
      }
    });
  }

  Future<void> _generate() async {
    if (_sections.isEmpty) {
      setState(() => _error = 'Selecione ao menos uma seção.');
      return;
    }
    setState(() { _generating = true; _error = null; });
    try {
      final dateFrom = _from.toIso8601String().substring(0, 10);
      final dateTo   = _to.toIso8601String().substring(0, 10);
      final fmt      = NumberFormat.currency(locale: 'pt_BR', symbol: 'R\$');

      // Buscar dados conforme seções selecionadas
      List<Transaction>  txs          = [];
      List<FixedExpense> fixedList    = [];
      List<Installment>  installList  = [];

      await Future.wait([
        if (_sections.contains('transactions'))
          DB.getTransactionsByRange(dateFrom, dateTo)
              .then((v) => txs = v),
        if (_sections.contains('fixed'))
          DB.getAllFixed().then((v) => fixedList = v),
        if (_sections.contains('installments'))
          DB.getInstallments().then((v) => installList = v),
      ]);

      final bytes = await _buildPdf(
        fmt: fmt,
        dateFrom: _fmtDate(_from),
        dateTo: _fmtDate(_to),
        txs: txs,
        fixedList: fixedList,
        installList: installList,
      );

      await Printing.sharePdf(
        bytes: bytes,
        filename: 'relatorio_${dateFrom}_${dateTo}.pdf',
      );

      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) setState(() {
        _generating = false;
        _error = 'Erro ao gerar PDF: $e';
      });
    }
  }

  Future<Uint8List> _buildPdf({
    required NumberFormat fmt,
    required String dateFrom,
    required String dateTo,
    required List<Transaction> txs,
    required List<FixedExpense> fixedList,
    required List<Installment> installList,
  }) async {
    final doc = pw.Document();
    final font      = await PdfGoogleFonts.notoSansRegular();
    final fontBold  = await PdfGoogleFonts.notoSansBold();
    final now       = DateFormat('dd/MM/yyyy HH:mm').format(DateTime.now());

    // Cores
    const headerBg  = PdfColor.fromInt(0xFF1E1B4B);
    const accent    = PdfColor.fromInt(0xFF6366F1);
    const rowAlt    = PdfColor.fromInt(0xFFF5F5F5);
    const green     = PdfColor.fromInt(0xFF16A34A);
    const red       = PdfColor.fromInt(0xFFDC2626);

    pw.TextStyle ts(
            {double size = 9,
             pw.Font? f,
             PdfColor color = PdfColors.black}) =>
        pw.TextStyle(font: f ?? font, fontSize: size, color: color);

    pw.Widget sectionTitle(String title) => pw.Container(
          margin: const pw.EdgeInsets.only(top: 16, bottom: 6),
          padding: const pw.EdgeInsets.symmetric(horizontal: 8, vertical: 5),
          decoration: const pw.BoxDecoration(color: accent,
              borderRadius: pw.BorderRadius.all(pw.Radius.circular(4))),
          child: pw.Text(title,
              style: pw.TextStyle(font: fontBold, fontSize: 10,
                  color: PdfColors.white)),
        );

    pw.Widget headerCell(String t) => pw.Padding(
          padding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 4),
          child: pw.Text(t, style: pw.TextStyle(font: fontBold, fontSize: 8,
              color: PdfColors.white)),
        );

    pw.Widget cell(String t, {PdfColor? color, pw.Font? f}) => pw.Padding(
          padding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 3),
          child: pw.Text(t,
              style: ts(size: 8, color: color ?? PdfColors.black, f: f)),
        );

    // ── Monta conteúdo ────────────────────────────────────────
    final content = <pw.Widget>[
      // Cabeçalho do documento
      pw.Container(
        padding: const pw.EdgeInsets.all(12),
        decoration: const pw.BoxDecoration(color: headerBg,
            borderRadius: pw.BorderRadius.all(pw.Radius.circular(6))),
        child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
          pw.Text('Relatório Financeiro',
              style: pw.TextStyle(font: fontBold, fontSize: 16, color: PdfColors.white)),
          pw.SizedBox(height: 4),
          pw.Text('Período: $dateFrom – $dateTo',
              style: ts(size: 10, color: PdfColors.grey300)),
          pw.Text('Gerado em: $now',
              style: ts(size: 9, color: PdfColors.grey400)),
        ]),
      ),
    ];

    // ── Lançamentos ───────────────────────────────────────────
    if (txs.isNotEmpty) {
      double totalInc = 0, totalExp = 0;
      for (final t in txs) {
        if (t.type == 'income') totalInc += t.amount;
        else totalExp += t.amount;
      }

      content.add(sectionTitle('Lançamentos  (${txs.length} registros)'));

      final rows = <pw.TableRow>[
        pw.TableRow(
          decoration: const pw.BoxDecoration(color: accent),
          children: ['Data','Descrição','Categoria','Tipo','Valor','Status','Cartão']
              .map(headerCell).toList(),
        ),
        ...txs.asMap().entries.map((e) {
          final t = e.value;
          final isIncome = t.type == 'income';
          final bg = e.key.isEven ? PdfColors.white : rowAlt;
          return pw.TableRow(
            decoration: pw.BoxDecoration(color: bg),
            children: [
              cell(fmtDate(t.date)),
              cell(t.description ?? '—'),
              cell(t.categoryName ?? '—'),
              cell(isIncome ? 'Entrada' : 'Saída',
                  color: isIncome ? green : red),
              cell(fmt.format(t.amount),
                  color: isIncome ? green : red),
              cell(t.paymentLabel ?? '—'),
              cell(t.creditCardName ?? '—'),
            ],
          );
        }),
      ];

      content.add(pw.Table(
        border: pw.TableBorder.all(color: PdfColors.grey300, width: 0.5),
        columnWidths: const {
          0: pw.FixedColumnWidth(52),
          1: pw.FlexColumnWidth(3),
          2: pw.FlexColumnWidth(2),
          3: pw.FixedColumnWidth(44),
          4: pw.FixedColumnWidth(64),
          5: pw.FixedColumnWidth(52),
          6: pw.FlexColumnWidth(2),
        },
        children: rows,
      ));

      // Totais
      content.add(pw.Container(
        margin: const pw.EdgeInsets.only(top: 6),
        padding: const pw.EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        decoration: pw.BoxDecoration(
            color: rowAlt,
            border: pw.Border.all(color: PdfColors.grey300)),
        child: pw.Row(children: [
          pw.Expanded(child: pw.Text('Total entradas: ${fmt.format(totalInc)}',
              style: pw.TextStyle(font: fontBold, fontSize: 9, color: green))),
          pw.Expanded(child: pw.Text('Total saídas: ${fmt.format(totalExp)}',
              style: pw.TextStyle(font: fontBold, fontSize: 9, color: red))),
          pw.Expanded(child: pw.Text(
              'Saldo: ${fmt.format(totalInc - totalExp)}',
              style: pw.TextStyle(font: fontBold, fontSize: 9,
                  color: totalInc >= totalExp ? green : red))),
        ]),
      ));
    }

    // ── Despesas / Receitas Fixas ─────────────────────────────
    if (fixedList.isNotEmpty) {
      content.add(sectionTitle('Fixos  (${fixedList.length} registros)'));

      final rows = <pw.TableRow>[
        pw.TableRow(
          decoration: const pw.BoxDecoration(color: accent),
          children: ['Descrição','Categoria','Tipo','Valor','Dia venc.','Ativo desde','Status']
              .map(headerCell).toList(),
        ),
        ...fixedList.asMap().entries.map((e) {
          final f = e.value;
          final bg = e.key.isEven ? PdfColors.white : rowAlt;
          return pw.TableRow(
            decoration: pw.BoxDecoration(color: bg),
            children: [
              cell(f.description),
              cell(f.categoryName ?? '—'),
              cell(f.type == 'income' ? 'Entrada' : 'Saída',
                  color: f.type == 'income' ? green : red),
              cell(fmt.format(f.amount),
                  color: f.type == 'income' ? green : red),
              cell(f.dueDay != null ? 'Dia ${f.dueDay}' : '—'),
              cell(fmtDate(f.validFrom)),
              cell(f.active ? 'Ativo' : 'Inativo',
                  color: f.active ? green : PdfColors.grey600),
            ],
          );
        }),
      ];

      content.add(pw.Table(
        border: pw.TableBorder.all(color: PdfColors.grey300, width: 0.5),
        columnWidths: const {
          0: pw.FlexColumnWidth(3),
          1: pw.FlexColumnWidth(2),
          2: pw.FixedColumnWidth(44),
          3: pw.FixedColumnWidth(64),
          4: pw.FixedColumnWidth(50),
          5: pw.FixedColumnWidth(60),
          6: pw.FixedColumnWidth(44),
        },
        children: rows,
      ));
    }

    // ── Parcelamentos ─────────────────────────────────────────
    if (installList.isNotEmpty) {
      content.add(sectionTitle('Parcelamentos  (${installList.length} registros)'));

      final rows = <pw.TableRow>[
        pw.TableRow(
          decoration: const pw.BoxDecoration(color: accent),
          children: ['Descrição','Categoria','Total','Parcelas','Valor/parc.','Início']
              .map(headerCell).toList(),
        ),
        ...installList.asMap().entries.map((e) {
          final inst = e.value;
          final bg = e.key.isEven ? PdfColors.white : rowAlt;
          return pw.TableRow(
            decoration: pw.BoxDecoration(color: bg),
            children: [
              cell(inst.description),
              cell(inst.categoryName ?? '—'),
              cell(fmt.format(inst.totalAmount), color: red),
              cell('${inst.totalParcelas}x'),
              cell(fmt.format(inst.installmentAmount)),
              cell(fmtDate(inst.startDate)),
            ],
          );
        }),
      ];

      content.add(pw.Table(
        border: pw.TableBorder.all(color: PdfColors.grey300, width: 0.5),
        columnWidths: const {
          0: pw.FlexColumnWidth(3),
          1: pw.FlexColumnWidth(2),
          2: pw.FixedColumnWidth(64),
          3: pw.FixedColumnWidth(44),
          4: pw.FixedColumnWidth(64),
          5: pw.FixedColumnWidth(60),
        },
        children: rows,
      ));
    }

    // Rodapé de página
    doc.addPage(pw.MultiPage(
      pageFormat: PdfPageFormat.a4,
      margin: const pw.EdgeInsets.all(24),
      footer: (ctx) => pw.Row(
        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
        children: [
          pw.Text('Gerado pelo app Finanças Pessoais',
              style: ts(size: 7, color: PdfColors.grey500)),
          pw.Text('Pág. ${ctx.pageNumber}/${ctx.pagesCount}',
              style: ts(size: 7, color: PdfColors.grey500)),
        ],
      ),
      build: (_) => content,
    ));

    return doc.save();
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 20, 24, 40),
      child: Column(mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start, children: [
        // Handle
        Center(child: Container(width: 36, height: 4,
          margin: const EdgeInsets.only(bottom: 16),
          decoration: BoxDecoration(color: kBorder,
              borderRadius: BorderRadius.circular(2)))),

        const Text('Exportar Relatório',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
        const SizedBox(height: 4),
        Text('Gera um PDF detalhado para análise',
            style: TextStyle(fontSize: 13, color: kMuted)),
        const SizedBox(height: 20),

        // Período
        Text('PERÍODO', style: TextStyle(fontSize: 11, color: kMuted,
            fontWeight: FontWeight.w600, letterSpacing: 0.8)),
        const SizedBox(height: 8),
        Row(children: [
          Expanded(child: _DateButton(
            label: 'De',
            date: _fmtDate(_from),
            onTap: () => _pickDate(isFrom: true),
          )),
          const SizedBox(width: 10),
          Expanded(child: _DateButton(
            label: 'Até',
            date: _fmtDate(_to),
            onTap: () => _pickDate(isFrom: false),
          )),
        ]),
        const SizedBox(height: 20),

        // Seções
        Text('O QUE INCLUIR', style: TextStyle(fontSize: 11, color: kMuted,
            fontWeight: FontWeight.w600, letterSpacing: 0.8)),
        const SizedBox(height: 8),
        ..._sectionLabels.entries.map((e) => CheckboxListTile(
          value: _sections.contains(e.key),
          onChanged: (v) => setState(() {
            if (v == true) _sections.add(e.key);
            else _sections.remove(e.key);
          }),
          title: Text(e.value, style: const TextStyle(fontSize: 14)),
          activeColor: kPurple,
          contentPadding: EdgeInsets.zero,
          controlAffinity: ListTileControlAffinity.leading,
          dense: true,
        )),
        const SizedBox(height: 4),
        // Atalho "Tudo"
        TextButton.icon(
          onPressed: () => setState(() =>
              _sections.addAll(_sectionLabels.keys)),
          icon: Icon(Icons.select_all, size: 16, color: kPurple),
          label: Text('Selecionar tudo', style: TextStyle(color: kPurple, fontSize: 13)),
          style: TextButton.styleFrom(padding: EdgeInsets.zero,
              minimumSize: Size.zero, tapTargetSize: MaterialTapTargetSize.shrinkWrap),
        ),

        if (_error != null) ...[
          const SizedBox(height: 8),
          Text(_error!, style: const TextStyle(color: kRed, fontSize: 13)),
        ],
        const SizedBox(height: 20),

        SizedBox(width: double.infinity, child: ElevatedButton.icon(
          onPressed: _generating ? null : _generate,
          icon: _generating
              ? const SizedBox(width: 16, height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
              : const Icon(Icons.picture_as_pdf_outlined),
          label: Text(_generating ? 'Gerando PDF…' : 'Gerar e baixar PDF'),
          style: ElevatedButton.styleFrom(backgroundColor: kPurple,
              foregroundColor: Colors.white, padding: const EdgeInsets.symmetric(vertical: 14)),
        )),
      ]),
    );
  }
}

class _DateButton extends StatelessWidget {
  final String label, date;
  final VoidCallback onTap;
  const _DateButton({required this.label, required this.date, required this.onTap});

  @override
  Widget build(BuildContext context) => InkWell(
    onTap: onTap,
    borderRadius: BorderRadius.circular(10),
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        border: Border.all(color: kBorder),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(children: [
        Icon(Icons.calendar_today_outlined, size: 15, color: kMuted),
        const SizedBox(width: 8),
        Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label, style: TextStyle(fontSize: 10, color: kMuted)),
          Text(date, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
        ]),
      ]),
    ),
  );
}

// ─────────────────────────────────────────────────────────────
// Simulador de Compras
// ─────────────────────────────────────────────────────────────

Future<void> showSimulatorSheet(BuildContext context) async {
  await showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    backgroundColor: kSurface,
    shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
    builder: (ctx) => const _SimulatorSheet(),
  );
}

class _SimulatorSheet extends StatefulWidget {
  const _SimulatorSheet();
  @override
  State<_SimulatorSheet> createState() => _SimulatorSheetState();
}

class _SimulatorSheetState extends State<_SimulatorSheet> {
  final _amtCtrl  = TextEditingController();
  final _parcCtrl = TextEditingController(text: '1');
  bool  _parcelado = false;
  bool  _loading   = false;
  String? _error;
  DateTime _startDate = DateTime(DateTime.now().year, DateTime.now().month, 1);

  // Resultado
  List<_MonthFlow>? _flow;
  final _fmt = NumberFormat.currency(locale: 'pt_BR', symbol: 'R\$');
  final _months = ['Jan','Fev','Mar','Abr','Mai','Jun',
                   'Jul','Ago','Set','Out','Nov','Dez'];

  @override
  void dispose() {
    _amtCtrl.dispose();
    _parcCtrl.dispose();
    super.dispose();
  }

  Future<void> _pickStartDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _startDate,
      firstDate: DateTime(2020),
      lastDate: DateTime(2035, 12),
    );
    if (picked != null) {
      setState(() {
        // Normaliza para o 1º dia do mês escolhido
        _startDate = DateTime(picked.year, picked.month, 1);
        _flow = null;
      });
    }
  }

  Future<void> _simulate() async {
    final amt  = parsePositiveAmount(_amtCtrl.text);
    final parc = int.tryParse(_parcCtrl.text.trim()) ?? 1;
    if (amt == null || amt <= 0) {
      setState(() => _error = 'Informe um valor válido.');
      return;
    }
    if (_parcelado && (parc < 2 || parc > 120)) {
      setState(() => _error = 'Informe entre 2 e 120 parcelas.');
      return;
    }
    setState(() { _loading = true; _error = null; _flow = null; });

    try {
      final nMonths = _parcelado ? parc : 1;
      // Usa a data de início escolhida pelo usuário
      final rawFlow = await DB.getMonthlyFlow(_startDate, months: nMonths + 1);

      final installAmt = _parcelado ? amt / parc : amt;

      final flow = rawFlow.asMap().entries.map((e) {
        final f      = e.value;
        final impact = e.key < nMonths ? installAmt : 0.0;
        return _MonthFlow(
          year:         f['year'] as int,
          month:        f['month'] as int,
          income:       f['income'] as double,
          expenses:     f['expenses'] as double,
          newExpense:   impact,
        );
      }).toList();

      setState(() { _flow = flow; _loading = false; });
    } catch (e) {
      setState(() {
        _loading = false;
        _error = 'Erro ao simular: $e';
      });
    }
  }

  Widget _flowCard(_MonthFlow f, {required bool isFirst}) {
    final balanceNow  = f.income - f.expenses;
    final balanceWith = f.income - f.expenses - f.newExpense;
    final hasImpact   = f.newExpense > 0;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: kSurface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
            color: hasImpact ? kPurple.withOpacity(0.4) : kBorder),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Text('${_months[f.month - 1]} ${f.year}',
              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
          if (hasImpact) ...[
            const SizedBox(width: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: kPurple.withOpacity(0.15),
                borderRadius: BorderRadius.circular(4),
              ),
              child: Text('–${_fmt.format(f.newExpense)}',
                  style: TextStyle(fontSize: 11, color: kPurple,
                      fontWeight: FontWeight.w600)),
            ),
          ],
        ]),
        const SizedBox(height: 8),
        Row(children: [
          Expanded(child: _FlowRow(
            label: 'Entradas', value: f.income, color: kGreen, fmt: _fmt)),
          Expanded(child: _FlowRow(
            label: 'Saídas', value: f.expenses, color: kRed, fmt: _fmt)),
        ]),
        if (hasImpact) Padding(
          padding: const EdgeInsets.only(top: 4),
          child: _FlowRow(label: 'Nova compra',
              value: f.newExpense, color: kOrange, fmt: _fmt),
        ),
        const Divider(height: 16),
        Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
          Text('Saldo atual', style: TextStyle(fontSize: 12,
              color: balanceNow >= 0 ? kGreen : kRed)),
          Text(_fmt.format(balanceNow),
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600,
                  color: balanceNow >= 0 ? kGreen : kRed)),
        ]),
        if (hasImpact) Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text('Saldo com compra',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700,
                    color: balanceWith >= 0 ? kGreen : kRed)),
            Text(_fmt.format(balanceWith),
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700,
                    color: balanceWith >= 0 ? kGreen : kRed)),
          ],
        ),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.6,
      minChildSize: 0.4,
      maxChildSize: 0.95,
      builder: (ctx, scroll) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.of(ctx).viewInsets.bottom),
        child: ListView(controller: scroll,
            padding: const EdgeInsets.fromLTRB(24, 8, 24, 40), children: [
          // Handle
          Center(child: Container(width: 36, height: 4,
            margin: const EdgeInsets.only(bottom: 16),
            decoration: BoxDecoration(color: kBorder,
                borderRadius: BorderRadius.circular(2)))),

          const Text('Simulador de Compras',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
          const SizedBox(height: 4),
          Text('Veja o impacto no seu fluxo de caixa antes de comprar',
              style: TextStyle(fontSize: 13, color: kMuted)),
          const SizedBox(height: 20),

          // Valor
          TextField(
            controller: _amtCtrl,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(
              labelText: 'Valor da compra',
              prefixText: 'R\$ ',
            ),
          ),
          const SizedBox(height: 12),

          // Data de início
          GestureDetector(
            onTap: _pickStartDate,
            child: InputDecorator(
              decoration: InputDecoration(
                labelText: 'Mês de início',
                prefixIcon: Icon(Icons.calendar_month_outlined, color: kMuted),
              ),
              child: Text(
                '${_months[_startDate.month - 1]} ${_startDate.year}',
                style: TextStyle(fontSize: 15, color: kText),
              ),
            ),
          ),
          const SizedBox(height: 12),

          // Toggle à vista / parcelado
          Row(children: [
            Expanded(child: _ModeBtn(
              label: 'À vista',
              icon: Icons.payments_outlined,
              selected: !_parcelado,
              onTap: () => setState(() { _parcelado = false; _parcCtrl.text = '1'; }),
            )),
            const SizedBox(width: 10),
            Expanded(child: _ModeBtn(
              label: 'Parcelado',
              icon: Icons.view_list_outlined,
              selected: _parcelado,
              onTap: () => setState(() { _parcelado = true; _parcCtrl.text = '12'; }),
            )),
          ]),

          if (_parcelado) ...[
            const SizedBox(height: 12),
            TextField(
              controller: _parcCtrl,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                labelText: 'Número de parcelas',
                suffixText: 'x',
              ),
            ),
          ],

          if (_error != null) ...[
            const SizedBox(height: 8),
            Text(_error!, style: const TextStyle(color: kRed, fontSize: 13)),
          ],
          const SizedBox(height: 16),

          SizedBox(width: double.infinity, child: ElevatedButton.icon(
            onPressed: _loading ? null : _simulate,
            icon: _loading
                ? const SizedBox(width: 16, height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                : const Icon(Icons.calculate_outlined),
            label: Text(_loading ? 'Calculando…' : 'Simular impacto'),
            style: ElevatedButton.styleFrom(backgroundColor: kPurple,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(vertical: 14)),
          )),

          // Resultados
          if (_flow != null) ...[
            const SizedBox(height: 20),
            Text('IMPACTO NO FLUXO DE CAIXA',
                style: TextStyle(fontSize: 11, color: kMuted,
                    fontWeight: FontWeight.w600, letterSpacing: 0.8)),
            const SizedBox(height: 10),
            ..._flow!.asMap().entries.map((e) =>
                _flowCard(e.value, isFirst: e.key == 0)),
          ],
        ]),
      ),
    );
  }
}

class _ModeBtn extends StatelessWidget {
  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;
  const _ModeBtn({required this.label, required this.icon,
      required this.selected, required this.onTap});

  @override
  Widget build(BuildContext context) => GestureDetector(
    onTap: onTap,
    child: AnimatedContainer(
      duration: const Duration(milliseconds: 180),
      padding: const EdgeInsets.symmetric(vertical: 12),
      decoration: BoxDecoration(
        color: selected ? kPurple : kSurface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
            color: selected ? kPurple : kBorder, width: 1.5),
      ),
      child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
        Icon(icon, size: 16,
            color: selected ? Colors.white : kMuted),
        const SizedBox(width: 6),
        Text(label,
            style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13,
                color: selected ? Colors.white : kMuted)),
      ]),
    ),
  );
}

class _FlowRow extends StatelessWidget {
  final String label;
  final double value;
  final Color color;
  final NumberFormat fmt;
  const _FlowRow({required this.label, required this.value,
      required this.color, required this.fmt});

  @override
  Widget build(BuildContext context) => Row(children: [
    Text('$label: ', style: TextStyle(fontSize: 12, color: kMuted)),
    Text(fmt.format(value),
        style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: color)),
  ]);
}

class _MonthFlow {
  final int year, month;
  final double income, expenses, newExpense;
  const _MonthFlow({
    required this.year, required this.month,
    required this.income, required this.expenses,
    required this.newExpense,
  });
}
