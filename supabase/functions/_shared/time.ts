// Time helpers that work in the household time zone.

function partsIn(timeZone: string, instant: Date): Record<string, number> {
  const parts = new Intl.DateTimeFormat("en-US", {
    timeZone,
    hourCycle: "h23",
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
    hour: "2-digit",
    minute: "2-digit",
    second: "2-digit",
  }).formatToParts(instant);
  const out: Record<string, number> = {};
  for (const p of parts) {
    if (p.type !== "literal") out[p.type] = Number(p.value);
  }
  return out;
}

/** Calendar date (YYYY-MM-DD) of an instant in the given zone. */
export function localDate(timeZone: string, instant: Date): string {
  const p = partsIn(timeZone, instant);
  const pad = (n: number, w = 2) => String(n).padStart(w, "0");
  return `${pad(p.year, 4)}-${pad(p.month)}-${pad(p.day)}`;
}

/** Wall-clock time (HH:MM, 24-hour) of an instant in the given zone. */
export function localTime(timeZone: string, instant: Date): string {
  const p = partsIn(timeZone, instant);
  const pad = (n: number) => String(n).padStart(2, "0");
  return `${pad(p.hour)}:${pad(p.minute)}`;
}

/** The instant at which the zone's wall clock reads `date` `time`. */
export function zonedToUtc(timeZone: string, date: string, time: string): Date {
  const wall = new Date(`${date}T${time}:00Z`).getTime();
  const offsetAt = (instant: Date) => {
    const p = partsIn(timeZone, instant);
    return Date.UTC(p.year, p.month - 1, p.day, p.hour, p.minute, p.second) - instant.getTime();
  };
  // Two passes settle the offset across daylight-saving changes.
  let utc = wall - offsetAt(new Date(wall));
  utc = wall - offsetAt(new Date(utc));
  return new Date(utc);
}
