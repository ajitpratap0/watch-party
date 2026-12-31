// Renders every screen, sheet and dialog at 3x to $SHOTS (default /tmp/shots).
// GUIDES=1 also prints accessibility misses (tap size, labels, contrast). Items cut
// off by a scroll edge and disabled buttons show up too; ignore those.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/apps/streaming_apps.dart';
import 'package:watch_party/party/party_screen.dart';
import 'package:watch_party/party/room_full_view.dart';
import 'package:watch_party/party/create_party_screen.dart';
import 'package:watch_party/safety/block_list.dart';
import 'package:watch_party/safety/blocked_people_screen.dart';
import 'package:watch_party/safety/people_sheet.dart';
import 'package:watch_party/safety/person_sheet.dart';
import 'package:watch_party/safety/report_sheet.dart';
import 'package:watch_party/safety/room_closed_view.dart';
import 'package:watch_party/shell/app_shell.dart';
import 'package:watch_party/sync/protocol.dart';
import 'package:watch_party/voice/voice_service.dart';

import '../test/support/harness.dart';
import '../test/support/screens.dart';

typedef Step = Future<void> Function(WidgetTester t);

Future<void> _fonts() async {
  for (final (family, weights) in [
    ('Outfit', ['Medium', 'SemiBold', 'Bold']),
    ('NunitoSans', ['Regular', 'Medium', 'Bold']),
    ('RobotoMono', ['Medium']),
  ]) {
    final l = FontLoader(family);
    for (final w in weights) {
      l.addFont(rootBundle.load('assets/fonts/$family-$w.ttf'));
    }
    await l.load();
  }
  final emoji = File('/usr/share/fonts/truetype/noto/NotoColorEmoji.ttf');
  if (emoji.existsSync()) {
    await (FontLoader(
          'Noto Color Emoji',
        )..addFont(Future.value(ByteData.sublistView(emoji.readAsBytesSync()))))
        .load();
  }
  final sdk = Platform.environment['FLUTTER_ROOT'] ?? '/opt/fl/flutter';
  final icons = File(
    '$sdk/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
  );
  await (FontLoader('MaterialIcons')
        ..addFont(Future.value(ByteData.sublistView(icons.readAsBytesSync()))))
      .load();
}

Future<void> _tap(WidgetTester t, Finder f) async {
  await t.ensureVisible(f.first);
  await t.pump();
  await t.tap(f.first, warnIfMissed: false);
  for (var i = 0; i < 6; i++) {
    await t.pump(const Duration(milliseconds: 200));
  }
}

Step tapText(String s) =>
    (t) => _tap(t, find.text(s));
Step tapTip(String s) =>
    (t) => _tap(t, find.byTooltip(s));

Step sheet(Widget Function(FakeSession) build) => (t) async {
  final s = t.widget<RoomView>(find.byType(RoomView)).session as FakeSession;
  showModalBottomSheet<void>(
    context: t.element(find.byType(RoomView)),
    isScrollControlled: true,
    builder: (_) => build(s),
  );
  await t.pump();
  await t.pump(const Duration(milliseconds: 600));
};

