import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/party/companion_room.dart';
import 'package:watch_party/sync/protocol.dart';

import 'support/harness.dart';

class _Session extends FakeSession {
  final sent = <String>[];
  @override
  int serverNow() => 0;
  @override
  void countdown([double? pos]) => sent.add('countdown $pos');
  @override
  void pause(double pos) => sent.add('pause $pos');
  @override
  void reportPosition(double pos) => sent.add('at $pos');
}

void main() {
  testWidgets('large phone text keeps companion clock and controls usable', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.75;
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final prefs = await testPrefs();
    final session = _Session();
    const me = Member(id: 'host', name: 'Host');
    session.show(
      members: const [me],
      me: me,
      host: me.id,
      state: const PlaybackState(
        mediaId: 'nf:80100172',
        mediaTitle: 'A title',
        playing: true,
        position: 754,
        refTime: 0,
        rate: 1,
        version: 1,
      ),
    );
    await tester.pumpWidget(
      app(prefs, Scaffold(body: CompanionPanel(session: session))),
    );
    expect(tester.takeException(), isNull);
    expect(find.text('HOST • PLAYING'), findsOneWidget);
    expect(find.byKey(const ValueKey('host-clock')), findsOneWidget);
    await tester.tap(find.text('+10'));
    await tester.pump();
    await tester.tap(find.text('I’m here'));
    await tester.tap(find.textContaining('Start 3-2-1'));
    await tester.pump();
    await tester.tap(find.byTooltip('Pause room clock'));
    expect(session.sent, ['at 764.0', 'countdown 764.0', 'pause 754.0']);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    session.dispose();
  });
}
