import 'package:firebase_auth/firebase_auth.dart';
import 'package:material_ui/material_ui.dart';

import '../api/api_client.dart';
import '../auth/auth_service.dart';
import '../party/party_screen.dart';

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
        return Scaffold(
          appBar: AppBar(
            title: const Text('Watch Party'),
            actions: [
              if (user != null)
                IconButton(
                  tooltip: 'Sign out',
                  icon: const Icon(Icons.logout),
                  onPressed: () => _run(widget.auth.signOut),
                ),
            ],
          ),
          body: ListView(
            padding: const EdgeInsets.all(24),
            children: [
              if (_busy) const LinearProgressIndicator(),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Text(
                    _error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
              if (user == null) ..._signedOut() else ..._signedIn(user),
            ],
          ),
        );
      },
    );
  }

  List<Widget> _signedOut() => [
    FilledButton.icon(
      icon: const Icon(Icons.login),
      label: const Text('Continue with Google'),
      onPressed: _busy ? null : () => _run(widget.auth.signInWithGoogle),
    ),
    const SizedBox(height: 32),
    TextField(
      controller: _name,
      decoration: const InputDecoration(labelText: 'Or just your name'),
    ),
    const SizedBox(height: 12),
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
    Text(
      'Hi ${user.displayName ?? 'there'}',
      style: Theme.of(context).textTheme.titleLarge,
    ),
    const SizedBox(height: 16),
    FilledButton.icon(
      icon: const Icon(Icons.celebration),
      label: const Text('Start a party'),
      onPressed: _busy
          ? null
          : () => _run(() async => _open(await widget.api.createParty())),
    ),
    const SizedBox(height: 32),
    TextField(
      controller: _code,
      textCapitalization: TextCapitalization.characters,
      decoration: const InputDecoration(labelText: 'Party code'),
    ),
    const SizedBox(height: 12),
    OutlinedButton(
      onPressed: _busy
          ? null
          : () => _run(() async {
              final p = await widget.api.getParty(_code.text.trim());
              if (p == null) throw 'No party with that code';
              _open(p);
            }),
      child: const Text('Join'),
    ),
    if (user.isAnonymous) ...[
      const SizedBox(height: 32),
      TextButton(
        onPressed: _busy ? null : () => _run(widget.auth.signInWithGoogle),
        child: const Text('Keep your account: link Google'),
      ),
    ],
  ];
}
