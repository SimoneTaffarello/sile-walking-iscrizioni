-- =====================================================================
-- Sile Walking · App iscrizioni · 06 · Permessi sulle tabelle
-- I progetti Supabase recenti non danno più in automatico i permessi
-- sulle tabelle a "authenticated": li diamo esplicitamente.
-- Le RLS (03) restano il filtro vero su chi vede/scrive cosa.
-- =====================================================================

grant select on public.isc_impostazioni, public.isc_soci, public.isc_dispositivi, public.isc_ospiti,
                public.isc_staff, public.isc_luoghi, public.isc_modelli, public.isc_eventi,
                public.isc_eventi_giorni, public.isc_eventi_foto, public.isc_iscrizioni, public.isc_avvisi,
                public.isc_importazioni, public.isc_registro
  to authenticated;

-- scrittura diretta solo dove esiste una politica per l'admin
grant insert, update, delete on public.isc_impostazioni, public.isc_staff, public.isc_luoghi, public.isc_modelli,
                               public.isc_eventi, public.isc_eventi_giorni, public.isc_eventi_foto, public.isc_avvisi
  to authenticated;
grant insert, update on public.isc_soci to authenticated;
grant update, delete on public.isc_dispositivi, public.isc_ospiti to authenticated;

-- isc_tentativi e la scrittura di isc_iscrizioni: nessun permesso diretto (solo tramite funzioni)
revoke all on public.isc_tentativi from authenticated, anon;
