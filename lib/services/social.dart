import 'dart:async';
import 'dart:convert';
import 'package:cryptography/cryptography.dart' show SecretKey;
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../main.dart' show supabaseUrl, supabaseKey;
import '../models/social.dart';
import 'biometric.dart';
import 'chat_crypto.dart';
import 'db.dart';

/// Pedidos recebidos e mensagens não lidas, para o contador da aba.
final socialBadge = ValueNotifier<int>(0);

/// Mensagem do servidor, quando ele explica o motivo; senão, a informada.
String socialError(Object e, String fallback) {
  if (e is PostgrestException && e.code == 'P0001' && e.message != 'chat_key_changed') return e.message;
  if (e is BiometricException) return e.message;
  return fallback;
}

bool isKeyChanged(Object e) => e is PostgrestException && e.message == 'chat_key_changed';

/// Amizades, conversas e compartilhamento. As regras de acesso ficam no banco.
class Social {
  static final _sb = Supabase.instance.client;

  static Future<List<Friend>> overview() async => [
        for (final m in (await _sb.rpc('social_overview') as List?) ?? const []) Friend.fromMap(m as Map),
      ];

  static Future<void> refreshBadge() async {
    try {
      final n = await _sb.rpc('social_badge');
      socialBadge.value = n is num ? n.toInt() : 0;
    } catch (_) {} // sem rede: mantém o último número
  }

  static Future<({String? first, String? last})> myName() async {
    final m = await _sb.from('user_profiles').select('first_name, last_name').eq('id', DB.uid).maybeSingle();
    return (first: m?['first_name'] as String?, last: m?['last_name'] as String?);
  }

  static Future<void> setName(String first, String last) =>
      _rpc('social_set_name', {'p_first': first, 'p_last': last});

  static Future<void> request(String email) => _rpc('social_request', {'p_email': email});
  static Future<void> respond(String id, bool accept) =>
      _rpc('social_respond', {'p_id': id, 'p_accept': accept});
  static Future<void> cancel(String id) => _rpc('social_cancel', {'p_id': id});
  static Future<void> unfriend(String id) => _rpc('social_unfriend', {'p_id': id});
  static Future<void> markRead(String id) => _rpc('social_mark_read', {'p_friendship': id});
  static Future<void> archive(String id, bool archived) =>
      _rpc('social_archive', {'p_friendship': id, 'p_archived': archived});
  static Future<void> clear(String id) => _rpc('social_clear', {'p_friendship': id});

  static Future<void> share(String friendshipId, String kind, {String? ref, DateTime? month}) =>
      _rpc('social_share', {
        'p_friendship': friendshipId, 'p_kind': kind, 'p_ref': ref,
        'p_month': month == null ? null : _date(month),
      });
  static Future<void> unshare(String id) => _rpc('social_unshare', {'p_id': id});
  static Future<List<SharedItem>> shares(String friendshipId) async => [
        for (final m in (await _sb.rpc('social_shares', params: {'p_friendship': friendshipId}) as List?) ?? const [])
          SharedItem.fromMap(m as Map),
      ];
  static Future<Map<String, dynamic>> view(String shareId, {DateTime? month}) async =>
      Map<String, dynamic>.from(await _sb.rpc('social_view', params: {
        'p_share': shareId, 'p_month': month == null ? null : _date(month),
      }) as Map);

  static Future<void> _rpc(String name, Map<String, dynamic> params) async {
    await _sb.rpc(name, params: params);
  }

