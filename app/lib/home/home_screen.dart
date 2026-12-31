import 'package:material_ui/material_ui.dart';

import '../l10n.dart';
import '../api/api_client.dart';
import '../auth/account_feedback.dart';
import '../friends/friends_screen.dart' show showRoomHistory;
import '../prefs/app_prefs.dart';
import '../party/room_flow.dart';
import '../theme/syncroom.dart';
import '../ui/glass.dart';
import 'cinema_banner.dart';

/// Entry points for invitations, hosting and account-scoped room history.
class HomeScreen extends StatefulWidget {
  const HomeScreen({
    super.key,
    required this.api,
    required this.userName,
    required this.isGuest,
    required this.onManageApps,
    this.onLinkGoogle,
    this.active = true,
    this.selectionIsCurrent,
  });
  final ApiClient api;
  final String userName;
  final bool isGuest;
  final VoidCallback onManageApps;
  final Future<void> Function()? onLinkGoogle;

  /// Whether Home is the selected tab. Leaving cancels pending room lookups.
  final bool active;
  final bool Function()? selectionIsCurrent;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  int _rejoinRequest = 0;
  String? _rejoining;
  bool _linking = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (ModalRoute.of(context)?.isCurrent == false) {
      _rejoinRequest++;
      _rejoining = null;
    }
  }

  @override
  void didUpdateWidget(HomeScreen old) {
    super.didUpdateWidget(old);
    if (old.api != widget.api || (old.active && !widget.active)) {
      _rejoinRequest++;
      _rejoining = null;
    }
  }

  Future<void> _rejoin(
    BuildContext context,
    RecentRoom r,
    int generation,
  ) async {
    if (!mounted || PrefsScope.of(context).accountGeneration != generation) {
      return;
    }
    final route = ModalRoute.of(context);
    final selectionIsCurrent = widget.selectionIsCurrent;
    if (!widget.active ||
        selectionIsCurrent?.call() == false ||
        route?.isCurrent == false ||
        _rejoining == r.code) {
      return;
    }
    final request = ++_rejoinRequest;
    setState(() => _rejoining = r.code);
    bool isCurrent() =>
        mounted &&
        widget.active &&
        selectionIsCurrent?.call() != false &&
        request == _rejoinRequest &&
        route?.isCurrent != false;
    final messenger = ScaffoldMessenger.of(context);
    try {
      final error = await RoomFlow.join(
        context,
        widget.api,
        r.code,
        isCurrent: isCurrent,
      );
      if (isCurrent() && messenger.mounted && error != null) {
        messenger.showSnackBar(SnackBar(content: Text(error)));
      }
    } finally {
      if (mounted && request == _rejoinRequest) {
        setState(() => _rejoining = null);
      }
    }
  }

  Future<void> _linkGoogle() async {
    if (_linking) return;
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _linking = true);
    try {
      await widget.onLinkGoogle!();
    } catch (e) {
      final message = accountFeedback(e);
      if (mounted && messenger.mounted && message != null) {
        messenger.showSnackBar(SnackBar(content: Text(message)));
      }
    } finally {
      if (mounted) setState(() => _linking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final prefs = PrefsScope.of(context);
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodyMedium?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    final rooms = prefs.recentRooms;
    final generation = prefs.accountGeneration;
    final first = widget.userName.trim().split(' ').first;
    final title = widget.isGuest || first.isEmpty
        ? context.text.homeReadyToWatch
        : rooms.isEmpty
        ? context.text.homeYourFirstMovieNight
        : context.text.homeMovieNightName(first);
    final welcome = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        CinemaTitle(title),
        const SizedBox(height: 4),
        Text(context.text.homeHaveAnInvitePasteThe, style: muted),
        const SizedBox(height: 18),
        _RoomActions(
          onJoin: () => RoomFlow.askForCode(context, widget.api),
          onStart: () =>
              RoomFlow.create(context, widget.api, userName: widget.userName),
        ),
      ],
    );
    final shelves = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (rooms.isNotEmpty) ...[
          _Heading(context.text.commonRecentRooms, context.text.commonEdit, () {
            if (prefs.accountGeneration == generation && widget.active) {
              showRoomHistory(context);
            }
          }),
          LayoutBuilder(
            builder: (context, constraints) {
              // Assign the two decorative scenes by label, independent of recency.
              final labels = rooms.map(prefs.recentRoomLabel).toList();
              final byName = [...labels]..sort();
              final width = constraints.maxWidth;
              final large = MediaQuery.textScalerOf(context).scale(14) > 18;
              final columns = large ? 1 : (width >= 580 ? 3 : 2);
              final cardWidth = (width - 12 * (columns - 1)) / columns;
              return Wrap(
                spacing: 12,
                runSpacing: 12,
                children: [
                  for (final (index, r) in rooms.indexed)
                    SizedBox(
                      width: cardWidth,
                      child: _RoomShortcut(
                        label: labels[index],
                        art: byName.indexOf(labels[index]).isEven
                            ? 'assets/images/train.webp'
                            : 'assets/images/rooftop-cinema.jpg',
                        busy: _rejoining == r.code,
                        onTap: () => _rejoin(context, r, generation),
                      ),
                    ),
                ],
              );
            },
          ),
        ],
        if (rooms.isNotEmpty) const SizedBox(height: 14),
        _Heading(
          context.text.homeYourApps,
          context.text.homeManage,
          widget.onManageApps,
        ),
        _SavedApps(onManage: widget.onManageApps),
        if (widget.isGuest && widget.onLinkGoogle != null) ...[
          const SizedBox(height: SyncRoom.gutterLg),
          GlassCard(
            padding: const EdgeInsets.all(SyncRoom.gutterLg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  context.text.homeKeepYourGuestAccount,
                  style: theme.textTheme.titleMedium,
                ),
                const SizedBox(height: 4),
                Text(context.text.homeLinkGoogleToKeepYour, style: muted),
                const SizedBox(height: SyncRoom.gutterMd),
                GlassPillButton(
                  label: _linking
                      ? context.text.homeLinking
                      : context.text.commonLinkGoogle,
                  onPressed: _linking ? null : _linkGoogle,
                ),
              ],
            ),
          ),
        ],
      ],
    );
    return LayoutBuilder(
      builder: (context, box) {
        final rail = Layout.rail(context);
        final gutter = rail ? SyncRoom.gutterXl : SyncRoom.pageMargin;
        if (Layout.twoPane(box.maxWidth, context)) {
          return ListView(
            padding: EdgeInsets.symmetric(horizontal: gutter, vertical: 4),
            children: [
              Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 1120),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            const CinemaBanner(framed: true),
                            const SizedBox(height: 20),
                            welcome,
                          ],
                        ),
                      ),
                      const SizedBox(width: SyncRoom.section),
                      Expanded(child: shelves),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: SyncRoom.gutterXl),
            ],
          );
        }
        return ListView(
          padding: const EdgeInsets.only(bottom: SyncRoom.gutterXl),
          children: [
            Padding(
              padding: EdgeInsets.symmetric(horizontal: rail ? gutter : 0),
              child: CinemaBanner(framed: rail),
            ),
            if (rail) const SizedBox(height: 20),
            Padding(
              padding: EdgeInsets.symmetric(horizontal: gutter),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [welcome, const SizedBox(height: 14), shelves],
              ),
            ),
          ],
        );
      },
    );
  }
}

