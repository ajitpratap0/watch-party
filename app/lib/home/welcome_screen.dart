import 'package:material_ui/material_ui.dart';

import '../l10n.dart';
import '../api/api_client.dart';
import '../auth/account_feedback.dart';
import '../auth/auth_service.dart';
import '../safety/terms_notice.dart';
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

enum _SignIn { google, guest }

class _WelcomeScreenState extends State<WelcomeScreen> {
  final _name = TextEditingController();
  final _nameFocus = FocusNode();
  final _feedback = GlobalKey();
  _SignIn? _busy;
  _SignIn? _failed;
  String? _error;

  void _revealError() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final feedback = _feedback.currentContext;
      if (feedback != null) Scrollable.ensureVisible(feedback, alignment: 1);
    });
  }

  Future<void> _continueAsGuest() async {
    if (_busy != null) return;
    final name = _name.text.trim();
    if (name.isEmpty || name.length > 40) {
      setState(() {
        _failed = _SignIn.guest;
        _error = name.isEmpty
            ? appText.welcomeEnterANameFirst
            : appText.welcomeUseANameWith40;
      });
      _nameFocus.requestFocus();
      _revealError();
      return;
    }
    final auth = widget.auth;
    final api = widget.api;
    await _run(_SignIn.guest, () async {
      await auth.signInAsGuest(name);
      // Home has usually replaced this page by now and can't show an error.
      await keepTrying(
        () => api.setName(name),
        wanted: () => !mounted && auth.user?.displayName == name,
      );
    });
  }

  @override
  void dispose() {
    _nameFocus.dispose();
    _name.dispose();
    super.dispose();
  }

  Future<void> _run(_SignIn method, Future<void> Function() signIn) async {
    if (_busy != null) return;
    setState(() {
      _busy = method;
      _failed = null;
      _error = null;
    });
    try {
      await signIn();
    } catch (e) {
      if (!mounted) return;
      _error = accountFeedback(e);
      if (_error != null) {
        _failed = method;
        _revealError();
      }
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  Widget _feedbackText(Color color) => Semantics(
    key: _feedback,
    liveRegion: true,
    child: HelperText(_error!, color: color),
  );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = theme.colorScheme;
    final large = MediaQuery.textScalerOf(context).scale(14) > 18;
    final muted = theme.textTheme.bodyMedium?.copyWith(
      color: s.onSurfaceVariant,
    );
    const margin = EdgeInsets.symmetric(horizontal: SyncRoom.pageMargin);
    final form = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        CinemaTitle(
          large
              ? context.text.commonWatchTogether
              : context.text.welcomeAMovieNightWhereverYou,
          welcome: true,
        ),
        const SizedBox(height: 10),
        Text(
          large
              ? context.text.welcomeGuestsCanJoinWithA
              : context.text.welcomeWatchYoutubeHereOrCount,
          style: muted,
        ),
        const SizedBox(height: 14),
        TermsNotice(
          style: theme.textTheme.bodySmall?.copyWith(color: s.onSurfaceVariant),
        ),
        const SizedBox(height: 6),
        if (AuthService.googleAvailable)
          PrimaryPill(
            icon: Icons.account_circle_outlined,
            label: context.text.welcomeContinueWithGoogle,
            busy: _busy == _SignIn.google,
            onPressed: _busy != null
                ? null
                : () => _run(_SignIn.google, widget.auth.signInWithGoogle),
          )
        else
          Text(context.text.welcomeContinueAsAGuestIn, style: muted),
        if (_failed == _SignIn.google) _feedbackText(s.error),
        const SizedBox(height: 16),
        LayoutBuilder(
          builder: (context, line) => Row(
            children: [
              // The rules keep a stub each, so large text wraps between them.
              const Expanded(child: Divider()),
              ConstrainedBox(
                constraints: BoxConstraints(maxWidth: line.maxWidth - 32),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Text(
                    context.text.welcomeOrJoinAsAGuest,
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: s.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
              const Expanded(child: Divider()),
            ],
          ),
        ),
        const SizedBox(height: 16),
        TextField(
          controller: _name,
          focusNode: _nameFocus,
          enabled: _busy == null,
          textCapitalization: TextCapitalization.words,
          textInputAction: TextInputAction.done,
          onSubmitted: (_) => _continueAsGuest(),
          onChanged: (_) {
            if (_failed == _SignIn.guest) {
              setState(() {
                _error = null;
                _failed = null;
              });
            }
          },
          decoration: InputDecoration(
            labelText: context.text.welcomeGuestName,
            prefixIcon: Icon(Icons.person_rounded, size: 20),
          ),
        ),
        if (_failed == _SignIn.guest) _feedbackText(s.error),
        const SizedBox(height: 12),
        OutlinedButton.icon(
          icon: _busy == _SignIn.guest
              ? SizedBox.square(
                  dimension: 18,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    semanticsLabel: context.text.welcomeStartingGuestSession,
                  ),
                )
              : const Icon(Icons.arrow_forward_rounded),
          label: Text(
            context.text.welcomeContinueAsGuest,
            textAlign: TextAlign.center,
          ),
          style: OutlinedButton.styleFrom(
            minimumSize: const Size(0, 52),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
          ),
          onPressed: _busy == null ? _continueAsGuest : null,
        ),
        const SizedBox(height: 16),
        Text(
          context.text.welcomeGuestsCanHostAndJoin,
          textAlign: TextAlign.center,
          style: theme.textTheme.bodySmall?.copyWith(color: s.onSurfaceVariant),
        ),
        const SizedBox(height: SyncRoom.gutterXl),
      ],
    );
    return Scaffold(
      body: AmbientBackdrop(
        child: SafeArea(
          child: LayoutBuilder(
            builder: (context, box) {
              final split =
                  box.maxWidth > box.maxHeight &&
                  Layout.twoPane(box.maxWidth, context);
              final tablet = box.maxWidth >= 600;
              return SingleChildScrollView(
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    minHeight: tablet ? box.maxHeight : 0,
                  ),
                  child: Center(
                    child: ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: split ? 1040 : 520),
                      child: split
                          ? Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 24,
                                vertical: 16,
                              ),
                              child: Row(
                                children: [
                                  const Expanded(
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      crossAxisAlignment:
                                          CrossAxisAlignment.stretch,
                                      children: [
                                        CinemaMark(),
                                        SizedBox(height: 16),
                                        CinemaBanner(framed: true),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: 40),
                                  Expanded(child: form),
                                ],
                              ),
                            )
                          : Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                SizedBox(height: large ? 10 : 12),
                                const Padding(
                                  padding: margin,
                                  child: CinemaMark(),
                                ),
                                SizedBox(height: tablet ? 16 : 4),
                                Padding(
                                  padding: tablet ? margin : EdgeInsets.zero,
                                  child: CinemaBanner(framed: tablet),
                                ),
                                if (tablet) const SizedBox(height: 20),
                                Padding(padding: margin, child: form),
                              ],
                            ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}
