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
import 'chat_media.dart';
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

  /// Até quando o amigo leu a conversa.
  static Future<DateTime?> peerRead(String friendshipId) async => DateTime.tryParse(
      '${await _sb.rpc('social_peer_read', params: {'p_friendship': friendshipId})}');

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

/// [needsKey]: a chave que abre as mensagens está em outro aparelho ou
/// protegida por uma senha anterior; o resto da aba funciona.
enum ChatAccess { loading, failed, needsKey, open }

/// Chave das conversas e trava do app neste aparelho.
///
/// A chave é criada sozinha. No servidor ela fica cifrada com a senha de
/// acesso, lida só na hora em que a pessoa a digita, e por isso abre em outro
/// aparelho após o login. Com o Face ID ou a digital ligado, o app inteiro
/// trava e a chave só existe aqui cifrada com o segredo que o aparelho libera.
class ChatSession extends ChangeNotifier {
  ChatSession._();
  static final instance = ChatSession._();

  /// Marca a chave que nenhuma senha abre: quem já estava com o app aberto
  /// não digitou a senha, então ela só existe neste aparelho.
  static const _deviceOnly = 100000;

  late SharedPreferences prefs; // definido ao iniciar o app
  String? _uid;
  String? serverKeyId;
  WrappedKey? _server;
  ChatKeyPair? _key;
  ChatKeyPair? _released; // liberada pelo Face ID ou por uma senha anterior
  ({String id, List<int> salt, String wrapped, String publicKey})? _bio;
  ({String id, List<int> salt})? _pendingBio;
  List<int>? _secret;
  String? _password; // só em memória, até proteger a chave
  final _conversationKeys = <String, SecretKey>{};

  ChatAccess access = ChatAccess.loading;
  bool biometricAvailable = false;
  bool _unlocked = false, _authenticating = false, _oldPassword = false;
  Future<void>? _loading;
  bool _loadAgain = false;

  bool get isOpen => access == ChatAccess.open;
  bool get isReady => isOpen || access == ChatAccess.needsKey;
  bool get biometricOn => _bio != null;

  /// A senha de acesso atual abre a chave em outro aparelho.
  bool get isBackedUp => _server != null && _server!.iterations > _deviceOnly && !_oldPassword;

  String? get _currentUser => Supabase.instance.client.auth.currentUser?.id;
  String get _keyPref => 'chat_key_$_uid';
  String get _bioPref => 'chat_bio_$_uid';

  void _set(ChatAccess value) {
    access = value;
    notifyListeners();
  }

  void _reset(String? uid) {
    _uid = uid;
    serverKeyId = null;
    _server = null;
    _closeKey();
    _pendingBio = null;
    _oldPassword = false;
    _unlocked = _password != null;
    _bio = null;
    access = ChatAccess.loading;
    final bio = uid == null ? null : _read(_bioPref);
    if (bio != null) {
      try {
        _bio = (id: bio['id'] as String, salt: base64Decode(bio['salt'] as String),
            wrapped: bio['wrapped'] as String, publicKey: bio['public'] as String);
      } catch (_) {} // dado inválido: vale como trava desligada
    }
  }

  void _closeKey() {
    _key = null;
    _released = null;
    _secret = null;
    _conversationKeys.clear();
    ChatMediaStore.clear();
  }

  Map? _read(String name) {
    try {
      final m = jsonDecode(prefs.getString(name) ?? 'null');
      return m is Map ? m : null;
    } catch (_) {
      return null;
    }
  }

  // ── Trava do app ────────────────────────────────────────────

  /// Chamado ao desenhar a tela: não avisa os ouvintes.
  bool isLocked(String uid) {
    if (_uid != uid) _reset(uid);
    return _bio != null && !_unlocked;
  }

  void lock() {
    if (_bio == null || !_unlocked) return;
    _unlocked = false;
    _closeKey();
    _set(ChatAccess.loading);
  }

  /// A senha acabou de ser digitada no login, no cadastro ou na troca de
  /// senha. Destrava o app e, no próximo carregamento, protege a chave.
  void passwordTyped(String password) {
    _password = password;
    _unlocked = true;
  }

  void passwordRejected() => _password = null;

