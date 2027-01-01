import 'dart:async';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../services/chat_crypto.dart';
import '../services/page_color.dart';
import '../services/social.dart';
import '../theme.dart';
import '../widgets/widgets.dart';

/// Cobre o app inteiro, inclusive telas e janelas abertas, até a pessoa usar o
/// Face ID, a digital ou a senha de acesso.
class LockGate extends StatefulWidget {
  final Widget child;
  const LockGate({super.key, required this.child});
  @override
  State<LockGate> createState() => _LockGateState();
}

class _LockGateState extends State<LockGate> {
  final _session = ChatSession.instance;
  StreamSubscription<AuthState>? _auth;

  @override
  void initState() {
    super.initState();
    _session.addListener(_refresh);
    _auth = Supabase.instance.client.auth.onAuthStateChange.listen((_) => _refresh());
  }

  @override
  void dispose() {
    _session.removeListener(_refresh);
    _auth?.cancel();
    super.dispose();
  }

  void _refresh() { if (mounted) setState(() {}); }

  @override
  Widget build(BuildContext context) {
    final uid = Supabase.instance.client.auth.currentSession?.user.id;
    final locked = uid != null && _session.isLocked(uid);
    return Stack(fit: StackFit.expand, children: [
      ExcludeFocus(excluding: locked, child: ExcludeSemantics(excluding: locked, child: widget.child)),
      if (locked) HeroControllerScope.none(child: Navigator(
        onGenerateRoute: (_) => PageRouteBuilder(pageBuilder: (_, __, ___) => const LockScreen()))),
    ]);
  }
}

class LockScreen extends StatefulWidget {
  const LockScreen({super.key});
  @override
  State<LockScreen> createState() => _LockScreenState();
}

class _LockScreenState extends State<LockScreen> {
  final _session = ChatSession.instance;
  final _pass = TextEditingController();
  bool _busy = false, _usePassword = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      hideSplash();
      // Tenta sozinho; se o sistema exigir um toque, resta o botão.
      _session.unlockWithBiometric().catchError((_) {});
    });
  }

  @override
  void dispose() {
    _pass.dispose();
    super.dispose();
  }

  Future<void> _biometric() async {
    setState(() => _error = null);
    try {
      await _session.unlockWithBiometric();
    } catch (e) {
      if (mounted) setState(() => _error = socialError(e, 'Não foi possível desbloquear. Use a senha.'));
    }
  }

  Future<void> _password() async {
    if (_busy || _pass.text.isEmpty) return;
    setState(() { _busy = true; _error = null; });
    try {
      await _session.confirmPassword(_pass.text);
    } on WrongSecret {
      _error = 'Senha incorreta.';
    } catch (_) {
      _error = 'Não foi possível conferir a senha. Verifique a internet e tente novamente.';
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _signOut() async {
    final ok = await confirmSheet(context, title: 'Sair da conta?',
      body: 'Depois você entra com email e senha. Se esqueceu a senha, dá para redefinir na tela de entrada.',
      confirmLabel: 'Sair');
    if (ok != true) return;
    try {
      await Supabase.instance.client.auth.signOut();
      await _session.forget();
    } catch (_) {
      if (mounted) setState(() => _error = 'Não foi possível sair. Tente novamente.');
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: kBg,
    body: SafeArea(child: Center(child: SingleChildScrollView(
      padding: const EdgeInsets.all(28),
      child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 380), child: Column(children: [
        Container(width: 84, height: 84,
          decoration: BoxDecoration(color: kPurple.withOpacity(0.15), borderRadius: BorderRadius.circular(24),
            border: Border.all(color: kPurple.withOpacity(0.5), width: 1.5)),
          child: Icon(Icons.account_balance_wallet_outlined, color: kPurple, size: 40)),
        const SizedBox(height: 20),
        Text('Finanças Pessoais', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700, color: kText)),
        const SizedBox(height: 6),
        Text(Supabase.instance.client.auth.currentUser?.email ?? '', style: TextStyle(fontSize: 13, color: kMuted)),
        const SizedBox(height: 32),
        if (_usePassword) ...[
          TextField(controller: _pass, obscureText: true, autofocus: true, enabled: !_busy,
            autocorrect: false, enableSuggestions: false, autofillHints: const [AutofillHints.password],
            textInputAction: TextInputAction.done, onSubmitted: (_) => _password(),
            decoration: const InputDecoration(labelText: 'Senha de acesso')),
          const SizedBox(height: 14),
          SizedBox(width: double.infinity, child: ElevatedButton(
            onPressed: _busy ? null : _password, child: Text(_busy ? 'Aguarde…' : 'Entrar'))),
          TextButton(onPressed: _busy ? null : () => setState(() { _usePassword = false; _error = null; }),
            child: const Text('Usar Face ID ou biometria')),
        ] else ...[
          SizedBox(width: double.infinity, child: ElevatedButton.icon(
            onPressed: _biometric, icon: const Icon(Icons.fingerprint), label: const Text('Desbloquear'))),
          TextButton(onPressed: () => setState(() { _usePassword = true; _error = null; }),
            child: const Text('Usar a senha de acesso')),
        ],
        if (_error != null) Padding(padding: const EdgeInsets.only(top: 8),
          child: Text(_error!, textAlign: TextAlign.center, style: const TextStyle(color: kRed))),
        const SizedBox(height: 20),
        TextButton(onPressed: _busy ? null : _signOut,
          child: Text('Sair da conta', style: TextStyle(color: kMuted, fontSize: 13))),
      ])),
    ))),
  );
}
