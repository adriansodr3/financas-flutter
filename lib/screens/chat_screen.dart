import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:uuid/uuid.dart';
import '../models/social.dart';
import '../services/app_link.dart';
import '../services/social.dart';
import '../theme.dart';
import '../widgets/widgets.dart';
import 'friends_screen.dart' show FriendAvatar, FriendsGate, confirmClear, notice, showKeySheet;
import 'shared_screen.dart';

/// Mensagem ainda não confirmada pelo servidor.
class _Outgoing {
  final String id = const Uuid().v4(), text;
  final DateTime at = DateTime.now();
  bool failed = false;
  _Outgoing(this.text);
}

class ChatScreen extends StatefulWidget {
  final Friend friend;
  const ChatScreen({super.key, required this.friend});
  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> with WidgetsBindingObserver {
  static const _maxLength = 2000;
  final _session = ChatSession.instance;
  final _input = TextEditingController();
  final _scroll = ScrollController();
  late Friend _friend = widget.friend;

  final _messages = <String, ChatMessage>{};
  final _texts = <String, String?>{};
  final _outbox = <_Outgoing>[];
  String? _cursor; // última mensagem recebida em ordem do servidor
  bool _loading = true, _failed = false, _hasOlder = false, _loadingOlder = false;
  bool _keyChanged = false, _syncing = false, _syncAgain = false, _wasOpen = true;
  void Function()? _unlisten;
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _session.addListener(_onSession);
    _scroll.addListener(() {
      if (_scroll.position.extentAfter < 300) _loadOlder();
    });
    _checkKey();
    _sync();
    if (_friend.isFriend) _unlisten = Social.listen(_friend.id, _sync);
    // O aviso imediato pode falhar (rede móvel, tela bloqueada).
    _poll = Timer.periodic(const Duration(seconds: 8), (_) {
      if (WidgetsBinding.instance.lifecycleState != AppLifecycleState.hidden) _sync();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _session.removeListener(_onSession);
    _poll?.cancel();
    _unlisten?.call();
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _sync();
  }

  void _onSession() {
    final open = _session.isOpen;
    if (!open) {
      _texts.clear(); // bloqueou: o texto sai da memória
    } else if (!_wasOpen) {
      _decrypt(_messages.values).then((_) { if (mounted) setState(() {}); });
      _sync();
    }
    _wasOpen = open;
  }

  Future<void> _checkKey() async {
    final changed = await _session.peerKeyChanged(_friend);
    if (mounted && changed != _keyChanged) setState(() => _keyChanged = changed);
  }

  Future<void> _reloadFriend() async {
    final friends = await Social.overview();
    for (final f in friends) {
      if (f.id == _friend.id) _friend = f;
    }
    await _checkKey();
  }

  Future<void> _decrypt(Iterable<ChatMessage> list) async {
    for (final m in list.toList()) {
      if (_texts[m.id] == null) _texts[m.id] = await _session.read(_friend, m);
    }
  }

  Future<void> _add(List<ChatMessage> list) async {
    if (list.any((m) => _friend.keyById(m.senderKeyId) == null || _friend.keyById(m.recipientKeyId) == null)) {
      await _reloadFriend();
    }
    await _decrypt(list);
    for (final m in list) {
      _messages[m.id] = m;
      _outbox.removeWhere((o) => o.id == m.id);
    }
  }

  Future<void> _sync() async {
    if (!_session.isReady) return;
    if (_syncing) { _syncAgain = true; return; }
    _syncing = true;
    try {
      do {
        _syncAgain = false;
        final first = _cursor == null;
        final list = first ? await Social.messagesBefore(_friend.id)
            : await Social.messagesAfter(_friend.id, _cursor!);
        if (!mounted) return;
        await _add(list);
        if (list.isNotEmpty) _cursor = (first ? list.first : list.last).createdAt;
        if (first) _hasOlder = list.length == Social.pageSize;
        if (list.length == 200) _syncAgain = true;
        if (!mounted) return;
        if (_loading || _failed || list.isNotEmpty) setState(() { _loading = false; _failed = false; });
        if ((first && _friend.unread > 0) || (!first && list.any((m) => m.senderId == _friend.peerId))) {
          await _markRead();
        }
      } while (_syncAgain && mounted);
    } catch (_) {
      if (mounted && _loading) setState(() { _loading = false; _failed = true; });
    } finally {
      _syncing = false;
    }
  }

  Future<void> _markRead() async {
    closeNotifications('chat-${_friend.id}');
    try {
      await Social.markRead(_friend.id);
      await Social.refreshBadge();
    } catch (_) {}
  }

  Future<void> _loadOlder() async {
    if (!_hasOlder || _loadingOlder || !_session.isReady) return;
    _loadingOlder = true;
    try {
      final list = await Social.messagesBefore(_friend.id, _ordered.first.createdAt);
      await _add(list);
      _hasOlder = list.length == Social.pageSize;
      if (mounted) setState(() {});
    } catch (_) {
      // Tenta de novo na próxima rolagem.
    } finally {
      _loadingOlder = false;
    }
  }

  List<ChatMessage> get _ordered =>
      _messages.values.toList()..sort((a, b) => a.createdAt.compareTo(b.createdAt));

  void _submit() {
    final text = _input.text.trim();
    if (text.isEmpty || _friend.peerKey == null || _keyChanged) return;
    _input.clear();
    final out = _Outgoing(text);
    setState(() => _outbox.add(out));
    if (_scroll.hasClients) _scroll.jumpTo(0);
    _deliver(out);
  }

  Future<void> _deliver(_Outgoing out, {bool retry = true}) async {
    setState(() => out.failed = false);
    try {
      final sent = await _session.send(_friend, out.id, out.text);
      _messages[sent.id] = sent;
      _texts[sent.id] = out.text;
      _outbox.remove(out);
    } catch (e) {
      out.failed = true;
      if (isKeyChanged(e)) {
        // Alguém passou a usar outra chave: busca a atual e deixa a pessoa decidir.
        await _session.load();
        await _reloadFriend().catchError((_) {});
        if (retry && mounted && _session.isOpen && !_keyChanged) return _deliver(out, retry: false);
        if (mounted) notice(context, 'As chaves da conversa mudaram. Confira e toque na mensagem para reenviar.');
      } else if (mounted) {
        notice(context, socialError(e, 'Mensagem não enviada. Toque nela para tentar de novo.'));
      }
    }
    if (mounted) setState(() {});
  }

  Future<void> _failedMenu(_Outgoing out) async {
    final action = await showModalBottomSheet<String>(context: context, builder: (ctx) => SafeArea(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        ListTile(leading: Icon(Icons.refresh, color: kPurple), title: const Text('Enviar de novo'),
          onTap: () => Navigator.pop(ctx, 'retry')),
        ListTile(leading: const Icon(Icons.delete_outline, color: kRed),
          title: const Text('Descartar', style: TextStyle(color: kRed)), onTap: () => Navigator.pop(ctx, 'drop')),
      ])));
    if (!mounted) return;
    if (action == 'retry' && !_keyChanged) _deliver(out);
    if (action == 'drop') setState(() => _outbox.remove(out));
  }

