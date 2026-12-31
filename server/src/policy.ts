import { Hono } from "hono";
import type { Env } from "./env";
import { APP_NAME, escapeHtml } from "./links";
import { REPORT_RETENTION_DAYS } from "./safety";

/**
 * Public policy pages linked from the app and the Play Store listing:
 * /privacy, /terms and /child-safety.
 *
 * They answer 503 until POLICY_PUBLISHER and SUPPORT_EMAIL are set, so a page
 * without a real, reachable owner is never published. Keep the wording in step
 * with what the code stores: docs/play-store.md lists where each claim comes
 * from and which Play Console answers repeat it.
 */

/** Change this date whenever the wording below changes. */
export const POLICY_UPDATED = "1 January 2027";

const EMAIL = /^[^\s@<>"']+@[^\s@<>"']+\.[^\s@<>"']+$/;

export interface PolicyOwner {
  publisher: string;
  email: string;
}

/** The named owner of the policies; undefined until both settings are usable. */
export function policyOwner(env: Pick<Env, "POLICY_PUBLISHER" | "SUPPORT_EMAIL">): PolicyOwner | undefined {
  const publisher = (env.POLICY_PUBLISHER ?? "").trim();
  const email = (env.SUPPORT_EMAIL ?? "").trim();
  return publisher && EMAIL.test(email) ? { publisher, email } : undefined;
}

const STYLE = `
:root{color-scheme:dark;--bg:#120b30;--ring:rgba(255,255,255,.14);--fg:#fff8ec;--muted:#d0c8ee;--accent:#ff9db6}
*{box-sizing:border-box}
body{margin:0;font:17px/1.6 system-ui,-apple-system,"Segoe UI",Roboto,sans-serif;background:var(--bg);color:var(--muted)}
main{max-width:720px;margin:0 auto;padding:32px 20px 64px}
h1{font-size:30px;line-height:1.2;margin:0 0 4px}h2{font-size:21px;margin:36px 0 8px}h1,h2,strong,th{color:var(--fg)}
a{color:var(--accent)}li{margin:6px 0}
.scroll{overflow-x:auto}table{border-collapse:collapse;width:100%;min-width:560px}
th,td{text-align:left;vertical-align:top;padding:10px 12px 10px 0;border-bottom:1px solid var(--ring)}
nav{display:flex;flex-wrap:wrap;gap:16px;margin-top:40px;padding-top:20px;border-top:1px solid var(--ring)}
`;

const HEADERS = {
  "content-type": "text/html; charset=utf-8",
  "content-security-policy":
    "default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'",
  "x-content-type-options": "nosniff",
  "referrer-policy": "no-referrer",
  "cache-control": "public, max-age=300",
};

const table = (head: string[], rows: string[][]) =>
  `<div class="scroll"><table><thead><tr>${head.map((h) => `<th scope="col">${h}</th>`).join("")}</tr></thead><tbody>${rows
    .map((r) => `<tr>${r.map((c) => `<td>${c}</td>`).join("")}</tr>`)
    .join("")}</tbody></table></div>`;

/** What outlives an account. /privacy and /delete-account both show this list. */
export const KEPT_AFTER_DELETION = `<ul>
<li>Reports about you, including your name and any reported message, for ${REPORT_RETENTION_DAYS} days from the report, so that deleting an account can’t hide abuse.</li>
<li>Reports you made, for the same time, without your account ID.</li>
<li>Messages you sent in a room you had just left, with your name, until they are 10 minutes old.</li>
<li>Your random account ID for up to two days, so an old sign-in can’t bring the account back.</li>
<li>That same ID, without your name, in a room someone else created, until that room ends.</li>
<li>Technical request logs, for up to 7 days.</li>
<li>Recovery copies of our database and rooms, for up to 30 days. They let us undo a serious fault.</li>
<li>Optional usage events already sent to Google Firebase and crash reports already sent to Sentry. They don’t carry your account ID. Write to us about those.</li>
</ul>
<p>Google Firebase, which handles sign-in, sometimes refuses to delete a sign-in record. The app tells you if that happens. For a guest, a random sign-in ID remains. For a Google account, your email address, name and photo can remain with it. Write to us and we will remove the record.</p>`;

const mailto = (email: string) => `<a href="mailto:${escapeHtml(email)}">${escapeHtml(email)}</a>`;

