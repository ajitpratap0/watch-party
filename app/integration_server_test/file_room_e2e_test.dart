// Run against the local Worker and Auth emulator; see party_e2e_test.dart.
@Tags(['e2e'])
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:watch_party/api/api_client.dart';
import 'package:watch_party/files/file_sync.dart';

import '../test/support/files.dart';
import 'companion_reports_e2e_test.dart' show connect;
import 'party_e2e_test.dart' show emulatorGuest, until;

void main() {
  final base = Platform.environment['WP_API'];
  final emulator = Platform.environment['WP_AUTH_EMULATOR'] ?? '127.0.0.1:9099';
  final watch = Stopwatch()..start();
  int clock() => watch.elapsedMilliseconds;

  test('two copies of a file follow one room', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    HttpOverrides.global = null;
    final url = Uri.parse(base!);
    final owner = ApiClient(base: url, token: await emulatorGuest(emulator));
    final viewer = ApiClient(base: url, token: await emulatorGuest(emulator));
    final party = await owner.createParty(title: 'Film', appId: 'file');
    expect(party.appId, 'file');
    final host = connect(owner, party.id);
    await until(() => host.ready && host.isHost);
    final guest = connect(viewer, party.id);
    await until(() => guest.ready && host.members.length == 2);
    host.load('file:7200000-abc123', title: 'Goa trip');
    await until(
      () => [
        host,
        guest,
      ].every((s) => s.state.mediaTitle == 'Goa trip' && s.clockReady),
      what: 'both phones got the video and measured the clock',
    );
    expect(guest.appId, 'file');

    // The guest's phone is slower to jump than the host's.
    final a = FakeFilePlayer(clock: clock, seekTakes: 100);
    final b = FakeFilePlayer(clock: clock, seekTakes: 600);
    final hostSync = FileSync(host, a);
    final guestSync = FileSync(guest, b);
    addTearDown(hostSync.dispose);
    addTearDown(guestSync.dispose);

    guest.reportPosition(0);
    await until(() => host.positionReports.containsKey(guest.me!.id));

    await hostSync.toggle();
    await until(() => a.playing && b.playing, what: 'both copies play');
    await Future<void>.delayed(const Duration(seconds: 5));
    expect((a.now - b.now).abs(), lessThan(.15));

    hostSync.seek(3600);
    await until(() => a.now > 3600 && b.now > 3600, what: 'both jumped');
    await Future<void>.delayed(const Duration(seconds: 10));
    expect((a.now - b.now).abs(), lessThan(.15));

    await hostSync.toggle();
    expect(a.playing, isFalse);
    await until(() => !b.playing, what: 'the guest paused too');
    await Future<void>.delayed(const Duration(seconds: 1));
    expect((a.now - b.now).abs(), lessThan(.3));
  }, skip: base == null ? 'set WP_API to run' : false);
}
