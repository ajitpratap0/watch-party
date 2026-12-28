part of 'party_screen.dart';

class _ChatList extends StatefulWidget {
  const _ChatList({
    required this.session,
    required this.events,
    required this.covered,
    this.onMessageAction,
    this.onViewportChanged,
  });
  final PartySession session;
  final List<RoomEvent> events;
  final bool covered;
  final ValueChanged<ChatMessage>? onMessageAction;
  final ValueChanged<ScrollMetrics>? onViewportChanged;

  @override
  State<_ChatList> createState() => _ChatListState();
}

class _ChatListState extends State<_ChatList> with WidgetsBindingObserver {
  final _scroll = ScrollController();
  final _viewport = GlobalKey();
  final _rows = <String, GlobalKey>{};
  final _notices = <int, GlobalKey>{};
  final _visitedOffsets = <double>{};
  bool _scheduled = false;
  String? _target;
  RoomChat get chat => widget.session.roomChat;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _scroll.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _measure();
      WidgetsBinding.instance.scheduleFrame();
    }
  }

  void _measure() {
    if (_scheduled) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (!mounted ||
          widget.covered ||
          WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed ||
          ModalRoute.of(context)?.isCurrent == false ||
          widget.session.isCurrent?.call() == false ||
          !widget.session.chatOn ||
          !_scroll.hasClients) {
        _target = null;
        return;
      }
      final box = _viewport.currentContext?.findRenderObject() as RenderBox?;
      if (box == null || !box.hasSize || box.size.isEmpty) return;
      final visible = <String>{};
      final view = box.localToGlobal(Offset.zero) & box.size;
      for (final row in _rows.entries) {
        final child =
            row.value.currentContext?.findRenderObject() as RenderBox?;
        if (child == null || !child.attached || !child.hasSize) continue;
        final rect = child.localToGlobal(Offset.zero) & child.size;
        // Require more than a sliver of padding, including for tall bubbles.
        if (rect.overlaps(view) &&
            rect.intersect(view).height >=
                math.min(view.height, rect.height) / 2) {
          visible.add(row.key);
        }
      }
      if (_target != null && !visible.contains(_target) && _seek(visible)) {
        return;
      }
      _target = null;
      chat.markVisible(visible);
    });
  }

  // Variable-height rows outside the lazy cache have no render object.
  // Page toward the target, skipping read updates on intermediate frames.
  bool _seek(Set<String> visible) {
    final target = _target!;
    final timeline = chat.timeline(widget.events);
    final index = timeline.indexOfMessage(target);
    if (index == null) return false;
    final row = _rows[target]?.currentContext?.findRenderObject();
    final position = _scroll.position;
    final before = position.pixels;
    if (!_visitedOffsets.add(before)) return false;
    if (row != null) {
      unawaited(position.ensureVisible(row, alignment: 0.5));
    } else {
      final reference =
          visible.firstOrNull ??
          _rows.keys
              .where((id) => _rows[id]?.currentContext != null)
              .firstOrNull;
      // The viewport and its cache may contain only room notices.
      final anchor = reference == null
          ? _notices.entries
                .where((e) => e.value.currentContext != null)
                .firstOrNull
                ?.key
          : timeline.indexOfMessage(reference);
      if (anchor == null) return false;
      final older = anchor < index;
      final step = position.viewportDimension * (older ? 1 : -1);
      _scroll.jumpTo((before + step).clamp(0.0, position.maxScrollExtent));
    }
    return before != position.pixels;
  }

  Widget _roomStatus(ThemeData theme) {
    final session = widget.session;
    return StreamBuilder<int>(
      stream: session.ready && session.state.playing
          ? Stream.periodic(const Duration(seconds: 1), (tick) => tick)
          : null,
      builder: (context, _) {
        final facts = _facts();
        return Tooltip(
          message: facts,
          child: Text(
            facts,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.labelMedium,
          ),
        );
      },
    );
  }

  String _facts() {
    final session = widget.session;
    if (!session.ready) return 'Waiting for room';
    final host = session.members
        .where((m) => m.id == session.hostId)
        .firstOrNull;
    final state = session.state;
    final now = session.serverNow();
    final timed = session.clockReady || !state.playing;
    final phase = state.mediaId == null
        ? 'No media'
        : !state.playing
        ? 'Paused'
        : !timed
        ? 'Calibrating'
        : state.countdownRemaining(now) > 0
        ? 'Countdown'
        : 'Playing';
    final time = timed && state.mediaId != null
        ? ' ${formatClock(state.expectedPosition(now))}'
        : '';
    return 'Host: ${host?.name ?? "Unknown"} · $phase$time';
  }

  @override
  Widget build(BuildContext context) {
    // Recheck the viewport on route changes, including sheet dismissal.
    ModalRoute.isCurrentOf(context);
    return ListenableBuilder(
      listenable: chat,
      builder: (context, _) => LayoutBuilder(
        builder: (context, box) {
          final timeline = chat.timeline(widget.events);
          _rows.removeWhere((id, _) => timeline.indexOfMessage(id) == null);
          _notices.removeWhere(
            (i, _) =>
                i >= timeline.rows.length || timeline.rows[i] is! RoomEvent,
          );
          _measure();
          final count = chat.unreadCount;
          final full =
              box.maxHeight > MediaQuery.textScalerOf(context).scale(136);
          final theme = Theme.of(context);
          return Column(
            children: [
              if (full) const Divider(indent: 16, endIndent: 16, height: 10),
              if (full || (box.maxHeight > 72 && (count > 0 || chat.hasGap)))
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: SyncRoom.pageMargin,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              count > 0 ? '$count unread' : 'Room chat',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.titleMedium,
                            ),
                            if (full && (count > 0 || chat.hasGap))
                              _roomStatus(theme),
                          ],
                        ),
                      ),
                      if (chat.hasGap)
                        const Tooltip(
                          message: 'Some messages may be missing',
                          child: Icon(Icons.info_outline),
                        ),
                      if (full)
                        Text(
                          '${widget.session.members.length} here',
                          style: theme.textTheme.labelMedium,
                        ),
                      if (count > 0)
                        IconButton(
                          tooltip: 'Jump to unread',
                          icon: const Icon(Icons.mark_chat_unread_outlined),
                          onPressed: () {
                            _visitedOffsets.clear();
                            _target = chat.unread.firstOrNull?.id;
                            _measure();
                            WidgetsBinding.instance.scheduleFrame();
                          },
                        ),
                    ],
                  ),
                ),
              Expanded(child: _messages(timeline)),
            ],
          );
        },
      ),
    );
  }

  Widget _messages(ChatTimeline timeline) {
    final items = timeline.rows;
    final list = ListView.builder(
      key: _viewport,
      controller: _scroll,
      reverse: true,
      padding: const EdgeInsets.fromLTRB(
        SyncRoom.pageMargin,
        SyncRoom.gutterSm,
        SyncRoom.pageMargin,
        SyncRoom.gutterSm,
      ),
      itemCount: items.length,
      findChildIndexCallback: (key) =>
          key is ValueKey<String> ? timeline.indexOfMessage(key.value) : null,
      itemBuilder: (context, i) => switch (items[i]) {
        final ChatMessage m => KeyedSubtree(
          key: ValueKey(m.id),
          child: _Bubble(
            key: _rows.putIfAbsent(m.id, () => GlobalKey()),
            message: m,
            session: widget.session,
            onAction: widget.onMessageAction,
          ),
        ),
        final RoomEvent e => KeyedSubtree(
          key: _notices.putIfAbsent(i, () => GlobalKey()),
          child: _EventLine(e.text),
        ),
        _ => const SizedBox.shrink(),
      },
    );
    return NotificationListener<ScrollMetricsNotification>(
      onNotification: (event) {
        _measure();
        widget.onViewportChanged?.call(event.metrics);
        return false;
      },
      child: NotificationListener<ScrollNotification>(
        onNotification: (event) {
          if (event is ScrollStartNotification && event.dragDetails != null) {
            _target = null;
          }
          _measure();
          widget.onViewportChanged?.call(event.metrics);
          return false;
        },
        child: list,
      ),
    );
  }
}
