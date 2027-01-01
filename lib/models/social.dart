import 'dart:convert';
import 'package:intl/intl.dart';

/// Chave pública de um dos participantes da conversa.
class PublicChatKey {
  final String id, userId, publicKey;
  const PublicChatKey({required this.id, required this.userId, required this.publicKey});

  factory PublicChatKey.fromMap(Map m) => PublicChatKey(
      id: m['id'] as String, userId: m['user_id'] as String, publicKey: m['public_key'] as String);
}

/// Mensagem como está no servidor: só o texto cifrado.
class ChatMessage {
  final String id, friendshipId, senderId, senderKeyId, recipientKeyId, nonce, body;
  final String createdAt; // como veio do servidor; na web o DateTime perde os microssegundos
  const ChatMessage({
    required this.id, required this.friendshipId, required this.senderId,
    required this.senderKeyId, required this.recipientKeyId,
    required this.nonce, required this.body, required this.createdAt,
  });

  factory ChatMessage.fromMap(Map m) => ChatMessage(
      id: m['id'] as String, friendshipId: m['friendship_id'] as String,
      senderId: m['sender_id'] as String, senderKeyId: m['sender_key_id'] as String,
      recipientKeyId: m['recipient_key_id'] as String,
      nonce: m['nonce'] as String, body: m['body'] as String,
      createdAt: m['created_at'] as String);

  DateTime get sentAt => DateTime.parse(createdAt).toLocal();
}

class Friend {
  final String id, status; // pending | accepted | declined | ended
  final bool incoming, archived;
  final String? peerId, name;
  final String email;
  final DateTime createdAt;
  final int unread;
  final ChatMessage? last;
  final String? avatarVersion; // nulo: sem foto
  final DateTime? peerReadAt;
  final List<PublicChatKey> keys;
  const Friend({
    required this.id, required this.status, required this.incoming, required this.archived,
    required this.peerId, required this.name, required this.email, required this.createdAt,
    required this.unread, required this.last, required this.keys,
    this.avatarVersion, this.peerReadAt,
  });

  factory Friend.fromMap(Map m) => Friend(
      id: m['id'] as String, status: m['status'] as String,
      incoming: m['incoming'] == true, archived: m['archived'] == true,
      peerId: m['peer_id'] as String?, name: m['name'] as String?,
      email: m['email'] as String? ?? '',
      createdAt: DateTime.parse(m['created_at'] as String).toLocal(),
      unread: (m['unread'] as num?)?.toInt() ?? 0,
      last: m['last'] is Map ? ChatMessage.fromMap(m['last'] as Map) : null,
      avatarVersion: m['avatar'] as String?,
      peerReadAt: DateTime.tryParse('${m['peer_read_at']}'),
      keys: [for (final k in (m['keys'] as List?) ?? const []) PublicChatKey.fromMap(k as Map)]);

  /// Mensagem minha que o amigo já abriu.
  bool hasRead(ChatMessage m) => wasRead(m, peerReadAt);

  bool get isFriend => status == 'accepted';
  bool get isConversation => isFriend || (status == 'ended' && last != null);
  String get title => name ?? email;

  /// Chaves do amigo, da mais antiga para a atual.
  List<PublicChatKey> get peerKeys => keys.where((k) => k.userId == peerId).toList();
  PublicChatKey? get peerKey => peerKeys.isEmpty ? null : peerKeys.last;
  PublicChatKey? keyById(String id) {
    for (final k in keys) {
      if (k.id == id) return k;
    }
    return null;
  }
}

bool wasRead(ChatMessage m, DateTime? readAt) => readAt != null && !readAt.isBefore(m.sentAt);

/// Foto ou áudio de uma mensagem. Vai no texto cifrado, com a chave do arquivo.
class ChatMedia {
  final bool isImage;
  final String key, mime;
  final int ms, width, height;
  const ChatMedia({required this.isImage, required this.key, required this.mime,
      this.ms = 0, this.width = 0, this.height = 0});

  static const _mark = '\u0001';

