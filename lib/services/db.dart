import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:supabase_flutter/supabase_flutter.dart';
import '../models/models.dart';
import 'receipt_picker.dart' show PickedReceipt, ReceiptException;

class DB {
  static final _sb = Supabase.instance.client;
  static String get uid {
    final user = _sb.auth.currentUser;
    if (user == null) throw Exception('Usuario nao autenticado');
    return user.id;
  }

  // ── Categories ────────────────────────────────────────────

  static Future<List<Category>> getCategories({String? type}) async {
    var q = _sb.from('categories').select().eq('user_id', uid);
    if (type != null) {
      final data = await q.eq('type', type).order('name');
      return (data as List).map((m) => Category.fromMap(m)).toList();
    }
    final data = await q.order('type').order('name');
    return (data as List).map((m) => Category.fromMap(m)).toList();
  }

  static Future<void> createCategory(
      String name, String type, String icon) async {
    await _sb.from('categories').insert({
      'user_id': uid,
      'name': name,
      'type': type,
      'icon': icon,
      'color': type == 'income' ? '#22c55e' : '#ef4444',
    });
  }

  /// Preserve historic classification by refusing to delete a used category.
  static Future<bool> deleteCategory(String id) async {
    final deleted = await _sb.rpc('delete_unused_finance_category',
        params: {'p_id': id});
    return deleted == true;
  }

  // ── Seed default categories on first login ────────────────

  static Future<void> seedDefaultCategories() async {
    final user = _sb.auth.currentUser;
    if (user == null) return; // sem sessao, nao faz nada
    final existing = await _sb
        .from('categories')
        .select('id')
        .eq('user_id', user.id)
        .limit(1);
    if ((existing as List).isNotEmpty) return;

    final defaults = [
      {'name': 'Salario', 'type': 'income', 'icon': 'work', 'color': '#22c55e'},
      {'name': 'Freelance', 'type': 'income', 'icon': 'computer', 'color': '#10b981'},
      {'name': 'Outros', 'type': 'income', 'icon': 'add_circle', 'color': '#8b5cf6'},
      {'name': 'Moradia', 'type': 'expense', 'icon': 'home', 'color': '#ef4444'},
      {'name': 'Alimentacao', 'type': 'expense', 'icon': 'restaurant', 'color': '#f97316'},
      {'name': 'Transporte', 'type': 'expense', 'icon': 'directions_car', 'color': '#eab308'},
      {'name': 'Saude', 'type': 'expense', 'icon': 'favorite', 'color': '#14b8a6'},
      {'name': 'Educacao', 'type': 'expense', 'icon': 'school', 'color': '#6366f1'},
      {'name': 'Lazer', 'type': 'expense', 'icon': 'celebration', 'color': '#ec4899'},
      {'name': 'Contas', 'type': 'expense', 'icon': 'receipt_long', 'color': '#64748b'},
      {'name': 'Roupas', 'type': 'expense', 'icon': 'checkroom', 'color': '#a855f7'},
      {'name': 'Outros', 'type': 'expense', 'icon': 'more_horiz', 'color': '#94a3b8'},
    ];

    await _sb.from('categories').upsert(
      defaults.map((d) => {...d, 'user_id': user.id}).toList(),
      onConflict: 'user_id,name,type', ignoreDuplicates: true,
    );
  }

  // ── Transactions ──────────────────────────────────────────

  static Future<List<Transaction>> getTransactions(int year, int month) async {
    final start = '${year.toString().padLeft(4,'0')}-${month.toString().padLeft(2,'0')}-01';
    final endM = month == 12 ? 1 : month + 1;
    final endY = month == 12 ? year + 1 : year;
    final end = '${endY.toString().padLeft(4,'0')}-${endM.toString().padLeft(2,'0')}-01';

    await _ensureFixedThrough(year, month);
    final transactions = <Transaction>[];
    const pageSize = 500;
    for (var offset = 0; ; offset += pageSize) {
      final data = await _sb
          .from('transactions')
          .select('*, categories(name, icon, color), credit_cards(name), receipts(id)')
          .eq('user_id', uid)
          .gte('date', start)
          .lt('date', end)
          .order('date', ascending: false)
          .order('created_at', ascending: false)
          .order('id')
          .range(offset, offset + pageSize - 1) as List;
      transactions.addAll(data.map((m) => Transaction.fromMap(m)));
      if (data.length < pageSize) return transactions;
    }
  }

  static Future<void> setTransactionPaid(String id, bool paid) async {
    await _sb.rpc('finops_set_expense_paid', params: {'p_id': id, 'p_paid': paid});
  }

  /// Saldo acumulado antes do mês; o banco gera os fixos do caminho e soma.
  static Future<double> getBalanceBefore(int year, int month) async {
    final total = await _sb.rpc('finops_balance_before', params: {
      'p_date': _financeIsoDate(DateTime(year, month, 1)),
    });
    return (total as num).toDouble();
  }

  /// O banco mantém os fixos gerados 12 meses à frente. Só consultas além
  /// disso precisam pedir que ele preencha até o mês final.
  static Future<void> _ensureFixedThrough(int year, int month) async {
    final now = DateTime.now();
    if ((year - now.year) * 12 + month - now.month > 11) {
      await materializeFixed(year, month);
    }
  }

