// A second person for the emulator walk: joins a room, says something and waits
// for a reply. Usage: node friend.mjs CODE SAY EXPECT
const [code, say, expected] = process.argv.slice(2);
const server = "127.0.0.1:8787";

async function post(url, body, token) {
  const res = await fetch(url, {
    method: "POST",
    headers: { "content-type": "application/json", ...(token && { authorization: `Bearer ${token}` }) },
    body: JSON.stringify(body),
  });
  if (!res.ok) throw new Error(`${url} answered ${res.status}: ${await res.text()}`);
  return res.json();
}

const timer = setTimeout(() => {
  console.error("No reply from the phone in time");
  process.exit(1);
}, 180_000);

const { idToken } = await post(
  "http://127.0.0.1:9099/identitytoolkit.googleapis.com/v1/accounts:signUp?key=local",
  { returnSecureToken: true },
);
const { ticket } = await post(`http://${server}/api/parties/${code}/ticket`, {}, idToken);
const ws = new WebSocket(`ws://${server}/parties/party-room/${code}?ticket=${ticket}`);
ws.onclose = (e) => {
  console.error(`The room closed the connection: ${e.code}`);
  process.exit(1);
};
ws.onmessage = ({ data }) => {
  const m = JSON.parse(data);
  if (m.t === "welcome") {
    console.log(`joined with ${m.members.length} people`);
    ws.send(JSON.stringify({ t: "chat", text: say }));
  }
  if (m.t === "chat" && m.text === expected) {
    console.log("got the phone's reply");
    clearTimeout(timer);
    process.exit(0);
  }
};