  /// Versões antigas do app mostram só a primeira parte.
  String toText() => '${isImage ? 'Foto' : 'Áudio'} (atualize o app para abrir)$_mark${jsonEncode({
        't': isImage ? 'image' : 'audio', 'k': key, 'm': mime, 'd': ms, 'w': width, 'h': height})}';

  static ChatMedia? parse(String? text) {
    final i = text?.indexOf(_mark) ?? -1;
    if (i < 0) return null;
    try {
      final m = jsonDecode(text!.substring(i + 1)) as Map;
      if (m['t'] != 'image' && m['t'] != 'audio') return null;
      int n(String k) => ((m[k] as num?) ?? 0).toInt().clamp(0, 1 << 30);
      return ChatMedia(isImage: m['t'] == 'image', key: m['k'] as String, mime: '${m['m']}',
          ms: n('d'), width: n('w'), height: n('h'));
    } catch (_) {
      return null;
    }
  }

  String get label => isImage ? 'Foto' : 'Áudio (${clockLabel(ms)})';
}

String clockLabel(int ms) {
  final s = (ms / 1000).round();
  return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
}

class SharedItem {
  final String id, kind, title;
  final bool mine;
  final DateTime? month;
  const SharedItem({required this.id, required this.kind, required this.title,
      required this.mine, this.month});

  factory SharedItem.fromMap(Map m) => SharedItem(
      id: m['id'] as String, kind: m['kind'] as String,
      title: m['title'] as String? ?? 'Item excluído', mine: m['mine'] == true,
      month: m['month'] == null ? null : DateTime.parse(m['month'] as String));

  String get subtitle => kind == 'report'
      ? (month == null ? 'Todos os meses' : monthLabel(month!))
      : shareKindLabel(kind);
}

String shareKindLabel(String kind) => const {
      'transaction': 'Lançamento',
      'installment': 'Parcelamento',
      'fixed': 'Fixo',
      'card': 'Cartão',
      'receivable': 'A receber ou a pagar',
      'report': 'Relatório completo',
    }[kind] ?? kind;

/// O que a outra pessoa passa a ver, para confirmar antes de compartilhar.
String shareScope(String kind, {DateTime? month}) => switch (kind) {
      'installment' => 'o parcelamento e todas as parcelas dele',
      'fixed' => 'o valor, a categoria e o vencimento deste fixo',
      'card' => 'todas as compras deste cartão, de todos os meses, inclusive as futuras',
      'receivable' => 'o valor, a data e a pessoa deste item',
      'report' when month != null =>
        'todos os seus lançamentos de ${monthLabel(month)}: receitas, despesas e saldo do mês',
      'report' =>
        'todos os seus lançamentos, de todos os meses, inclusive os futuros: receitas, despesas e saldo',
      _ => 'o valor, a data, a categoria e o cartão deste lançamento',
    };

const _months = ['Janeiro', 'Fevereiro', 'Março', 'Abril', 'Maio', 'Junho', 'Julho',
  'Agosto', 'Setembro', 'Outubro', 'Novembro', 'Dezembro'];
String monthLabel(DateTime d) => '${_months[d.month - 1]} de ${d.year}';

// ── Datas das conversas ───────────────────────────────────────

int _daysAgo(DateTime day, DateTime now) => DateTime.utc(now.year, now.month, now.day)
    .difference(DateTime.utc(day.year, day.month, day.day)).inDays;

String chatTime(DateTime d) => DateFormat('HH:mm').format(d);

/// Separador entre os dias da conversa.
String chatDay(DateTime d, DateTime now) => switch (_daysAgo(d, now)) {
      0 => 'Hoje',
      1 => 'Ontem',
      _ => DateFormat('dd/MM/yyyy').format(d),
    };

/// Data curta na lista de conversas.
String chatListTime(DateTime d, DateTime now) => switch (_daysAgo(d, now)) {
      0 => chatTime(d),
      1 => 'Ontem',
      _ => DateFormat('dd/MM/yy').format(d),
    };

String initials(String name) {
  final parts = name.trim().split(RegExp(r'\s+')).where((p) => p.isNotEmpty).toList();
  if (parts.isEmpty) return '?';
  final first = String.fromCharCode(parts.first.runes.first);
  final last = parts.length > 1 ? String.fromCharCode(parts.last.runes.first) : '';
  return (first + last).toUpperCase();
}
