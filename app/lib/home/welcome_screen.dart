import 'package:material_ui/material_ui.dart';

import '../api/api_client.dart';
import '../auth/account_feedback.dart';
import '../auth/auth_service.dart';
import '../theme/syncroom.dart';
import '../ui/glass.dart';
import 'cinema_banner.dart';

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
  final _feedback = GlobalKey();
  bool _busy = false;
  String? _error;

  void _revealError() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final feedback = _feedback.currentContext;
      if (feedback != null) Scrollable.ensureVisible(feedback, alignment: 1);
    });
  }

  Future<void> _continueAsGuest() async {
    final name = _name.text.trim();
    if (name.isEmpty || name.length > 40) {
      setState(() {
        _error = name.isEmpty
            ? 'Enter a name first'
            : 'Use a name with 40 characters or fewer';
      });
      _revealError();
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
      if (_error != null) _revealError();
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
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(SyncRoom.pageMargin),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 520),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const SizedBox(height: SyncRoom.gutterSm),
                    Row(
                      children: [
                        Container(
                          width: 44,
                          height: 44,
                          decoration: BoxDecoration(
                            color: s.primary,
                            borderRadius: BorderRadius.circular(
                              SyncRoom.radiusXl,
                            ),
                          ),
                          child: Icon(Icons.smart_display, color: s.onPrimary),
                        ),
                        const SizedBox(width: SyncRoom.gutterMd),
                        Flexible(
                          child: Text(
                            'SyncRoom',
                            style: theme.textTheme.headlineMedium,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: SyncRoom.section),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(SyncRoom.radius2xl),
                      child: const CinemaBanner(maxHeight: 208),
                    ),
                    const SizedBox(height: SyncRoom.gutterXl),
                    Text(
                      'Your crew, in sync',
                      style: theme.textTheme.displayMedium,
                    ),
                    const SizedBox(height: SyncRoom.gutterSm),
                    Text(
                      'Share a room code to watch together on your own phones. Join voice chat whenever you’re ready.',
                      style: theme.textTheme.bodyLarge?.copyWith(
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
                    if (_error != null)
                      Semantics(
                        key: _feedback,
                        liveRegion: true,
                        child: HelperText(_error!, color: s.error),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
