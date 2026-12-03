// Transcribes dictated audio with OpenAI gpt-4o-transcribe for signed-in users who opted in.
// Set OPENAI_API_KEY as a function secret. It never reaches the apps.
import OpenAI from "npm:openai@7.50.0";
import { createHandler } from "./handler.mjs";

const apiKey = Deno.env.get("OPENAI_API_KEY");
const client = apiKey ? new OpenAI({ apiKey, timeout: 25_000, maxRetries: 0 }) : null;

const supabaseURL = Deno.env.get("SUPABASE_URL") ?? "";
const open = (url: string) => fetch(url, { method: "HEAD" }).then((response) => response.body?.cancel());

Deno.serve(createHandler({
  supabaseURL,
  fetch,
  preconnect: () => Promise.all([open(`${supabaseURL}/rest/v1/`), open("https://api.openai.com/v1/")]),
  createTranscription: client ? (params) => client.audio.transcriptions.create(params) : null,
}));
