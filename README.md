# SyncRoom

Watch together on Android and iPhone in rooms of up to eight people.
For YouTube, one person holds the remote and everyone’s player follows.
For a film in another app, pick a starting time together and press play
on the countdown.

**[Host or join a room](docs/watch-together.md)** · **[Run locally](docs/development.md)** · **[Deploy a Worker](docs/deployment.md)** · **[See test results](docs/device-results.md)**

<p align="center">
  <img src="app/screenshots/out/home.png" width="30%" alt="Home with recent rooms, Join with code and Start party">
  &nbsp;
  <img src="app/screenshots/out/create_room.png" width="30%" alt="Choose a streaming service, name the room and set voice and chat options">
  &nbsp;
  <img src="app/screenshots/out/room_companion.png" width="30%" alt="Watch Together on Netflix with three people, a shared clock at 42 minutes 18 seconds and manual reports">
</p>

*Home, room setup and a companion watch party, rendered with sample data.*

## Try it with a friend

Need the app? [Get an Android test build or set up an iPhone](docs/deployment.md#install-a-test-build).
Use the same server on both phones. Enter a name and choose **Continue as guest**.

1. **Host** — Select **Start party**, choose YouTube and paste a video link.
   Set voice and chat before tapping **Invite**. Share the eight-character
   code, then tap **Launch watch room**.
2. **Guest** — Tap **Join with code**, paste the code or invite link, check the room
   name and tap **Join watch room**. If a link opens in a browser, copy the
   code from the page.
3. **Together** — Have the host pause and seek. The guest’s player should
   follow. Use **Join voice** to talk if the room offers it.

Anyone with the code can join while there’s space. Share it privately.

## Which player do we use?

| What you’re watching | Where it plays | What SyncRoom does |
| --- | --- | --- |
| YouTube | Inside the room | Follows the host’s play, pause and seek actions. Corrects drift on guest phones. Pauses the room while someone’s video is stuck on an ad. |
| [Netflix](docs/watch-together.md#watch-together-on-netflix) | Each person’s own Netflix app | Review a shared title link on Android or [configured iPhones](docs/deployment.md#netflix-sharing-on-iphone), or enter a title manually. Check in, count down, request a pause or catch up privately. Each viewer operates their own player. |
| Prime Video, JioHotstar, Apple TV, Zee5 or SonyLIV | Each person’s own streaming app | Shares a title, countdown and clock. Each viewer controls their own video and can report where they are. |

For example, if one person is four seconds ahead, they can pause their
stream for four seconds. The [companion walkthrough](docs/watch-together.md#watch-in-another-app)
shows how to compare positions and restart together.

## Build and test

The Flutter client lives in [`app/`](app/). A [Cloudflare Worker](server/src/index.ts)
verifies Firebase sign-in, D1 stores account and room records, and a Durable
Object coordinates each room over WebSockets. Voice uses Cloudflare Realtime.

| I want to… | Start here |
| --- | --- |
| Run the app against local services | [Development setup](docs/development.md) — Auth emulator, local D1, Worker and Flutter |
| Change a screen or test a flow | [Flutter guide](app/README.md) — code map, targeted tests and screenshot fixtures |
| Trace a sync or reconnect problem | [How a room works](docs/architecture.md) — message flow, clocks and recovery |
| Configure a deployment | [Deployment guide](docs/deployment.md) — migrations, sign-in, voice, push and [invite links](docs/deployment.md#invite-links) |
| Measure playback and voice on phones | [Phone checklist](docs/phone-test.md) and [device results](docs/device-results.md) |
| Choose the next product change | [Priorities and phone observations](docs/product-roadmap.md) · [Parallel work queue](docs/workflows.md) |
| Decide what’s ready to ship | [Release roadmap](docs/roadmap.md) and [CI runs](https://github.com/ajitpratap0/watch-party/actions/workflows/ci.yml) |

## What still needs testing?

The current milestone is a full watch session on different networks. Each
guest needs a 95th-percentile playback error below 250 ms, and voice should
connect in under two seconds. The [POCO tests](docs/device-results.md) still
miss the voice target. A single host phone can verify microphone release
and playback recovery. Measuring guest drift, two-way speech and echo
requires another participant.

The [CI workflow](.github/workflows/ci.yml) builds a debug Android APK.
Its iOS build is unsigned. See [deployment](docs/deployment.md) for the
signing and service configuration needed on real devices.
