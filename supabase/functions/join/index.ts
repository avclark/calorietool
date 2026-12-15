// join: checks the household code and maps this phone to a member.
//
// POST { code, display_name, role }  ->  { member, household }
//
// The phone is already signed in anonymously. This is the only place a
// `members` row is created, so a phone without the code can read nothing.

import { authenticate, json, requireEnv, serviceClient } from "../_shared/http.ts";

const HOUSEHOLD_COLUMNS =
  "id, timezone, day_start, day_end, calorie_target, protein_target_g, created_at";

async function sha256Hex(text: string): Promise<string> {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text));
  return Array.from(new Uint8Array(digest), (b) => b.toString(16).padStart(2, "0")).join("");
}

/** Compares two equal-length hex digests without leaking where they differ. */
function sameDigest(a: string, b: string): boolean {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
}

Deno.serve(async (req) => {
  try {
    if (req.method !== "POST") return json({ error: "method_not_allowed" }, 405);

    const session = await authenticate(req);
    if (!session) return json({ error: "not_signed_in" }, 401);

    const body = await req.json().catch(() => null);
    const code = typeof body?.code === "string" ? body.code.trim() : "";
    const displayName = typeof body?.display_name === "string" ? body.display_name.trim() : "";
    const role = body?.role;

    if (!code || !displayName || displayName.length > 40) {
      return json({ error: "invalid_request" }, 400);
    }
    if (role !== "tracked" && role !== "supporter") {
      return json({ error: "invalid_request" }, 400);
    }

    const expectedHash = await sha256Hex(requireEnv("HOUSEHOLD_JOIN_CODE").trim());
    const givenHash = await sha256Hex(code);
    if (!sameDigest(expectedHash, givenHash)) {
      // Slow down guessing.
      await new Promise((resolve) => setTimeout(resolve, 1500));
      return json({ error: "wrong_code" }, 403);
    }

    const admin = serviceClient();

    // There is one household. Create it the first time a phone joins.
    let { data: household, error: householdError } = await admin
      .from("households")
      .select(HOUSEHOLD_COLUMNS)
      .order("created_at", { ascending: true })
      .limit(1)
      .maybeSingle();
    if (householdError) throw householdError;

    if (!household) {
      const created = await admin
        .from("households")
        .insert({ join_code_hash: expectedHash })
        .select(HOUSEHOLD_COLUMNS)
        .single();
      if (created.error) throw created.error;
      household = created.data;
    } else {
      // Keep the stored hash in step if the code secret is changed later.
      const synced = await admin
        .from("households")
        .update({ join_code_hash: expectedHash })
        .eq("id", household.id);
      if (synced.error) throw synced.error;
    }

    const { data: member, error: memberError } = await admin
      .from("members")
      .upsert(
        {
          household_id: household.id,
          auth_user_id: session.user.id,
          display_name: displayName,
          role,
        },
        { onConflict: "auth_user_id" },
      )
      .select("id, household_id, auth_user_id, display_name, role")
      .single();
    if (memberError) throw memberError;

    return json({ member, household });
  } catch (error) {
    console.error("join failed:", error);
    return json({ error: "server_error" }, 500);
  }
});
