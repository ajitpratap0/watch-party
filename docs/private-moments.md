# Private moments trial

Both switches default to off and require a debug build. In a test room with
a title loaded, open **Private moments** beside the reaction buttons and tap
**Mark this moment**. The list shows the most recent 32 bookmarks and
suggestions for the current title on this device. Each entry stores only a
whole second and a viewer count. A bookmark has a zero count. Leaving the
room, losing access, switching accounts or changing titles clears the list.
A temporary reconnect keeps saved entries but starts a new reaction window.

| Debug build flags | Behavior |
| --- | --- |
| Neither flag, or only `--dart-define=WP_REACTION_MOMENTS=true` | No collection or button |
| `--dart-define=WP_MOMENTS=true` | Manual bookmarks only |
| `--dart-define=WP_MOMENTS=true --dart-define=WP_REACTION_MOMENTS=true` | Manual bookmarks plus local suggestions |

## What the time means

Times come from the room's calibrated playback clock. Companion times are
estimates because SyncRoom cannot observe the external streaming app.
No media is captured. Marking or viewing a time never sends a command,
moves the player or opens another app. The list is never saved or shared.

Suggestions use accepted room reactions in server order during playback.
The first valid reaction starts a five-second window. A second account
creates a suggestion at the first reaction's position. Further accounts
update its count. Multiple devices using one account count once. A new
roster, playback snapshot, clock reset, foreground transition, local player
interruption or reconnection discards the open window. A fresh clock sample
is required after resume. Calibration must be less than 15 seconds old.
Future, out-of-order and more than two-second-old reactions are ignored.
These conservative cutoffs can miss real moments.

## Relevance decision is pending

Use consenting testers in approved private trials. Start with manual
bookmarks alone. Then enable both flags and ask each viewer to keep marking
their own highlights. Before leaving, compare suggestions with bookmarks on
the device. Count distinct matches within five seconds, missed bookmarks,
useful additional suggestions and nuisance suggestions separately. Include
a sparse room, two devices on one account, a seek and a return from a
companion app. Record only aggregate counts and the viewer's preference.
Keep names, times, titles, reactions, codes and screenshots out of reports.

The coordinator decides whether suggestions help after reviewing the trials.
Keep the manual-only switch if suggestions add little value. Leave both
switches off if neither path helps. Automated tests establish behavior only.