  Future<void> _onMenu(String action) async {
    try {
      switch (action) {
        case 'shares':
          await Navigator.push(context, MaterialPageRoute(builder: (_) => FriendSharesScreen(friend: _friend)));
        case 'code':
          await _showCode();
        case 'archive':
          await Social.archive(_friend.id, !_friend.archived);
          if (mounted) Navigator.pop(context);
        case 'clear':
          if (!await confirmClear(context, _friend)) return;
          await Social.clear(_friend.id);
          if (mounted) Navigator.pop(context);
        case 'unfriend':
          final ok = await confirmSheet(context, title: 'Desfazer amizade',
            body: 'Vocês deixam de trocar mensagens e tudo o que compartilharam um com o outro para de aparecer. '
                'O histórico da conversa continua.',
            confirmLabel: 'Desfazer');
          if (ok != true) return;
          await Social.unfriend(_friend.id);
          if (mounted) Navigator.pop(context);
      }
    } catch (e) {
      if (mounted) notice(context, socialError(e, 'Não foi possível concluir. Tente novamente.'));
    }
  }

  Future<void> _showCode() async {
    final code = await _session.securityCode(_friend);
    if (!mounted) return;
    await showModalBottomSheet(context: context, builder: (ctx) => SafeArea(child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        const Text('Código de segurança', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
        const SizedBox(height: 8),
        Text('Compare com o código que aparece no celular de ${_friend.title}, de preferência pessoalmente. '
            'Se for igual, ninguém está no meio da conversa.',
          textAlign: TextAlign.center, style: TextStyle(color: kTextDim, fontSize: 13, height: 1.4)),
        const SizedBox(height: 16),
        SelectableText(code, textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 18, height: 1.6, letterSpacing: 1, fontFeatures: [FontFeature.tabularFigures()])),
      ]),
    )));
  }

  // ── Visual ──────────────────────────────────────────────────

  Widget _day(DateTime d) => Center(child: Container(
    margin: const EdgeInsets.symmetric(vertical: 10),
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
    decoration: BoxDecoration(color: kCard, borderRadius: BorderRadius.circular(10), border: Border.all(color: kBorder)),
    child: Text(chatDay(d, DateTime.now()), style: TextStyle(fontSize: 11, color: kTextDim)),
  ));

  Widget _bubble({required bool mine, required String? text, required DateTime at, IconData? status,
      Color? statusColor, VoidCallback? onTap}) {
    final color = mine ? Colors.white : kText;
    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: GestureDetector(
        onTap: onTap,
        onLongPress: text == null ? null : () {
          Clipboard.setData(ClipboardData(text: text));
          notice(context, 'Mensagem copiada.');
        },
        child: Container(
          constraints: BoxConstraints(maxWidth: MediaQuery.of(context).size.width * 0.78),
          margin: const EdgeInsets.symmetric(vertical: 2),
          padding: const EdgeInsets.fromLTRB(12, 8, 10, 6),
          decoration: BoxDecoration(
            color: mine ? kPurple : kCard,
            border: mine ? null : Border.all(color: kBorder),
            borderRadius: BorderRadius.only(
              topLeft: const Radius.circular(14), topRight: const Radius.circular(14),
              bottomLeft: Radius.circular(mine ? 14 : 3), bottomRight: Radius.circular(mine ? 3 : 14))),
          child: Column(crossAxisAlignment: CrossAxisAlignment.end, mainAxisSize: MainAxisSize.min, children: [
            Text(text ?? 'Esta mensagem não abre neste aparelho.',
              style: TextStyle(fontSize: 15, height: 1.3, color: text == null ? color.withOpacity(0.7) : color,
                fontStyle: text == null ? FontStyle.italic : null)),
            const SizedBox(height: 2),
            Row(mainAxisSize: MainAxisSize.min, children: [
              Text(chatTime(at), style: TextStyle(fontSize: 10, color: color.withOpacity(0.75))),
              if (status != null) ...[
                const SizedBox(width: 4),
                Icon(status, size: 13, color: statusColor ?? color.withOpacity(0.75)),
              ],
            ]),
          ]),
        ),
      ),
    );
  }

  Widget _history() {
    if (_loading) return Center(child: CircularProgressIndicator(color: kPurple));
    if (_failed) {
      return Center(child: TextButton(
        onPressed: () { setState(() { _loading = true; _failed = false; }); _sync(); },
        child: const Text('Não foi possível carregar. Tentar novamente')));
    }
    final rows = <Widget>[];
    DateTime? previous;
    void dayOf(DateTime d) {
      if (previous == null || chatDay(d, previous!) != 'Hoje') rows.add(_day(d));
      previous = d;
    }
    for (final m in _ordered) {
      dayOf(m.sentAt);
      final mine = m.senderId != _friend.peerId;
      rows.add(_bubble(mine: mine, text: _texts[m.id], at: m.sentAt, status: mine ? Icons.check : null));
    }
    for (final o in _outbox) {
      dayOf(o.at);
      rows.add(_bubble(mine: true, text: o.text, at: o.at,
        status: o.failed ? Icons.error_outline : Icons.schedule,
        onTap: o.failed ? () => _failedMenu(o) : null));
    }
    if (rows.isEmpty) {
      return Center(child: Padding(padding: const EdgeInsets.all(32), child: EmptyState(
        icon: Icons.lock_outline,
        message: 'As mensagens são criptografadas de ponta a ponta.\nSó você e ${_friend.title} conseguem ler.')));
    }
    return ListView.builder(
      controller: _scroll, reverse: true,
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
      itemCount: rows.length + (_hasOlder ? 1 : 0),
      itemBuilder: (_, i) => i < rows.length ? rows[rows.length - 1 - i]
          : Padding(padding: const EdgeInsets.all(12), child: Center(child: SizedBox(width: 20, height: 20,
              child: CircularProgressIndicator(strokeWidth: 2, color: kPurple)))),
    );
  }

  Widget _keyWarning() => Container(
    width: double.infinity, color: kOrange.withOpacity(0.12), padding: const EdgeInsets.fromLTRB(16, 10, 8, 6),
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('A chave de segurança de ${_friend.title} mudou. Isso acontece quando ela recomeça as conversas em outro aparelho. '
          'Se tiver dúvida, confirme com ela antes de continuar.',
        style: const TextStyle(fontSize: 12, color: kOrange, height: 1.4)),
      Row(mainAxisAlignment: MainAxisAlignment.end, children: [
        TextButton(onPressed: _showCode, child: const Text('Ver código')),
        TextButton(onPressed: () async {
          await _session.acceptPeerKeys(_friend);
          if (mounted) setState(() => _keyChanged = false);
        }, child: const Text('Continuar')),
      ]),
    ]),
  );

  Widget _composer() {
    if (!_friend.isFriend) {
      return Padding(padding: const EdgeInsets.all(16),
        child: Text('Vocês não são mais amigos. Para voltar a conversar, envie um novo pedido.',
          textAlign: TextAlign.center, style: TextStyle(fontSize: 13, color: kMuted)));
    }
    if (!_session.isOpen) {
      return Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 12), child: SizedBox(width: double.infinity,
        child: ElevatedButton.icon(onPressed: () => showKeySheet(context),
          icon: const Icon(Icons.lock_open_outlined), label: const Text('Abrir mensagens neste aparelho'))));
    }
    if (_friend.peerKey == null) {
      return Padding(padding: const EdgeInsets.all(16),
        child: Text('${_friend.title} precisa abrir a versão nova do app para vocês conversarem.',
          textAlign: TextAlign.center, style: TextStyle(fontSize: 13, color: kMuted)));
    }
    return Container(
      decoration: BoxDecoration(color: kSurface, border: Border(top: BorderSide(color: kBorder))),
      padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
      child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
        Expanded(child: TextField(
          controller: _input, enabled: !_keyChanged, minLines: 1, maxLines: 5, maxLength: _maxLength,
          textCapitalization: TextCapitalization.sentences, keyboardType: TextInputType.multiline,
          decoration: const InputDecoration(hintText: 'Mensagem', counterText: '', isDense: true,
            contentPadding: EdgeInsets.symmetric(horizontal: 14, vertical: 12)))),
        const SizedBox(width: 4),
        IconButton(onPressed: _keyChanged ? null : _submit, tooltip: 'Enviar',
          icon: Icon(Icons.send_rounded, color: _keyChanged ? kMuted : kPurple)),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      titleSpacing: 0,
      title: Row(children: [
        FriendAvatar(_friend, size: 34),
        const SizedBox(width: 10),
        Expanded(child: Text(_friend.title, overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600))),
      ]),
      actions: [
        if (_friend.isFriend) IconButton(onPressed: () => _onMenu('shares'),
          tooltip: 'Compartilhados', icon: const Icon(Icons.folder_shared_outlined)),
        PopupMenuButton<String>(color: kSurface, onSelected: _onMenu, itemBuilder: (_) => [
          if (_friend.isFriend && _session.isOpen && _friend.peerKey != null)
            const PopupMenuItem(value: 'code', child: Text('Código de segurança')),
          PopupMenuItem(value: 'archive', child: Text(_friend.archived ? 'Desarquivar' : 'Arquivar conversa')),
          const PopupMenuItem(value: 'clear', child: Text('Excluir conversa', style: TextStyle(color: kRed))),
          if (_friend.isFriend)
            const PopupMenuItem(value: 'unfriend', child: Text('Desfazer amizade', style: TextStyle(color: kRed))),
        ]),
      ],
      bottom: PreferredSize(preferredSize: const Size.fromHeight(1), child: Divider(height: 1, color: kBorder)),
    ),
    body: SafeArea(child: FriendsGate(builder: (_) => Column(children: [
      if (_keyChanged) _keyWarning(),
      Expanded(child: _history()),
      _composer(),
    ]))),
  );
}
