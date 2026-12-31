import 'dart:async';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'theme.dart';
import 'services/db.dart';
import 'services/app_link.dart';
import 'services/page_color.dart';
import 'services/push_service.dart';
import 'services/social.dart';
import 'screens/login_screen.dart';
import 'screens/set_password_screen.dart';
import 'screens/pending_screen.dart';
import 'screens/dashboard_screen.dart';
import 'screens/other_screens.dart';
import 'screens/extra_screens.dart';
import 'screens/friends_screen.dart';
import 'screens/fixed_screen.dart';
import 'screens/investments_screen.dart';
import 'screens/receivables_screen.dart';
import 'screens/credit_cards_screen.dart';

const supabaseUrl = 'https://cogmxnspkpqycygqlvwu.supabase.co';
const supabaseKey = 'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6ImNvZ214bnNwa3BxeWN5Z3Fsdnd1Iiwicm9sZSI6ImFub24iLCJpYXQiOjE3NzY5NzkzMjQsImV4cCI6MjA5MjU1NTMyNH0.fNSglyjQMvoCrPJCQZHIIuBguwsJwPE3DL3wO676aD8';

const _kThemePrefKey = 'app_theme_id';

/// Notifier do tema atual (id string, ex: 'dark_purple', 'light')
final themeNotifier = ValueNotifier<String>('dark_purple');

/// Salva o tema e atualiza o notifier
Future<void> setTheme(String id) async {
  themeNotifier.value = id;
  final prefs = await SharedPreferences.getInstance();
  await prefs.setString(_kThemePrefKey, id);
}

enum PasswordSetup { invite, recovery }
final passwordSetup = ValueNotifier<PasswordSetup?>(null);

Future<void> finishPasswordSetup() async {
  passwordSetup.value = null;
  if (kIsWeb) {
    await SystemNavigator.routeInformationUpdated(uri: Uri(path: '/'), replace: true);
  }
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  try {
    final uri = Uri.base;
    final fragment = Uri.splitQueryString(uri.fragment);
    final type = fragment['type'] ?? uri.queryParameters['type'];
    final hasAuthToken = fragment['access_token']?.isNotEmpty == true ||
        uri.queryParameters['code']?.isNotEmpty == true ||
        uri.queryParameters['token_hash']?.isNotEmpty == true ||
        uri.queryParameters['token']?.isNotEmpty == true;
    if (hasAuthToken && type == 'invite') {
      passwordSetup.value = PasswordSetup.invite;
    } else if (hasAuthToken && type == 'recovery') {
      passwordSetup.value = PasswordSetup.recovery;
    }
  } on FormatException {
    // Se a URL não contém dados válidos, o login normal continua disponível.
  }

  await Supabase.initialize(url: supabaseUrl, anonKey: supabaseKey);

  // Carregar tema salvo e aplicar cores globais imediatamente
  final prefs = await SharedPreferences.getInstance();
  final savedTheme = prefs.getString(_kThemePrefKey);
  if (savedTheme != null) themeNotifier.value = savedTheme;
  applyThemeColors(themeById(themeNotifier.value));

  runApp(const FinancasApp());
}

class FinancasApp extends StatelessWidget {
  const FinancasApp({super.key});
  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<String>(
      valueListenable: themeNotifier,
      builder: (_, themeId, __) {
        final cfg = themeById(themeId);
        applyThemeColors(cfg);   // atualiza kBg, kPurple, etc. antes do rebuild
        setPageColors(bg: cfg.bg.value, accent: cfg.accent.value, text: cfg.text.value);
        return MaterialApp(
        title: 'Finanças Pessoais',
        color: cfg.bg,
        theme: buildTheme(cfg),
        builder: (_, child) => AnnotatedRegion<SystemUiOverlayStyle>(
          value: overlayStyle(cfg), child: child!),
        debugShowCheckedModeBanner: false,
        home: const _AuthGate(),
      );
      },
    );
  }
}

class _AuthGate extends StatefulWidget {
  const _AuthGate();
  @override
  State<_AuthGate> createState() => _AuthGateState();
}

