import 'package:intl/intl.dart';

final _currencyFmt = NumberFormat.currency(locale: 'pt_BR', symbol: 'R\$');
String fmtCurrency(double v) => _currencyFmt.format(v);
String fmtDate(String iso) {
  try {
    final d = DateTime.parse(iso);
    return DateFormat('dd/MM/yyyy').format(d);
  } catch (_) {
    return iso;
  }
}

// ── Category ──────────────────────────────────────────────

class Category {
  final String id;
  final String userId;
  final String name;
  final String type; // income | expense
  final String color;
  final String icon;

  const Category({
    required this.id,
    required this.userId,
    required this.name,
    required this.type,
    this.color = '#6366f1',
    this.icon = 'attach_money',
  });

  factory Category.fromMap(Map<String, dynamic> m) => Category(
        id: m['id'] as String,
        userId: m['user_id'] as String,
        name: m['name'] as String,
        type: m['type'] as String,
        color: m['color'] as String? ?? '#6366f1',
        icon: m['icon'] as String? ?? 'attach_money',
      );

  Map<String, dynamic> toInsert() => {
        'user_id': userId,
        'name': name,
        'type': type,
        'color': color,
        'icon': icon,
      };
}

// ── Transaction ───────────────────────────────────────────

class Transaction {
  final String id;
  final String userId;
  final String? categoryId;
  final String type;
  final double amount;
  final String? description;
  final String date; // vencimento da fatura / data do lançamento (usado em dashboard/saldo/relatórios)
  final bool isFixed;
  final bool? isPaid; // null: lançamento anterior ao controle de pagamentos
  final String? fixedExpenseId;
  final String? installmentId;
  final int? installmentNumber;
  final String? creditCardId;   // cartão usado (null = não é compra no cartão)
  final String? purchaseDate;   // data real da compra (null = não informada)
  // joined
  final String? categoryName;
  final String? categoryIcon;
  final String? creditCardName; // joined de credit_cards
  final int receiptCount;       // comprovantes anexados

  const Transaction({
    required this.id,
    required this.userId,
    this.categoryId,
    required this.type,
    required this.amount,
    this.description,
    required this.date,
    this.isFixed = false,
    this.isPaid,
    this.fixedExpenseId,
    this.installmentId,
    this.installmentNumber,
    this.creditCardId,
    this.purchaseDate,
    this.categoryName,
    this.categoryIcon,
    this.creditCardName,
    this.receiptCount = 0,
  });

  factory Transaction.fromMap(Map<String, dynamic> m) => Transaction(
        id: m['id'] as String,
        userId: m['user_id'] as String,
        categoryId: m['category_id'] as String?,
        type: m['type'] as String,
        amount: (m['amount'] as num).toDouble(),
        description: m['description'] as String?,
        date: m['date'] as String,
        isFixed: m['is_fixed'] as bool? ?? false,
        isPaid: m['is_paid'] as bool?,
        fixedExpenseId: m['fixed_expense_id'] as String?,
        installmentId: m['installment_id'] as String?,
        installmentNumber: m['installment_number'] as int?,
        creditCardId: m['credit_card_id'] as String?,
        purchaseDate: m['purchase_date'] as String?,
        categoryName: m['categories'] != null
            ? (m['categories'] as Map)['name'] as String?
            : null,
        categoryIcon: m['categories'] != null
            ? (m['categories'] as Map)['icon'] as String?
            : null,
        creditCardName: m['credit_cards'] != null
            ? (m['credit_cards'] as Map)['name'] as String?
            : null,
        receiptCount: (m['receipts'] as List?)?.length ?? 0,
      );

  bool get isExpense => type == 'expense';
  bool get isCreditCard => creditCardId != null;
  /// Símbolo + nome do cartão, para qualquer origem (manual, fixo ou parcela).
  String? get cardLabel => isCreditCard ? '💳 ${creditCardName ?? 'Cartão'}' : null;
  String? get paymentLabel =>
      !isExpense ? null : isPaid == true ? 'Pago' : isPaid == false ? 'A pagar' : 'Sem status';