  /// Junta todas as páginas: a API devolve no máximo 1000 linhas por vez.
  static Future<List<dynamic>> _allPages(
      Future<dynamic> Function(int from, int to) fetch) async {
    const pageSize = 500;
    final rows = <dynamic>[];
    while (true) {
      final page = await fetch(rows.length, rows.length + pageSize - 1) as List;
      rows.addAll(page);
      if (page.length < pageSize) return rows;
    }
  }

  /// Retorna o id do lançamento criado.
  static Future<String> createTransaction({
    required String type,
    required double amount,
    required String description,
    required String date,
    String? categoryId,
    bool isFixed = false,
    String? fixedExpenseId,
    String? installmentId,
    int? installmentNumber,
    String? creditCardId,
    String? purchaseDate,
    bool? isPaid,
  }) async {
    final row = await _sb.from('transactions').insert({
      'user_id': uid,
      'category_id': categoryId,
      'type': type,
      'amount': amount,
      'description': description,
      'date': date,
      'is_fixed': isFixed,
      'fixed_expense_id': fixedExpenseId,
      'installment_id': installmentId,
      'installment_number': installmentNumber,
      'credit_card_id': creditCardId,
      'purchase_date': purchaseDate,
      if (isPaid != null) 'is_paid': isPaid,
    }).select('id').single();
    return row['id'] as String;
  }

  // ── Comprovantes ──────────────────────────────────────────
  // A leitura é direta (cada um só vê os seus). Envio e exclusão passam pela
  // função "receipts", que valida o arquivo; o banco recusa gravação direta.

  static const _receiptsUrl =
      'https://cogmxnspkpqycygqlvwu.supabase.co/functions/v1/receipts';

  static Future<List<Receipt>> getReceipts(String transactionId) async {
    final rows = await _sb.from('receipts')
        .select('id, path, file_name, mime_type, size_bytes')
        .eq('transaction_id', transactionId)
        .order('created_at', ascending: true) as List;
    return Future.wait(rows.map((r) async => Receipt(
          id: r['id'] as String,
          fileName: r['file_name'] as String,
          mimeType: r['mime_type'] as String,
          sizeBytes: r['size_bytes'] as int,
          url: await _sb.storage.from('receipts')
              .createSignedUrl(r['path'] as String, 600),
        )));
  }

  static Future<void> uploadReceipt(String transactionId, PickedReceipt file) =>
      _receiptRequest('POST', {'transaction_id': transactionId}, file: file);

  static Future<void> deleteReceipt(String id) =>
      _receiptRequest('DELETE', {'id': id});

  static Future<void> _receiptRequest(String method, Map<String, String> query,
      {PickedReceipt? file}) async {
    if (_sb.auth.currentSession?.isExpired ?? false) await _sb.auth.refreshSession();
    final token = _sb.auth.currentSession?.accessToken;
    if (token == null) throw const ReceiptException('Sua sessão expirou. Entre de novo.');
    final request = http.Request(
        method, Uri.parse(_receiptsUrl).replace(queryParameters: query));
    request.headers['Authorization'] = 'Bearer $token';
    if (file != null) {
      request.headers['Content-Type'] = 'application/octet-stream';
      request.headers['X-File-Name'] = Uri.encodeComponent(file.name);
      request.bodyBytes = file.bytes;
    }
    final response = await http.Response.fromStream(
        await request.send().timeout(const Duration(seconds: 60)));
    if (response.statusCode >= 200 && response.statusCode < 300) return;
    String? message;
    try {
      message = (jsonDecode(utf8.decode(response.bodyBytes)) as Map)['error'] as String?;
    } catch (_) {}
    throw ReceiptException(message ?? 'Não foi possível concluir. Tente de novo.');
  }

  static Future<void> updateTransaction({
    required String id,
    required double amount,
    required String description,
    required String date,
    String? categoryId,
    // cartão — usar _sentinel para distinguir "não alterar" de "remover"
    Object? creditCardId = _unset,
    Object? purchaseDate = _unset,
  }) async {
    final Map<String, dynamic> body = {
      'amount': amount,
      'description': description,
      'date': date,
      'category_id': categoryId,
    };
    if (creditCardId != _unset) body['credit_card_id'] = creditCardId;
    if (purchaseDate  != _unset) body['purchase_date']  = purchaseDate;
    await _sb.from('transactions').update(body).eq('id', id).eq('user_id', uid);
  }

  static const Object _unset = Object();

  static Future<void> deleteTransaction(String id) async {
    await _sb.from('transactions').delete().eq('id', id).eq('user_id', uid);
  }

  static Future<List<Map<String, dynamic>>> getSummaryByCategory(
      int year, int month) async {
    return summarizeTransactionsByCategory(await getTransactions(year, month));
  }

  static List<Map<String, dynamic>> summarizeTransactionsByCategory(
      List<Transaction> txs) {
    final Map<String, Map<String, dynamic>> groups = {};
    for (final t in txs) {
      final key = '${t.categoryId ?? "none"}_${t.type}';
      if (!groups.containsKey(key)) {
        groups[key] = {
          'category_id': t.categoryId,
          'name': t.categoryName ?? 'Sem categoria',
          'icon': t.categoryIcon ?? 'more_horiz',
          'type': t.type,
          'total': 0.0,
        };
      }
      groups[key]!['total'] = (groups[key]!['total'] as double) + t.amount;
    }
    return groups.values.toList()
      ..sort((a, b) => (b['total'] as double).compareTo(a['total'] as double));
  }

  // ── Fixed Expenses ────────────────────────────────────────