class _AuthGateState extends State<_AuthGate> with WidgetsBindingObserver {
  bool? _isApproved;
  bool _approvalFailed = false;
  String? _approvalUser;
  String? _checkingUser;
  StreamSubscription<AuthState>? _authChanges;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _authChanges = Supabase.instance.client.auth.onAuthStateChange.listen((state) {
      if (state.event == AuthChangeEvent.passwordRecovery) {
        passwordSetup.value = PasswordSetup.recovery;
      } else if (state.event == AuthChangeEvent.signedOut) {
        passwordSetup.value = null;
        if (mounted) {
          setState(() {
            _approvalUser = null;
            _checkingUser = null;
            _isApproved = null;
            _approvalFailed = false;
          });
        }
      }
    });
  }

  @override
  void dispose() {
    _authChanges?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      final uid = Supabase.instance.client.auth.currentUser?.id;
      if (uid != null && passwordSetup.value == null) _checkApproval(uid);
    }
  }

  Future<void> _checkApproval(String uid) async {
    if (_checkingUser == uid) return;
    _checkingUser = uid;
    final client = Supabase.instance.client;
    try {
      final data = await client.from('user_profiles').select('status').eq('id', uid).maybeSingle();
      final approved = data?['status'] == 'approved';
      if (approved && client.auth.currentUser?.id == uid) {
        // A provisão falha separadamente: não invalida uma conta aprovada.
        try {
          await DB.seedDefaultCategories();
        } catch (_) {}
      }
      if (mounted && client.auth.currentUser?.id == uid) {
        setState(() {
          _approvalUser = uid;
          _isApproved = approved;
          _approvalFailed = data == null;
        });
      }
    } catch (_) {
      if (mounted && client.auth.currentUser?.id == uid) {
        setState(() {
          _approvalUser = uid;
          _isApproved = null;
          _approvalFailed = true;
        });
      }
    } finally {
      if (_checkingUser == uid) _checkingUser = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<PasswordSetup?>(
      valueListenable: passwordSetup,
      builder: (context, setup, _) {
        return StreamBuilder<AuthState>(
          stream: Supabase.instance.client.auth.onAuthStateChange,
          builder: (context, snapshot) {
            final session = Supabase.instance.client.auth.currentSession;
            if (session == null) return const _Ready(child: LoginScreen());
            final uid = session.user.id;
            if (setup != null) {
              return _Ready(child: SetPasswordScreen(recovery: setup == PasswordSetup.recovery));
            }
            if (_approvalUser == uid && _approvalFailed) {
              return _Ready(child: Scaffold(body: Center(child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  const Text('Não foi possível verificar a aprovação da conta.',
                    textAlign: TextAlign.center),
                  const SizedBox(height: 12),
                  ElevatedButton(onPressed: () {
                    setState(() => _approvalFailed = false);
                    _checkApproval(uid);
                  }, child: const Text('Tentar novamente')),
                  TextButton(onPressed: () => Supabase.instance.client.auth.signOut(),
                    child: const Text('Sair da conta')),
                ]),
              ))));
            }
            if (_approvalUser != uid || _isApproved == null) {
              _checkApproval(uid);
              return Scaffold(
                body: Center(child: CircularProgressIndicator(color: kPurple)));
            }
            if (!_isApproved!) return const _Ready(child: PendingApprovalScreen());
            return const _MainShell();
          },
        );
      },
    );
  }
}

/// Encerra a abertura quando a primeira tela de verdade aparece. A tela
/// principal faz isso por conta própria, já com os dados carregados.
class _Ready extends StatefulWidget {
  final Widget child;
  const _Ready({required this.child});
  @override
  State<_Ready> createState() => _ReadyState();
}

class _ReadyState extends State<_Ready> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => hideSplash());
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class _MainShell extends StatefulWidget {
  const _MainShell();
  @override
  State<_MainShell> createState() => _MainShellState();
}

class _MainShellState extends State<_MainShell> with WidgetsBindingObserver {
  static const _friendsTab = 9;
  static const _relockAfter = Duration(minutes: 2);
  int _idx = 0;
  Timer? _badgeTimer;
  DateTime? _hiddenAt;

