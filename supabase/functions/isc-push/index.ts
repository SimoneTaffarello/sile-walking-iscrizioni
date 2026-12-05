// Sile Walking · Edge Function "isc-push"
// Chiamata ogni minuto dal database (pg_cron), solo se ci sono notifiche in coda,
// con l'intestazione x-cron-secret. Prende le notifiche e le spedisce come Web Push.
// Le chiavi (VAPID e segreto) stanno nel Vault del database e si leggono con la chiave di servizio.
// Non cancella nulla: le chat restano in archivio.
import webpush from "npm:web-push@3.6.7";
import { createClient } from "npm:@supabase/supabase-js@2";

const sb = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, {
  auth: { persistSession: false },
});

let segreti: Record<string, string> | null = null;
async function leggiSegreti() {
  if (!segreti) {
    const { data, error } = await sb.rpc("isc__segreti_push");
    if (error) throw new Error(error.message);
    segreti = data as Record<string, string>;
    webpush.setVapidDetails(segreti.isc_vapid_subject, segreti.isc_vapid_public, segreti.isc_vapid_private);
  }
  return segreti;
}

async function invia() {
  const { data: coda, error } = await sb.rpc("isc__prendi_notifiche", { p_limite: 200 });
  if (error) throw new Error(error.message);
  const scadute: string[] = [];
  let ok = 0, ko = 0;
  await Promise.all((coda ?? []).map(async (n: Record<string, string>) => {
    const payload = JSON.stringify({ titolo: n.titolo, corpo: n.corpo, url: n.url, tag: n.tag });
    try {
      await webpush.sendNotification(
        { endpoint: n.endpoint, keys: { p256dh: n.p256dh, auth: n.chiave_auth } },
        payload,
        { TTL: 60 * 60 * 12, urgency: "high" },
      );
      ok++;
    } catch (e) {
      ko++;
      const s = (e as { statusCode?: number }).statusCode;
      if (s === 404 || s === 410) scadute.push(n.endpoint);   // abbonamento del telefono non più valido
    }
  }));
  if (scadute.length) await sb.rpc("isc__push_scadute", { p_endpoint: scadute });
  return { inviate: ok, fallite: ko, rimosse: scadute.length };
}

Deno.serve(async (req) => {
  try {
    const s = await leggiSegreti();
    if (req.headers.get("x-cron-secret") !== s.isc_cron_secret) return new Response("Non autorizzato", { status: 401 });
    return Response.json(await invia());
  } catch (e) {
    return Response.json({ errore: String((e as Error).message ?? e) }, { status: 500 });
  }
});
