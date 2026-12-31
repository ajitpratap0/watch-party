import { COMPANION_APPS, companionApp } from "./companion";
import { isFileId } from "./protocol";

/** Rooms where everyone plays their own copy of a video file. */
const FILE_APP = "file";

/** Persisted room policy, independent of the current host or connection. */
export interface RoomOptions {
  appId: string;
  chatOn: boolean;
  voiceOn: boolean;
}

const isAppId = (value: unknown): value is string =>
  value === "youtube" || value === FILE_APP || COMPANION_APPS.some((app) => app.appId === value);

/** Only a genuinely empty legacy body bypasses JSON parsing. */
export function parseRoomCreate(raw: string, defaultTitle: string): (RoomOptions & { title: string }) | null {
  let body: unknown;
  try {
    body = raw === "" ? {} : JSON.parse(raw);
  } catch {
    return null;
  }
  if (body === null || typeof body !== "object" || Array.isArray(body)) return null;
  const value = body as Record<string, unknown>;
  if (value.title !== undefined && typeof value.title !== "string") return null;
  if (value.appId !== undefined && !isAppId(value.appId)) return null;
  if (value.chatOn !== undefined && typeof value.chatOn !== "boolean") return null;
  if (value.voiceOn !== undefined && typeof value.voiceOn !== "boolean") return null;
  return {
    title: (typeof value.title === "string" ? value.title : defaultTitle).slice(0, 80),
    appId: typeof value.appId === "string" ? value.appId : "youtube",
    chatOn: typeof value.chatOn === "boolean" ? value.chatOn : true,
    voiceOn: typeof value.voiceOn === "boolean" ? value.voiceOn : true,
  };
}

const mediaApp = (mediaId: string): string =>
  isFileId(mediaId) ? FILE_APP : companionApp(mediaId)?.appId ?? "youtube";

/** Existing rooms default to enabled chat/voice; loaded media determines the current app. */
export function roomOptions(meta: Partial<RoomOptions> | null, mediaId: string | null): RoomOptions {
  return {
    appId: mediaId !== null ? mediaApp(mediaId) : meta?.appId ?? "youtube",
    chatOn: meta?.chatOn ?? true,
    voiceOn: meta?.voiceOn ?? true,
  };
}