  String get badge {
    if (isFixed) return ' 📌';
    if (installmentId != null) return ' (${installmentNumber}x)';
    return '';
  }
}

// ── Receipt ───────────────────────────────────────────────────

class Receipt {
  final String id;
  final String fileName;
  final String mimeType;
  final int sizeBytes;
  final String url; // link temporário

  const Receipt({
    required this.id, required this.fileName, required this.mimeType,
    required this.sizeBytes, required this.url,
  });

  bool get isPdf => mimeType == 'application/pdf';
  String get sizeLabel => sizeBytes < 1024 * 1024
      ? '${(sizeBytes / 1024).ceil()} KB'
      : '${(sizeBytes / (1024 * 1024)).toStringAsFixed(1).replaceAll('.', ',')} MB';
}

// ── CreditCard ────────────────────────────────────────────────

class CreditCard {
  final String id;
  final String userId;
  final String name;
  final int billingDay;
  final int closingDay;
  final bool archived;
  final String createdAt;

  const CreditCard({
    required this.id,
    required this.userId,
    required this.name,
    required this.billingDay,
    required this.closingDay,
    required this.archived,
    required this.createdAt,
  });

  factory CreditCard.fromMap(Map<String, dynamic> m) => CreditCard(
        id: m['id'] as String,
        userId: m['user_id'] as String,
        name: m['name'] as String,
        billingDay: m['billing_day'] as int,
        closingDay: m['closing_day'] as int? ?? 1,
        archived: m['archived'] as bool? ?? false,
        createdAt: m['created_at'] as String,
      );

  /// Retorna a data de vencimento sugerida a partir de uma data de compra.
  ///
  /// Regra:
  ///   - Compra ANTES do fechamento (day < closingDay) → vence no MESMO mês
  ///   - Compra NO ou APÓS o fechamento (day >= closingDay) → vence no mês SEGUINTE
  ///
  /// Exemplo: fechamento=5, vencimento=12
  ///   Compra 04/01 → vence 12/01
  ///   Compra 05/01 → vence 12/02
  ///
  /// Quando o vencimento não é posterior ao fechamento dentro do mês, a fatura
  /// só vence no mês seguinte ao que fecha. Exemplo: fechamento=23, vencimento=1
  ///   Compra 09/12 → fecha 23/12 → vence 01/01
  ///   Compra 23/12 → fecha 23/01 → vence 01/02
  String suggestBillingDate(DateTime purchaseDate) {
    final lastOfSameMonth = DateTime(purchaseDate.year, purchaseDate.month + 1, 0).day;
    final effectiveClosing = closingDay.clamp(1, lastOfSameMonth);

    // Antes do fechamento → mesmo mês; no fechamento ou depois → mês seguinte
    final monthOffset = (purchaseDate.day < effectiveClosing ? 0 : 1) +
        (billingDay <= closingDay ? 1 : 0);

    final rawMonth = purchaseDate.month + monthOffset;
    final billingYear  = purchaseDate.year + (rawMonth - 1) ~/ 12;
    final billingMonth = ((rawMonth - 1) % 12) + 1;

    final lastOfBillingMonth = DateTime(billingYear, billingMonth + 1, 0).day;
    final effectiveBillingDay = billingDay.clamp(1, lastOfBillingMonth);

    return '$billingYear-'
        '${billingMonth.toString().padLeft(2, '0')}-'
        '${effectiveBillingDay.toString().padLeft(2, '0')}';
  }
}

// ── FixedExpense ──────────────────────────────────────────

