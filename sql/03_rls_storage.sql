-- =====================================================================
-- Sile Walking · App iscrizioni · 03 · Sicurezza (RLS) e Storage
-- Regola generale: senza una politica esplicita nessuno legge né scrive.
-- Iscrizioni e dispositivi si scrivono solo tramite le funzioni (02).
-- =====================================================================

alter table public.isc_impostazioni  enable row level security;
alter table public.isc_soci          enable row level security;
alter table public.isc_dispositivi   enable row level security;
alter table public.isc_ospiti        enable row level security;
alter table public.isc_staff         enable row level security;
alter table public.isc_tentativi     enable row level security;
alter table public.isc_luoghi        enable row level security;
alter table public.isc_modelli       enable row level security;
alter table public.isc_eventi        enable row level security;
alter table public.isc_eventi_giorni enable row level security;
alter table public.isc_eventi_foto   enable row level security;
alter table public.isc_iscrizioni    enable row level security;
alter table public.isc_avvisi        enable row level security;
alter table public.isc_importazioni  enable row level security;
alter table public.isc_registro      enable row level security;

-- Nessun accesso per chi non ha nemmeno la sessione anonima
revoke all on public.isc_impostazioni, public.isc_soci, public.isc_dispositivi, public.isc_ospiti,
              public.isc_staff, public.isc_tentativi, public.isc_luoghi, public.isc_modelli,
              public.isc_eventi, public.isc_eventi_giorni, public.isc_eventi_foto, public.isc_iscrizioni,
              public.isc_avvisi, public.isc_importazioni, public.isc_registro
  from anon;

-- Impostazioni: quelle "pubbliche" le leggono tutti, il resto solo l'admin
create policy isc_imp_sel   on public.isc_impostazioni for select to authenticated
  using (pubblica or (select public.isc_e_admin()));
create policy isc_imp_admin on public.isc_impostazioni for all to authenticated
  using ((select public.isc_e_admin())) with check ((select public.isc_e_admin()));

-- Soci: ognuno vede solo sé stesso; lo staff vede tutti; solo l'admin modifica (niente cancellazioni)
create policy isc_soci_sel on public.isc_soci for select to authenticated
  using (id in (select public.isc__miei_soci()) or (select public.isc_e_staff()));
create policy isc_soci_ins on public.isc_soci for insert to authenticated
  with check ((select public.isc_e_admin()));
create policy isc_soci_upd on public.isc_soci for update to authenticated
  using ((select public.isc_e_admin())) with check ((select public.isc_e_admin()));

-- Dispositivi: ognuno vede i propri; l'admin approva/revoca
create policy isc_disp_sel on public.isc_dispositivi for select to authenticated
  using (auth_uid = (select auth.uid()) or (select public.isc_e_admin()));
create policy isc_disp_upd on public.isc_dispositivi for update to authenticated
  using ((select public.isc_e_admin())) with check ((select public.isc_e_admin()));
create policy isc_disp_del on public.isc_dispositivi for delete to authenticated
  using ((select public.isc_e_admin()));

-- Ospiti
create policy isc_osp_sel on public.isc_ospiti for select to authenticated
  using (auth_uid = (select auth.uid()) or (select public.isc_e_staff()));
create policy isc_osp_upd on public.isc_ospiti for update to authenticated
  using ((select public.isc_e_admin())) with check ((select public.isc_e_admin()));
create policy isc_osp_del on public.isc_ospiti for delete to authenticated
  using ((select public.isc_e_admin()));

-- Staff
create policy isc_staff_sel   on public.isc_staff for select to authenticated
  using (socio_id in (select public.isc__miei_soci()) or (select public.isc_e_admin()));
create policy isc_staff_admin on public.isc_staff for all to authenticated
  using ((select public.isc_e_admin())) with check ((select public.isc_e_admin()));

-- isc_tentativi: nessuna politica = nessun accesso diretto

-- Luoghi: leggibili da tutti; li gestisce l'admin
create policy isc_luoghi_sel   on public.isc_luoghi for select to authenticated using (true);
create policy isc_luoghi_admin on public.isc_luoghi for all to authenticated
  using ((select public.isc_e_admin())) with check ((select public.isc_e_admin()));

-- Modelli: staff in lettura, admin in scrittura
create policy isc_modelli_sel   on public.isc_modelli for select to authenticated
  using ((select public.isc_e_staff()));
create policy isc_modelli_admin on public.isc_modelli for all to authenticated
  using ((select public.isc_e_admin())) with check ((select public.isc_e_admin()));

-- Eventi e dettagli: visibili se non in bozza; admin in scrittura
create policy isc_eventi_sel   on public.isc_eventi for select to authenticated
  using (stato <> 'bozza' or (select public.isc_e_staff()));
create policy isc_eventi_admin on public.isc_eventi for all to authenticated
  using ((select public.isc_e_admin())) with check ((select public.isc_e_admin()));

create policy isc_giorni_sel   on public.isc_eventi_giorni for select to authenticated
  using (exists (select 1 from public.isc_eventi e where e.id = evento_id));
create policy isc_giorni_admin on public.isc_eventi_giorni for all to authenticated
  using ((select public.isc_e_admin())) with check ((select public.isc_e_admin()));

create policy isc_foto_sel   on public.isc_eventi_foto for select to authenticated
  using (exists (select 1 from public.isc_eventi e where e.id = evento_id));
create policy isc_foto_admin on public.isc_eventi_foto for all to authenticated
  using ((select public.isc_e_admin())) with check ((select public.isc_e_admin()));

-- Iscrizioni: ognuno vede le proprie righe, lo staff tutte. Scrittura solo via funzioni.
create policy isc_iscr_sel on public.isc_iscrizioni for select to authenticated
  using (socio_id in (select public.isc__miei_soci())
         or ospite_id = (select public.isc__mio_ospite())
         or (select public.isc_e_staff()));

-- Avvisi: pubblicati e non scaduti; l'admin vede e gestisce tutto
create policy isc_avvisi_sel   on public.isc_avvisi for select to authenticated
  using ((pubblica_dal <= now() and (scade_il is null or scade_il > now())) or (select public.isc_e_admin()));
create policy isc_avvisi_admin on public.isc_avvisi for all to authenticated
  using ((select public.isc_e_admin())) with check ((select public.isc_e_admin()));

-- Registri: solo admin in lettura
create policy isc_import_sel   on public.isc_importazioni for select to authenticated using ((select public.isc_e_admin()));
create policy isc_registro_sel on public.isc_registro     for select to authenticated using ((select public.isc_e_admin()));

-- ---------------------------------------------------------------------
-- Storage: bucket pubblico in lettura (locandine, foto, immagini avvisi),
-- scrittura solo admin. Massimo 3 MB per file, solo immagini.
-- ---------------------------------------------------------------------
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('isc-media', 'isc-media', true, 3145728, array['image/webp', 'image/jpeg', 'image/png'])
on conflict (id) do nothing;

create policy isc_media_sel on storage.objects for select to authenticated
  using (bucket_id = 'isc-media' and (select public.isc_e_admin()));
create policy isc_media_ins on storage.objects for insert to authenticated
  with check (bucket_id = 'isc-media' and (select public.isc_e_admin()));
create policy isc_media_upd on storage.objects for update to authenticated
  using (bucket_id = 'isc-media' and (select public.isc_e_admin()))
  with check (bucket_id = 'isc-media' and (select public.isc_e_admin()));
create policy isc_media_del on storage.objects for delete to authenticated
  using (bucket_id = 'isc-media' and (select public.isc_e_admin()));
