import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show Supabase;
import '../models/social.dart';
import '../services/chat_crypto.dart';
import '../services/chat_media.dart';
import '../services/social.dart';
import '../theme.dart';
import '../widgets/widgets.dart';
import 'chat_screen.dart';

void notice(BuildContext context, String text) =>
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

class FriendAvatar extends StatelessWidget {
  final Friend friend;
  final double size;
  const FriendAvatar(this.friend, {super.key, this.size = 44});

  @override
  Widget build(BuildContext context) {
    final letters = Container(
      width: size, height: size, alignment: Alignment.center,
      decoration: BoxDecoration(color: kPurple.withOpacity(0.15), shape: BoxShape.circle),
      child: Text(initials(friend.title),
          style: TextStyle(color: kPurple, fontWeight: FontWeight.w700, fontSize: size * 0.34)),
    );
    final version = friend.avatarVersion, id = friend.peerId;
    if (version == null || id == null) return letters;
    return FutureBuilder<Uint8List>(
      future: ChatMediaStore.avatar(id, version),
      builder: (_, snap) => snap.data == null ? letters : ClipOval(child: Image.memory(
        snap.data!, width: size, height: size, fit: BoxFit.cover, gaplessPlayback: true,
        semanticLabel: 'Foto de ${friend.title}', errorBuilder: (_, __, ___) => letters)),
    );
  }
}

/// Espera o carregamento da chave das conversas.
class FriendsGate extends StatelessWidget {
  final Widget Function(BuildContext) builder;
  const FriendsGate({super.key, required this.builder});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: ChatSession.instance,
    builder: (context, _) {
      final session = ChatSession.instance;
      return switch (session.access) {
        ChatAccess.open || ChatAccess.needsKey => builder(context),
        ChatAccess.loading => Center(child: CircularProgressIndicator(color: kPurple)),
        ChatAccess.failed => Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
            const EmptyState(icon: Icons.cloud_off_outlined, message: 'Não foi possível carregar suas conversas.'),
            const SizedBox(height: 12),
            TextButton(onPressed: session.load, child: const Text('Tentar novamente')),
          ])),
      };
    },
  );
}

/// Abre as mensagens antigas neste aparelho, ou protege a chave com a senha de
/// acesso para elas abrirem em outro.
Future<void> showKeySheet(BuildContext context) => showModalBottomSheet<void>(
    context: context, isScrollControlled: true, builder: (_) => const _KeySheet());

class _KeySheet extends StatefulWidget {
  const _KeySheet();
  @override
  State<_KeySheet> createState() => _KeySheetState();
}

class _KeySheetState extends State<_KeySheet> {
  final _session = ChatSession.instance;
  final _pass = TextEditingController();
  late final bool _recovering = _session.access == ChatAccess.needsKey;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _pass.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() { _busy = true; _error = null; });
    try {
      await action();
      if (mounted) Navigator.pop(context);
      return;
    } on WrongSecret {
      _error = _recovering ? 'Essa senha não abre as mensagens. Tente outra que você já usou.' : 'Senha incorreta.';
    } catch (e) {
      _error = socialError(e, 'Não foi possível concluir. Tente novamente.');
    }
    if (mounted) setState(() => _busy = false);
  }

  void _submit() {
    if (_pass.text.isEmpty) return;
    _run(() => _recovering ? _session.recover(_pass.text) : _session.confirmPassword(_pass.text));
  }

  Future<void> _startOver() async {
    final ok = await confirmSheet(context, title: 'Começar de novo?',
      body: 'As mensagens antigas deixam de abrir para você em todos os aparelhos. '
          'Seus amigos continuam com as deles.', confirmLabel: 'Começar de novo');
    if (ok == true && mounted) _run(_session.startOver);
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.fromLTRB(24, 20, 24, 32 + MediaQuery.of(context).viewInsets.bottom),
    child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(_recovering ? 'Abrir mensagens antigas' : 'Proteger mensagens',
        style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
      const SizedBox(height: 6),
      Text(_recovering
          ? 'Informe a senha de entrar no app. Se ela mudou há pouco, tente a anterior, '
            'ou abra o app no outro aparelho e toque em Proteger na aba Amigos.'
          : 'Confirme a senha de entrar no app. Assim as mensagens também abrem se você trocar de celular.',
        style: TextStyle(fontSize: 13, color: kMuted, height: 1.4)),
      const SizedBox(height: 16),
      TextField(controller: _pass, obscureText: true, enabled: !_busy, autocorrect: false, enableSuggestions: false,
        textInputAction: TextInputAction.done, onSubmitted: (_) => _submit(),
        decoration: InputDecoration(labelText: _recovering ? 'Senha atual ou anterior' : 'Senha de acesso')),
      if (_error != null) Padding(padding: const EdgeInsets.only(top: 8),
        child: Text(_error!, style: const TextStyle(color: kRed))),
      const SizedBox(height: 16),
      SizedBox(width: double.infinity, child: ElevatedButton(
        onPressed: _busy ? null : _submit, child: Text(_busy ? 'Aguarde…' : _recovering ? 'Abrir' : 'Proteger'))),
      if (_recovering && _session.biometricOn) SizedBox(width: double.infinity, child: TextButton(
        onPressed: _busy ? null : () => _run(_session.unlockWithBiometric),
        child: const Text('Usar Face ID ou biometria'))),
      if (_recovering) SizedBox(width: double.infinity, child: TextButton(
        onPressed: _busy ? null : _startOver, child: const Text('Não lembro: começar de novo'))),
    ]),
  );
}

