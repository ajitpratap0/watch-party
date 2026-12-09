import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:youtube_player_iframe/youtube_player_iframe.dart';

import '../api/api_client.dart';
import '../sync/party_client.dart';
import '../voice/voice_service.dart';
import 'party_session.dart';
import 'player_sync.dart';

/// Shows sync and voice numbers under the player for spike-week phone tests.
/// Turn off with --dart-define=DIAGNOSTICS=false.
const kDiagnostics = bool.fromEnvironment('DIAGNOSTICS', defaultValue: true);

class PartyScreen extends StatefulWidget {
  const PartyScreen({
    super.key,
    required this.api,
    required this.code,
    required this.title,
  });
  final ApiClient api;
  final String code;
  final String title;

  @override
  State<PartyScreen> createState() => _PartyScreenState();
}

class _PartyScreenState extends State<PartyScreen> {
  late final PartySession session;
  late final YoutubePlayerController player;
  late final PlayerSync sync;
  late final CloudflareVoice voice;
  final _chatInput = TextEditingController();
  final _videoInput = TextEditingController();

  @override
  void initState() {
    super.initState();
    session = PartySession(
      widget.code,
      PartyClient(uri: () => widget.api.partySocketUri(widget.code)),
    );
    player = YoutubePlayerController(
      params: const YoutubePlayerParams(
        showFullscreenButton: true,
        strictRelatedVideos: true,
        // YouTube asks embedded players to identify the app; see the plan's YouTube section.
        origin: 'https://watchparty.app',
      ),
    );
    sync = PlayerSync(session, player);
    voice = CloudflareVoice(
      api: widget.api,
      code: widget.code,
      announce: session.sendRaw,
    );
    session.voice = voice;
  }

  Future<void> _toggleVoice() async {
    try {
      switch (voice.status.value) {
        case VoiceStatus.off || VoiceStatus.failed:
          await voice.join();
        case VoiceStatus.live:
          await voice.setMuted(!voice.muted.value);
        case VoiceStatus.joining:
          return;
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Voice didn’t connect: $e')));
    }
  }

  @override
  void dispose() {
    session.voice = null;
    unawaited(voice.dispose());
    sync.dispose();
    session.dispose();
    player.close();
    _chatInput.dispose();
    _videoInput.dispose();
    super.dispose();
  }

  void _loadVideo() {
    final text = _videoInput.text.trim();
    final id =
        YoutubePlayerController.convertUrlToId(text) ??
        (text.length == 11 ? text : null);
    if (id == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('That doesn’t look like a YouTube link')),
      );
      return;
    }
    session.load(id);
    _videoInput.clear();
    FocusScope.of(context).unfocus();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: session,
      builder: (context, _) {
        return Scaffold(
          appBar: AppBar(
            title: Text(widget.title),
            actions: [
              _MicButton(
                voice: voice,
                onTap: _toggleVoice,
                onLongPress: () => voice.leave(),
              ),
              TextButton.icon(
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: widget.code));
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('Party code copied')),
                  );
                },
                icon: const Icon(Icons.copy, size: 16),
                label: Text(widget.code),
              ),
            ],
          ),
          body: Column(
            children: [
              if (session.status != ConnectionStatus.connected)
                const LinearProgressIndicator(minHeight: 2),
              YoutubePlayer(controller: player),
              if (kDiagnostics)
                _Diagnostics(session: session, sync: sync, voice: voice),
              _MembersBar(session: session),
              if (session.isHost)
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                  child: Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _videoInput,
                          decoration: const InputDecoration(
                            hintText: 'Paste a YouTube link',
                            isDense: true,
                          ),
                          onSubmitted: (_) => _loadVideo(),
                        ),
                      ),
                      IconButton(
                        onPressed: _loadVideo,
                        icon: const Icon(Icons.play_circle),
                      ),
                    ],
                  ),
                ),
              Expanded(child: _ChatList(session: session)),
              SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 4, 8),
                  child: Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _chatInput,
                          decoration: const InputDecoration(
                            hintText: 'Say something',
                            isDense: true,
                          ),
                          onSubmitted: (t) {
                            session.sendChat(t);
                            _chatInput.clear();
                          },
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.send),
                        onPressed: () {
                          session.sendChat(_chatInput.text);
                          _chatInput.clear();
                        },
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// Tap: join voice, then mute/unmute. Long press: leave voice.
class _MicButton extends StatelessWidget {
  const _MicButton({
    required this.voice,
    required this.onTap,
    required this.onLongPress,
  });
  final VoiceService voice;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([voice.status, voice.muted]),
      builder: (context, _) {
        final (icon, tip) = switch (voice.status.value) {
          VoiceStatus.off => (Icons.headset_mic_outlined, 'Join voice'),
          VoiceStatus.joining => (Icons.more_horiz, 'Joining voice'),
          VoiceStatus.failed => (
            Icons.error_outline,
            'Voice failed, tap to retry',
          ),
          VoiceStatus.live =>
            voice.muted.value
                ? (Icons.mic_off, 'Unmute (hold to leave voice)')
                : (Icons.mic, 'Mute (hold to leave voice)'),
        };
        return GestureDetector(
          onLongPress: onLongPress,
          child: IconButton(tooltip: tip, icon: Icon(icon), onPressed: onTap),
        );
      },
    );
  }
}

/// One line of numbers for the phone test: drift, round trip, voice.
class _Diagnostics extends StatelessWidget {
  const _Diagnostics({
    required this.session,
    required this.sync,
    required this.voice,
  });
  final PartySession session;
  final PlayerSync sync;
  final VoiceService voice;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([sync.stats, voice.status]),
      builder: (context, _) {
        final s = sync.stats.value;
        final rtt = session.client.clock.bestRttMs;
        final speaking = session.voicePeers.where((p) => !p.muted).length;
        final parts = [
          s.lastMs == null
              ? 'drift –'
              : 'drift ${s.lastMs} ms (p50 ${s.p50Ms}, p95 ${s.p95Ms}, n=${s.samples})',
          'rtt ${rtt ?? '–'} ms',
          'voice ${voice.status.value.name}'
              '${voice.lastJoinMs == null ? '' : ' in ${voice.lastJoinMs} ms'}'
              ' · ${session.voicePeers.length} on mic, $speaking unmuted',
        ];
        return Container(
          width: double.infinity,
          color: Theme.of(context).colorScheme.surfaceContainerHighest,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          child: Text(
            parts.join('  ·  '),
            style: Theme.of(context).textTheme.labelSmall
                ?.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
          ),
        );
      },
    );
  }
}

class _MembersBar extends StatelessWidget {
  const _MembersBar({required this.session});
  final PartySession session;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 48,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        children: [
          for (final m in session.members)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
              child: Chip(
                avatar: m.id == session.hostId
                    ? const Icon(Icons.star, size: 16)
                    : null,
                label: Text(
                  m.id == session.me?.id ? '${m.name} (you)' : m.name,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _ChatList extends StatelessWidget {
  const _ChatList({required this.session});
  final PartySession session;

  @override
  Widget build(BuildContext context) {
    final items = session.chat.reversed.toList();
    return ListView.builder(
      reverse: true,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      itemCount: items.length,
      itemBuilder: (context, i) {
        final m = items[i];
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Text.rich(
            TextSpan(
              children: [
                TextSpan(
                  text: '${m.from.name}  ',
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                TextSpan(text: m.text),
              ],
            ),
          ),
        );
      },
    );
  }
}