  static Future<List<FixedExpense>> getActiveFixed() async {
    final data = await _sb
        .from('fixed_expenses')
        .select('*, categories(name, icon, color), credit_cards(name)')
        .eq('user_id', uid)
        .eq('active', true)
        .order('description');
    return (data as List).map((m) => FixedExpense.fromMap(m)).toList();
  }

  // An absent migration disables generation, not access to rows already saved.
  static Future<bool> materializeFixed(int year, int month) async {
    try {
      await _sb.rpc('finops_materialize_fixed', params: {
        'p_month': _financeIsoDate(DateTime(year, month, 1)),
      });
      return true;
    } on PostgrestException catch (error) {
      if (error.code == 'PGRST202') return false;
      rethrow;
    }
  }

  static Future<void> createFixed({
    required String type,
    required double amount,
    required String description,
    String? categoryId,
    String? validFrom,
    int? dueDay,
    String? creditCardId,
  }) async {
    await _sb.rpc('finops_create_fixed', params: {
      'p_type': type,
      'p_amount': amount,
      'p_description': description,
      'p_category': categoryId,
      'p_valid_from': validFrom ?? _financeIsoDate(DateTime(DateTime.now().year, DateTime.now().month, 1)),
      'p_due_day': dueDay,
      if (creditCardId != null) 'p_credit_card': creditCardId,
    });
  }

  static Future<void> deactivateFixed(String id) async {
    await _sb.from('fixed_expenses').update({'active': false})
        .eq('id', id).eq('user_id', uid);
  }

  static Future<void> deleteFixedMonth(
      String txId, String fixedExpenseId, int year, int month) async {
    await _sb.rpc('finops_fixed_occurrence_action', params: {
      'p_id': txId,
      'p_fixed_id': fixedExpenseId,
      'p_action': 'delete',
      'p_expected_date': null,
      'p_date': null,
      'p_amount': null,
      'p_description': null,
      'p_category': null,
    });
  }

  static Future<void> editFixedMonth({
    required String txId,
    required String fixedExpenseId,
    required int year,
    required int month,
    required double amount,
    required String description,
    required String date,
    String? categoryId,
    required String type,
  }) async {
    await _sb.rpc('finops_fixed_occurrence_action', params: {
      'p_id': txId,
      'p_fixed_id': fixedExpenseId,
      'p_action': 'edit',
      'p_expected_date': null,
      'p_date': date,
      'p_amount': amount,
      'p_description': description,
      'p_category': categoryId,
    });
  }

  // ── Installments ──────────────────────────────────────────

  static Future<void> updateInstallment({
    required String id,
    required String description,
    String? categoryId,
  }) async {
    // Atualiza o registro principal
    await _sb.from('installments').update({
      'description': description,
      'category_id': categoryId,
    }).eq('id', id).eq('user_id', uid);
    // Atualiza category_id nas parcelas existentes
    await _sb.from('transactions').update({
      'category_id': categoryId,
    }).eq('installment_id', id).eq('user_id', uid);
    // Atualiza prefixo da descricao nas parcelas (mantendo o numero da parcela)
    final parcelas = await _sb
        .from('transactions')
        .select('id, installment_number, description')
        .eq('installment_id', id)
        .eq('user_id', uid);
    // Buscar total de parcelas
    final inst = await _sb.from('installments').select('total_parcelas').eq('id', id).single();
    final total = inst['total_parcelas'] as int;
    for (final p in parcelas as List) {
      final n = p['installment_number'] as int;
      await _sb.from('transactions').update({
        'description': '$description ($n/$total)',
        'category_id': categoryId,
      }).eq('id', p['id']).eq('user_id', uid);
    }
  }

  static Future<List<Installment>> getInstallments() async {
    final data = await _sb
        .from('installments')
        .select('*, categories(name, icon)')
        .eq('user_id', uid)
        .order('start_date', ascending: false);
    final open = (data as List).where((m) => m['closed_at'] == null).toList();
    if (open.isEmpty) return [];

    // O cartão fica nas parcelas. Não há chave estrangeira entre as tabelas,
    // então a leitura é separada; a ordem garante todos os planos primeiro.
    final linked = await _sb
        .from('transactions')
        .select('installment_id, credit_card_id, credit_cards(name)')
        .eq('user_id', uid)
        .not('installment_id', 'is', null)
        .not('credit_card_id', 'is', null)
        .order('installment_number') as List;
    return open
        .map((m) => Installment.fromMap({
              ...m as Map<String, dynamic>,
              'transactions':
                  linked.where((t) => t['installment_id'] == m['id']).toList(),
            }))
        .toList();
  }

  static Future<List<Transaction>> getInstallmentParcelas(String instId) async {
    final data = await _sb
        .from('transactions')
        .select()
        .eq('user_id', uid)
        .eq('installment_id', instId)
        .order('installment_number');
    return (data as List).map((m) => Transaction.fromMap(m)).toList();
  }

  static Future<void> createInstallment({
    required String description,
    required double totalAmount,
    required int nParcelas,
    required String startDate,
    String? categoryId,
    String? creditCardId,
  }) async {
    await _sb.rpc('finops_create_installment', params: {
      'p_description': description,
      'p_amount': totalAmount / nParcelas,
      'p_count': nParcelas,
      'p_start': startDate,
      'p_category': categoryId,
      if (creditCardId != null) 'p_credit_card': creditCardId,
    });
  }