/// Liga ou desliga o Face ID/digital do app. Chamar direto do toque.
Future<void> toggleBiometric(BuildContext context) async {
  final session = ChatSession.instance;
  try {
    if (session.biometricOn) {
      await session.disableBiometric();
      if (context.mounted) notice(context, 'O app não pede mais Face ID ou biometria neste aparelho.');
    } else {
      await session.enableBiometric(Supabase.instance.client.auth.currentUser?.email ?? 'Finanças Pessoais');
      if (context.mounted && session.biometricOn) {
        notice(context, 'Pronto: o app agora abre com Face ID ou biometria.');
      }
    }
  } catch (e) {
    if (context.mounted) notice(context, socialError(e, 'Não foi possível ativar agora. Tente novamente.'));
  }
}

/// Oferta única, depois de entrar.
Future<void> offerBiometric(BuildContext context) => showModalBottomSheet<void>(
  context: context,
  builder: (ctx) => SafeArea(child: Padding(
    padding: const EdgeInsets.fromLTRB(24, 24, 24, 16),
    child: Column(mainAxisSize: MainAxisSize.min, children: [
      Container(width: 64, height: 64,
        decoration: BoxDecoration(color: kPurple.withOpacity(0.15), shape: BoxShape.circle),
        child: Icon(Icons.fingerprint, color: kPurple, size: 34)),
      const SizedBox(height: 14),
      const Text('Entrar com Face ID ou biometria?', textAlign: TextAlign.center,
        style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
      const SizedBox(height: 6),
      Text('O app passa a pedir o reconhecimento ao abrir. O celular vai pedir para salvar uma chave de acesso.',
        textAlign: TextAlign.center, style: TextStyle(fontSize: 13, color: kMuted, height: 1.4)),
      const SizedBox(height: 18),
      SizedBox(width: double.infinity, child: ElevatedButton(
        onPressed: () {
          final page = Navigator.of(ctx).context;
          toggleBiometric(page); // no próprio toque: o iOS exige
          Navigator.pop(ctx);
        },
        child: const Text('Ativar'))),
      TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Agora não')),
    ]),
  )),
);

class FriendsScreen extends StatefulWidget {
  const FriendsScreen({super.key});
  @override
  State<FriendsScreen> createState() => FriendsScreenState();
}

class FriendsScreenState extends State<FriendsScreen> {
  final _session = ChatSession.instance;
  List<Friend>? _friends;
  final _previews = <String, String?>{}; // id da última mensagem → texto
  final _busy = <String>{};
  bool _failed = false, _showArchived = false, _wasOpen = false;

  @override
  void initState() {
    super.initState();
    _wasOpen = _session.isOpen;
    _session.addListener(_onSession);
    socialBadge.addListener(_onBadge);
  }

  @override
  void dispose() {
    _session.removeListener(_onSession);
    socialBadge.removeListener(_onBadge);
    super.dispose();
  }

  void _onSession() {
    final open = _session.isOpen, ready = _session.isReady;
    if (!ready) _friends = null;
    if (open != _wasOpen) _previews.clear(); // o que dá para ler mudou
    if (ready && (_friends == null || open != _wasOpen)) _loadFriends();
    _wasOpen = open;
  }

  // Chegou pedido ou mensagem com a lista na tela.
  void _onBadge() { if (_session.isReady && _friends != null) _loadFriends(); }

  Future<void> load() async {
    if (_session.isReady) _loadFriends();
    await _session.load(); // a chave pode ter mudado em outro aparelho
  }

  Future<void> _loadFriends() async {
    try {
      final friends = await Social.overview();
      for (final f in friends) {
        final m = f.last;
        if (m != null && !_previews.containsKey(m.id)) {
          final text = await _session.read(f, m);
          _previews[m.id] = ChatMedia.parse(text)?.label ?? text;
        }
      }
      if (mounted && _session.isReady) setState(() { _friends = friends; _failed = false; });
      Social.refreshBadge();
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  Future<void> _act(Friend f, Future<void> Function() action, String fallback) async {
    if (!_busy.add(f.id)) return;
    setState(() {});
    try {
      await action();
      await _loadFriends();
    } catch (e) {
      if (mounted) notice(context, socialError(e, fallback));
      await _loadFriends();
    } finally {
      _busy.remove(f.id);
      if (mounted) setState(() {});
    }
  }

  Future<void> _add() async {
    final sent = await showModalBottomSheet<bool>(
      context: context, isScrollControlled: true, builder: (_) => const _AddFriendSheet());
    if (sent != true || !mounted) return;
    notice(context, 'Pedido enviado. Se a pessoa usa o app, ela recebe um aviso.');
    _loadFriends();
  }

  Future<void> _open(Friend f) async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => ChatScreen(friend: f)));
    if (mounted) _loadFriends();
  }

  Future<void> _menu(Friend f) async {
    final action = await showModalBottomSheet<String>(context: context, builder: (ctx) => SafeArea(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Padding(padding: const EdgeInsets.all(16),
          child: Text(f.title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700))),
        ListTile(leading: Icon(f.archived ? Icons.unarchive_outlined : Icons.archive_outlined, color: kPurple),
          title: Text(f.archived ? 'Desarquivar' : 'Arquivar conversa'), onTap: () => Navigator.pop(ctx, 'archive')),
        ListTile(leading: const Icon(Icons.delete_outline, color: kRed),
          title: const Text('Excluir conversa', style: TextStyle(color: kRed)), onTap: () => Navigator.pop(ctx, 'clear')),
      ])));
    if (!mounted) return;
    if (action == 'archive') {
      _act(f, () => Social.archive(f.id, !f.archived), 'Não foi possível arquivar. Tente novamente.');
    } else if (action == 'clear' && await confirmClear(context, f) && mounted) {
      _act(f, () => Social.clear(f.id), 'Não foi possível excluir. Tente novamente.');
    }
  }

  Widget _conversation(Friend f) {
    final m = f.last;
    final mine = m != null && m.senderId != f.peerId;
    final text = m == null ? 'Toque para conversar' : _previews[m.id] ?? 'Mensagem protegida';
    return Card(margin: const EdgeInsets.symmetric(vertical: 3), child: ListTile(
      onTap: () => _open(f),
      onLongPress: () => _menu(f),
      leading: FriendAvatar(f),
      title: Text(f.title, maxLines: 1, overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
      subtitle: Row(children: [
        if (mine) Padding(padding: const EdgeInsets.only(right: 4), child: Icon(
          f.hasRead(m) ? Icons.done_all : Icons.check, size: 15, color: f.hasRead(m) ? kPurple : kMuted,
          semanticLabel: f.hasRead(m) ? 'Lida' : 'Enviada')),
        Expanded(child: Text('${mine ? 'Você: ' : ''}${text.replaceAll('\n', ' ')}',
          maxLines: 1, overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: 13, color: f.unread > 0 ? kText : kMuted))),
      ]),
      trailing: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.end, children: [
        if (m != null) Text(chatListTime(m.sentAt, DateTime.now()),
          style: TextStyle(fontSize: 11, color: f.unread > 0 ? kPurple : kMuted)),
        if (f.unread > 0) Container(
          margin: const EdgeInsets.only(top: 4), padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
          decoration: BoxDecoration(color: kPurple, borderRadius: BorderRadius.circular(10)),
          child: Text(f.unread > 99 ? '99+' : '${f.unread}',
            style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w700))),
      ]),
    ));
  }

  Widget _incoming(Friend f) {
    final busy = _busy.contains(f.id);
    return Card(margin: const EdgeInsets.symmetric(vertical: 3), child: Padding(
      padding: const EdgeInsets.all(14),
      child: Column(children: [
        Row(children: [
          FriendAvatar(f),
          const SizedBox(width: 12),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(f.title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
            Text(f.email, style: TextStyle(fontSize: 12, color: kMuted), overflow: TextOverflow.ellipsis),
          ])),
        ]),
        const SizedBox(height: 12),
        Row(children: [
          Expanded(child: OutlinedButton(
            onPressed: busy ? null : () => _act(f, () => Social.respond(f.id, false), 'Não foi possível recusar. Tente novamente.'),
            style: OutlinedButton.styleFrom(side: BorderSide(color: kBorder), foregroundColor: kText,
              padding: const EdgeInsets.symmetric(vertical: 14)),
            child: const Text('Recusar'))),
          const SizedBox(width: 8),
          Expanded(child: ElevatedButton(
            onPressed: busy ? null : () => _act(f, () => Social.respond(f.id, true), 'Não foi possível aceitar. Tente novamente.'),
            child: const Text('Aceitar'))),
        ]),
      ]),
    ));
  }

  Widget _sent(Friend f) {
    final declined = f.status == 'declined';
    return Card(margin: const EdgeInsets.symmetric(vertical: 3), child: ListTile(
      leading: Icon(declined ? Icons.person_off_outlined : Icons.schedule, color: declined ? kRed : kOrange),
      title: Text(f.title, style: const TextStyle(fontSize: 14), overflow: TextOverflow.ellipsis),
      subtitle: Text(declined ? 'Pedido recusado' : 'Pendente desde ${chatDay(f.createdAt, DateTime.now()).toLowerCase()}',
        style: TextStyle(fontSize: 12, color: declined ? kRed : kMuted)),
      trailing: TextButton(
        onPressed: _busy.contains(f.id) ? null
            : () => _act(f, () => Social.cancel(f.id), 'Não foi possível cancelar. Tente novamente.'),
        child: Text(declined ? 'Dispensar' : 'Cancelar')),
    ));
  }

  Widget _keyCard() {
    final recovering = _session.access == ChatAccess.needsKey;
    return Card(margin: const EdgeInsets.symmetric(vertical: 3), child: Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
      child: Row(children: [
        Icon(Icons.lock_outline, color: recovering ? kOrange : kPurple, size: 24),
        const SizedBox(width: 12),
        Expanded(child: Text(recovering
            ? 'As mensagens ainda não abrem neste aparelho.'
            : 'Suas mensagens só abrem neste aparelho.', style: const TextStyle(fontSize: 13))),
        TextButton(onPressed: () => showKeySheet(context), child: Text(recovering ? 'Abrir' : 'Proteger')),
      ]),
    ));
  }

  Widget _list(BuildContext context) {
    final friends = _friends;
    if (friends == null) {
      return _failed
          ? Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
              const EmptyState(icon: Icons.cloud_off_outlined, message: 'Não foi possível carregar seus amigos.'),
              TextButton(onPressed: _loadFriends, child: const Text('Tentar novamente')),
            ]))
          : Center(child: CircularProgressIndicator(color: kPurple));
    }
    final incoming = friends.where((f) => f.status == 'pending' && f.incoming).toList();
    final sent = friends.where((f) => !f.incoming && (f.status == 'pending' || f.status == 'declined')).toList();
    final chats = friends.where((f) => f.isConversation && !f.archived).toList();
    final archived = friends.where((f) => f.isConversation && f.archived).toList();
    return RefreshIndicator(onRefresh: _loadFriends, color: kPurple, child: ListView(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 88),
      children: [
        if (!_session.isOpen || (!_session.isBackedUp && chats.isNotEmpty)) _keyCard(),
        if (incoming.isNotEmpty) ...[const SectionHeader('Pedidos de amizade'), ...incoming.map(_incoming)],
        if (chats.isNotEmpty) ...[const SectionHeader('Conversas'), ...chats.map(_conversation)],
        if (friends.isEmpty || (chats.isEmpty && archived.isEmpty && incoming.isEmpty && sent.isEmpty))
          const Padding(padding: EdgeInsets.only(top: 80),
            child: EmptyState(icon: Icons.group_outlined,
              message: 'Adicione um amigo pelo email para\nconversar e compartilhar informações.')),
        if (sent.isNotEmpty) ...[const SectionHeader('Pedidos enviados'), ...sent.map(_sent)],
        if (archived.isNotEmpty) ...[
          const SizedBox(height: 8),
          TextButton.icon(
            onPressed: () => setState(() => _showArchived = !_showArchived),
            icon: Icon(_showArchived ? Icons.expand_less : Icons.archive_outlined, size: 18),
            label: Text('Arquivadas (${archived.length})')),
          if (_showArchived) ...archived.map(_conversation),
        ],
      ],
    ));
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _session,
    builder: (context, _) => Scaffold(
      appBar: AppBar(title: const Text('Amigos', style: TextStyle(fontSize: 16)), elevation: 0,
        bottom: PreferredSize(preferredSize: const Size.fromHeight(1), child: Divider(height: 1, color: kBorder))),
      body: FriendsGate(builder: _list),
      floatingActionButton: !_session.isReady ? null : FloatingActionButton(
        backgroundColor: kPurple, onPressed: _add, tooltip: 'Adicionar amigo',
        child: const Icon(Icons.person_add_alt_1)),
    ),
  );
}

