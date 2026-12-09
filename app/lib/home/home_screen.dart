import 'package:material_ui/material_ui.dart';

import '../api/api_client.dart';
import '../party/party_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, required this.api});
  final ApiClient api;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final _name = TextEditingController();
  final _code = TextEditingController();
  bool _signedIn = false;
  bool _busy = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    widget.api
        .restoreSession()
        .then((ok) {
          if (mounted) {
            setState(() {
              _signedIn = ok;
              _busy = false;
            });
          }
        })
        .catchError((Object e) {
          if (mounted) {
            setState(() {
              _busy = false;
              _error = '$e';
            });
          }
        });
  }

  Future<void> _run(Future<void> Function() f) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await f();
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
    return Scaffold(
      appBar: AppBar(
        title: const Text('Watch Party'),
        actions: [
          if (_signedIn)
            IconButton(
              tooltip: 'Sign out',
              icon: const Icon(Icons.logout),
              onPressed: () => _run(() async {
                await widget.api.signOut();
                _signedIn = false;
              }),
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
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          if (!_signedIn) ...[
            TextField(
              controller: _name,
              decoration: const InputDecoration(labelText: 'Your name'),
            ),
            const SizedBox(height: 12),
            FilledButton(
              onPressed: _busy
                  ? null
                  : () => _run(() async {
                      final n = _name.text.trim();
                      if (n.isEmpty) throw 'Enter a name first';
                      await widget.api.signInAsGuest(n);
                      _signedIn = true;
                    }),
              child: const Text('Continue as guest'),
            ),
            const SizedBox(height: 8),
            const Text(
              'Google and Apple sign-in arrive once their app IDs are set up.',
            ),
          ] else ...[
            FilledButton.icon(
              icon: const Icon(Icons.celebration),
              label: const Text('Start a party'),
              onPressed: _busy
                  ? null
                  : () =>
                        _run(() async => _open(await widget.api.createParty())),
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
          ],
        ],
      ),
    );
  }
}
