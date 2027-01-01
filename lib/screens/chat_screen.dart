import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart' show ImageSource;
import 'package:uuid/uuid.dart';
import '../models/social.dart';
import '../services/app_link.dart';
import '../services/chat_crypto.dart';
import '../services/chat_media.dart';
import '../services/receipt_picker.dart';
import '../services/social.dart';
import '../services/voice.dart';
import '../theme.dart';
import '../widgets/chat_media.dart';
import '../widgets/widgets.dart';
import 'friends_screen.dart' show FriendAvatar, FriendsGate, confirmClear, notice, showKeySheet;
import 'shared_screen.dart';

/// Mensagem ainda não confirmada pelo servidor.
class _Outgoing {
  final String id = const Uuid().v4(), text;
  final DateTime at = DateTime.now();
  final ChatMedia? media;
  Uint8List? sealed; // arquivo cifrado, ainda por enviar
  bool failed = false;
  _Outgoing(this.text, {this.media, this.sealed});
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

  // Gravação: nula, em andamento ou parada à espera do envio.
  DateTime? _recordingFrom;
  int? _recordedMs;
  bool _startingVoice = false, _preparing = false;
  Timer? _clock;

  final _messages = <String, ChatMessage>{};
  final _texts = <String, String?>{};
  final _outbox = <_Outgoing>[];
  String? _cursor; // última mensagem recebida em ordem do servidor
  bool _loading = true, _failed = false, _hasOlder = false, _loadingOlder = false;
  bool _keyChanged = false, _syncing = false, _syncAgain = false, _wasOpen = true;
  void Function()? _unlisten;
  Timer? _poll;
  DateTime? _readAt; // até quando o amigo leu
  bool _readPending = false; // chegou mensagem com a tela apagada
  int _ticks = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _session.addListener(_onSession);
    _scroll.addListener(() {
      if (_scroll.position.extentAfter < 300) _loadOlder();
    });
    _readAt = _friend.peerReadAt;
    _input.addListener(_onType);
    _checkKey();
    _sync();
    if (_friend.isFriend) _unlisten = Social.listen(_friend.id, _sync);
    // O aviso imediato pode falhar (rede móvel, tela bloqueada).
    _poll = Timer.periodic(const Duration(seconds: 4), (_) {
      if (!_visible) return;
      if (_ticks++ % 2 == 1) _sync();
      _checkRead();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _session.removeListener(_onSession);
    _poll?.cancel();
    _clock?.cancel();
    Voice.cancel();
    VoicePlayer.stop();
    _unlisten?.call();
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    _sync();
    if (_readPending) _markRead();
  }

  bool get _visible {
    final state = WidgetsBinding.instance.lifecycleState;
    return state != AppLifecycleState.hidden && state != AppLifecycleState.paused;
  }

  bool _typed = false;
  void _onType() {
    final typed = _input.text.trim().isNotEmpty;
    if (typed != _typed) setState(() => _typed = typed); // troca microfone por enviar
  }

  /// Só pergunta enquanto houver mensagem minha sem leitura.
  Future<void> _checkRead() async {
    if (!_friend.isFriend || !_session.isReady ||
        !_messages.values.any((m) => m.senderId != _friend.peerId && !wasRead(m, _readAt))) return;
    try {
      final at = await Social.peerRead(_friend.id);
      if (mounted && at != null && at != _readAt) setState(() => _readAt = at);
    } catch (_) {} // volta a perguntar daqui a pouco
  }

  void _onSession() {
    final open = _session.isOpen;
    if (!open) {
      _texts.clear(); // bloqueou: o texto sai da memória
      Voice.pause();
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
    // Lida é a mensagem que a pessoa teve como ver.
    _readPending = !_visible || !_session.isOpen;
    if (_readPending) return;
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
    _queue(_Outgoing(text));
  }

  void _queue(_Outgoing out) {
    setState(() => _outbox.add(out));
    if (_scroll.hasClients) _scroll.jumpTo(0);
    _deliver(out);
  }

  Future<void> _deliver(_Outgoing out, {bool retry = true}) async {
    setState(() => out.failed = false);
    try {
      final sealed = out.sealed;
      if (sealed != null) {
        await ChatMediaStore.upload(_friend.id, out.id, sealed);
        out.sealed = null; // já chegou: repetir o envio só refaz a mensagem
      }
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
        notice(context, socialError(e, out.sealed != null
            ? 'Não foi possível enviar o arquivo. Confira a conexão e toque nele para tentar de novo.'
            : 'Mensagem não enviada. Toque nela para tentar de novo.'));
      }
    }
    if (mounted) setState(() {});
  }

  // ── Fotos e áudios ──────────────────────────────────────────

  Future<void> _sendFile(Uint8List bytes, {required bool image, required String mime,
      int ms = 0, int width = 0, int height = 0}) async {
    if (bytes.length > ChatMediaStore.maxBytes) {
      notice(context, 'O arquivo passa do limite de 10 MB.');
      return;
    }
    final key = ChatCrypto.randomBytes(32);
    final media = ChatMedia(isImage: image, key: base64Encode(key), mime: mime, ms: ms, width: width, height: height);
    final out = _Outgoing(media.toText(), media: media);
    setState(() => _preparing = true);
    try {
      out.sealed = await ChatCrypto.encryptFile(bytes, key, '${_friend.id}|${out.id}|media');
      ChatMediaStore.put(out.id, bytes);
      if (mounted) _queue(out);
    } catch (_) {
      if (mounted) notice(context, 'Não foi possível preparar o arquivo. Tente de novo.');
    } finally {
      if (mounted) setState(() => _preparing = false);
    }
  }

  Future<void> _photoMenu() => showModalBottomSheet<void>(context: context, builder: (ctx) {
    // O seletor abre no próprio toque: o navegador exige.
    void pick(ImageSource source) {
      final photo = pickReceiptImage(source, maxSide: 1600);
      Navigator.pop(ctx);
      _onPhoto(photo);
    }
    return SafeArea(child: Column(mainAxisSize: MainAxisSize.min, children: [
      const SizedBox(height: 8),
      ListTile(leading: Icon(Icons.photo_camera_outlined, color: kPurple), title: const Text('Tirar foto'),
        onTap: () => pick(ImageSource.camera)),
      ListTile(leading: Icon(Icons.image_outlined, color: kPurple), title: const Text('Escolher da galeria'),
        onTap: () => pick(ImageSource.gallery)),
      const SizedBox(height: 8),
    ]));
  });

  Future<void> _onPhoto(Future<PickedReceipt?> photo) async {
    try {
      final file = await photo;
      if (file == null || !mounted) return;
      final codec = await ui.instantiateImageCodec(file.bytes);
      final image = (await codec.getNextFrame()).image;
      final width = image.width, height = image.height;
      image.dispose();
      if (!mounted || !await showPhoto(context, file.bytes, sendTo: _friend.title) || !mounted) return;
      await _sendFile(file.bytes, image: true, mime: mediaMime(file.bytes) ?? 'image/jpeg', width: width, height: height);
    } on ReceiptException catch (e) {
      if (mounted) notice(context, e.message);
    } catch (_) {
      if (mounted) notice(context, 'Não foi possível abrir a foto. Tente de novo.');
    }
  }

  Future<void> _startVoice() async {
    if (_startingVoice || _recordingFrom != null) return;
    setState(() => _startingVoice = true);
    VoicePlayer.stop();
    try {
      await Voice.start(_onVoiceEnded);
      if (!mounted) return Voice.cancel();
      _recordingFrom = DateTime.now();
      _recordedMs = null;
      _clock = Timer.periodic(const Duration(milliseconds: 500), (_) => setState(() {}));
    } on VoiceException catch (e) {
      if (mounted) notice(context, e.message);
    } finally {
      if (mounted) setState(() => _startingVoice = false);
    }
  }

  int get _voiceMs => _recordedMs ?? DateTime.now().difference(_recordingFrom!).inMilliseconds;

  /// Parou sozinha (5 minutos, app em segundo plano, ligação): espera a pessoa.
  void _onVoiceEnded() {
    if (!mounted || _recordingFrom == null) return;
    _clock?.cancel();
    setState(() => _recordedMs = _voiceMs);
  }

  void _closeVoice() {
    _clock?.cancel();
    setState(() { _recordingFrom = null; _recordedMs = null; });
  }

  void _cancelVoice() {
    Voice.cancel();
    _closeVoice();
  }

  Future<void> _sendVoice() async {
    try {
      final clip = await Voice.stop();
      if (!mounted) return;
      _closeVoice();
      final mime = mediaMime(clip.bytes);
      if (mime == null || mime.startsWith('image/')) {
        notice(context, 'A gravação não funcionou neste aparelho. Tente de novo.');
      } else if (clip.ms < 700) {
        notice(context, 'Gravação muito curta.');
      } else {
        await _sendFile(clip.bytes, image: false, mime: mime, ms: clip.ms);
      }
    } on VoiceException catch (e) {
      if (mounted) { _cancelVoice(); notice(context, e.message); }
    }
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

  Widget _bubble({required String id, required bool mine, required String? text, required DateTime at,
      IconData? status, String? statusLabel, VoidCallback? onTap}) {
    final color = mine ? Colors.white : kText;
    final media = ChatMedia.parse(text);
    final width = MediaQuery.of(context).size.width * 0.78;
    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: GestureDetector(
        onTap: onTap,
        onLongPress: text == null || media != null ? null : () {
          Clipboard.setData(ClipboardData(text: text));
          notice(context, 'Mensagem copiada.');
        },
        child: Container(
          constraints: BoxConstraints(maxWidth: width),
          margin: const EdgeInsets.symmetric(vertical: 2),
          padding: media?.isImage == true ? const EdgeInsets.fromLTRB(4, 4, 4, 6) : const EdgeInsets.fromLTRB(12, 8, 10, 6),
          decoration: BoxDecoration(
            color: mine ? kPurple : kCard,
            border: mine ? null : Border.all(color: kBorder),
            borderRadius: BorderRadius.only(
              topLeft: const Radius.circular(14), topRight: const Radius.circular(14),
              bottomLeft: Radius.circular(mine ? 14 : 3), bottomRight: Radius.circular(mine ? 3 : 14))),
          child: Column(crossAxisAlignment: CrossAxisAlignment.end, mainAxisSize: MainAxisSize.min, children: [
            if (media != null && media.isImage)
              ChatPhoto(key: ValueKey(id), friendshipId: _friend.id, messageId: id, media: media, maxWidth: width - 8, color: color)
            else if (media != null)
              VoiceBubble(key: ValueKey(id), friendshipId: _friend.id, messageId: id, media: media, color: color)
            else Text(text ?? 'Esta mensagem não abre neste aparelho.',
              style: TextStyle(fontSize: 15, height: 1.3, color: text == null ? color.withOpacity(0.7) : color,
                fontStyle: text == null ? FontStyle.italic : null)),
            const SizedBox(height: 2),
            Row(mainAxisSize: MainAxisSize.min, children: [
              Text(chatTime(at), style: TextStyle(fontSize: 10, color: color.withOpacity(0.75))),
              if (status != null) ...[
                const SizedBox(width: 4),
                Icon(status, size: status == Icons.done_all ? 15 : 13, semanticLabel: statusLabel,
                  color: color.withOpacity(status == Icons.done_all ? 1 : 0.75)),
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
      final read = mine && wasRead(m, _readAt);
      rows.add(_bubble(id: m.id, mine: mine, text: _texts[m.id], at: m.sentAt,
        status: !mine ? null : read ? Icons.done_all : Icons.check, statusLabel: read ? 'Lida' : 'Enviada'));
    }
    for (final o in _outbox) {
      dayOf(o.at);
      rows.add(_bubble(id: o.id, mine: true, text: o.text, at: o.at,
        status: o.failed ? Icons.error_outline : Icons.schedule, statusLabel: o.failed ? 'Não enviada' : 'Enviando',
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
      padding: const EdgeInsets.fromLTRB(6, 8, 8, 8),
      child: _recordingFrom != null ? _recorder() : Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
        IconButton(onPressed: _keyChanged || _preparing ? null : _photoMenu, tooltip: 'Enviar foto',
          icon: Icon(Icons.photo_camera_outlined, color: _keyChanged ? kMuted : kTextDim)),
        Expanded(child: TextField(
          controller: _input, enabled: !_keyChanged, minLines: 1, maxLines: 5, maxLength: _maxLength,
          textCapitalization: TextCapitalization.sentences, keyboardType: TextInputType.multiline,
          decoration: const InputDecoration(hintText: 'Mensagem', counterText: '', isDense: true,
            contentPadding: EdgeInsets.symmetric(horizontal: 14, vertical: 12)))),
        const SizedBox(width: 4),
        if (_preparing || _startingVoice)
          SizedBox(width: 48, height: 48, child: Center(child: SizedBox(width: 20, height: 20,
            child: CircularProgressIndicator(strokeWidth: 2, color: kPurple))))
        else if (!_typed && _canRecord)
          IconButton(onPressed: _keyChanged ? null : _startVoice, tooltip: 'Gravar áudio',
            icon: Icon(Icons.mic_none_rounded, color: _keyChanged ? kMuted : kPurple))
        else
          IconButton(onPressed: _keyChanged ? null : _submit, tooltip: 'Enviar',
            icon: Icon(Icons.send_rounded, color: _keyChanged ? kMuted : kPurple)),
      ]),
    );
  }

  final _canRecord = Voice.canRecord;

  Widget _recorder() => Row(children: [
    IconButton(onPressed: _cancelVoice, tooltip: 'Descartar áudio',
      icon: const Icon(Icons.delete_outline, color: kRed)),
    Icon(_recordedMs == null ? Icons.fiber_manual_record : Icons.mic_none_rounded, color: kRed, size: 16),
    const SizedBox(width: 8),
    Text(clockLabel(_voiceMs), style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600,
      fontFeatures: [FontFeature.tabularFigures()])),
    const SizedBox(width: 10),
    Expanded(child: Text(_recordedMs == null ? 'Gravando…' : 'Pronto para enviar',
      overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, color: kMuted))),
    IconButton(onPressed: _keyChanged ? null : _sendVoice, tooltip: 'Enviar áudio',
      icon: Icon(Icons.send_rounded, color: kPurple)),
  ]);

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
