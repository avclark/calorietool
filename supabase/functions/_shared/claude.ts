// The one place the app talks to the Claude API.

import Anthropic from "npm:@anthropic-ai/sdk@1.21.0";
import { requireEnv } from "./http.ts";

export { Anthropic };

// A current Claude model that accepts images.
const MODEL = "claude-sonnet-5-5";

const SYSTEM_PROMPT = `You estimate the nutrition of food that one person ate, for a shared food log.

You get a short description, a photo of the food, or both. Work out what was eaten and estimate calories, protein, carbohydrate and fat for each food.

Rules:
- Never ask a follow-up question. Always give your best estimate.
- When no amount is given, assume a typical home portion for one adult.
- When a photo and a note are both present, the note corrects or adds to what the photo shows.
- "title" is a short, plain name for what was eaten, in sentence case, such as "Two eggs and buttered toast". Leave out times and filler like "I had".
- "items" has one row per distinct food or drink. "quantity" is the amount you assumed, such as "2 large" or "1 cup".
- Calories are whole numbers. Grams may have one decimal place.
- "eaten_at": if the description states a clock time for when the food was eaten ("at noon", "around 8:30 this morning"), give that time as 24-hour HH:MM. Otherwise null. Do not guess a time from a meal name such as "breakfast".
- If nothing that could be food or drink is described or shown, return an empty "items" list and a title that says so.`;

const OUTPUT_SCHEMA = {
  type: "object",
  properties: {
    title: { type: "string" },
    items: {
      type: "array",
      items: {
        type: "object",
        properties: {
          name: { type: "string" },
          quantity: { type: "string" },
          calories: { type: "integer" },
          protein_g: { type: "number" },
          carbs_g: { type: "number" },
          fat_g: { type: "number" },
        },
        required: ["name", "quantity", "calories", "protein_g", "carbs_g", "fat_g"],
        additionalProperties: false,
      },
    },
    totals: {
      type: "object",
      properties: {
        calories: { type: "integer" },
        protein_g: { type: "number" },
        carbs_g: { type: "number" },
        fat_g: { type: "number" },
      },
      required: ["calories", "protein_g", "carbs_g", "fat_g"],
      additionalProperties: false,
    },
    eaten_at: { anyOf: [{ type: "string" }, { type: "null" }] },
  },
  required: ["title", "items", "totals", "eaten_at"],
  additionalProperties: false,
} as const;

export interface EstimateItem {
  name: string;
  quantity: string;
  calories: number;
  protein_g: number;
  carbs_g: number;
  fat_g: number;
}

export interface Estimate {
  title: string;
  items: EstimateItem[];
  totals: { calories: number; protein_g: number; carbs_g: number; fat_g: number };
  eaten_at: string | null;
}

export const IMAGE_TYPES = ["image/jpeg", "image/png", "image/webp"] as const;
export type ImageType = (typeof IMAGE_TYPES)[number];

export async function askClaude(
  text: string,
  image: { data: string; mediaType: ImageType } | null,
  loggedAtLocal: string,
): Promise<Estimate> {
  const anthropic = new Anthropic({
    apiKey: requireEnv("ANTHROPIC_API_KEY"),
    timeout: 60_000,
    maxRetries: 1,
  });

  const content: Anthropic.Beta.BetaContentBlockParam[] = [];
  if (image) {
    content.push({
      type: "image",
      source: { type: "base64", media_type: image.mediaType, data: image.data },
    });
  }
  const lines = [`Logged at ${loggedAtLocal} local time.`];
  if (text) lines.push(`Description: ${text}`);
  else lines.push("No description was given. Estimate from the photo.");
  content.push({ type: "text", text: lines.join("\n") });

  const response = await anthropic.beta.messages.create({
    model: MODEL,
    max_tokens: 8000,
    system: SYSTEM_PROMPT,
    messages: [{ role: "user", content }],
    output_config: {
      // Logging should take seconds, and this is a small, well-specified job.
      effort: "low",
      format: { type: "json_schema", schema: OUTPUT_SCHEMA },
    },
    // If a safety classifier declines the request, let the API retry it on
    // the recommended fallback model inside the same call.
    betas: ["server-side-fallback-2026-07-01"],
    fallbacks: "default",
  });

  if (response.stop_reason !== "end_turn") {
    throw new Error(`Claude stopped with ${response.stop_reason}`);
  }
  const textBlock = response.content.find((block) => block.type === "text");
  if (!textBlock || textBlock.type !== "text") throw new Error("Claude returned no text");
  return JSON.parse(textBlock.text) as Estimate;
}
