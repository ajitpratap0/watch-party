import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:youtube_player_iframe/youtube_player_iframe.dart';

import '../api/api_client.dart';
import '../sync/party_client.dart';
import 'party_session.dart';
import 'player_sync.dart';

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
  }

  @override
  void dispose() {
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