  static Future<Map<String, double>> getInstallmentPaidPending(
      String instId) async {
    final parcelas = await getInstallmentParcelas(instId);
    final now = DateTime.now();
    final cutoff = DateTime(now.year, now.month, now.day);
    double paid = 0, pending = 0;
    for (final p in parcelas) {
      final d = DateTime.parse(p.date);
      if (d.isBefore(cutoff)) {
        paid += p.amount;
      } else if (p.isPaid != true) {
        pending += p.amount;
      }
    }
    return {'paid': paid, 'pending': double.parse(pending.toStringAsFixed(2))};
  }

  static Future<double> settleInstallment(
    Installment inst, {
    required double expectedAmount,
    required String confirmedDate,
  }) async {
    final result = await _sb.rpc('finops_close_installment', params: {
      'p_id': inst.id,
      'p_mode': 'settle',
      'p_on': confirmedDate,
      'p_expected': expectedAmount,
    });
    return (result as num).toDouble();
  }

  static Future<void> editInstallment({
    required String instId,
    required String description,
    String? categoryId,
  }) async {
    // Atualizar registro do parcelamento
    await _sb.from('installments').update({
      'description': description,
      'category_id': categoryId,
    }).eq('id', instId).eq('user_id', uid);
    // Atualizar categoria das transactions vinculadas
    await _sb.from('transactions')
        .update({'category_id': categoryId})
        .eq('installment_id', instId)
        .eq('user_id', uid);
    // Atualizar descrições (manter o padrão "desc (N/total)")
    final parcelas = await _sb.from('transactions')
        .select('id, installment_number')
        .eq('installment_id', instId)
        .eq('user_id', uid)
        .order('installment_number');
    final inst = await _sb.from('installments')
        .select('total_parcelas')
        .eq('id', instId)
        .single();
    final total = inst['total_parcelas'] as int;
    for (final p in parcelas as List) {
      final n = p['installment_number'] as int;
      await _sb.from('transactions').update({
        'description': '$description ($n/$total)',
      }).eq('id', p['id']);
    }
  }

  static Future<void> cancelInstallment(String instId) async {
    await _sb.rpc('finops_close_installment', params: {
      'p_id': instId,
      'p_mode': 'cancel',
      'p_on': _financeIsoDate(DateTime.now()),
      'p_expected': null,
    });
  }

  // ── Investments ──────────────────────────────────────────

  static Future<List<Map<String, dynamic>>> getInvestments() async {
    final data = await _sb
        .from('investments')
        .select()
        .eq('user_id', uid)
        .order('created_at', ascending: false);
    return List<Map<String, dynamic>>.from(data as List);
  }

  static Future<void> createInvestment({
    required String name,
    required double amount,
    required String type,
    required String date,
    String? notes,
  }) async {
    await _sb.rpc('create_investment_with_transaction', params: {
      'p_name': name,
      'p_amount': amount,
      'p_type': type,
      'p_date': date,
      'p_notes': notes,
    });
  }

  static Future<void> deleteInvestment(String id) async {
    await _sb.rpc('delete_investment_with_transaction', params: {'p_id': id});
  }

  // ── Advance payment (adiantar para mês atual) ─────────────

  static Future<void> advanceTransaction({
    required String txId,
    required String newDate,
    String? fixedExpenseId,
    String? originalDate,
  }) async {
    if (fixedExpenseId != null) {
      await _sb.rpc('finops_fixed_occurrence_action', params: {
        'p_id': txId,
        'p_fixed_id': fixedExpenseId,
        'p_action': 'advance',
        'p_expected_date': originalDate,
        'p_date': newDate,
        'p_amount': null,
        'p_description': null,
        'p_category': null,
      });
      return;
    }
    await _sb.from('transactions')
        .update({'date': newDate})
        .eq('id', txId)
        .eq('user_id', uid);
  }

  static String _financeIsoDate(DateTime date) {
    final month = date.month.toString().padLeft(2, '0');
    final day = date.day.toString().padLeft(2, '0');
    return '${date.year}-$month-$day';
  }

  // ── Edit fixed forward (mês atual em diante) ─────────────

  static Future<void> editFixedForward({
    required String fixedId,
    required double amount,
    required String description,
    String? categoryId,
    required int fromYear,
    required int fromMonth,
    int? dueDay,
    String? creditCardId,
  }) async {
    await _sb.rpc('finops_change_fixed', params: {
      'p_id': fixedId,
      'p_from_month': _financeIsoDate(DateTime(fromYear, fromMonth, 1)),
      'p_deactivate': false,
      'p_description': description,
      'p_amount': amount,
      'p_category': categoryId,
      'p_due_day': dueDay,
      'p_credit_card': creditCardId,
      'p_set_card': true,
    });
  }

  // ── Deactivate fixed forward (mantém meses passados) ─────

  static Future<void> deactivateFixedForward({
    required String fixedId,
    required int fromYear,
    required int fromMonth,
  }) async {
    await _sb.rpc('finops_change_fixed', params: {
      'p_id': fixedId,
      'p_from_month': _financeIsoDate(DateTime(fromYear, fromMonth, 1)),
      'p_deactivate': true,
      'p_description': null,
      'p_amount': null,
      'p_category': null,
      'p_due_day': null,
    });
  }

  // ── Update installment all months ────────────────────────