  @override
  void initState() {
    super.initState();
    // Rede lenta: a abertura não espera os dados para sempre.
    Timer(const Duration(seconds: 4), hideSplash);
    unawaited(_enableAlerts());
    WidgetsBinding.instance.addObserver(this);
    onOpenTab(_openPendingTab);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _openPendingTab();
      _askName();
    });
    ChatSession.instance.load();
    Social.refreshBadge();
    _badgeTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (_hiddenAt == null) Social.refreshBadge();
    });
  }

  @override
  void dispose() {
    onOpenTab(null);
    _badgeTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.hidden || state == AppLifecycleState.paused) {
      _hiddenAt ??= DateTime.now();
    } else if (state == AppLifecycleState.resumed) {
      final away = _hiddenAt;
      _hiddenAt = null;
      if (away != null && DateTime.now().difference(away) > _relockAfter) ChatSession.instance.lock();
      Social.refreshBadge();
    }
  }

  /// Aba pedida pelo toque em uma notificação.
  void _openPendingTab() {
    if (!mounted || takePendingTab() != 'amigos') return;
    if (_idx != _friendsTab) Navigator.of(context).popUntil((route) => route.isFirst);
    _onTabChange(_friendsTab);
  }

  /// Contas sem nome precisam informá-lo: é como os amigos as identificam.
  Future<void> _askName() async {
    try {
      final name = await Social.myName();
      if (name.first == null && mounted && await showNameDialog(context)) _profKey.currentState?.refresh();
    } catch (_) {} // sem rede: pergunta na próxima abertura
  }

  /// Avisos de vencimento ficam ligados para quem permite no sistema.
  Future<void> _enableAlerts() async {
    for (var attempt = 0; attempt < 2; attempt++) {
      final sub = await PushService.autoSubscribe();
      if (sub == null || !mounted) return;
      try {
        await DB.savePushSubscription(
          endpoint: sub['endpoint']!, p256dh: sub['p256dh']!, auth: sub['auth']!);
        return;
      } catch (_) {
        // Pode ser uma inscrição antiga de outra conta: gera uma nova e repete.
        if (attempt == 0) await PushService.unsubscribe();
      }
    }
  }

  final _dashKey    = GlobalKey<DashboardScreenState>();
  final _txKey      = GlobalKey<TransactionsScreenState>();
  final _instKey    = GlobalKey<InstallmentsScreenState>();
  final _fixedKey   = GlobalKey<FixedScreenState>();
  final _recKey     = GlobalKey<ReceivablesScreenState>();
  final _cardsKey   = GlobalKey<CreditCardsScreenState>();
  final _repKey     = GlobalKey<ReportsScreenState>();
  final _catKey     = GlobalKey<CategoriesScreenState>();
  final _investKey  = GlobalKey<InvestmentsScreenState>();
  final _friendsKey = GlobalKey<FriendsScreenState>();
  final _profKey    = GlobalKey<ProfileScreenState>();

  void _onTabChange(int i) {
    // O pedido do Face ID ou da digital precisa partir do próprio toque na aba.
    if (i == _friendsTab && ChatSession.instance.access == ChatAccess.biometric) {
      ChatSession.instance.unlockWithBiometric().catchError((_) {}); // resta o botão da tela
    }
    setState(() => _idx = i);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      switch (i) {
        case 0: _dashKey.currentState?.load(); break;
        case 1: _txKey.currentState?.load(); break;
        case 2: _instKey.currentState?.load(); break;
        case 3: _fixedKey.currentState?.load(); break;
        case 4: _recKey.currentState?.load(); break;
        case 5: _cardsKey.currentState?.load(); break;
        case 6: _repKey.currentState?.load(); break;
        case 7: _catKey.currentState?.load(); break;
        case 8: _investKey.currentState?.load(); break;
        case _friendsTab: _friendsKey.currentState?.load(); break;
        case 10: _profKey.currentState?.refresh(); break;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final screens = <Widget>[
      DashboardScreen(key: _dashKey),
      TransactionsScreen(key: _txKey),
      InstallmentsScreen(key: _instKey),
      FixedScreen(key: _fixedKey),
      ReceivablesScreen(key: _recKey),
      CreditCardsScreen(key: _cardsKey),
      ReportsScreen(key: _repKey),
      CategoriesScreen(key: _catKey),
      InvestmentsScreen(key: _investKey),
      FriendsScreen(key: _friendsKey),
      ProfileScreen(key: _profKey),
    ];

    return Scaffold(
      body: SafeArea(child: IndexedStack(index: _idx, children: screens)),
      bottomNavigationBar: _TabBar(selected: _idx, onTap: _onTabChange),
    );
  }
}

const _tabs = <(IconData, IconData, String)>[
  (Icons.home_outlined, Icons.home_rounded, 'Início'),
  (Icons.receipt_long_outlined, Icons.receipt_long, 'Lançamentos'),
  (Icons.view_week_outlined, Icons.view_week, 'Parcelas'),
  (Icons.push_pin_outlined, Icons.push_pin, 'Fixos'),
  (Icons.swap_horiz_outlined, Icons.swap_horiz, 'A receber e a pagar'),
  (Icons.credit_card_outlined, Icons.credit_card, 'Cartões'),
  (Icons.bar_chart_outlined, Icons.bar_chart, 'Relatórios'),
  (Icons.label_outline, Icons.label, 'Categorias'),
  (Icons.savings_outlined, Icons.savings, 'Investimentos'),
  (Icons.group_outlined, Icons.group, 'Amigos'),
  (Icons.person_outline, Icons.person, 'Perfil'),
];