Future<bool> confirmClear(BuildContext context, Friend f) async => await confirmSheet(context,
    title: 'Excluir conversa',
    body: 'As mensagens somem para você em todos os seus aparelhos. ${f.title} continua com o histórico.',
    confirmLabel: 'Excluir') == true;

class _AddFriendSheet extends StatefulWidget {
  const _AddFriendSheet();
  @override
  State<_AddFriendSheet> createState() => _AddFriendSheetState();
}

class _AddFriendSheetState extends State<_AddFriendSheet> {
  final _email = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _email.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    if (_busy || _email.text.trim().isEmpty) return;
    setState(() { _busy = true; _error = null; });
    try {
      await Social.request(_email.text);
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) setState(() {
        _busy = false;
        _error = socialError(e, 'Não foi possível enviar o pedido. Tente novamente.');
      });
    }
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.fromLTRB(24, 20, 24, 40 + MediaQuery.of(context).viewInsets.bottom),
    child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
      const Text('Adicionar amigo', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
      const SizedBox(height: 4),
      Text('Informe o email que a pessoa usa no app. Ela precisa aceitar.', style: TextStyle(fontSize: 13, color: kMuted)),
      const SizedBox(height: 16),
      TextField(controller: _email, enabled: !_busy, autofocus: true, autocorrect: false,
        keyboardType: TextInputType.emailAddress, textInputAction: TextInputAction.send,
        onSubmitted: (_) => _send(),
        decoration: const InputDecoration(labelText: 'Email do amigo', prefixIcon: Icon(Icons.mail_outline, size: 18))),
      if (_error != null) Padding(padding: const EdgeInsets.only(top: 8),
        child: Text(_error!, style: const TextStyle(color: kRed))),
      const SizedBox(height: 16),
      SizedBox(width: double.infinity, child: ElevatedButton(
        onPressed: _busy ? null : _send, child: Text(_busy ? 'Enviando…' : 'Enviar pedido'))),
    ]),
  );
}