  static Future<void> updateInstallmentFull({
    required String instId,
    required String description,
    required double newAmount,
    required int newParcelas,
    required String startDate,
    String? categoryId,
    String? creditCardId,
  }) async {
    await _sb.rpc('finops_modify_installment', params: {
      'p_id': instId,
      'p_description': description,
      'p_amount': newAmount,
      'p_count': newParcelas,
      'p_start': startDate,
      'p_category': categoryId,
      'p_from': _financeIsoDate(DateTime.now()),
      'p_credit_card': creditCardId,
      'p_set_card': true,
    });
  }

  // ── Avatar ───────────────────────────────────────────────

  // Pasta privada: leitura por link temporário, gravação só pela função
  // "receipts", com a mesma validação dos comprovantes.

  static Future<String?> getAvatarUrl() async {
    final userId = uid;
    final bucket = _sb.storage.from('avatars');
    final objects = await bucket.list(path: userId);
    if (!objects.any((object) => object.name == 'avatar')) return null;
    return bucket.createSignedUrl('$userId/avatar', 3600);
  }

  static Future<void> removeAvatar() =>
      _receiptRequest('DELETE', {'avatar': '1'});

  static Future<String?> uploadAvatar(PickedReceipt file) async {
    await _receiptRequest('POST', {'avatar': '1'}, file: file);
    return getAvatarUrl();
  }

  // ── Reset all user data ───────────────────────────────────

  static Future<void> resetAllData() async {
    await _sb.rpc('reset_all_finance_data');
  }

  // ── Reports helpers ──────────────────────────────────────

  /// Retorna stats de receita/despesa para um mês, classificando despesas
  /// em fixas, parceladas e variáveis.
  static Future<Map<String, double>> getMonthStats(int year, int month) async {
    final txs = await getTransactions(year, month);
    double income = 0, expense = 0, fixedExp = 0, instExp = 0, varExp = 0;
    for (final t in txs) {
      if (t.type == 'income') {
        income += t.amount;
      } else {
        expense += t.amount;
        if (t.isFixed) fixedExp += t.amount;
        else if (t.installmentId != null) instExp += t.amount;
        else varExp += t.amount;
      }
    }
    return {
      'income': income,
      'expense': expense,
      'fixedExp': fixedExp,
      'instExp': instExp,
      'varExp': varExp,
    };
  }

  /// Retorna dados mensais para os últimos [months] meses (uma query só).
  static Future<List<Map<String, dynamic>>> getEvolution(
      int year, int month, {int months = 6}) async {
    // Calcular mês inicial
    int startM = month - months + 1;
    int startY = year;
    while (startM <= 0) { startM += 12; startY--; }

    final start = '${startY.toString().padLeft(4,'0')}-${startM.toString().padLeft(2,'0')}-01';
    final endM = month == 12 ? 1 : month + 1;
    final endY = month == 12 ? year + 1 : year;
    final end = '${endY.toString().padLeft(4,'0')}-${endM.toString().padLeft(2,'0')}-01';

    await _ensureFixedThrough(year, month);
    final data = await _allPages((from, to) async => await _sb
        .from('transactions')
        .select('type, amount, date, is_fixed, installment_id')
        .eq('user_id', uid)
        .gte('date', start)
        .lt('date', end)
        .order('id')
        .range(from, to));

    // Inicializar mapa com todos os meses no intervalo
    final Map<String, Map<String, double>> byMonth = {};
    for (int i = 0; i < months; i++) {
      int m = month - (months - 1 - i);
      int y = year;
      while (m <= 0) { m += 12; y--; }
      while (m > 12) { m -= 12; y++; }
      final key = '${y.toString().padLeft(4,'0')}-${m.toString().padLeft(2,'0')}';
      byMonth[key] = {'income': 0, 'expense': 0, 'fixedExp': 0, 'instExp': 0, 'varExp': 0};
    }

    for (final r in data as List) {
      final key = (r['date'] as String).substring(0, 7);
      if (!byMonth.containsKey(key)) continue;
      final amount = (r['amount'] as num).toDouble();
      final type = r['type'] as String;
      final isFixed = r['is_fixed'] as bool? ?? false;
      final hasInst = r['installment_id'] != null;
      if (type == 'income') {
        byMonth[key]!['income'] = byMonth[key]!['income']! + amount;
      } else {
        byMonth[key]!['expense'] = byMonth[key]!['expense']! + amount;
        if (isFixed) byMonth[key]!['fixedExp'] = byMonth[key]!['fixedExp']! + amount;
        else if (hasInst) byMonth[key]!['instExp'] = byMonth[key]!['instExp']! + amount;
        else byMonth[key]!['varExp'] = byMonth[key]!['varExp']! + amount;
      }
    }

    final sorted = byMonth.entries.toList()..sort((a, b) => a.key.compareTo(b.key));
    return sorted.map((e) {
      final parts = e.key.split('-');
      return <String, dynamic>{
        'year': int.parse(parts[0]),
        'month': int.parse(parts[1]),
        'key': e.key,
        ...e.value,
      };
    }).toList();
  }

