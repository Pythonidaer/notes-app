/** The name on an audio card. */
export function audioLabel(attrs) {
  return (attrs?.fileName && String(attrs.fileName).trim()) || "Audio clip";
}

/** "Nov 18, 2026 at 5:33 PM", or "" when the timestamp is missing or unreadable. */
export function audioDate(value, locale = undefined) {
  if (!value) return "";
  const date = new Date(value);
  if (Number.isNaN(date.getTime())) return "";
  const day = date.toLocaleDateString(locale, { month: "short", day: "numeric", year: "numeric" });
  const time = date.toLocaleTimeString(locale, { hour: "numeric", minute: "2-digit" });
  return `${day} at ${time}`;
}

/** A short verbatim excerpt for the phone card. Empty when there is no transcript. */
export function phoneAudioPreviewText(value) {
  if (typeof value !== "string") return "";
  const text = value.replace(/\s+/g, " ").trim();
  if (text.length <= 160) return text;
  return `${text.slice(0, 157)}…`;
}

/** "0s", "42s", "3m 5s", "1h 2m". */
export function audioDuration(seconds) {
  if (!Number.isFinite(seconds) || seconds < 0) return "0s";
  const whole = Math.round(seconds);
  const hours = Math.floor(whole / 3600);
  const minutes = Math.floor((whole % 3600) / 60);
  const secs = whole % 60;
  if (hours > 0) return `${hours}h ${minutes}m`;
  if (minutes > 0) return `${minutes}m ${secs}s`;
  return `${secs}s`;
}

/**
 * Node attributes for a new recording sent from Swift, or null when the payload is unusable.
 * New recordings are bare managed file names, so a folder or traversal segment is rejected.
 */
export function newAudioAttributes(payload) {
  let value = payload;
  if (typeof payload === "string") {
    try {
      value = JSON.parse(payload);
    } catch {
      return null;
    }
  }
  if (!value || typeof value !== "object") return null;
  const storagePath = String(value.storagePath ?? "");
  if (!storagePath || storagePath === "." || storagePath === ".." || /[/\\\0]/.test(storagePath)) return null;
  const sizeBytes = Number.isInteger(value.sizeBytes) && value.sizeBytes >= 0 ? value.sizeBytes : null;
  return {
    storagePath,
    fileName: String(value.fileName ?? "").trim() || "New Recording",
    mimeType: String(value.mimeType ?? ""),
    sizeBytes,
    uploadedAt: String(value.uploadedAt ?? ""),
  };
}