void main() {
  setUpAll(_fonts);
  final base = figmaScreens();
  final api = fakeApi({
    'GET /api/friends': sampleFriends(),
    'GET /api/voice': {'enabled': true},
  });
  final blocks = BlockList(api);
  const aarav = Member(id: 'u2', name: 'Aarav');
  Step room({
    String? host,
    PlaybackState? state,
    bool waitingRoom = false,
    bool alone = false,
    List<String> held = const [],
  }) => (t) async {
    final s = t.widget<RoomView>(find.byType(RoomView)).session as FakeSession;
    s.waitingFor = held;
    s.show(
      members: alone ? [s.me!] : s.members,
      me: s.me!,
      host: host ?? s.hostId!,
      state: state,
      voice: alone ? const [] : s.voicePeers.toList(),
    );
    await t.pump(const Duration(milliseconds: 100));
  };
  PlaybackState nf({bool playing = false, double pos = 0, int lead = 0}) =>
      PlaybackState(
        mediaId: 'nf:80100172',
        mediaTitle: 'Night Shift · S1 E3',
        playing: playing,
        position: pos,
        refTime: DateTime.now().millisecondsSinceEpoch + lead,
        rate: 1,
        version: 9,
      );

  Step match(Map<String, double> delays, Set<String>? tapped, String place) =>
      (t) async {
        final s =
            t.widget<RoomView>(find.byType(RoomView)).session as FakeSession;
        s
          ..fakeMatch = MatchUpdate(
            delays: delays,
            line: tapped == null
                ? null
                : LineUp(
                    id: 'l1',
                    over: 15,
                    by: 'u3',
                    until: DateTime.now().millisecondsSinceEpoch + 600000,
                    tapped: tapped,
                  ),
          )
          ..positionReports.clear();
        await room(
          state: const PlaybackState(
            mediaId: 'hs:live-1',
            mediaTitle: 'Mumbai v Chennai',
            playing: false,
            position: 0,
            refTime: 0,
            rate: 1,
            version: 9,
          ),
        )(t);
        if (place != 'This phone') {
          await tapTip('Change where you’re watching')(t);
          await tapText(place)(t);
        }
      };

  final shots = <String, (Future<Widget> Function(), List<Step>)>{
    for (final e in base.entries) e.key: (e.value, const []),
    'create_file': (
      base['create_file_room']!,
      [
        (t) => _tap(t, find.byKey(const ValueKey(StreamingApp.file))),
        tapText('Choose a video'),
      ],
    ),
    'room_file_playing': (
      base['room_file']!,
      [
        room(
          state: PlaybackState(
            mediaId: 'file:7634000-h',
            mediaTitle: 'Goa trip',
            playing: true,
            position: 2538,
            refTime: DateTime.now().millisecondsSinceEpoch,
            rate: 1,
            version: 9,
          ),
        ),
      ],
    ),
    'room_file_fullscreen': (base['room_file']!, [tapTip('Full screen')]),
    'home_first': (
      () async => app(
        await testPrefs(),
        SignedInShell(
          userName: 'Kabir',
          isGuest: true,
          api: fakeApi({
            'GET /api/friends': {
              'code': 'K7Q2MXA',
              'friends': [],
              'incoming': [],
              'outgoing': [],
            },
          }),
          onProfile: () {},
          onLinkGoogle: () async {},
        ),
      ),
      [],
    ),
    'friends_empty': (
      () async => app(
        await testPrefs(),
        SignedInShell(
          userName: 'Kabir',
          isGuest: true,
          initialTab: 1,
          api: fakeApi({
            'GET /api/friends': {
              'code': 'K7Q2MXA',
              'friends': [],
              'incoming': [],
              'outgoing': [],
            },
          }),
          onProfile: () {},
        ),
      ),
      [],
    ),
    'friends_error': (
      () async => app(
        await testPrefs(),
        SignedInShell(
          userName: 'Kabir',
          isGuest: true,
          initialTab: 1,
          api: fakeApi(),
          onProfile: () {},
        ),
      ),
      [],
    ),
    'friends_scrolled': (
      base['friends']!,
      [
        (t) async {
          await t.drag(
            find.byType(ListView).at(0),
            const Offset(0, -500),
            warnIfMissed: false,
          );
          await t.pump(const Duration(seconds: 1));
        },
      ],
    ),
    'sheet_code': (base['home']!, [tapText('Join with code')]),
    'sheet_history': (base['home']!, [tapText('Edit')]),
    'sheet_add_friend': (base['friends']!, [tapText('Add friend')]),
    'dialog_remove_friend': (
      base['friends']!,
      [
        (t) => _tap(
          t,
          find.byIcon(Icons.person_remove_outlined).evaluate().isEmpty
              ? find.byWidgetPredicate(
                  (w) => w is Tooltip && (w.message ?? '').startsWith('Remove'),
                )
              : find.byIcon(Icons.person_remove_outlined),
        ),
      ],
    ),
    'dialog_edit_name': (base['profile']!, [tapText('Edit')]),
    'create_netflix': (base['create_room']!, [tapText('Netflix')]),
    'create_match': (
      base['create_room']!,
      [tapText('JioHotstar'), tapText('Live match')],
    ),
    for (final (name, delays, line, place) in [
      ('match_unset', <String, double>{}, null, 'This phone'),
      ('match_set', {'u1': 0.0, 'u2': 21.0, 'u3': 14.0}, null, 'This phone'),
      ('match_tv', {'u2': 0.0, 'u3': 6.0}, null, 'TV'),
      ('match_tap', <String, double>{}, <String>{}, 'This phone'),
      ('match_wait', <String, double>{}, {'u3'}, 'This phone'),
    ])
      name: (base['room_companion']!, [match(delays, line, place)]),
    'match_edit': (
      base['room_companion']!,
      [
        match({'u1': 0.0, 'u3': 14.0}, null, 'This phone'),
        tapText('Change'),
      ],
    ),
    'match_typing': (
      base['room_companion']!,
      [
        match({}, {}, 'This phone'),
        (t) async {
          final wide = t.view.physicalSize.aspectRatio > 1;
          t.view.viewInsets = FakeViewPadding(
            bottom: (wide ? 190 : 300) * t.view.devicePixelRatio,
          );
          await t.pump(const Duration(milliseconds: 300));
        },
      ],
    ),
    'match_sheet': (
      base['room_companion']!,
      [
        match({'u1': 0.0, 'u3': 14.0}, null, 'This phone'),
        tapText('Change'),
        tapText('Line up screens'),
      ],
    ),
    'create_hotstar': (base['create_room']!, [tapText('JioHotstar')]),
    'create_more_apps': (base['create_room']!, [tapText('More apps')]),
    'sheet_region': (base['apps']!, [tapText('Show apps for')]),
    'apps_us': (
      base['apps']!,
      [tapText('Show apps for'), tapText('United States')],
    ),
    'create_bottom': (
      base['create_room']!,
      [
        (t) async {
          await t.drag(
            find.byType(SingleChildScrollView).first,
            const Offset(0, -600),
          );
          await t.pump(const Duration(milliseconds: 500));
        },
      ],
    ),
    'sheet_remote': (base['room_companion']!, [tapTip('Pass remote')]),
    'sheet_invite': (
      base['room_synced']!,
      [
        sheet(
          (s) => InviteSheet(
            code: 'K7Q2MXAB',
            title: 'Friday Movie Night',
            api: api,
            isCurrent: () => true,
          ),
        ),
      ],
    ),
    'sheet_episode': (base['room_companion']!, [tapText('Change title')]),
    'sheet_options': (base['room_companion']!, [tapTip('Netflix options')]),
    'sheet_people': (
      base['room_companion']!,
      [tapText('3 watching on Netflix')],
    ),
    'sheet_start_time': (
      base['room_companion']!,
      [room(state: nf(pos: 2538)), tapTip('Set starting time')],
    ),
    'room_nf_ready': (base['room_companion']!, [room(state: nf(pos: 2538))]),
    'room_nf_guest': (
      base['room_companion']!,
      [room(host: 'u1', state: nf(pos: 2538))],
    ),
    'room_nf_count': (
      base['room_companion']!,
      [
        (t) => room(state: nf(pos: 2538, playing: true, lead: 2900))(t),
        (t) => t.pump(const Duration(milliseconds: 400)),
      ],
    ),
    'room_nf_manual': (base['room_companion']!, [tapText('My time')]),
    'room_tv': (
      base['room_companion']!,
      [tapTip('Change where you’re watching'), tapText('TV')],
    ),
    for (final host in ['u3', 'u1'])
      'room_tv_play_$host': (
        base['room_companion']!,
        [
          tapTip('Change where you’re watching'),
          tapText('TV'),
          room(host: host, state: nf(playing: true, pos: 2538)),
        ],
      ),
    'room_prime': (
      base['room_companion']!,
      [
        room(
          state: PlaybackState(
            mediaId: 'pv:1',
            mediaTitle: 'Panchayat S3 E1',
            playing: false,
            position: 0,
            refTime: 0,
            rate: 1,
            version: 9,
          ),
        ),
      ],
    ),
    'room_empty_host': (
      base['room_synced']!,
      [room(host: 'u3', state: PlaybackState.empty, alone: true)],
    ),
    'room_empty_guest': (
      base['room_synced']!,
      [room(state: PlaybackState.empty)],
    ),
    'room_host_yt': (base['room_synced']!, [room(host: 'u3')]),
    'room_hold': (
      base['room_synced']!,
      [
        room(held: ['u2']),
      ],
    ),
    'room_voice_off': (
      base['room_synced']!,
      [
        (t) async {
          t.widget<RoomView>(find.byType(RoomView)).voice!.status.value =
              VoiceStatus.off;
          await t.pump();
        },
      ],
    ),
    'sheet_safety': (
      base['room_companion']!,
      [
        sheet((s) {
          s.creatorId = s.me!.id;
          return PeopleSheet(
            api: api,
            session: s,
            blocks: blocks,
            onPerson: (_) {},
          );
        }),
      ],
    ),
    'sheet_person': (
      base['room_companion']!,
      [
        sheet(
          (_) => PersonSheet(
            api: api,
            blocks: blocks,
            person: aarav,
            roomCode: 'K7Q2MXAB',
            message: 'Snacks ready',
            canRemove: () => true,
          ),
        ),
      ],
    ),
    'sheet_report': (
      base['room_companion']!,
      [
        sheet(
          (_) => ReportSheet(
            api: api,
            person: aarav,
            roomCode: 'K7Q2MXAB',
            message: 'Snacks ready',
          ),
        ),
      ],
    ),
    'blocked': (
      () async => app(
        await testPrefs(),
        BlockedPeopleScreen(
          api: fakeApi({
            'GET /api/blocks': {
              'blocked': [
                {'id': 'u8', 'name': 'Rohan', 'image': null},
                {'id': 'u9', 'name': 'Dev', 'image': null},
              ],
            },
          }),
        ),
      ),
      [],
    ),
    'blocked_empty': (
      () async => app(
        await testPrefs(),
        BlockedPeopleScreen(
          api: fakeApi({
            'GET /api/blocks': {'blocked': <Object>[]},
          }),
        ),
      ),
      [],
    ),
    'room_ended': (
      () async => app(
        await testPrefs(),
        const RoomClosedView(
          reason: RoomClosure.ended,
          title: 'Friday Movie Night',
        ),
      ),
      [],
    ),
    'profile_bottom': (
      base['profile']!,
      [
        (t) async {
          await t.drag(find.byType(Scrollable).first, const Offset(0, -2000));
          await t.pump(const Duration(milliseconds: 800));
        },
      ],
    ),
    'auto_dialog': (base['room_companion']!, [tapText('Follow my Netflix')]),
    'auto_no_access': (
      base['room_companion']!,
      [
        (t) async => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('app.watchparty/media_sync'),
          (_) async => false,
        ),
        tapText('Follow my Netflix'),
        tapText('Continue'),
        (t) async {
          ScaffoldMessenger.of(t.element(find.byType(RoomView)))
              .removeCurrentSnackBar();
          await t.pump(const Duration(milliseconds: 500));
        },
      ],
    ),
    for (final (name, pos) in [('auto_on', 0), ('auto_drift', -9)])
      name: (
        base['room_companion']!,
        [
          (t) async {
            final m = t.binding.defaultBinaryMessenger;
            m.setMockMethodCallHandler(
              const MethodChannel('app.watchparty/media_sync'),
              (_) async => true,
            );
            m.setMockStreamHandler(
              const EventChannel('app.watchparty/media_sync_changes'),
              MockStreamHandler.inline(
                onListen: (_, sink) => sink.success({
                  'state': 'playing',
                  'pos': 2538.0 + pos,
                  'at': DateTime.now().millisecondsSinceEpoch,
                  'speed': 1.0,
                  'canSeek': true,
                  'ad': false,
                }),
              ),
            );
          },
          if (pos != 0) room(host: 'u1', state: nf(playing: true, pos: 2538)),
          tapText('Follow my Netflix'),
          tapText('Continue'),
        ],
      ),
    'room_full': (
      () async => app(
        await testPrefs(),
        const RoomFullView(title: 'Friday Movie Night'),
      ),
      [],
    ),
  };
  final only = Platform.environment['ONLY']?.split(',');
  final size = (Platform.environment['SIZE'] ?? '390x844')
      .split('x')
      .map(double.parse)
      .toList();
  final scale = double.parse(Platform.environment['TEXT'] ?? '1');
  final dpr = double.parse(Platform.environment['DPR'] ?? '2');
  final out = Platform.environment['SHOTS'] ?? '/tmp/shots';
  Directory(out).createSync(recursive: true);
  for (final MapEntry(key: name, value: (build, steps)) in shots.entries) {
    if (only != null && !only.contains(name)) continue;
    testWidgets(name, (t) async {
      t.view.physicalSize = Size(size[0], size[1]) * dpr;
      t.view.devicePixelRatio = dpr;
      t.view.padding = FakeViewPadding(
        top: (size[1] < 480 ? 0 : 40) * dpr,
        bottom: 24 * dpr,
      );
      t.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(t.view.reset);
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      await t.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
      final c = t.element(find.byType(ScaffoldMessenger).first);
      await t.runAsync(() async {
        for (final f in Directory('assets/images').listSync()) {
          await precacheImage(AssetImage(f.path), c);
        }
      });
      final key = GlobalKey();
      await t.pumpWidget(RepaintBoundary(key: key, child: await build()));
      await t.pump(const Duration(milliseconds: 760));
      try {
        for (final s in steps) {
          await s(t);
        }
      } catch (e) {
        // ignore: avoid_print
        print('STEP FAILED $name: ${'$e'.split('\n').first}');
      }
      if (Platform.environment['GUIDES'] == '1') {
        final handle = t.ensureSemantics();
        await t.pump();
        for (final (label, g) in <(String, AccessibilityGuideline)>[
          ('tap size', androidTapTargetGuideline),
          ('label', labeledTapTargetGuideline),
          ('contrast', textContrastGuideline),
        ]) {
          final r = await g.evaluate(t);
          // ignore: avoid_print
          if (!r.passed) print('GUIDE $name | $label | ${r.reason}');
        }
        handle.dispose();
      }
      await t.runAsync(() async {
        final img =
            await (key.currentContext!.findRenderObject()!
                    as RenderRepaintBoundary)
                .toImage(pixelRatio: dpr);
        final data = await img.toByteData(format: ui.ImageByteFormat.png);
        File('$out/$name.png').writeAsBytesSync(data!.buffer.asUint8List());
      });
      await t.pumpWidget(const SizedBox.shrink());
      await t.pump(const Duration(seconds: 10));
    });
  }
}
