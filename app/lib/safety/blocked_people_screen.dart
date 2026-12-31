import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../l10n.dart';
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
        SnackBar(content: Text(appText.blockedCouldntUnblockTryAgain)),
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
          SafeArea(
            bottom: false,
            child: BackTitle(context.text.commonBlockedPeople),
          ),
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
                            child: Text(
                              context.text.blockedCouldntLoadTryAgain,
                            ),
                          )
                        : const CircularProgressIndicator(),
                  );
                }
                return ListView(
                  padding: EdgeInsets.symmetric(
                    horizontal: math.max(
                      SyncRoom.pageMargin,
                      (MediaQuery.sizeOf(context).width - 640) / 2,
                    ),
                    vertical: SyncRoom.gutterSm,
                  ),
                  children: [
                    Text(
                      context.text.blockedBlockedPeopleCantAddYou,
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: SyncRoom.gutterXl),
                    if (_blocks.people.isEmpty)
                      GroupCard(
                        children: [
                          ListRow(
                            leading: IconTile(
                              Icons.sentiment_satisfied_rounded,
                            ),
                            title: context.text.blockedYouHaventBlockedAnyone,
                          ),
                        ],
                      )
                    else
                      GroupCard(
                        children: [
                          for (final person in _blocks.people)
                            ListRow(
                              leading: InitialsAvatar(
                                name: person.name,
                                size: 46,
                              ),
                              title: person.name,
                              trailing: TextButton(
                                onPressed: () => _unblock(person.id),
                                child: Text(
                                  context.text.blockedUnblock,
                                  semanticsLabel: context.text
                                      .commonUnblockName(person.name),
                                ),
                              ),
                            ),
                        ],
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
