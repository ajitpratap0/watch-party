import 'package:firebase_auth/firebase_auth.dart';
import 'package:material_ui/material_ui.dart';

import '../api/api_client.dart';
import '../auth/auth_service.dart';
import '../sync/drift.dart';
import '../theme/syncroom.dart';

/// SyncRoom "profile & settings": who you are, how sync behaves, sign out.
class ProfileScreen extends StatefulWidget {
  const ProfileScreen({super.key, required this.auth, required this.api});
  final AuthService auth;
  final ApiClient api;

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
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

  Future<void> _editName(User user) async {
    final name = await showDialog<String>(
      context: context,
      builder: (context) => _NameDialog(initial: user.displayName ?? ''),
    );
    if (!mounted || name == null || name.isEmpty) return;
    await _run(() async {
      await widget.auth.updateName(name);
      await widget.api.setName(name);
    });
  }

  Future<void> _signOut() async {
    await _run(widget.auth.signOut);
    if (mounted && widget.auth.user == null) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return StreamBuilder<User?>(
      stream: widget.auth.userChanges,
      initialData: widget.auth.user,
      builder: (context, snap) {
        final user = snap.data;
        return Scaffold(
          appBar: AppBar(title: const Text('Profile & settings')),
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
              if (user != null) _Identity(user: user, onEdit: _editName),
              const SizedBox(height: SyncRoom.section),
              Text('Playback & sync', style: theme.textTheme.titleLarge),
              const SizedBox(height: SyncRoom.gutterMd),
              const _SettingRow(
                icon: Icons.sync,
                title: 'Sync tolerance',
                subtitle: 'Re-align if your player drifts from the room',
                value: '${DriftPolicy.defaultSeekThreshold}s',
              ),
              const _SettingRow(
                icon: Icons.settings_remote,
                title: 'Remote',
                subtitle:
                    'Whoever holds the remote controls play, pause '
                    'and scrub for everyone',
              ),
              const SizedBox(height: SyncRoom.section),
              if (user != null && user.isAnonymous) ...[
                Text('Keep your account', style: theme.textTheme.titleLarge),
                const SizedBox(height: SyncRoom.gutterSm),
                Text(
                  'You are signed in as a guest. Link Google to keep your '
                  'name and rooms on another phone.',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: SyncRoom.gutterMd),
                FilledButton.icon(
                  icon: const Icon(Icons.link),
                  label: const Text('Link Google'),
                  onPressed: _busy
                      ? null
                      : () => _run(widget.auth.signInWithGoogle),
                ),
                const SizedBox(height: SyncRoom.section),
              ],
              OutlinedButton.icon(
                icon: const Icon(Icons.logout),
                label: const Text('Sign out'),
                style: OutlinedButton.styleFrom(foregroundColor: scheme.error),
                onPressed: _busy || user == null ? null : _signOut,
              ),
            ],
          ),
        );
      },
    );
  }
}

/// Owns its text controller, so it lives exactly as long as the dialog.
class _NameDialog extends StatefulWidget {
  const _NameDialog({required this.initial});
  final String initial;

  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  late final _controller = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Your name'),
    content: TextField(
      controller: _controller,
      autofocus: true,
      textCapitalization: TextCapitalization.words,
      maxLength: 40,
      decoration: const InputDecoration(hintText: 'Name your crew sees'),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: () => Navigator.of(context).pop(_controller.text.trim()),
        child: const Text('Save'),
      ),
    ],
  );
}

class _Identity extends StatelessWidget {
  const _Identity({required this.user, required this.onEdit});
  final User user;
  final void Function(User) onEdit;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final name = user.displayName?.trim() ?? '';
    final how = user.isAnonymous
        ? 'Guest'
        : (user.email ?? 'Signed in with Google');
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(SyncRoom.gutterLg),
        child: Row(
          children: [
            CircleAvatar(
              radius: 28,
              backgroundColor: scheme.primaryContainer,
              child: Text(
                name.isEmpty ? '?' : name.substring(0, 1).toUpperCase(),
                style: theme.textTheme.headlineMedium?.copyWith(
                  color: scheme.onPrimaryContainer,
                ),
              ),
            ),
            const SizedBox(width: SyncRoom.gutterLg),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    name.isEmpty ? 'No name yet' : name,
                    style: theme.textTheme.headlineMedium,
                  ),
                  Text(
                    how,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            TextButton(
              onPressed: () => onEdit(user),
              child: const Text('Edit'),
            ),
          ],
        ),
      ),
    );
  }
}

class _SettingRow extends StatelessWidget {
  const _SettingRow({
    required this.icon,
    required this.title,
    required this.subtitle,
    this.value,
  });
  final IconData icon;
  final String title;
  final String subtitle;
  final String? value;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Icon(icon, color: scheme.primary),
      title: Text(title),
      subtitle: Text(subtitle),
      trailing: value == null
          ? null
          : Text(value!, style: SyncRoom.monoSmall(scheme.secondary)),
    );
  }
}