class _Heading extends StatelessWidget {
  const _Heading(this.title, this.action, this.onTap);
  final String title;
  final String action;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Expanded(
        child: Semantics(
          header: true,
          child: Text(title, style: Theme.of(context).textTheme.titleLarge),
        ),
      ),
      // The label lines up with the page edge; the target reaches past it.
      Transform.translate(
        offset: const Offset(12, 0),
        child: TextButton(onPressed: onTap, child: Text(action)),
      ),
    ],
  );
}

class _SavedApps extends StatelessWidget {
  const _SavedApps({required this.onManage});
  final VoidCallback onManage;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final linked = PrefsScope.of(context).linkedApps;
    final large = MediaQuery.textScalerOf(context).scale(14) > 18;
    if (linked.length == 1) {
      final s = theme.colorScheme;
      return Semantics(
        hint: context.text.homeManageSavedApps,
        button: true,
        child: GlassCard(
          onTap: onManage,
          padding: const EdgeInsets.all(SyncRoom.gutterLg),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  ExcludeSemantics(child: AppBadge(linked.single)),
                  const SizedBox(width: SyncRoom.gutterMd),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          linked.single.name,
                          style: theme.textTheme.titleMedium,
                        ),
                        Text(
                          context.text.commonPlaysHereInYapcorn,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: s.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Icon(Icons.chevron_right_rounded, color: s.onSurfaceVariant),
                ],
              ),
              const SizedBox(height: SyncRoom.gutterMd),
              Text(
                context.text.homeWatchingInAnotherAppStart,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: s.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      );
    }
    if (large) {
      return Column(
        children: [
          for (final app in linked)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: ExcludeSemantics(child: AppBadge(app, size: 40)),
              title: Text(app.name),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: onManage,
            ),
        ],
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final columns = (constraints.maxWidth / 72).floor().clamp(1, 4);
        return Wrap(
          children: [
            for (final app in linked)
              SizedBox(
                width: constraints.maxWidth / columns,
                child: TextButton(
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(
                      vertical: 8,
                      horizontal: 1,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(SyncRoom.radiusXl),
                    ),
                  ),
                  onPressed: onManage,
                  child: Column(
                    children: [
                      ExcludeSemantics(child: AppBadge(app, size: 56)),
                      const SizedBox(height: 8),
                      Text(
                        app.name,
                        textAlign: TextAlign.center,
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

/// The illustration is decorative. The full label identifies the room.
class _RoomShortcut extends StatelessWidget {
  const _RoomShortcut({
    required this.label,
    required this.art,
    required this.onTap,
    required this.busy,
  });

  final String label;
  final String art;
  final VoidCallback onTap;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = theme.colorScheme;
    // Reserve two lines in a shared row. At large sizes cards stack and can grow freely.
    final scale = MediaQuery.textScalerOf(context);
    final stacked = scale.scale(14) > 18;
    const fontSize = 16.0;
    const lineHeight = 1.3;
    final titleStyle = theme.textTheme.titleMedium?.copyWith(
      fontSize: fontSize,
      height: lineHeight,
    );
    // Text lays its lines out on whole pixels.
    final line = (scale.scale(fontSize) * lineHeight).ceilToDouble();
    return Semantics(
      button: true,
      enabled: !busy,
      liveRegion: busy,
      label: busy ? context.text.commonJoiningRoom(label) : label,
      hint: busy ? null : context.text.homePreviewThisRecentRoom,
      onTap: busy ? null : onTap,
      excludeSemantics: true,
      child: Tooltip(
        message: label,
        excludeFromSemantics: true,
        child: Material(
          borderRadius: BorderRadius.circular(22),
          clipBehavior: Clip.antiAlias,
          color: s.surfaceContainerLow,
          child: InkWell(
            onTap: busy ? null : onTap,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 104),
                  child: AspectRatio(aspectRatio: 2, child: CinemaArt(art)),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 8, 12, 10),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      minHeight: stacked ? 0 : line * 2,
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            label,
                            maxLines: stacked ? null : 2,
                            overflow: stacked ? null : TextOverflow.ellipsis,
                            style: titleStyle,
                          ),
                        ),
                        const SizedBox(width: 4),
                        if (busy)
                          SizedBox.square(
                            dimension: 18,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: s.primary,
                            ),
                          )
                        else
                          Icon(
                            Icons.arrow_forward_rounded,
                            size: 18,
                            color: s.onSurfaceVariant,
                          ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _RoomActions extends StatelessWidget {
  const _RoomActions({required this.onJoin, required this.onStart});
  final VoidCallback onJoin;
  final VoidCallback onStart;

  @override
  Widget build(BuildContext context) {
    final join = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 52),
      child: PrimaryPill(
        label: context.text.homeJoinWithCode,
        icon: Icons.confirmation_number_rounded,
        onPressed: onJoin,
      ),
    );
    final start = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 52),
      child: GlassPillButton(
        label: context.text.homeStartParty,
        icon: Icons.add_rounded,
        onPressed: onStart,
      ),
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth <
            23 * MediaQuery.textScalerOf(context).scale(14)) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [join, const SizedBox(height: 10), start],
          );
        }
        return IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(child: join),
              const SizedBox(width: 12),
              Expanded(child: start),
            ],
          ),
        );
      },
    );
  }
}
