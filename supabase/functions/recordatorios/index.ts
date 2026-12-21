// Recordatorio del turno de mañana como notificación de la app (Web Push).
// - GET  → devuelve la clave pública VAPID (la genera la primera vez).
// - POST {tipo:'reserva', turno} → avisa a los hosts que un cliente reservó.
// - POST {tipo:'cambio', para:'host'|'cliente', ...} → alguien movió o canceló una sesión (trigger avisar_cambio).
// - POST {tipo:'diario'} → 21 hs, recordatorio para anotar en el diario.
// - POST → lo llama pg_cron todos los días a las 18:00 (Argentina) con la
//          clave de Vault en x-cron-key; avisa a cada cliente con turno mañana.
import { createClient } from "npm:@supabase/supabase-js@2";
import webpush from "npm:web-push@3.6.7";

const TZ = "America/Argentina/Buenos_Aires";
const DIAS = ["Domingo", "Lunes", "Martes", "Miércoles", "Jueves", "Viernes", "Sábado"];
const CORS = { "Access-Control-Allow-Origin": "*", "Access-Control-Allow-Headers": "authorization, apikey, content-type" };

const json = (data: unknown, status = 200) =>
  new Response(JSON.stringify(data), { status, headers: { ...CORS, "Content-Type": "application/json" } });

const db = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);

async function claves() {
  const { data } = await db.from("push_config").select("public_key, private_key").eq("id", 1).maybeSingle();
  if (data) return data;
  const k = webpush.generateVAPIDKeys();
  await db.from("push_config").upsert({ id: 1, public_key: k.publicKey, private_key: k.privateKey }, { onConflict: "id", ignoreDuplicates: true });
  const { data: d2 } = await db.from("push_config").select("public_key, private_key").eq("id", 1).single();
  return d2!;
}