  /// Estatísticas agregadas para um período (De startY/startM até endY/endM, inclusive).
  static Future<Map<String, double>> getStatsForPeriod(
      int startYear, int startMonth, int endYear, int endMonth) async {
    final start = '${startYear.toString().padLeft(4,'0')}-${startMonth.toString().padLeft(2,'0')}-01';
    final eM = endMonth == 12 ? 1 : endMonth + 1;
    final eY = endMonth == 12 ? endYear + 1 : endYear;
    final end = '${eY.toString().padLeft(4,'0')}-${eM.toString().padLeft(2,'0')}-01';
    await _ensureFixedThrough(endYear, endMonth);
    final data = await _allPages((from, to) async => await _sb
        .from('transactions')
        .select('type, amount, is_fixed, installment_id')
        .eq('user_id', uid)
        .gte('date', start)
        .lt('date', end)
        .order('id')
        .range(from, to));
    double income = 0, expense = 0, fixedExp = 0, instExp = 0, varExp = 0;
    for (final r in data as List) {
      final amount = (r['amount'] as num).toDouble();
      final isFixed = r['is_fixed'] as bool? ?? false;
      final hasInst = r['installment_id'] != null;
      if (r['type'] == 'income') {
        income += amount;
      } else {
        expense += amount;
        if (isFixed) fixedExp += amount;
        else if (hasInst) instExp += amount;
        else varExp += amount;
      }
    }
    return {'income': income, 'expense': expense, 'fixedExp': fixedExp, 'instExp': instExp, 'varExp': varExp};
  }

  /// Sumário por categoria para um período.
  static Future<List<Map<String, dynamic>>> getSummaryByCategoryForPeriod(
      int startYear, int startMonth, int endYear, int endMonth) async {
    final start = '${startYear.toString().padLeft(4,'0')}-${startMonth.toString().padLeft(2,'0')}-01';
    final eM = endMonth == 12 ? 1 : endMonth + 1;
    final eY = endMonth == 12 ? endYear + 1 : endYear;
    final end = '${eY.toString().padLeft(4,'0')}-${eM.toString().padLeft(2,'0')}-01';
    await _ensureFixedThrough(endYear, endMonth);
    final data = await _allPages((from, to) async => await _sb
        .from('transactions')
        .select('type, amount, category_id, categories(name, icon)')
        .eq('user_id', uid)
        .gte('date', start)
        .lt('date', end)
        .order('id')
        .range(from, to));
    final Map<String, Map<String, dynamic>> groups = {};
    for (final r in data as List) {
      final catId = r['category_id'] as String?;
      final type = r['type'] as String;
      final key = '${catId ?? "none"}_$type';
      if (!groups.containsKey(key)) {
        final cat = r['categories'] as Map?;
        groups[key] = {
          'category_id': catId,
          'name': cat?['name'] ?? 'Sem categoria',
          'icon': cat?['icon'] ?? 'more_horiz',
          'type': type,
          'total': 0.0,
        };
      }
      groups[key]!['total'] = (groups[key]!['total'] as double) + (r['amount'] as num).toDouble();
    }
    return groups.values.toList()
      ..sort((a, b) => (b['total'] as double).compareTo(a['total'] as double));
  }

  /// Evolução mês a mês para um período explícito.
  static Future<List<Map<String, dynamic>>> getEvolutionForPeriod(
      int startYear, int startMonth, int endYear, int endMonth) async {
    final start = '${startYear.toString().padLeft(4,'0')}-${startMonth.toString().padLeft(2,'0')}-01';
    final eM = endMonth == 12 ? 1 : endMonth + 1;
    final eY = endMonth == 12 ? endYear + 1 : endYear;
    final end = '${eY.toString().padLeft(4,'0')}-${eM.toString().padLeft(2,'0')}-01';
    await _ensureFixedThrough(endYear, endMonth);
    final data = await _allPages((from, to) async => await _sb
        .from('transactions')
        .select('type, amount, date, is_fixed, installment_id')
        .eq('user_id', uid)
        .gte('date', start)
        .lt('date', end)
        .order('id')
        .range(from, to));
    final Map<String, Map<String, double>> byMonth = {};
    int m = startMonth, y = startYear;
    while (y < endYear || (y == endYear && m <= endMonth)) {
      final key = '${y.toString().padLeft(4,'0')}-${m.toString().padLeft(2,'0')}';
      byMonth[key] = {'income': 0, 'expense': 0, 'fixedExp': 0, 'instExp': 0, 'varExp': 0};
      m++; if (m > 12) { m = 1; y++; }
    }
    for (final r in data as List) {
      final key = (r['date'] as String).substring(0, 7);
      if (!byMonth.containsKey(key)) continue;
      final amount = (r['amount'] as num).toDouble();
      final isFixed = r['is_fixed'] as bool? ?? false;
      final hasInst = r['installment_id'] != null;
      if (r['type'] == 'income') {
        byMonth[key]!['income'] = byMonth[key]!['income']! + amount;
      } else {
        byMonth[key]!['expense'] = byMonth[key]!['expense']! + amount;
        if (isFixed) byMonth[key]!['fixedExp'] = byMonth[key]!['fixedExp']! + amount;
        else if (hasInst) byMonth[key]!['instExp'] = byMonth[key]!['instExp']! + amount;
        else byMonth[key]!['varExp'] = byMonth[key]!['varExp']! + amount;
      }
    }
    final sorted = byMonth.entries.toList()..sort((a, b) => a.key.compareTo(b.key));
    return sorted.map((e) {
      final parts = e.key.split('-');
      return <String, dynamic>{
        'year': int.parse(parts[0]),
        'month': int.parse(parts[1]),
        'key': e.key,
        ...e.value,
      };
    }).toList();
  }

  // ── Receivables ──────────────────────────────────────────

