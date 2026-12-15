// estimate: turns a description, a photo or both into calories and macros.
//
// POST { entry_id, text?, image_base64?, image_media_type?, mode? }
//
// The app has already inserted the entry with status `estimating`. This
// function asks Claude for the numbers and writes them back, setting status
// to `ready` (or `failed`). The photo is used for this one call and never
// stored. The Anthropic key lives only in this function's secrets.
//
// mode "new"  – first estimate: the entry takes Claude's title, and a time
//               stated in the description ("a sandwich at noon") sets eaten_at.
// mode "edit" – the description was edited: keep the person's wording and
//               the entry's time, refresh only the numbers.

import { Anthropic, askClaude, type Estimate, IMAGE_TYPES, type ImageType } from "../_shared/claude.ts";
import { authenticate, json, requireEnv } from "../_shared/http.ts";
import { localDate, localTime, zonedToUtc } from "../_shared/time.ts";

const round1 = (n: number) => Math.round(n * 10) / 10;
const nonNegative = (n: unknown) => (typeof n === "number" && isFinite(n) && n > 0 ? n : 0);

Deno.serve(async (req) => {
  try {
    if (req.method !== "POST") return json({ error: "method_not_allowed" }, 405);

    const session = await authenticate(req);
    if (!session) return json({ error: "not_signed_in" }, 401);
    const db = session.userClient; // acts as the phone; row-level security applies

    const body = await req.json().catch(() => null);
    const entryId = typeof body?.entry_id === "string" ? body.entry_id : "";
    const text = typeof body?.text === "string" ? body.text.trim().slice(0, 2000) : "";
    const imageData = typeof body?.image_base64 === "string" ? body.image_base64 : "";
    const mediaType = (body?.image_media_type ?? "image/jpeg") as ImageType;
    const mode = body?.mode === "edit" ? "edit" : "new";

    if (!entryId || (!text && !imageData)) return json({ error: "invalid_request" }, 400);
    if (imageData && !IMAGE_TYPES.includes(mediaType)) {
      return json({ error: "invalid_request" }, 400);
    }
    // About 4.5 MB of image. The app sends roughly a tenth of that.
    if (imageData.length > 6_000_000) return json({ error: "image_too_large" }, 413);

    const { data: entry, error: entryError } = await db
      .from("entries")
      .select("id, household_id, eaten_at")
      .eq("id", entryId)
      .maybeSingle();
    if (entryError) throw entryError;
    if (!entry) return json({ error: "entry_not_found" }, 404);

    const { data: household, error: householdError } = await db
      .from("households")
      .select("timezone")
      .eq("id", entry.household_id)
      .single();
    if (householdError) throw householdError;
    const timeZone: string = household.timezone;
    const entryInstant = new Date(entry.eaten_at);

    let estimate: Estimate;
    try {
      estimate = await askClaude(
        text,
        imageData ? { data: imageData, mediaType } : null,
        localTime(timeZone, entryInstant),
      );
    } catch (error) {
      if (error instanceof Anthropic.RateLimitError) {
        console.error("estimate: rate limited by the Claude API");
      } else if (error instanceof Anthropic.APIError) {
        console.error(`estimate: Claude API error ${error.status}: ${error.message}`);
      } else {
        console.error("estimate: could not get an estimate:", error);
      }
      await markFailed(db, entryId);
      return json({ error: "estimate_failed" }, 502);
    }

    const items = (estimate.items ?? []).map((item) => ({
      name: String(item.name),
      quantity: String(item.quantity),
      calories: Math.round(nonNegative(item.calories)),
      protein_g: round1(nonNegative(item.protein_g)),
      carbs_g: round1(nonNegative(item.carbs_g)),
      fat_g: round1(nonNegative(item.fat_g)),
    }));

    if (items.length === 0) {
      // Nothing edible recognised: let the person retry or type numbers in.
      await markFailed(db, entryId);
      return json({ error: "nothing_recognised" }, 422);
    }

    // Totals are the sum of the rows, so the breakdown always adds up.
    const sum = (key: "calories" | "protein_g" | "carbs_g" | "fat_g") =>
      items.reduce((total, item) => total + item[key], 0);

    const update: Record<string, unknown> = {
      status: "ready",
      items,
      calories: Math.round(sum("calories")),
      protein_g: round1(sum("protein_g")),
      carbs_g: round1(sum("carbs_g")),
      fat_g: round1(sum("fat_g")),
    };

    if (mode === "new") {
      const title = String(estimate.title ?? "").trim();
      if (title) update.description = title.slice(0, 200);

      const stated = typeof estimate.eaten_at === "string" ? estimate.eaten_at.trim() : "";
      const match = /^([01]?\d|2[0-3]):([0-5]\d)$/.exec(stated);
      if (match) {
        const time = `${match[1].padStart(2, "0")}:${match[2]}`;
        update.eaten_at = zonedToUtc(timeZone, localDate(timeZone, entryInstant), time)
          .toISOString();
      }
    }

    // Numbers typed in by hand are never overwritten: the write only lands
    // while `edited_manually` is still false.
    const { data: written, error: writeError } = await db
      .from("entries")
      .update(update)
      .eq("id", entryId)
      .eq("edited_manually", false)
      .select("id");
    if (writeError) throw writeError;

    if (!written || written.length === 0) {
      // Edited by hand (or deleted) while we were estimating. Just make sure
      // the row is not left spinning.
      const { error } = await db
        .from("entries")
        .update({ status: "ready" })
        .eq("id", entryId)
        .eq("status", "estimating");
      if (error) throw error;
      return json({ status: "ready", kept_manual_numbers: true });
    }

    return json({ status: "ready" });
  } catch (error) {
    console.error("estimate failed:", error);
    return json({ error: "server_error" }, 500);
  }
});

// deno-lint-ignore no-explicit-any
async function markFailed(db: any, entryId: string): Promise<void> {
  const { error } = await db
    .from("entries")
    .update({ status: "failed" })
    .eq("id", entryId)
    .eq("status", "estimating");
  if (error) console.error("estimate: could not mark entry failed:", error);
}