// Fecha de mañana en Argentina (YYYY-MM-DD).
function manana(): string {
  const hoy = new Intl.DateTimeFormat("en-CA", { timeZone: TZ }).format(new Date());
  const d = new Date(hoy + "T12:00:00Z");
  d.setUTCDate(d.getUTCDate() + 1);
  return d.toISOString().slice(0, 10);
}
const hora = (min: number) => `${String(Math.floor(min / 60)).padStart(2, "0")}:${String(min % 60).padStart(2, "0")}`;

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS });
  const k = await claves();
  if (req.method === "GET") return json({ publicKey: k.public_key });

  const { data: clave } = await db.rpc("recordatorios_clave");
  if (!clave || req.headers.get("x-cron-key") !== clave) return json({ error: "no autorizado" }, 401);
  webpush.setVapidDetails("mailto:contacto@simviosis.com", k.public_key, k.private_key);

  // Aviso al host: un cliente reservó (lo llama el trigger avisar_reserva).
  const body = await req.json().catch(() => ({}));
  if (body?.tipo === "reserva" && body.turno) {
    const { data: t } = await db.from("turnos").select("id, fecha, inicio, nombre, clientes(nombre, email)").eq("id", body.turno).maybeSingle();
    if (!t) return json({ ok: false, motivo: "turno inexistente" });
    // deno-lint-ignore no-explicit-any
    const c: any = Array.isArray(t.clientes) ? t.clientes[0] : t.clientes;
    const quien = (c?.nombre || "").trim() || (c?.email || "").split("@")[0] || "Un cliente";
    const [yy, mm, d0] = t.fecha.split("-").map(Number);
    const cuando = `${DIAS[new Date(Date.UTC(yy, mm - 1, d0)).getUTCDay()]} ${d0}/${mm} a las ${hora(t.inicio)} hs`;
    const payload = JSON.stringify({ title: `Nueva reserva: ${quien}`, body: `${t.nombre} · ${cuando}`, tag: `reserva-${t.id}`, url: "./#host" });
    const { data: hs } = await db.from("push_hosts").select("endpoint, p256dh, auth");
    let enviados = 0;
    for (const s of hs || []) {
      try { await webpush.sendNotification({ endpoint: s.endpoint, keys: { p256dh: s.p256dh, auth: s.auth } }, payload, { TTL: 3600 }); enviados++; }
      catch (e) {
        // deno-lint-ignore no-explicit-any
        const code = (e as any)?.statusCode;
        if (code === 404 || code === 410) await db.from("push_hosts").delete().eq("endpoint", s.endpoint);
      }
    }
    return json({ ok: true, enviados });
  }

  // Cambio o cancelación (Sergio 21/12): del cliente a los hosts, o del host al cliente. Los datos vienen
  // en el pedido porque una sesión eliminada ya no está en la base.
  if (body?.tipo === "cambio" && body.turno) {
    const cuando = (f: string, i: number) => {
      const [yy, mm, d0] = f.split("-").map(Number);
      return `${DIAS[new Date(Date.UTC(yy, mm - 1, d0)).getUTCDay()]} ${d0}/${mm} a las ${hora(i)} hs`;
    };
    const host = body.para === "host", movida = body.que === "movida", antes = cuando(body.fecha_antes, body.inicio_antes);
    const payload = JSON.stringify({
      title: host ? `${body.quien} ${movida ? "cambió" : "canceló"} su sesión` : movida ? "Movimos tu sesión en Simviosis" : "Cancelamos tu sesión en Simviosis",
      body: movida ? `${body.nombre} · Ahora: ${cuando(body.fecha, body.inicio)} (antes: ${antes})` : `${body.nombre} · ${antes}`,
      tag: `cambio-${body.turno}`,
      url: host ? "./#host" : "./",
    });
    const tabla = host ? "push_hosts" : "push_suscripciones";
    const pedido = db.from(tabla).select("endpoint, p256dh, auth");
    const { data: subs } = host ? await pedido : await pedido.eq("cliente_id", body.cliente);
    let enviados = 0;
    for (const s of subs || []) {
      try { await webpush.sendNotification({ endpoint: s.endpoint, keys: { p256dh: s.p256dh, auth: s.auth } }, payload, { TTL: 43200 }); enviados++; }
      catch (e) {
        // deno-lint-ignore no-explicit-any
        const code = (e as any)?.statusCode;
        if (code === 404 || code === 410) await db.from(tabla).delete().eq("endpoint", s.endpoint);
      }
    }
    return json({ ok: true, enviados });
  }

  // Recordatorio del diario (Sergio 20/12): a las 21 hs, a quien lo activó y hoy no anotó.
  if (body?.tipo === "diario") {
    const hoy = new Intl.DateTimeFormat("en-CA", { timeZone: TZ }).format(new Date());
    const { data: cs } = await db.from("clientes").select("id").eq("recordar_diario", true);
    const ids = (cs || []).map((c) => c.id);
    if (!ids.length) return json({ ok: true, avisados: 0 });
    const { data: hechos } = await db.from("diario").select("cliente_id").eq("fecha", hoy).in("cliente_id", ids);
    const ya = new Set((hechos || []).map((x) => x.cliente_id));
    const faltan = ids.filter((id) => !ya.has(id));
    const { data: subs } = faltan.length
      ? await db.from("push_suscripciones").select("endpoint, cliente_id, p256dh, auth").in("cliente_id", faltan)
      : { data: [] };
    const payload = JSON.stringify({ title: "¿Cómo estuvo tu día?", body: "Anotalo en tu diario: con un toque alcanza.", tag: `diario-${hoy}`, url: "./" });
    let avisados = 0;
    for (const s of subs || []) {
      try { await webpush.sendNotification({ endpoint: s.endpoint, keys: { p256dh: s.p256dh, auth: s.auth } }, payload, { TTL: 10800 }); avisados++; }
      catch (e) {
        // deno-lint-ignore no-explicit-any
        const code = (e as any)?.statusCode;
        if (code === 404 || code === 410) await db.from("push_suscripciones").delete().eq("endpoint", s.endpoint);
      }
    }
    return json({ ok: true, hoy, avisados });
  }

  const fecha = manana();
  const { data: turnos, error } = await db.from("turnos")
    .select("id, cliente_id, fecha, inicio, nombre").eq("fecha", fecha).eq("estado", "reservado").order("inicio");
  if (error) return json({ error: error.message }, 500);
  const { data: hechos } = await db.from("recordatorios").select("turno_id, inicio").eq("fecha", fecha).eq("ok", true);
  const ya = new Set((hechos || []).map((r) => `${r.turno_id}|${r.inicio}`));
  const ids = [...new Set((turnos || []).map((t) => t.cliente_id))];
  const { data: subs } = ids.length
    ? await db.from("push_suscripciones").select("endpoint, cliente_id, p256dh, auth").in("cliente_id", ids)
    : { data: [] };

  const [y, m, dd] = fecha.split("-").map(Number);
  const dia = `${DIAS[new Date(Date.UTC(y, m - 1, dd)).getUTCDay()]} ${dd}/${m}`;
  const r = { fecha, avisados: 0, sin_avisos: 0, ya_avisados: 0, fallidos: 0 };

  for (const t of turnos || []) {
    if (ya.has(`${t.id}|${t.inicio}`)) { r.ya_avisados++; continue; }
    const mias = (subs || []).filter((s) => s.cliente_id === t.cliente_id);
    if (!mias.length) { r.sin_avisos++; continue; }
    const payload = JSON.stringify({
      title: "Mañana tenés sesión en Simviosis",
      body: `${dia} a las ${hora(t.inicio)} hs · ${t.nombre}. Si no podés venir, cancelala desde la app.`,
      tag: `turno-${t.id}`,
      url: "./",
    });
    let ok = false;
    const errores: string[] = [];
    for (const s of mias) {
      try {
        await webpush.sendNotification({ endpoint: s.endpoint, keys: { p256dh: s.p256dh, auth: s.auth } }, payload, { TTL: 43200 });
        ok = true;
      } catch (e) {
        // deno-lint-ignore no-explicit-any
        const code = (e as any)?.statusCode;
        errores.push(String(code || e));
        if (code === 404 || code === 410) await db.from("push_suscripciones").delete().eq("endpoint", s.endpoint);
      }
    }
    if (ok) r.avisados++; else r.fallidos++;
    await db.from("recordatorios").insert({ turno_id: t.id, fecha, inicio: t.inicio, ok, detalle: errores.join(", ").slice(0, 500) || null });
  }
  return json({ ok: true, ...r });
});