  static Future<List<Receivable>> getReceivables({
    String? type,   // 'income' | 'expense' | null = todos
    String? status, // 'open' | 'settled' | null = todos
  }) async {
    var q = _sb
        .from('receivables')
        .select('*, categories(name, icon)')
        .eq('user_id', uid);
    if (type != null)   q = q.eq('type', type);
    if (status != null) q = q.eq('status', status);
    final data = await q
        .order('due_date', ascending: true)
        .order('created_at', ascending: false);
    return (data as List).map((m) => Receivable.fromMap(m)).toList();
  }

  static Future<void> createReceivable({
    required String type,
    required double amount,
    required String description,
    required String dueDate,
    String? personName,
    String? categoryId,
    bool isRecurring = false,
    String? recurrencePeriod,
    int? recurrenceDueDay,
    String recurrenceEndType = 'forever',
    String? recurrenceEndDate,
    int? recurrenceMaxOccurrences,
  }) async {
    await _sb.from('receivables').insert({
      'user_id':                     uid,
      'type':                        type,
      'amount':                      amount,
      'description':                 description,
      'due_date':                    dueDate,
      'person_name':                 personName,
      'category_id':                 categoryId,
      'is_recurring':                isRecurring,
      'recurrence_period':           recurrencePeriod,
      'recurrence_due_day':          recurrenceDueDay,
      'recurrence_end_type':         recurrenceEndType,
      'recurrence_end_date':         recurrenceEndDate,
      'recurrence_max_occurrences':  recurrenceMaxOccurrences,
    });
  }

  static Future<void> updateReceivable({
    required String id,
    required String type,
    required double amount,
    required String description,
    required String dueDate,
    String? personName,
    String? categoryId,
    bool isRecurring = false,
    String? recurrencePeriod,
    int? recurrenceDueDay,
    String recurrenceEndType = 'forever',
    String? recurrenceEndDate,
    int? recurrenceMaxOccurrences,
  }) async {
    await _sb.from('receivables').update({
      'type':                        type,
      'amount':                      amount,
      'description':                 description,
      'due_date':                    dueDate,
      'person_name':                 personName,
      'category_id':                 categoryId,
      'is_recurring':                isRecurring,
      'recurrence_period':           recurrencePeriod,
      'recurrence_due_day':          recurrenceDueDay,
      'recurrence_end_type':         recurrenceEndType,
      'recurrence_end_date':         recurrenceEndDate,
      'recurrence_max_occurrences':  recurrenceMaxOccurrences,
    }).eq('id', id).eq('user_id', uid);
  }

  static Future<void> deleteReceivable(String id) async {
    await _sb.from('receivables')
        .delete()
        .eq('id', id)
        .eq('user_id', uid)
        .eq('status', 'open');
  }

  /// Baixa o item e cria o lançamento atomicamente.
  /// Retorna o id do lançamento criado.
  static Future<String> settleReceivable(String id, String actualDate) async {
    final result = await _sb.rpc('finops_settle_receivable', params: {
      'p_id':          id,
      'p_actual_date': actualDate,
    });
    return result as String;
  }

  /// Reverte a baixa.
  /// Retorna: 'ok' | 'tx_modified' | 'tx_missing_ok'
  static Future<String> unsettleReceivable(String id) async {
    final result = await _sb.rpc('finops_unsettle_receivable', params: {
      'p_id': id,
    });
    return result as String;
  }

  // ── Credit Cards ─────────────────────────────────────────

  static Future<List<CreditCard>> getCreditCards({bool includeArchived = false}) async {
    var q = _sb.from('credit_cards').select().eq('user_id', uid);
    if (!includeArchived) q = q.eq('archived', false);
    final data = await q.order('name', ascending: true);
    return (data as List).map((m) => CreditCard.fromMap(m)).toList();
  }

  static Future<void> createCreditCard({
    required String name,
    required int billingDay,
    required int closingDay,
  }) async {
    await _sb.from('credit_cards').insert({
      'user_id': uid,
      'name': name,
      'billing_day': billingDay,
      'closing_day': closingDay,
    });
  }

  static Future<void> updateCreditCard({
    required String id,
    required String name,
    required int billingDay,
    required int closingDay,
  }) async {
    await _sb.from('credit_cards').update({
      'name': name,
      'billing_day': billingDay,
      'closing_day': closingDay,
    }).eq('id', id).eq('user_id', uid);
  }

  static Future<void> archiveCreditCard(String id, {bool archived = true}) async {
    await _sb.from('credit_cards')
        .update({'archived': archived}).eq('id', id).eq('user_id', uid);
  }

  /// Lançamentos vinculados a um cartão.
  /// [year]/[month]: filtra pelo mês de vencimento (date). Null = todos.
  static Future<List<Transaction>> getCardTransactions(
      String cardId, {int? year, int? month,
      String? dateFrom, String? dateTo}) async {
    var q = _sb
        .from('transactions')
        .select('*, categories(name, icon, color), credit_cards(name)')
        .eq('user_id', uid)
        .eq('credit_card_id', cardId);

    if (dateFrom != null && dateTo != null) {
      // Período personalizado: inclui dateTo (adiciona 1 dia)
      final to = DateTime.tryParse(dateTo);
      if (to != null) await _ensureFixedThrough(to.year, to.month);
      final toExclusive = to != null
          ? '${to.add(const Duration(days: 1)).toIso8601String().substring(0, 10)}'
          : dateTo;
      q = q.gte('date', dateFrom).lt('date', toExclusive);
    } else if (year != null && month != null) {
      final start = '$year-${month.toString().padLeft(2, '0')}-01';
      final endM  = month == 12 ? 1 : month + 1;
      final endY  = month == 12 ? year + 1 : year;
      final end   = '$endY-${endM.toString().padLeft(2, '0')}-01';
      await _ensureFixedThrough(year, month);
      q = q.gte('date', start).lt('date', end);
    }

    final data = await _allPages((from, to) async => await q
        .order('date', ascending: false).order('created_at', ascending: false)
        .order('id').range(from, to));
    return data.map((m) => Transaction.fromMap(m)).toList();
  }