/// Pede nome e sobrenome. Sem [first], a conta ainda não tem nome e a janela
/// só fecha depois de salvar.
Future<bool> showNameDialog(BuildContext context, {String? first, String? last}) async =>
    await showDialog<bool>(context: context, barrierDismissible: first != null,
      builder: (_) => _NameDialog(first: first, last: last)) == true;

class _NameDialog extends StatefulWidget {
  final String? first, last;
  const _NameDialog({this.first, this.last});
  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  late final _first = TextEditingController(text: widget.first);
  late final _last = TextEditingController(text: widget.last);
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _first.dispose();
    _last.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_busy) return;
    if (_first.text.trim().isEmpty || _last.text.trim().isEmpty) {
      setState(() => _error = 'Informe nome e sobrenome.');
      return;
    }
    setState(() { _busy = true; _error = null; });
    try {
      await Social.setName(_first.text, _last.text);
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) setState(() {
        _busy = false;
        _error = socialError(e, 'Não foi possível salvar. Tente novamente.');
      });
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: widget.first != null && !_busy,
    child: AlertDialog(
      title: const Text('Como você se chama?', style: TextStyle(fontSize: 18)),
      content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
        Text('É o nome que seus amigos veem no app.', style: TextStyle(fontSize: 13, color: kMuted)),
        const SizedBox(height: 16),
        TextField(controller: _first, enabled: !_busy, maxLength: 40, textCapitalization: TextCapitalization.words,
          textInputAction: TextInputAction.next,
          decoration: const InputDecoration(labelText: 'Nome', counterText: '')),
        const SizedBox(height: 12),
        TextField(controller: _last, enabled: !_busy, maxLength: 60, textCapitalization: TextCapitalization.words,
          textInputAction: TextInputAction.done, onSubmitted: (_) => _save(),
          decoration: const InputDecoration(labelText: 'Sobrenome', counterText: '')),
        if (_error != null) Padding(padding: const EdgeInsets.only(top: 8),
          child: Text(_error!, style: const TextStyle(color: kRed))),
      ])),
      actions: [
        if (widget.first != null) TextButton(
          onPressed: _busy ? null : () => Navigator.pop(context, false),
          child: Text('Cancelar', style: TextStyle(color: kMuted))),
        TextButton(onPressed: _busy ? null : _save, child: Text(_busy ? 'Salvando…' : 'Salvar')),
      ],
    ),
  );
}