  static String _date(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  // ── Mensagens ───────────────────────────────────────────────

  static const pageSize = 50;
  static String _instant(String createdAt) => createdAt.replaceFirst('+00:00', 'Z');

  /// Página do histórico, da mais nova para a mais antiga.
  static Future<List<ChatMessage>> messagesBefore(String friendshipId, [String? before]) async {
    var q = _sb.from('chat_messages').select().eq('friendship_id', friendshipId);
    if (before != null) q = q.lt('created_at', _instant(before));
    return _messages(await q.order('created_at', ascending: false).limit(pageSize));
  }

  /// Mensagens que chegaram depois da última já recebida, em ordem.
  static Future<List<ChatMessage>> messagesAfter(String friendshipId, String after) async =>
      _messages(await _sb.from('chat_messages').select().eq('friendship_id', friendshipId)
          .gt('created_at', _instant(after)).order('created_at', ascending: true).limit(200));

  static List<ChatMessage> _messages(dynamic data) =>
      [for (final m in data as List) ChatMessage.fromMap(m as Map)];

  static Future<String> send({required String id, required String friendshipId,
      required String senderKeyId, required String recipientKeyId,
      required String nonce, required String body}) async =>
      await _sb.rpc('social_send', params: {
        'p_id': id, 'p_friendship': friendshipId, 'p_sender_key': senderKeyId,
        'p_recipient_key': recipientKeyId, 'p_nonce': nonce, 'p_body': body,
      }) as String;

  /// Avisa quando chega mensagem; o conteúdo vem sempre pela consulta normal.
  static void Function() listen(String friendshipId, void Function() onMessage) {
    final channel = _sb.channel('chat-$friendshipId')
      ..on(RealtimeListenTypes.postgresChanges,
          ChannelFilter(event: 'INSERT', schema: 'public', table: 'chat_messages',
              filter: 'friendship_id=eq.$friendshipId'),
          (payload, [ref]) => onMessage())
      ..subscribe();
    return () => unawaited(_sb.removeChannel(channel).then((_) {}, onError: (_) {}));
  }
}

/// [renew]: o administrador pediu a troca da senha e a chave ainda abre aqui;
/// a nova senha protege a mesma chave e o histórico continua legível.
enum ChatAccess { loading, failed, setup, password, biometric, renew, open }

/// Chave das conversas neste aparelho: criada com uma senha própria e, se a
/// pessoa quiser, trancada pelo Face ID ou pela digital.
class ChatSession extends ChangeNotifier {
  ChatSession._();
  static final instance = ChatSession._();
  static const minPassword = 8;

  String? _uid;
  String? serverKeyId;
  WrappedKey? _server;
  ChatKeyPair? _key;
  ({String id, List<int> salt, String wrapped})? _bio;
  ({String id, List<int> salt})? _pendingBio;
  final _conversationKeys = <String, SecretKey>{};

  ChatAccess access = ChatAccess.loading;
  bool biometricAvailable = false;
  bool resetRequested = false;
  bool _authenticating = false;

  bool get isOpen => access == ChatAccess.open;
  bool get biometricOn => _bio != null;

  void _set(ChatAccess value) {
    access = value;
    notifyListeners();
  }

  void _setOpen() => _set(resetRequested ? ChatAccess.renew : ChatAccess.open);

  void _sync() {
    final uid = DB.uid;
    if (_uid != uid) _reset(uid);
  }

  void _reset(String? uid) {
    _uid = uid;
    serverKeyId = null;
    _server = null;
    _key = null;
    _bio = null;
    _pendingBio = null;
    resetRequested = false;
    _conversationKeys.clear();
    access = ChatAccess.loading;
  }

  Future<void> load() async {
    try {
      _sync();
      final uid = _uid!;
      if (!biometricAvailable) biometricAvailable = await Biometric.available();
      final row = await Supabase.instance.client.rpc('social_my_key');
      final resetAt = await _resetAskedAt();
      if (_uid != uid) return;
      if (row == null) {
        _key = null;
        return _set(ChatAccess.setup);
      }
      final m = row as Map;
      serverKeyId = m['id'] as String;
      _server = WrappedKey(publicKey: m['public_key'] as String, wrapped: m['wrapped_key'] as String,
          salt: m['salt'] as String, iterations: (m['iterations'] as num).toInt());
      // Vale até a pessoa criar uma senha depois do pedido.
      resetRequested = resetAt != null && resetAt.isAfter(DateTime.parse(m['created_at'] as String));
      if (_key != null && _key!.publicKey == _server!.publicKey) return _setOpen();
      _key = null;
      _conversationKeys.clear();

      final prefs = await SharedPreferences.getInstance();
      final bio = _stored(prefs, _bioPref);
      _bio = bio == null ? null
          : (id: bio['id'] as String, salt: base64Decode(bio['salt'] as String), wrapped: bio['wrapped'] as String);
      if (_bio != null) return _set(ChatAccess.biometric);
      final local = _stored(prefs, _keyPref);
      if (local != null) {
        _key = ChatKeyPair(_server!.publicKey, base64Decode(local['private'] as String));
        return _setOpen();
      }
      _set(ChatAccess.password);
    } catch (_) {
      if (access == ChatAccess.loading || access == ChatAccess.failed) _set(ChatAccess.failed);
    }
  }

