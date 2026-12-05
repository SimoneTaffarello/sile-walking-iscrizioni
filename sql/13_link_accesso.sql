-- =====================================================================
-- Sile Walking · App iscrizioni · 13 · Link d'accesso personale
-- 1. Il coordinatore manda a ogni socio, in privato su WhatsApp, un link personale:
--    toccato una volta, collega il telefono al socio (subito attivo, senza scrivere il numero).
--    Il link vale una volta sola e scade se non usato (impostazione invito_ore, default 48 ore, max 7 giorni).
--    Una volta usato, il telefono resta collegato per sempre (come oggi).
-- 2. Chi non è riconosciuto non legge più nulla: allenamenti, uscite, bacheca e luoghi
--    rispondono solo a soci collegati, ospiti (se ammessi) e staff.
-- 3. Entrare scrivendo il numero resta come ripiego, ma ogni nuovo telefono va approvato.
-- =====================================================================

-- Inviti: si salva solo l'impronta (sha256) del codice, mai il codice in chiaro
create table if not exists public.isc_inviti (
  id          uuid primary key default gen_random_uuid(),
  socio_id    uuid not null references public.isc_soci(id) on delete cascade,
  codice_hash text not null unique,
  creato_da   uuid references public.isc_soci(id) on delete set null,
  creato_il   timestamptz not null default now(),
  scade_il    timestamptz not null,
  usato_il    timestamptz,
  usato_da    uuid
);
create index if not exists isc_inviti_socio_idx on public.isc_inviti (socio_id);
alter table public.isc_inviti enable row level security;     -- nessuna regola: si usa solo dalle funzioni
revoke all on public.isc_inviti from anon, authenticated;

insert into public.isc_impostazioni (chiave, valore, pubblica, descrizione) values
  ('invito_ore', '48', false, 'Link d''accesso personale: per quante ore resta valido se non viene usato (1–168)')
on conflict (chiave) do nothing;

-- Ripiego col numero: ogni nuovo telefono va approvato dal coordinatore
update public.isc_impostazioni set valore = '"approvazione_sempre"' where chiave = 'modalita_verifica';

-- ---------------------------------------------------------------------
-- Chi può leggere: soci collegati, ospiti (se ammessi), staff
-- ---------------------------------------------------------------------
create or replace function public.isc__riconosciuto()
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from isc__miei_soci())
      or (isc__mio_ospite() is not null and isc__imp_txt('ospiti_ammessi', 'true') = 'true')
      or isc_e_staff()
$$;

-- ---------------------------------------------------------------------
-- Il coordinatore crea il link per un socio
-- ---------------------------------------------------------------------
create or replace function public.isc_crea_invito(p_socio uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  s       isc_soci;
  v_cod   text := replace(gen_random_uuid()::text, '-', '') || replace(gen_random_uuid()::text, '-', '');
  v_ore   int := least(greatest(isc__imp_int('invito_ore', 48), 1), 168);
  v_scade timestamptz := now() + make_interval(hours => v_ore);
begin
  if not isc_e_admin() then raise exception 'Funzione riservata agli amministratori'; end if;
  select * into s from isc_soci where id = p_socio;
  if not found or not s.attivo then raise exception 'Socio non trovato o non attivo'; end if;

  -- un solo link valido per socio: i precedenti non ancora usati smettono di funzionare
  update isc_inviti set scade_il = now() where socio_id = p_socio and usato_il is null and scade_il > now();
  insert into isc_inviti (socio_id, codice_hash, creato_da, scade_il)
  values (p_socio, encode(sha256(convert_to(v_cod, 'UTF8')), 'hex'), (select isc__miei_soci() limit 1), v_scade);

  return jsonb_build_object('codice', v_cod, 'scade_il', v_scade, 'ore', v_ore,
                            'nome', s.nome, 'telefono', s.telefono);
end $$;

-- ---------------------------------------------------------------------
-- Il socio tocca il link: questo telefono viene collegato e attivato
-- ---------------------------------------------------------------------
create or replace function public.isc_entra_con_invito(p_codice text, p_descrizione text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  i   isc_inviti;
  v_n int;
begin
  if auth.uid() is null then raise exception 'Sessione mancante: ricarica la pagina'; end if;

  -- freno ai tentativi a caso
  select count(*) into v_n from isc_tentativi where auth_uid = auth.uid() and creato_il > now() - interval '1 hour';
  if v_n >= 20 then raise exception 'Troppi tentativi: riprova tra un''ora o chiedi al coordinatore'; end if;

  select * into i from isc_inviti
   where codice_hash = encode(sha256(convert_to(btrim(coalesce(p_codice, '')), 'UTF8')), 'hex')
   for update;
  if not found then
    insert into isc_tentativi (auth_uid, telefono) values (auth.uid(), 'link');
    raise exception 'Link non valido: chiedi al coordinatore di mandartene uno nuovo';
  end if;
  if i.usato_il is not null then
    if i.usato_da = auth.uid() then return isc_io(); end if;   -- lo stesso telefono ritocca il link: va bene
    raise exception 'Questo link è già stato usato. Se non l''hai usato tu, avvisa il coordinatore e chiedi un link nuovo';
  end if;
  if i.scade_il <= now() then raise exception 'Il link è scaduto: chiedi al coordinatore di mandartene uno nuovo'; end if;
  if not exists (select 1 from isc_soci where id = i.socio_id and attivo) then
    raise exception 'Socio non attivo: avvisa il coordinatore';
  end if;

  insert into isc_dispositivi (auth_uid, socio_id, stato, descrizione, approvato_da, approvato_il)
  values (auth.uid(), i.socio_id, 'attivo', left(coalesce(nullif(p_descrizione, ''), 'Telefono') || ' · link personale', 200), i.creato_da, now())
  on conflict (auth_uid, socio_id) do update
    set stato = 'attivo', descrizione = excluded.descrizione, approvato_da = excluded.approvato_da, approvato_il = now();
  update isc_inviti set usato_il = now(), usato_da = auth.uid() where id = i.id;

  return isc_io();
end $$;

-- ---------------------------------------------------------------------
-- Elenco eventi, bacheca, scheda evento: solo per chi è riconosciuto
-- (stesso corpo della versione 11, più il controllo iniziale)
-- ---------------------------------------------------------------------
create or replace function public.isc_elenco_eventi(p_dal date default null, p_al date default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v_dal date := coalesce(p_dal, (now() at time zone 'Europe/Rome')::date);
begin
  if auth.uid() is null then raise exception 'Sessione mancante: ricarica la pagina'; end if;
  if not isc__riconosciuto() then raise exception 'Telefono non riconosciuto'; end if;
  return coalesce((
    select jsonb_agg(isc__evento_json(e) || jsonb_build_object('miei', isc__miei(e.id)) order by e.data_inizio)
      from isc_eventi e
     where e.evento_padre_id is null
       and e.stato in ('in_arrivo', 'pubblicato', 'annullato')
       and (isc__visibile(e) or isc__iscritto_io(e.id))
       and coalesce(e.data_fine, e.data_inizio) >= (v_dal::timestamp at time zone 'Europe/Rome')
       and (p_al is null or e.data_inizio < ((p_al + 1)::timestamp at time zone 'Europe/Rome'))
  ), '[]'::jsonb);
end $$;

create or replace function public.isc_bacheca()
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'Sessione mancante: ricarica la pagina'; end if;
  if not isc__riconosciuto() then raise exception 'Telefono non riconosciuto'; end if;
  return jsonb_build_object(
    'avvisi', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', a.id, 'titolo', a.titolo, 'testo', a.testo, 'immagine_path', a.immagine_path,
               'categoria', a.categoria, 'in_evidenza', a.in_evidenza, 'pubblica_dal', a.pubblica_dal,
               'scade_il', a.scade_il, 'evento_id', a.evento_id)
             order by a.in_evidenza desc, a.ordine, a.pubblica_dal desc)
        from isc_avvisi a
       where a.pubblica_dal <= now() and (a.scade_il is null or a.scade_il > now())), '[]'::jsonb),
    'uscite', coalesce((
      select jsonb_agg(isc__evento_json(e) || jsonb_build_object('miei', isc__miei(e.id)) order by e.data_inizio)
        from isc_eventi e
       where e.tipo = 'uscita' and e.evento_padre_id is null
         and e.stato in ('in_arrivo', 'pubblicato', 'annullato')
         and (isc__visibile(e) or isc__iscritto_io(e.id))
         and coalesce(e.data_fine, e.data_inizio) >= now() - interval '12 hours'), '[]'::jsonb));
