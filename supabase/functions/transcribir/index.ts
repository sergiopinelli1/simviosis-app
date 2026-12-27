// Pasa a texto un audio del diario (Sergio 22/12).
// POST con el audio en el cuerpo y la sesión del cliente → { texto }. Con ?idioma=en, el audio es en inglés.
// Usa Whisper en Cloudflare Workers AI, plan gratis: 10.000 neuronas por día (unos 210 minutos de audio).
// Si se pasan, Cloudflare responde error y no cobra. Acá no se guarda ni se registra nada del audio ni del texto.
// Claves en Supabase → Edge Functions → Secrets: CF_ACCOUNT_ID y CF_AI_TOKEN (plantilla "Workers AI": Read y Edit).
// Se publica con verify_jwt = false: la sesión la valida la base (mi_cliente_id), que acepta todos los tipos de firma.
import { createClient } from "npm:@supabase/supabase-js@2";
import { encodeBase64 } from "jsr:@std/encoding@1/base64";

const MAX = 10 * 1024 * 1024; // igual que el bucket 'diario'
const CORS = { "Access-Control-Allow-Origin": "*", "Access-Control-Allow-Headers": "authorization, apikey, content-type, x-client-info" };
const json = (data: unknown, status = 200) =>
  new Response(JSON.stringify(data), { status, headers: { ...CORS, "Content-Type": "application/json" } });

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS });
  if (req.method !== "POST") return json({ error: "método no permitido" }, 405);

  // Solo clientes con sesión iniciada.
  const auth = req.headers.get("authorization") ?? "";
  if (!auth) return json({ error: "no autorizado" }, 401);
  const db = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_ANON_KEY")!, { global: { headers: { Authorization: auth } } });
  const { data: cliente, error } = await db.rpc("mi_cliente_id");
  if (error) console.error("sesion", error.code, error.message);
  if (error || !cliente) return json({ error: "no autorizado", codigo: error?.code ?? null }, 401);

  const cuenta = Deno.env.get("CF_ACCOUNT_ID"), token = Deno.env.get("CF_AI_TOKEN");
  if (!cuenta || !token) return json({ error: "falta configurar" }, 503);

  if (Number(req.headers.get("content-length") ?? 0) > MAX) return json({ error: "audio muy largo" }, 413);
  const audio = new Uint8Array(await req.arrayBuffer());
  if (!audio.length) return json({ error: "falta el audio" }, 400);
  if (audio.length > MAX) return json({ error: "audio muy largo" }, 413);

  // Idioma en que la persona usa la app (?idioma=en); sin aclarar, español.
  const idioma = new URL(req.url).searchParams.get("idioma") === "en" ? "en" : "es";
  const r = await fetch(`https://api.cloudflare.com/client/v4/accounts/${cuenta}/ai/run/@cf/openai/whisper-large-v3-turbo`, {
    method: "POST",
    headers: { Authorization: `Bearer ${token}`, "Content-Type": "application/json" },
    body: JSON.stringify({ audio: encodeBase64(audio), language: idioma, vad_filter: true }),
  });
  const d = await r.json().catch(() => null);
  if (!r.ok || !d?.success) {
    console.error("cloudflare", r.status, JSON.stringify(d?.errors ?? null));
    return json({ error: "no se pudo pasar a texto" }, 502);
  }
  return json({ texto: String(d.result?.text ?? "").trim() });
});