  /// Confere a senha de acesso sem mexer na sessão atual.
  Future<void> _checkPassword(String password) async {
    final headers = {'apikey': supabaseKey, 'Content-Type': 'application/json'};
    final response = await http.post(Uri.parse('$supabaseUrl/auth/v1/token?grant_type=password'),
        headers: headers,
        body: jsonEncode({'email': Supabase.instance.client.auth.currentUser?.email, 'password': password}),
      ).timeout(const Duration(seconds: 15));
    if (response.statusCode == 400) throw const WrongSecret();
    if (response.statusCode != 200) throw Exception('Senha não conferida');
    // A conferência abre uma sessão à parte; encerra só ela.
    final token = (jsonDecode(response.body) as Map)['access_token'];
    unawaited(http.post(Uri.parse('$supabaseUrl/auth/v1/logout?scope=local'),
        headers: {...headers, 'Authorization': 'Bearer $token'}).then((_) {}, onError: (_) {}));
  }

  /// Destrava com a senha de acesso; também serve para proteger a chave.
  Future<void> confirmPassword(String password) async {
    final uid = _uid;
    await _checkPassword(password);
    if (_uid != uid) return;
    passwordTyped(password);
    _oldPassword = false;
    notifyListeners();
    await load();
  }

  /// Precisa partir de um toque: o iOS costuma recusar se houver espera antes.
  Future<void> unlockWithBiometric() async {
    final bio = _bio, uid = _uid;
    if (bio == null) return;
    final List<int> secret;
    final ChatKeyPair pair;
    try {
      secret = await Biometric.unlock(bio.id, bio.salt);
      pair = await ChatCrypto.unwrapWithSecret(bio.wrapped, secret, bio.publicKey);
    } on WrongSecret {
      throw const BiometricException('Não foi possível abrir com a biometria. Use a senha.');
    }
    if (_uid != uid) return;
    _secret = secret;
    _released = pair;
    _unlocked = true;
    notifyListeners();
    unawaited(load());
  }