end $$;

create or replace function public.isc_evento(p_evento uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  e isc_eventi;
begin
  if auth.uid() is null then raise exception 'Sessione mancante: ricarica la pagina'; end if;
  if not isc__riconosciuto() then raise exception 'Telefono non riconosciuto'; end if;
  select * into e from isc_eventi where id = p_evento;
  if not found or (not isc_e_staff() and not (isc__visibile(e) or isc__iscritto_io(e.id))) then
    raise exception 'Evento non trovato';
  end if;

  return isc__evento_json(e) || jsonb_build_object(
    'miei', isc__miei(e.id),
    'giorni', coalesce((select jsonb_agg(to_jsonb(g) - 'evento_id' order by g.giorno)
                          from isc_eventi_giorni g where g.evento_id = e.id), '[]'::jsonb),
    'foto', coalesce((select jsonb_agg(jsonb_build_object('path', f.path, 'didascalia', f.didascalia) order by f.ordine)
                        from isc_eventi_foto f where f.evento_id = e.id), '[]'::jsonb));
end $$;

-- ---------------------------------------------------------------------
-- Lettura diretta delle tabelle: stessa regola (altrimenti il blocco si aggira)
-- ---------------------------------------------------------------------
drop policy if exists isc_eventi_sel on public.isc_eventi;
create policy isc_eventi_sel on public.isc_eventi for select to authenticated
  using (((stato <> 'bozza' and (visibile_dal is null or visibile_dal <= now())) and (select public.isc__riconosciuto()))
         or (select public.isc_e_staff()));

drop policy if exists isc_avvisi_sel on public.isc_avvisi;
create policy isc_avvisi_sel on public.isc_avvisi for select to authenticated
  using (((pubblica_dal <= now() and (scade_il is null or scade_il > now())) and (select public.isc__riconosciuto()))
         or (select public.isc_e_admin()));

drop policy if exists isc_luoghi_sel on public.isc_luoghi;
create policy isc_luoghi_sel on public.isc_luoghi for select to authenticated
  using ((select public.isc__riconosciuto()));

-- Permessi (stesso schema dei file precedenti)
do $$
declare f record;
begin
  for f in select p.oid::regprocedure as sig, p.proname
             from pg_proc p join pg_namespace n on n.oid = p.pronamespace
            where n.nspname = 'public' and p.proname like 'isc%' and p.proname <> 'isc_ping' loop
    execute format('revoke all on function %s from public, anon, authenticated', f.sig);
    if f.proname not like 'isc\_\_%' or f.proname in ('isc__miei_soci', 'isc__mio_ospite', 'isc__riconosciuto') then
      execute format('grant execute on function %s to authenticated', f.sig);
    end if;
  end loop;
end $$;
grant execute on function public.isc__prendi_notifiche(int), public.isc__push_scadute(text[]),
                          public.isc__segreti_push() to service_role;
