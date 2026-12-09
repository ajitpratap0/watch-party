import 'package:firebase_auth/firebase_auth.dart';
import 'package:material_ui/material_ui.dart';

import '../api/api_client.dart';
import '../auth/auth_service.dart';
import '../party/party_screen.dart';
import '../profile/profile_screen.dart';
import '../theme/syncroom.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, required this.auth, required this.api});
  final AuthService auth;
  final ApiClient api;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final _name = TextEditingController();
  final _code = TextEditingController();
  bool _busy = false;
  String? _error;

  Future<void> _run(Future<void> Function() f) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await f();
    } on FirebaseAuthException catch (e) {
      _error = e.message ?? e.code;
    } catch (e) {
      _error = '$e';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _open(PartyInfo p) => Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => PartyScreen(api: widget.api, code: p.id, title: p.title),
    ),
  );

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<User?>(
      stream: widget.auth.changes,
      initialData: widget.auth.user,
      builder: (context, snap) {
        final user = snap.data;
        final scheme = Theme.of(context).colorScheme;
        return Scaffold(
          appBar: AppBar(
            title: Row(
              children: [
                Icon(Icons.smart_display, color: scheme.primary),
                const SizedBox(width: SyncRoom.gutterSm),
                const Text('Watch Party'),
              ],
            ),
            actions: [
              if (user != null)
                IconButton(
                  tooltip: 'Profile & settings',
                  icon: const Icon(Icons.account_circle),
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) =>
                          ProfileScreen(auth: widget.auth, api: widget.api),
                    ),
                  ),
                ),
            ],
          ),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(
              SyncRoom.pageMargin,
              SyncRoom.gutterSm,
              SyncRoom.pageMargin,
              SyncRoom.section,
            ),
            children: [
              if (_busy) const LinearProgressIndicator(),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: SyncRoom.gutterMd),
                  child: Text(_error!, style: TextStyle(color: scheme.error)),
                ),
              if (user == null) ..._signedOut() else ..._signedIn(user),
            ],
          ),
        );
      },
    );
  }

  List<Widget> _signedOut() => [
    _StageCard(
      eyebrow: 'Watch together',
      title: 'Your crew, in sync',
      subtitle: 'Start a room, share the code, and everyone plays together.',
      children: [
        FilledButton.icon(
          icon: const Icon(Icons.login),
          label: const Text('Continue with Google'),
          onPressed: _busy ? null : () => _run(widget.auth.signInWithGoogle),
        ),
      ],
    ),
    const SizedBox(height: SyncRoom.section),
    const _SectionTitle('Or jump in as a guest'),
    TextField(
      controller: _name,
      textCapitalization: TextCapitalization.words,
      decoration: const InputDecoration(
        hintText: 'Your name',
        prefixIcon: Icon(Icons.person_outline),
      ),
    ),
    const SizedBox(height: SyncRoom.gutterMd),
    OutlinedButton(
      onPressed: _busy
          ? null
          : () => _run(() async {
              final n = _name.text.trim();
              if (n.isEmpty) throw 'Enter a name first';
              await widget.auth.signInAsGuest(n);
              await widget.api.setName(n);
            }),
      child: const Text('Continue as guest'),
    ),
  ];

  List<Widget> _signedIn(User user) => [
    _StageCard(
      eyebrow: 'Hi ${user.displayName ?? 'there'}',
      title: 'Start a watch party',
      subtitle: 'You hold the remote. Paste a YouTube link once you are in.',
      children: [
        FilledButton.icon(
          icon: const Icon(Icons.add_circle),
          label: const Text('Start party'),
          onPressed: _busy
              ? null
              : () => _run(() async => _open(await widget.api.createParty())),
        ),
      ],
    ),
    const SizedBox(height: SyncRoom.section),
    const _SectionTitle('Join room'),
    TextField(
      controller: _code,
      textCapitalization: TextCapitalization.characters,
      style: SyncRoom.monoSmall(
        Theme.of(context).colorScheme.onSurface,
      ).copyWith(fontSize: 16, letterSpacing: 2),
      decoration: const InputDecoration(
        hintText: 'Room code',
        prefixIcon: Icon(Icons.tag),
      ),
    ),
    const SizedBox(height: SyncRoom.gutterMd),
    OutlinedButton.icon(
      icon: const Icon(Icons.play_arrow),
      onPressed: _busy
          ? null
          : () => _run(() async {
              final p = await widget.api.getParty(_code.text.trim());
              if (p == null) throw 'No room with that code';
              _open(p);
            }),
      label: const Text('Jump in'),
    ),
    if (user.isAnonymous) ...[
      const SizedBox(height: SyncRoom.section),
      TextButton(
        onPressed: _busy ? null : () => _run(widget.auth.signInWithGoogle),
        child: const Text('Keep your account: link Google'),
      ),
    ],
  ];
}

/// The design's full-bleed hero stage: a rounded card with a soft glow.
class _StageCard extends StatelessWidget {
  const _StageCard({
    required this.eyebrow,
    required this.title,
    required this.subtitle,
    required this.children,
  });
  final String eyebrow;
  final String title;
  final String subtitle;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(SyncRoom.radius3xl),
        gradient: RadialGradient(
          center: const Alignment(-0.8, -1),
          radius: 1.4,
          colors: [
            scheme.primaryContainer.withValues(alpha: 0.45),
            scheme.surfaceContainerLow,
          ],
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(SyncRoom.gutterXl),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              eyebrow.toUpperCase(),
              style: theme.textTheme.labelSmall?.copyWith(
                color: scheme.secondary,
              ),
            ),
            const SizedBox(height: SyncRoom.gutterSm),
            Text(title, style: theme.textTheme.displayMedium),
            const SizedBox(height: SyncRoom.gutterSm),
            Text(
              subtitle,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: SyncRoom.gutterXl),
            ...children,
          ],
        ),
      ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: SyncRoom.gutterMd),
    child: Text(text, style: Theme.of(context).textTheme.headlineMedium),
  );
}