  /// Quando o administrador pediu a troca da senha. Fica no cadastro de acesso,
  /// que a pessoa não altera; os dados da sessão local podem estar velhos.
  Future<DateTime?> _resetAskedAt() async {
    try {
      final token = Supabase.instance.client.auth.currentSession?.accessToken;
      final response = await http.get(Uri.parse('$supabaseUrl/auth/v1/user'),
          headers: {'apikey': supabaseKey, 'Authorization': 'Bearer $token'}).timeout(const Duration(seconds: 8));
      final metadata = (jsonDecode(response.body) as Map)['app_metadata'];
      return metadata is Map ? DateTime.tryParse('${metadata['chat_reset_at']}') : null;
    } catch (_) {
      return null; // sem rede: volta a conferir na próxima abertura da aba
    }
  }

  String get _keyPref => 'chat_key_$_uid';
  String get _bioPref => 'chat_bio_$_uid';

  /// Dado guardado neste aparelho, se ainda for da chave atual.
  Map? _stored(SharedPreferences prefs, String name) {
    try {
      final m = jsonDecode(prefs.getString(name) ?? 'null');
      return m is Map && m['public'] == _server!.publicKey ? m : null;
    } catch (_) {
      return null;
    }
  }

  /// Cria a chave com a senha escolhida. [reset] troca a atual, de quem
  /// esqueceu a senha: as mensagens antigas deixam de abrir para essa pessoa.
  Future<void> create(String password, {bool reset = false}) async {
    final uid = _uid;
    final pair = await ChatCrypto.newKeyPair();
    final wrapped = await _register(pair, password, reset ? serverKeyId : null);
    if (_uid != uid) return;
    _server = wrapped;
    _bio = null;
    _pendingBio = null;
    _conversationKeys.clear();
    await _open(pair);
  }

  /// Nova senha para a mesma chave: nada do histórico se perde.
  Future<void> renew(String password) async {
    final pair = _key, uid = _uid;
    if (pair == null) return;
    final wrapped = await _register(pair, password, serverKeyId);
    if (_uid != uid) return;
    _server = wrapped;
    await _open(pair);
  }

  Future<WrappedKey> _register(ChatKeyPair pair, String password, String? replaces) async {
    final uid = _uid;
    final wrapped = await ChatCrypto.wrap(pair, password);
    final id = await Supabase.instance.client.rpc('social_set_key', params: {
      'p_public': wrapped.publicKey, 'p_wrapped': wrapped.wrapped, 'p_salt': wrapped.salt,
      'p_iterations': wrapped.iterations, 'p_replace': replaces,
    });
    if (_uid == uid) {
      serverKeyId = id as String;
      resetRequested = false;
    }
    return wrapped;
  }

  Future<void> unlock(String password) async {
    final uid = _uid;
    final pair = await ChatCrypto.unwrap(_server!, password);
    if (_uid == uid) await _open(pair);
  }

  Future<void> _open(ChatKeyPair pair) async {
    _key = pair;
    final prefs = await SharedPreferences.getInstance();
    // Com biometria, a chave nunca fica aberta no aparelho.
    if (_bio == null) {
      await prefs.remove(_bioPref);
      await prefs.setString(_keyPref,
          jsonEncode({'public': pair.publicKey, 'private': base64Encode(pair.privateKey)}));
    }
    _setOpen();
  }

  /// Precisa partir direto de um toque: o iOS recusa se houver espera antes.
  Future<void> unlockWithBiometric() async {
    final bio = _bio, server = _server, uid = _uid;
    if (bio == null || server == null || _authenticating) return;
    _authenticating = true;
    try {
      final secret = await Biometric.unlock(bio.id, bio.salt);
      final pair = await ChatCrypto.unwrapWithSecret(bio.wrapped, secret, server.publicKey);
      if (_uid != uid) return;
      _key = pair;
      _setOpen();
    } on WrongSecret {
      throw const BiometricException('Não foi possível abrir com a biometria. Use a senha.');
    } finally {
      _authenticating = false;
    }
  }

  Future<void> enableBiometric(String accountName) async {
    final pair = _key, uid = _uid;
    if (pair == null || _authenticating) return;
    _authenticating = true;
    try {
      List<int>? secret;
      var pending = _pendingBio;
      if (pending == null) {
        final salt = ChatCrypto.randomBytes(32);
        final created = await Biometric.create(accountName, salt);
        pending = (id: created.id, salt: salt);
        secret = created.secret;
      }
      if (secret == null) {
        try {
          secret = await Biometric.unlock(pending.id, pending.salt);
        } on BiometricException catch (e) {
          _pendingBio = e.unsupported ? null : pending;
          if (e.unsupported) rethrow;
          throw const BiometricException('Falta uma etapa: toque em ativar de novo para confirmar.');
        }
      }
      final wrapped = await ChatCrypto.wrapWithSecret(pair, secret);
      if (_uid != uid) return;
      final prefs = await SharedPreferences.getInstance();
      final saved = await prefs.setString(_bioPref, jsonEncode({
        'public': pair.publicKey, 'id': pending.id,
        'salt': base64Encode(pending.salt), 'wrapped': wrapped,
      }));
      if (!saved) throw const BiometricException('Não foi possível salvar neste aparelho.');
      await prefs.remove(_keyPref);
      _bio = (id: pending.id, salt: pending.salt, wrapped: wrapped);
      _pendingBio = null;
      notifyListeners();
    } finally {
      _authenticating = false;
    }
  }

