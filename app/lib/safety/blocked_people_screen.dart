import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../api/api_client.dart';
import '../theme/syncroom.dart';
import '../ui/glass.dart';
import 'block_list.dart';

/// Everyone this account has blocked, with a way to undo each one.
class BlockedPeopleScreen extends StatefulWidget {
  const BlockedPeopleScreen({super.key, required this.api});
  final ApiClient api;

  @override
  State<BlockedPeopleScreen> createState() => _BlockedPeopleScreenState();
}

class _BlockedPeopleScreenState extends State<BlockedPeopleScreen> {
  late final _blocks = BlockList(widget.api);
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      await _blocks.load();
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  Future<void> _unblock(String id) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await _blocks.unblock(id);
    } catch (_) {
      if (!mounted) return;
      messenger.showSnackBar(
        const SnackBar(content: Text('Couldn’t unblock. Try again.')),
      );
    }
  }

  @override
  void dispose() {
    _blocks.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: Colors.transparent,
    body: AmbientBackdrop(
      child: Column(
        children: [
          const GlassHeader(leading: BackTitle('Blocked people')),
          Expanded(
            child: ListenableBuilder(
              listenable: _blocks,
              builder: (context, _) {
                if (!_blocks.loaded) {
                  return Center(
                    child: _failed
                        ? TextButton(
                            onPressed: () {
                              setState(() => _failed = false);
                              unawaited(_load());
                            },
                            child: const Text('Couldn’t load. Try again'),
                          )
                        : const CircularProgressIndicator(),
                  );
                }
                return ListView(
                  padding: const EdgeInsets.all(SyncRoom.pageMargin),
                  children: [
                    const Text(
                      'Blocked people can’t add you or join rooms you create. '
                      'You don’t see their messages or hear them.',
                    ),
                    const SizedBox(height: SyncRoom.gutterMd),
                    if (_blocks.people.isEmpty)
                      const Text('You haven’t blocked anyone.'),
                    for (final person in _blocks.people)
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: InitialsAvatar(name: person.name),
                        title: Text(person.name),
                        trailing: TextButton(
                          onPressed: () => _unblock(person.id),
                          child: Text(
                            'Unblock',
                            semanticsLabel: 'Unblock ${person.name}',
                          ),
                        ),
                      ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    ),
  );
}