/// Barra flutuante com as telas escolhidas; as demais ficam no Menu.
class _TabBar extends StatelessWidget {
  static const _main = [0, 2, 3];
  static const _others = [1, 5, 4, _MainShellState._friendsTab, 6, 8, 7, 10];

  final int selected;
  final ValueChanged<int> onTap;
  const _TabBar({required this.selected, required this.onTap});

  void _openMenu(BuildContext context) {
    showModalBottomSheet<void>(context: context, isScrollControlled: true,
      builder: (ctx) => SafeArea(child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 20),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Container(width: 40, height: 4,
            decoration: BoxDecoration(color: kMuted.withOpacity(0.4), borderRadius: BorderRadius.circular(2))),
          const SizedBox(height: 14),
          for (final i in _others) _menuItem(ctx, i),
        ]),
      )));
  }

  Widget _menuItem(BuildContext context, int i) {
    final on = i == selected;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: ListTile(
        onTap: () {
          Navigator.pop(context);
          onTap(i); // no próprio toque: o Face ID de Amigos depende disso
        },
        selected: on, selectedTileColor: kPurple.withOpacity(0.12),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        contentPadding: const EdgeInsets.symmetric(horizontal: 12),
        leading: Container(width: 40, height: 40,
          decoration: BoxDecoration(color: kPurple.withOpacity(0.14), borderRadius: BorderRadius.circular(12)),
          child: Icon(on ? _tabs[i].$2 : _tabs[i].$1, color: kPurple, size: 21)),
        title: Text(_tabs[i].$3, style: TextStyle(fontSize: 15, color: kText,
          fontWeight: on ? FontWeight.w700 : FontWeight.w500)),
        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
          if (i == _MainShellState._friendsTab) ValueListenableBuilder<int>(
            valueListenable: socialBadge,
            builder: (_, n, __) => n > 0 ? Badge(label: Text(n > 99 ? '99+' : '$n')) : const SizedBox.shrink()),
          const SizedBox(width: 6),
          Icon(Icons.chevron_right, color: kMuted, size: 20),
        ]),
      ),
    );
  }

  Widget _item({required IconData icon, required String label, required bool on,
      required VoidCallback onTap, bool badge = false}) {
    final color = on ? kPurple : kTextDim;
    final image = Icon(icon, size: 24, color: color);
    return Expanded(child: Semantics(button: true, selected: on, label: label, child: InkWell(
      onTap: onTap, borderRadius: BorderRadius.circular(20),
      child: ExcludeSemantics(child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
        AnimatedContainer(
          duration: const Duration(milliseconds: 200), curve: Curves.easeOut,
          width: 48, height: 30, alignment: Alignment.center,
          decoration: BoxDecoration(borderRadius: BorderRadius.circular(15),
            color: kPurple.withOpacity(on ? 0.16 : 0)),
          child: !badge ? image : ValueListenableBuilder<int>(
            valueListenable: socialBadge,
            builder: (_, n, __) => Badge(isLabelVisible: n > 0, label: Text(n > 99 ? '99+' : '$n'), child: image)),
        ),
        const SizedBox(height: 3),
        Padding(padding: const EdgeInsets.symmetric(horizontal: 3), child: FittedBox(fit: BoxFit.scaleDown,
          child: Text(label, maxLines: 1, style: TextStyle(fontSize: 11, color: color,
            fontWeight: on ? FontWeight.w700 : FontWeight.w500)))),
      ])),
    )));
  }

  @override
  Widget build(BuildContext context) => SafeArea(
    top: false,
    minimum: const EdgeInsets.only(bottom: 10),
    child: Container(
      height: 66,
      margin: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(24),
        boxShadow: [BoxShadow(color: Colors.black.withOpacity(0.18), blurRadius: 18, offset: const Offset(0, 6))]),
      child: Material(
        color: kSurface, clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24), side: BorderSide(color: kBorder)),
        child: Padding(padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4), child: Row(children: [
          for (final i in _main)
            _item(icon: i == selected ? _tabs[i].$2 : _tabs[i].$1, label: _tabs[i].$3, on: i == selected,
              onTap: () => onTap(i)),
          _item(icon: Icons.grid_view_rounded, label: 'Menu', on: _others.contains(selected),
            onTap: () => _openMenu(context), badge: true), // avisos de Amigos
        ])),
      ),
    ),
  );
}