  Future<void> disableBiometric() async {
    final pair = _key;
    if (pair == null) return;
    _bio = null;
    await _open(pair);
  }

  /// Volta a pedir o Face ID ou a digital.
  void lock() {
    if (_bio == null || _key == null) return;
    _key = null;
    _conversationKeys.clear();
    _set(ChatAccess.biometric);
  }

  /// Ao sair da conta, nada das conversas fica neste aparelho.
  Future<void> forget() async {
    final prefs = await SharedPreferences.getInstance();
    if (_uid != null) {
      await prefs.remove(_keyPref);
      await prefs.remove(_bioPref);
    }
    _reset(null);
    socialBadge.value = 0;
    notifyListeners();
  }

  // ── Mensagens ───────────────────────────────────────────────

  Future<SecretKey> _conversationKey(String peerPublic, String friendshipId) async =>
      _conversationKeys['$friendshipId|$peerPublic'] ??=
          await ChatCrypto.conversationKey(_key!, peerPublic, friendshipId);

  /// Texto da mensagem, ou null se foi cifrada para uma chave que não existe
  /// mais (senha redefinida) ou adulterada.
  Future<String?> read(Friend friend, ChatMessage m) async {
    final pair = _key;
    if (pair == null) return null;
    final sentByMe = m.senderId == _uid;
    final mine = friend.keyById(sentByMe ? m.senderKeyId : m.recipientKeyId);
    final peer = friend.keyById(sentByMe ? m.recipientKeyId : m.senderKeyId);
    if (mine?.publicKey != pair.publicKey || peer == null || peer.userId != friend.peerId) return null;
    try {
      return await ChatCrypto.decryptMessage(m.nonce, m.body,
          await _conversationKey(peer.publicKey, friend.id),
          ChatCrypto.messageContext(friendshipId: friend.id, messageId: m.id, senderId: m.senderId,
              senderKeyId: m.senderKeyId, recipientKeyId: m.recipientKeyId));
    } catch (_) {
      return null;
    }
  }

  /// Cifra e envia; devolve a mensagem como ficou no servidor.
  Future<ChatMessage> send(Friend friend, String messageId, String text) async {
    final peer = friend.peerKey!, uid = _uid!, keyId = serverKeyId!;
    final sealed = await ChatCrypto.encryptMessage(text,
        await _conversationKey(peer.publicKey, friend.id),
        ChatCrypto.messageContext(friendshipId: friend.id, messageId: messageId, senderId: uid,
            senderKeyId: keyId, recipientKeyId: peer.id));
    final at = await Social.send(id: messageId, friendshipId: friend.id, senderKeyId: keyId,
        recipientKeyId: peer.id, nonce: sealed.nonce, body: sealed.body);
    return ChatMessage(id: messageId, friendshipId: friend.id, senderId: uid, senderKeyId: keyId,
        recipientKeyId: peer.id, nonce: sealed.nonce, body: sealed.body, createdAt: at);
  }

  Future<String> securityCode(Friend friend) =>
      ChatCrypto.securityCode(_server!.publicKey, friend.peerKey!.publicKey);

  // ── Troca de chave do amigo ─────────────────────────────────

  String _knownPref(Friend f) => 'chat_known_${_uid}_${f.id}';

  /// Verdadeiro se o amigo passou a usar uma chave que este aparelho não
  /// conhecia. No primeiro contato, a atual é aceita e lembrada.
  Future<bool> peerKeyChanged(Friend f) async {
    final prefs = await SharedPreferences.getInstance();
    final known = prefs.getStringList(_knownPref(f));
    if (known == null) {
      if (f.peerKeys.isNotEmpty) await acceptPeerKeys(f);
      return false;
    }
    return f.peerKeys.any((k) => !known.contains(k.publicKey));
  }

  Future<void> acceptPeerKeys(Friend f) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_knownPref(f), [for (final k in f.peerKeys) k.publicKey]);
  }
}