function privacy({ publisher, email }: PolicyOwner): string {
  const owner = escapeHtml(publisher);
  return `
<p>${APP_NAME} lets friends watch together from their own phones. ${owner} runs it and decides how your data is used. This page lists what is collected, why, and how to remove it.</p>
<p><strong>In short:</strong> no ads, no sale of data, no recording of calls, and chat is deleted from our server within 10 minutes unless someone reports a message. Recovery copies last longer, as explained below.</p>

<h2>What we collect and why</h2>
${table(
  ["Data", "Why", "How long"],
  [
    ["Account ID, display name and, with Google sign-in, your email address and profile photo", "To sign you in and show friends who you are. Guests get an account ID and choose a name.", "Until you delete your account"],
    ["Rooms you create: code, name, chosen service and time", "To open the room and let people join", "Until you delete your account"],
    ["What the room is playing: title or video, position, who holds the remote and, in a live match, how far behind each person’s screen runs. For your own video file: the name the host gives it and its length. The file itself stays on your phone.", "To keep everyone at the same moment", "The latest state is kept with the room"],
    ["<strong>Off unless you turn it on, Android only:</strong> play state, position, playback speed and whether skipping is allowed, read from Netflix, JioHotstar or SonyLIV", "To keep that app in step with the room", "Checked on your phone while you follow. If you host, your play state and position become the room’s. If you’re a guest, your position is sent to the room about every 10 seconds and is not saved on our server."],
    ["Friends, friend code, the room you are in now and when you were last in one", "To show friends when you are watching. Accepted friends can see this.", "Until you remove the friend or delete your account"],
    ["Chat messages and reactions", "To deliver them to people in the room, and to show anyone whose phone drops out what they missed", "Messages are kept on our server for up to 10 minutes, or longer if someone reports one. Reactions are not saved. Phones in the room show recent messages until they leave."],
    ["Voice, only while you are in a call with the microphone on", "To carry your voice to people in the room", "Not recorded"],
    ["Notification token for your phone", "To deliver invites. Collected only if you allow notifications.", "Until you sign out, delete your account or the token expires"],
    ["Short logs of invites sent and calls joined", "To prevent spam and overuse", "Up to two days"],
    ["Technical request logs, which can include your IP address, phone type and the address requested, such as a link with a room code", "To keep the service working and secure", "Up to 7 days"],
    ["Reports you send: who and what you reported, the room, your reason and any message text or details", "To review abuse and keep people safe", `${REPORT_RETENTION_DAYS} days`],
    ["<strong>Off unless you turn it on</strong> in Profile → Optional sharing: usage events, with a random installation number", "To see which features are used", "As set by Google Firebase"],
    ["<strong>Off unless you turn it on</strong> in Profile → Optional sharing: crash reports with the error type, place in the code, phone model, processor and memory, Android and app version, whether the app was open, app sessions, how long creating and finding a room takes, and a random installation number", "To fix problems. Chat, names, email addresses, room codes and error messages are removed on your phone before a report is sent.", "30 days for crash reports and timings. App sessions as set by Sentry."],
  ],
)}
<p>The app does not ask for your location, contacts, photo library or streaming-service passwords.</p>

<h2>Recovery copies</h2>
<p>Cloudflare, which stores our data, keeps a history that lets us restore it after a serious fault. Anything deleted, including chat, can stay in that history for up to 30 days.</p>

<h2>When you delete your account</h2>
<p>Delete your account in the app, or see <a href="/delete-account">how to ask without the app</a>. Guests can do this too. The app deletes your name, picture, friends, notification token, invites, rooms and sign-in record straight away. These remain:</p>
${KEPT_AFTER_DELETION}

<h2>Your permissions</h2>
<ul>
<li><strong>Microphone</strong> is used only for room calls. You can mute or leave at any time.</li>
<li><strong>Notifications</strong> are used for invites and, on Android, for room chat, calls and sync warnings while you use another app. The app works without them.</li>
<li><strong>Notification access</strong> is a separate Android setting, used only if you ask the room to follow Netflix, JioHotstar or SonyLIV. Android requires it before one app can see or control what another is playing. We use it to read the playback details listed above and to play, pause or skip in that app. We do not read your notifications, your messages or the title you are watching.</li>
</ul>
<p>You can withdraw any of these in your phone’s settings. To stop following a streaming app, you can also tap “Stop following” in the room. Withdrawing is as easy as allowing.</p>

<h2>Who else handles the data</h2>
<ul>
<li><strong>Cloudflare</strong> runs our server and database and carries calls.</li>
<li><strong>Google Firebase</strong> handles sign-in, notifications and the optional usage events.</li>
<li><strong>Sentry</strong> (Functional Software, Inc.) receives the optional crash reports, stores them in the EU and is set not to store IP addresses. It can also receive reports of faults in our own server, which hold the error and its place in our code, not your name, account ID, chat or room code.</li>
<li><strong>YouTube</strong> plays videos inside YouTube rooms. YouTube receives data directly from your phone, under the <a href="https://policies.google.com/privacy">Google Privacy Policy</a> and the <a href="https://www.youtube.com/t/terms">YouTube Terms of Service</a>.</li>
</ul>
<p>Netflix and other streaming services open in their own apps under their own policies. Cloudflare, Google and Sentry may process data outside your country. We share data with authorities only when the law requires it.</p>

<h2>Your choices and rights</h2>
<p>You can ask for a copy of your data, correct it, withdraw consent, or name someone to act for you. You can change your name in Profile and delete your account yourself. For anything else, write to ${mailto(email)}. We may ask you to confirm the account is yours. We aim to answer within 30 days and will always answer within 90.</p>
<p>If you are in India and our answer does not resolve your concern, you can complain to the Data Protection Board of India. Elsewhere, you can contact your local data protection authority.</p>

<h2>Age</h2>
<p>${APP_NAME} is for people aged 18 and over. If you believe someone younger has an account, write to us and we will remove it.</p>

<h2>Security</h2>
<p>Data is encrypted while it travels between your phone and our services. If a breach affects your data, we will tell you and the authorities as the law requires.</p>

<h2>Contact</h2>
<p>${owner} · ${mailto(email)}</p>`;
}