  Future<void> enableBiometric(String accountName) async {
    final uid = _uid;
    if (uid == null || _authenticating) return;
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
      // Sem a chave das conversas aqui, uma descartável serve só para a trava.
      await _saveBio(pending.id, pending.salt, secret, _key ?? await ChatCrypto.newKeyPair());
      if (_uid != uid) return;
      _secret = secret;
      _pendingBio = null;
      _unlocked = true;
      notifyListeners();
    } finally {
      _authenticating = false;
    }
  }

  Future<void> _saveBio(String id, List<int> salt, List<int> secret, ChatKeyPair pair) async {
    final wrapped = await ChatCrypto.wrapWithSecret(pair, secret);
    final saved = await prefs.setString(_bioPref, jsonEncode({
      'public': pair.publicKey, 'id': id, 'salt': base64Encode(salt), 'wrapped': wrapped,
    }));
    if (!saved) throw const BiometricException('Não foi possível salvar neste aparelho.');
    await prefs.remove(_keyPref); // a chave aberta deixa de existir aqui
    _bio = (id: id, salt: salt, wrapped: wrapped, publicKey: pair.publicKey);
  }

  Future<void> disableBiometric() async {
    final pair = _key;
    if (_bio == null || !_unlocked) return;
    if (pair != null) await _savePlain(pair);
    await prefs.remove(_bioPref);
    _bio = null;
    _secret = null;
    notifyListeners();
  }

  // ── Chave das conversas ─────────────────────────────────────

  /// Um carregamento por vez: dois ao mesmo tempo criariam duas chaves.
  Future<void> load() {
    final running = _loading;
    if (running != null) {
      _loadAgain = true;
      return running;
    }
    return _loading = () async {
      try {
        do {
          _loadAgain = false;
          await _load();
        } while (_loadAgain);
      } finally {
        _loading = null;
      }
    }();
  }

  Future<void> _load() async {
    try {
      final uid = _currentUser;
      if (uid == null) return;
      if (_uid != uid) _reset(uid);
      if (!biometricAvailable) {
        biometricAvailable = await Biometric.available();
        if (biometricAvailable) notifyListeners();
      }
      if (isLocked(uid)) return;
      final row = await Supabase.instance.client.rpc('social_my_key');
      if (_uid != uid || isLocked(uid)) return;

      final password = _password;
      if (row == null) {
        final pair = await ChatCrypto.newKeyPair();
        await _keep(pair); // antes do servidor: se algo falhar, ela não se perde
        await _register(pair, password);
      } else {
        final m = row as Map;
        serverKeyId = m['id'] as String;
        _server = WrappedKey(publicKey: m['public_key'] as String, wrapped: m['wrapped_key'] as String,
            salt: m['salt'] as String, iterations: (m['iterations'] as num).toInt());
        var pair = _localKey();
        if (pair == null && password != null) {
          try {
            pair = await ChatCrypto.unwrap(_server!, password);
          } on WrongSecret {
            // Protegida por uma senha anterior ou só no outro aparelho.
          }
        }
        if (_uid != uid || isLocked(uid)) return;
        if (pair == null) {
          _key = null;
          _password = null;
          return _set(ChatAccess.needsKey);
        }
        await _keep(pair);
        if (password != null && !await _opens(password)) await _register(pair, password);
      }
      if (_uid != uid || isLocked(uid)) return;
      _password = null;
      _set(ChatAccess.open);
    } catch (_) {
      // Com a chave em mãos, uma falha de rede não fecha as conversas.
      if (!isOpen) _set(ChatAccess.failed);
    }
  }

  ChatKeyPair? _localKey() {
    final public = _server!.publicKey;
    for (final pair in [_key, _released]) {
      if (pair?.publicKey == public) return pair;
    }
    final plain = _read(_keyPref);
    return plain != null && plain['public'] == public
        ? ChatKeyPair(public, base64Decode(plain['private'] as String)) : null;
  }

  Future<bool> _opens(String password) async {
    if (!isBackedUp) return false;
    try {
      await ChatCrypto.unwrap(_server!, password);
      return true;
    } on WrongSecret {
      return false;
    }
  }

  Future<void> _savePlain(ChatKeyPair pair) => prefs.setString(_keyPref,
      jsonEncode({'public': pair.publicKey, 'private': base64Encode(pair.privateKey)}));

  /// Guarda a chave neste aparelho, cifrada se a trava estiver ligada.
  Future<void> _keep(ChatKeyPair pair) async {
    if (_key?.publicKey != pair.publicKey) _conversationKeys.clear();
    _key = pair;
    _released = null;
    final bio = _bio, secret = _secret;
    if (bio == null) {
      await _savePlain(pair);
    } else if (secret != null && bio.publicKey != pair.publicKey) {
      await _saveBio(bio.id, bio.salt, secret, pair);
    }
  }

  /// Publica a chave. A mesma chave com outra senha mantém todo o histórico.
  Future<void> _register(ChatKeyPair pair, String? password) async {
    final wrapped = password != null
        ? await ChatCrypto.wrap(pair, password)
        // Senha aleatória e descartada: no servidor, ninguém abre.
        : await ChatCrypto.wrap(pair, base64Encode(ChatCrypto.randomBytes(32)), iterations: _deviceOnly);
    final uid = _uid;
    final id = await Supabase.instance.client.rpc('social_set_key', params: {
      'p_public': wrapped.publicKey, 'p_wrapped': wrapped.wrapped, 'p_salt': wrapped.salt,
      'p_iterations': wrapped.iterations, 'p_replace': serverKeyId,
    });
    if (_uid != uid) return;
    serverKeyId = id as String;
    _server = wrapped;
    _oldPassword = false;
  }

  /// Abre a chave com a senha que a protege: a atual ou uma anterior.
  Future<void> recover(String password) async {
    final uid = _uid;
    final pair = await ChatCrypto.unwrap(_server!, password);
    var old = false;
    try {
      await _checkPassword(password);
    } catch (_) {
      old = true; // anterior, ou não deu para conferir: oferece proteger de novo
    }
    if (_uid != uid) return;
    _released = pair;
    _oldPassword = old;
    await load();
  }

  /// Desiste das mensagens antigas e começa com uma chave nova.
  Future<void> startOver() async {
    if (_bio != null && _secret == null) {
      // Sem o segredo do aparelho, a chave nova se perderia ao travar o app.
      throw const BiometricException('Toque antes em Usar Face ID ou biometria.');
    }
    final pair = await ChatCrypto.newKeyPair();
    await _keep(pair);
    await _register(pair, null);
    _set(ChatAccess.open);
  }

  /// Ao sair da conta. A chave que só existe aqui fica, para não perder o
  /// histórico: as mensagens continuam exigindo o login nesta conta.
  Future<void> forget() async {
    if (_uid != null) {
      final onlyHere = !isBackedUp;
      if (onlyHere && _key != null) {
        await _savePlain(_key!);
      } else if (!onlyHere) {
        await prefs.remove(_keyPref);
      }
      if (!onlyHere || _key != null) {
        await prefs.remove(_bioPref);
        await prefs.remove('bio_offered_$_uid');
      }
    }
    _password = null;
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
    final known = prefs.getStringList(_knownPref(f));
    if (known == null) {
      if (f.peerKeys.isNotEmpty) await acceptPeerKeys(f);
      return false;
    }
    return f.peerKeys.any((k) => !known.contains(k.publicKey));
  }

  Future<void> acceptPeerKeys(Friend f) async {
    await prefs.setStringList(_knownPref(f), [for (final k in f.peerKeys) k.publicKey]);
  }
}