class FixedExpense {
  final String id;
  final String userId;
  final String? categoryId;
  final String type;
  final double amount;
  final String description;
  final bool active;
  final String validFrom;
  final String? categoryName;
  final String? categoryIcon;
  /// Dia do mês em que a conta vence (1–31). Null = sem alerta configurado.
  final int? dueDay;
  final String? creditCardId;
  final String? creditCardName; // joined de credit_cards

  const FixedExpense({
    required this.id,
    required this.userId,
    this.categoryId,
    required this.type,
    required this.amount,
    required this.description,
    this.active = true,
    required this.validFrom,
    this.categoryName,
    this.categoryIcon,
    this.dueDay,
    this.creditCardId,
    this.creditCardName,
  });

  factory FixedExpense.fromMap(Map<String, dynamic> m) => FixedExpense(
        id: m['id'] as String,
        userId: m['user_id'] as String,
        categoryId: m['category_id'] as String?,
        type: m['type'] as String,
        amount: (m['amount'] as num).toDouble(),
        description: m['description'] as String,
        active: m['active'] as bool? ?? true,
        validFrom: m['valid_from'] as String,
        categoryName: m['categories'] != null
            ? (m['categories'] as Map)['name'] as String?
            : null,
        categoryIcon: m['categories'] != null
            ? (m['categories'] as Map)['icon'] as String?
            : null,
        dueDay: m['due_day'] as int?,
        creditCardId: m['credit_card_id'] as String?,
        creditCardName: m['credit_cards'] != null
            ? (m['credit_cards'] as Map)['name'] as String?
            : null,
      );

  /// Dias até o vencimento no mês atual (negativo = já venceu).
  int? get daysUntilDue {
    if (dueDay == null) return null;
    final today = DateTime.now();
    final due = DateTime(today.year, today.month, dueDay!);
    return due.difference(DateTime(today.year, today.month, today.day)).inDays;
  }
}

// ── Receivable ────────────────────────────────────────────

class Receivable {
  final String id;
  final String userId;
  final String type; // income | expense
  final double amount;
  final String description;
  final String? personName;
  final String dueDate;      // ISO date yyyy-MM-dd
  final String? actualDate;  // ISO date — só depois da baixa
  final String status;       // open | settled
  final String? categoryId;
  final String? categoryName;
  final String? categoryIcon;
  final String? transactionId;
  final String createdAt;
  // Recorrência
  final bool isRecurring;
  final String? recurrencePeriod;      // monthly | quarterly | semiannual | annual
  final int? recurrenceDueDay;         // 1–31
  final String? recurrenceParentId;
  final String recurrenceEndType;      // forever | until_date | occurrences
  final String? recurrenceEndDate;     // ISO date — só quando endType = until_date
  final int? recurrenceMaxOccurrences; // só quando endType = occurrences
  final int recurrenceOccurrenceIndex; // 1 = original, 2 = primeira renovação, …

  const Receivable({
    required this.id,
    required this.userId,
    required this.type,
    required this.amount,
    required this.description,
    this.personName,
    required this.dueDate,
    this.actualDate,
    required this.status,
    this.categoryId,
    this.categoryName,
    this.categoryIcon,
    this.transactionId,
    required this.createdAt,
    this.isRecurring = false,
    this.recurrencePeriod,
    this.recurrenceDueDay,
    this.recurrenceParentId,
    this.recurrenceEndType = 'forever',
    this.recurrenceEndDate,
    this.recurrenceMaxOccurrences,
    this.recurrenceOccurrenceIndex = 1,
  });