  /// Totais agregados de todos os cartões do usuário em um mês.
  /// Retorna {paid, open, upcoming} em valor absoluto.
  static Future<({double paid, double open, double upcoming})>
      getCardsTotals({int? year, int? month, String? dateFrom, String? dateTo}) async {
    final today = DateTime.now();

    // Monta query base
    var q = _sb
        .from('transactions')
        .select('amount, is_paid, date')
        .eq('user_id', uid)
        .eq('type', 'expense')
        .not('credit_card_id', 'is', null);

    // Aplica filtro de período
    if (dateFrom != null && dateTo != null) {
      // Range customizado
      final to = DateTime.tryParse(dateTo);
      if (to != null) await _ensureFixedThrough(to.year, to.month);
      q = q.gte('date', dateFrom).lte('date', dateTo);
    } else if (year != null && month != null) {
      // Mês específico
      final start = '$year-${month.toString().padLeft(2, '0')}-01';
      final endM  = month == 12 ? 1 : month + 1;
      final endY  = month == 12 ? year + 1 : year;
      final end   = '$endY-${endM.toString().padLeft(2, '0')}-01';
      await _ensureFixedThrough(year, month);
      q = q.gte('date', start).lt('date', end);
    }
    // Se nenhum filtro → busca tudo (sem .gte/.lt)

    final data = await _allPages((from, to) async => await q.order('id').range(from, to));

    double paid = 0, open = 0, upcoming = 0;
    for (final row in data) {
      final amt  = (row['amount'] as num).toDouble();
      final ip   = row['is_paid'] as bool?;
      final date = DateTime.tryParse(row['date'] as String? ?? '');
      if (ip == true) {
        paid += amt;
      } else if (date != null && date.isAfter(today)) {
        upcoming += amt;
      } else {
        open += amt;
      }
    }
    return (paid: paid, open: open, upcoming: upcoming);
  }

  /// Busca todas as transações do usuário em um intervalo de datas.
  /// Usado pelo exportador de relatório.
  static Future<List<Transaction>> getTransactionsByRange(
      String dateFrom, String dateTo) async {
    final to = DateTime.tryParse(dateTo);
    final toExclusive = to != null
        ? to.add(const Duration(days: 1)).toIso8601String().substring(0, 10)
        : dateTo;

    if (to != null) await _ensureFixedThrough(to.year, to.month);
    final data = await _allPages((from, to) async => await _sb
        .from('transactions')
        .select('*, categories(name, icon, color), credit_cards(name)')
        .eq('user_id', uid)
        .gte('date', dateFrom)
        .lt('date', toExclusive)
        .order('date', ascending: true)
        .order('created_at', ascending: true)
        .order('id')
        .range(from, to));
    return data.map((m) => Transaction.fromMap(m)).toList();
  }

  /// Fluxo mensal projetado para os próximos [months] meses a partir de [from].
  /// Retorna lista [{year, month, income, expenses}], com os fixos incluídos.
  static Future<List<Map<String, dynamic>>> getMonthlyFlow(
      DateTime from, {int months = 6}) async {
    final result = <Map<String, dynamic>>[];
    for (int i = 0; i < months; i++) {
      final raw = from.month + i;
      final y = from.year + (raw - 1) ~/ 12;
      final m = ((raw - 1) % 12) + 1;
      final txs = await getTransactions(y, m);
      double inc = 0, exp = 0;
      for (final t in txs) {
        if (t.type == 'income') inc += t.amount;
        else exp += t.amount;
      }
      result.add({'year': y, 'month': m, 'income': inc, 'expenses': exp});
    }
    return result;
  }

  /// Busca todos os fixos ativos (incluindo inativos).
  static Future<List<FixedExpense>> getAllFixed() async {
    final data = await _sb
        .from('fixed_expenses')
        .select('*, categories(name, icon, color)')
        .eq('user_id', uid)
        .order('valid_from', ascending: true) as List;
    return data.map((m) => FixedExpense.fromMap(m)).toList();
  }

  // ── Push Subscriptions ───────────────────────────────────

  static Future<void> savePushSubscription({
    required String endpoint,
    required String p256dh,
    required String auth,
  }) async {
    await _sb.from('push_subscriptions').upsert({
      'user_id': uid,
      'endpoint': endpoint,
      'p256dh': p256dh,
      'auth': auth,
      'updated_at': DateTime.now().toUtc().toIso8601String(),
    }, onConflict: 'endpoint');
  }

  static Future<void> deletePushSubscription(String endpoint) async {
    await _sb.from('push_subscriptions')
        .delete()
        .eq('user_id', uid)
        .eq('endpoint', endpoint);
  }

  // ── Session validation ────────────────────────────────────

  static Future<bool> isSessionValid() async {
    try {
      final session = _sb.auth.currentSession;
      if (session == null) return false;
      await _sb.auth.refreshSession();
      return true;
    } catch (_) {
      await _sb.auth.signOut();
      return false;
    }
  }
}
