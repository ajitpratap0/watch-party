import 'package:material_ui/material_ui.dart';

import '../api/api_client.dart';
import '../auth/account_feedback.dart';
import '../auth/auth_service.dart';
import '../theme/syncroom.dart';
import '../ui/glass.dart';

/// Signed-out entry: Google sign-in, or a guest name.
class WelcomeScreen extends StatefulWidget {
  const WelcomeScreen({super.key, required this.auth, required this.api});
  final AuthService auth;
  final ApiClient api;

  @override
  State<WelcomeScreen> createState() => _WelcomeScreenState();
}

class _WelcomeScreenState extends State<WelcomeScreen> {
  final _name = TextEditingController();
  bool _busy = false;
  String? _error;

  Future<void> _continueAsGuest() async {
    final name = _name.text.trim();
    if (name.isEmpty || name.length > 40) {
      setState(() {
        _error = name.isEmpty
            ? 'Enter a name first'
            : 'Use a name with 40 characters or fewer';
      });
      return;
    }
    await _run(() async {
      await widget.auth.signInAsGuest(name);
      await widget.api.setName(name);
    });
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() f) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await f();
    } catch (e) {
      _error = accountFeedback(e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = theme.colorScheme;
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: AmbientBackdrop(
        child: SafeArea(
          child: ListView(
            padding: const EdgeInsets.all(SyncRoom.pageMargin),
            children: [
              const SizedBox(height: SyncRoom.section),
              Row(
                children: [
                  Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      color: s.primary,
                      borderRadius: BorderRadius.circular(SyncRoom.radiusXl),
                    ),
                    child: Icon(Icons.smart_display, color: s.onPrimary),
                  ),
                  const SizedBox(width: SyncRoom.gutterMd),
                  Text('SyncRoom', style: theme.textTheme.headlineMedium),
                ],
              ),
              const SizedBox(height: SyncRoom.section),
              GlassCard(
                padding: const EdgeInsets.all(SyncRoom.gutterXl),
                radius: SyncRoom.radius3xl,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Align(
                      alignment: Alignment.centerLeft,
                      child: StatusPill('WATCH TOGETHER', tone: PillTone.mint),
                    ),
                    const SizedBox(height: SyncRoom.gutterMd),
                    Text(
                      'Your crew, in sync',
                      style: theme.textTheme.displayMedium,
                    ),
                    const SizedBox(height: SyncRoom.gutterSm),
                    Text(
                      'Start a room, share the code, and everyone plays '
                      'together on their own phone.',
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: s.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: SyncRoom.gutterXl),
                    PrimaryPill(
                      icon: Icons.login,
                      label: 'Continue with Google',
                      busy: _busy,
                      onPressed: () => _run(widget.auth.signInWithGoogle),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: SyncRoom.section),
              const SectionHeader('Or jump in as a guest'),
              GlassField(
                controller: _name,
                hint: 'Your name',
                icon: Icons.person_outline,
                textCapitalization: TextCapitalization.words,
              ),
              const SizedBox(height: SyncRoom.gutterMd),
              GlassPillButton(
                label: 'Continue as guest',
                onPressed: _busy ? null : _continueAsGuest,
              ),
              if (_error != null) HelperText(_error!, color: s.error),
            ],
          ),
        ),
      ),
    );
  }
}
