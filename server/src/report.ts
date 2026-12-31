import { createStackParser, createTransport } from "@sentry/core";
import { nodeStackLineParser, ServerRuntimeClient } from "@sentry/core/server";
import type { Env } from "./env";

/** The same error at the same place is sent at most this often, to stay inside the free quota. */
const REPEAT_MS = 60_000;
const MAX_REMEMBERED = 100;
const stackParser = createStackParser(nodeStackLineParser());
const lastSent = new Map<string, number>();

type ReportEnv = Pick<Env, "SENTRY_DSN" | "WP_ANDROID_BETA">;
type Waiter = Pick<ExecutionContext, "waitUntil">;

/**
 * Send an unexpected server error to Sentry. A no-op without SENTRY_DSN.
 *
 * Only what is listed here leaves the server: the error type, code locations
 * and a fixed `where` label. Error messages can quote what someone typed, a name or a
 * room code, so they stay in the Worker's own logs. The exception is D1's
 * `D1_ERROR:` text, which names tables and columns but never bound values.
 * Never throws and never delays a response.
 */
export function report(env: ReportEnv, ctx: Waiter, where: string, error: unknown, now = Date.now()): void {
  if (!env.SENTRY_DSN) return;
  try {
    const type = error instanceof Error ? error.name : typeof error;
    const key = `${where}:${type}`;
    if (now - (lastSent.get(key) ?? -Infinity) < REPEAT_MS) return;
    if (lastSent.size >= MAX_REMEMBERED) lastSent.clear();
    lastSent.set(key, now);
    const client = new ServerRuntimeClient({
      dsn: env.SENTRY_DSN,
      environment: env.WP_ANDROID_BETA === "true" ? "beta" : "production",
      platform: "javascript",
      stackParser,
      transport: (options) =>
        createTransport(options, async (request) => {
          const res = await fetch(options.url, { method: "POST", body: request.body, headers: options.headers });
          await res.body?.cancel();
          return { statusCode: res.status };
        }),
      integrations: [],
    });
    const message = error instanceof Error && error.message.startsWith("D1_ERROR:") ? error.message.slice(0, 200) : undefined;
    client.captureEvent({
      level: "error",
      tags: { where },
      exception: { values: [{ type, value: message, stacktrace: { frames: frames(error) } }] },
    });
    ctx.waitUntil(Promise.resolve(client.flush(2000)).then(() => client.dispose()).catch(() => undefined));
  } catch {
    console.error("sending an error report failed");
  }
}

/** Function and position of each stack line. The message comes first and may span lines, so it is cut off as a whole. */
function frames(error: unknown) {
  if (!(error instanceof Error) || !error.stack) return [];
  const start = error.stack.indexOf(error.message);
  if (start < 0) return [];
  return stackParser(error.stack.slice(start + error.message.length)).map(({ function: fn, filename, lineno, colno, in_app }) => ({
    function: fn,
    filename,
    lineno,
    colno,
    in_app,
  }));
}
