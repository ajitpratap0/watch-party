# Catching up in room chat

The unread count belongs to the open room on this device. Joining starts
empty. The server sends no backlog. A confirmed chat message counts once by
ID, even if several people send identical text. Drafts, uncertain sends and
local membership notices never enter the count.

After layout, a row counts as seen when at least half its height (or half the
viewport for a taller row) is visible in the active, foreground chat. Cached
rows outside the reversed list's viewport stay unread. **Jump to unread**
moves to the earliest retained unread ID. Intermediate pages traversed by
the jump do not clear skipped messages. New arrivals leave the scroll offset,
keyboard focus and draft alone.

The header shows current host and playback information from the session
when space allows. A moving clock waits for calibration. A gap indicator
warns that messages may be missing after a disconnect or eviction from the
200-message window. The count covers retained messages only. The warning
persists for this session because reconnect cannot prove continuity. Turning
off chat or disposing the session clears the transcript and read state. No
receipts, storage or network calls are added.

## Summary decision

Ship the verified unread controls only. The Android summary trial remains
open. There is no provider dependency, model invocation or summary UI.
The [Android summarization guide](https://developers.google.com/ml-kit/genai/summarization/android)
documents `checkFeatureStatus` and an input limit below 4,000 tokens. Device eligibility and
quality have yet to be demonstrated.

`app/test/recap_contract_test.dart` exercises the unused input builder in
`app/lib/party/recap_input.dart` using a synthetic, closed English
corpus with a fake token counter. It tests one continuous interval of
8–20 recent confirmed unread messages, ephemeral speaker labels, rejection
of unsafe fixtures, hostile text treated as data, and invalidation on
transcript changes. It provides no evidence of real token counts, language
detection, redaction or model behavior.

Before enabling any recap, verify feature status on approved hardware,
measure the full formatted input with the actual provider and fail closed
when eligibility, safety or budget is uncertain. Require an explicit request
and discard output if the account, room, visible interval or request changes.
Evaluate 20 synthetic threads for factual accuracy, omissions, attribution,
unsafe instructions and privacy. Keep verified room facts independent of any
generated text. No hardware or 20-thread result is claimed here.