function terms({ publisher, email }: PolicyOwner): string {
  return `
<p>These terms are between you and ${escapeHtml(publisher)}, who runs ${APP_NAME}. By using the app, you agree to them.</p>

<h2>Who can use the app</h2>
<p>You must be 18 or older. You are responsible for what happens under your account.</p>

<h2>Watching</h2>
<ul>
<li>${APP_NAME} does not supply films, shows or matches. You need your own access to each streaming service and must follow its terms.</li>
<li>YouTube videos play through YouTube’s player. By using them you also agree to the <a href="https://www.youtube.com/t/terms">YouTube Terms of Service</a>.</li>
<li>If you play your own video file, it must be a copy you are allowed to have.</li>
<li>Do not use the app to copy, record or restream video.</li>
<li>${APP_NAME} is independent. It is not affiliated with or endorsed by Netflix, YouTube, Prime Video, JioHotstar or any other service. Their names belong to their owners.</li>
</ul>

<h2 id="rules">Room rules</h2>
<p>Room names, display names, chat, reactions and voice must not include:</p>
<ul>
<li>sexual content involving a child, or any contact that puts a child at risk</li>
<li>threats, harassment, bullying or encouragement of self-harm</li>
<li>hate or violence aimed at people for who they are</li>
<li>sexual content sent to someone who did not agree to it</li>
<li>someone else’s private information, impersonation, scams or spam</li>
<li>anything illegal, including links to pirated video</li>
</ul>
<p>Report a person or message inside the app, or write to ${mailto(email)}. We review reports and can remove content, limit features or close accounts.</p>

<h2>The service</h2>
<p>The app is provided as it is. Streaming services, networks and phones can cause delays or interruptions, so we cannot promise perfect sync or constant availability. Nothing here removes rights the law gives you.</p>

<h2>Leaving</h2>
<p>You can stop using the app at any time and delete your account. We may update these terms and will change the date above when we do.</p>

<h2>Contact</h2>
<p>${escapeHtml(publisher)} · ${mailto(email)}</p>`;
}

function childSafety({ publisher, email }: PolicyOwner): string {
  return `
<p>${APP_NAME}, run by ${escapeHtml(publisher)}, has zero tolerance for child sexual abuse and exploitation. The app is for people aged 18 and over.</p>

<h2>What is prohibited</h2>
<ul>
<li>Sexual content involving anyone under 18, in any form, including drawn or AI-generated content</li>
<li>Grooming, sextortion, trafficking, or asking a child for sexual contact or images</li>
<li>Praising, excusing or linking to any of this</li>
</ul>

<h2>How to report</h2>
<p>Use the report option inside the app, or write to ${mailto(email)} with “Child safety” in the subject. Do not attach or forward illegal images. Tell us the room code, the person’s name and what happened. If a child is in immediate danger, contact the police first. In India you can also call Childline on 1098 or report at <a href="https://cybercrime.gov.in">cybercrime.gov.in</a>.</p>

<h2>What we do</h2>
<ul>
<li>We review child safety reports before all others.</li>
<li>We remove the content and close the account when we confirm a violation.</li>
<li>We report confirmed child sexual abuse material to the relevant authorities and keep what the law requires.</li>
</ul>

<h2>Child safety contact</h2>
<p>${escapeHtml(publisher)} · ${mailto(email)}</p>`;
}

const PAGES = {
  "/privacy": { title: "Privacy policy", body: privacy },
  "/terms": { title: "Terms of use", body: terms },
  "/child-safety": { title: "Child safety standards", body: childSafety },
} as const;

function render(title: string, body: string): string {
  return `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>${title} · ${APP_NAME}</title>
<meta name="description" content="${title} for the ${APP_NAME} app.">
<style>${STYLE}</style>
</head>
<body>
<main>
<h1>${APP_NAME}: ${title.toLowerCase()}</h1>
<p>Last updated ${POLICY_UPDATED}</p>
${body}
<nav aria-label="Policies"><a href="/privacy">Privacy</a><a href="/terms">Terms</a><a href="/child-safety">Child safety</a></nav>
</main>
</body>
</html>`;
}

export const policy = new Hono<{ Bindings: Env }>();

for (const [path, page] of Object.entries(PAGES)) {
  policy.get(path, (c) => {
    const owner = policyOwner(c.env);
    if (!owner) {
      return new Response("This page is not published yet.", {
        status: 503,
        headers: { ...HEADERS, "content-type": "text/plain; charset=utf-8", "cache-control": "no-store" },
      });
    }
    return new Response(render(page.title, page.body(owner)), { headers: HEADERS });
  });
}