  factory Receivable.fromMap(Map<String, dynamic> m) => Receivable(
        id: m['id'] as String,
        userId: m['user_id'] as String,
        type: m['type'] as String,
        amount: (m['amount'] as num).toDouble(),
        description: m['description'] as String,
        personName: m['person_name'] as String?,
        dueDate: m['due_date'] as String,
        actualDate: m['actual_date'] as String?,
        status: m['status'] as String,
        categoryId: m['category_id'] as String?,
        categoryName: m['categories'] != null
            ? (m['categories'] as Map)['name'] as String?
            : null,
        categoryIcon: m['categories'] != null
            ? (m['categories'] as Map)['icon'] as String?
            : null,
        transactionId: m['transaction_id'] as String?,
        createdAt: m['created_at'] as String,
        isRecurring: (m['is_recurring'] as bool?) ?? false,
        recurrencePeriod: m['recurrence_period'] as String?,
        recurrenceDueDay: m['recurrence_due_day'] as int?,
        recurrenceParentId: m['recurrence_parent_id'] as String?,
        recurrenceEndType: (m['recurrence_end_type'] as String?) ?? 'forever',
        recurrenceEndDate: m['recurrence_end_date'] as String?,
        recurrenceMaxOccurrences: m['recurrence_max_occurrences'] as int?,
        recurrenceOccurrenceIndex: (m['recurrence_occurrence_index'] as int?) ?? 1,
      );

  bool get isOpen     => status == 'open';
  bool get isSettled  => status == 'settled';
  bool get isIncome   => type == 'income';
  bool get isExpense  => type == 'expense';

  /// Dias até o vencimento (negativo = vencido; null = impossível)
  int get daysUntilDue {
    try {
      final due   = DateTime.parse(dueDate);
      final today = DateTime.now();
      final todayMidnight = DateTime(today.year, today.month, today.day);
      return due.difference(todayMidnight).inDays;
    } catch (_) {
      return 0;
    }
  }

  bool get isOverdue => isOpen && daysUntilDue < 0;
}

// ── Installment ───────────────────────────────────────────

class Installment {
  final String id;
  final String userId;
  final String? categoryId;
  final String description;
  final double totalAmount;
  final double installmentAmount;
  final int totalParcelas;
  final String startDate;
  final String? categoryName;
  final String? creditCardId;   // vem das parcelas; a compra é de um só cartão
  final String? creditCardName;

  const Installment({
    required this.id,
    required this.userId,
    this.categoryId,
    required this.description,
    required this.totalAmount,
    required this.installmentAmount,
    required this.totalParcelas,
    required this.startDate,
    this.categoryName,
    this.creditCardId,
    this.creditCardName,
  });

  /// Início sugerido ao trocar o cartão: mesmo mês, no dia de vencimento dele.
  /// Mantém a data atual se já houve parcela ou se o novo dia já passou.
  String startDateForCard(CreditCard? card, DateTime today) {
    final start = DateTime.tryParse(startDate);
    if (card == null || card.id == creditCardId || start == null) return startDate;
    final floor = DateTime(today.year, today.month, today.day);
    final lastDay = DateTime(start.year, start.month + 1, 0).day;
    final moved = DateTime(start.year, start.month, card.billingDay.clamp(1, lastDay).toInt());
    if (start.isBefore(floor) || moved.isBefore(floor)) return startDate;
    return '${moved.year}-${moved.month.toString().padLeft(2, '0')}-'
        '${moved.day.toString().padLeft(2, '0')}';
  }

  factory Installment.fromMap(Map<String, dynamic> m) {
    Map? withCard;
    for (final t in (m['transactions'] as List? ?? const [])) {
      if ((t as Map)['credit_card_id'] != null) {
        withCard = t;
        break;
      }
    }
    return Installment(
        id: m['id'] as String,
        userId: m['user_id'] as String,
        categoryId: m['category_id'] as String?,
        description: m['description'] as String,
        totalAmount: (m['total_amount'] as num).toDouble(),
        installmentAmount: (m['installment_amount'] as num).toDouble(),
        totalParcelas: m['total_parcelas'] as int,
        startDate: m['start_date'] as String,
        categoryName: m['categories'] != null
            ? (m['categories'] as Map)['name'] as String?
            : null,
        creditCardId: withCard?['credit_card_id'] as String?,
        creditCardName: (withCard?['credit_cards'] as Map?)?['name'] as String?,
      );
  }
}
