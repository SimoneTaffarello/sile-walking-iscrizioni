-- =====================================================================
-- Sile Walking · App iscrizioni · 11
-- Programmazione mensile dei post (A: pubblica ora · B: esce all'orario)
-- e almanacco del giorno (bozze, proposte dei soci, A + B + rotazione).
-- =====================================================================

-- ---------------------------------------------------------------------
-- Post degli eventi: testo, uscita e ritiro programmati
-- ---------------------------------------------------------------------
alter table public.isc_eventi  add column if not exists messaggio     text;
alter table public.isc_eventi  add column if not exists visibile_dal  timestamptz;   -- null = subito
alter table public.isc_eventi  add column if not exists visibile_fino timestamptz;   -- null = sempre
alter table public.isc_eventi  add column if not exists condiviso_il  timestamptz;   -- condiviso su WhatsApp
alter table public.isc_eventi  add column if not exists avvisato_il   timestamptz;   -- admin avvisato dell'uscita
alter table public.isc_modelli add column if not exists messaggio_modello     text;
alter table public.isc_modelli add column if not exists visibile_giorni_prima int;
alter table public.isc_modelli add column if not exists visibile_ora          time;

-- Il post è visibile ai soci?
create or replace function public.isc__visibile(e public.isc_eventi)
returns boolean language sql stable set search_path = public as $$
  select e.stato in ('in_arrivo', 'pubblicato', 'annullato')
     and (e.visibile_dal is null or e.visibile_dal <= now())
     and (e.visibile_fino is null or e.visibile_fino > now())
$$;

-- Sono iscritto (non cancellato) a questo evento?
create or replace function public.isc__iscritto_io(p_evento uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from isc_iscrizioni i
                  where i.evento_id = p_evento and i.stato <> 'cancellata'
                    and (i.socio_id in (select isc__miei_soci())
                         or (i.ospite_id is not null and i.ospite_id = isc__mio_ospite())))
$$;

-- Segnaposto nei messaggi: {giorno} {data} {ora} {luogo} {ritrovo} {posti} {istruttore} {titolo} {link}
create or replace function public.isc__compila_messaggio(p_tpl text, p_evento uuid)
returns text language plpgsql stable security definer set search_path = public as $$
declare
  e  isc_eventi;
  g  text[] := array['lunedì', 'martedì', 'mercoledì', 'giovedì', 'venerdì', 'sabato', 'domenica'];
  mm text[] := array['gennaio', 'febbraio', 'marzo', 'aprile', 'maggio', 'giugno', 'luglio', 'agosto', 'settembre', 'ottobre', 'novembre', 'dicembre'];
  d  timestamp;
  r  text := p_tpl;
begin
  if p_tpl is null then return null; end if;
  select * into e from isc_eventi where id = p_evento;
  if not found then return p_tpl; end if;
  d := e.data_inizio at time zone 'Europe/Rome';
  r := replace(r, '{giorno}', g[extract(isodow from d)::int]);
  r := replace(r, '{data}', extract(day from d)::int || ' ' || mm[extract(month from d)::int]);
  r := replace(r, '{ora}', to_char(d, 'HH24:MI'));
  r := replace(r, '{luogo}', coalesce((select nome from isc_luoghi where id = e.luogo_id), ''));
  r := replace(r, '{ritrovo}', coalesce(e.ritrovo_testo, ''));
  r := replace(r, '{posti}', coalesce(e.posti::text, 'illimitati'));
  r := replace(r, '{istruttore}', coalesce((select nome || ' ' || cognome from isc_soci where id = e.istruttore_id), ''));
  r := replace(r, '{titolo}', e.titolo);
  r := replace(r, '{link}', isc__imp_txt('link_app', '') || '#/evento/' || e.id);
  return r;
end $$;

-- Crea un allenamento da un modello per una data (null se esiste già o la data non è giusta)
create or replace function public.isc__crea_da_modello(p_modello uuid, p_data date, x jsonb, p_stato text, p_programma boolean)
returns uuid language plpgsql security definer set search_path = public as $$
declare
  m     isc_modelli;
  o     record;
  v_ora time;
  v_lun date;
  v_vis timestamptz;
  v_id  uuid;
begin
  select * into m from isc_modelli where id = p_modello and attivo;
  if not found or extract(isodow from p_data) <> m.giorno_settimana then return null; end if;
  v_lun := p_data - (extract(isodow from p_data)::int - 1);
  if exists (select 1 from isc_eventi where modello_id = m.id and settimana = v_lun) then return null; end if;

  v_ora := coalesce(nullif(x ->> 'ora_inizio', '')::time, m.ora_inizio);
  select * into o from isc__orari_modello(v_lun, m.giorno_settimana, v_ora, m.durata_minuti,
                                          m.apertura_giorni_prima, m.apertura_ora,
                                          m.chiusura_giorni_prima, m.chiusura_ora);
  if p_programma and m.visibile_giorni_prima is not null then
    v_vis := ((p_data - m.visibile_giorni_prima) + coalesce(m.visibile_ora, time '12:00')) at time zone 'Europe/Rome';
  end if;

  insert into isc_eventi (tipo, modello_id, settimana, titolo, tipo_attivita, data_inizio, data_fine,
                          luogo_id, ritrovo_testo, posti, istruttori_occupano_posti, aperto_ospiti,
                          apertura_iscrizioni, chiusura_iscrizioni, stato, istruttore_id,
                          gruppo_alternativo, ripensamento_attivo, locandina_path, visibile_dal, creato_da)
  values ('allenamento', m.id, v_lun, m.nome, m.tipo_attivita, o.inizio, o.fine,
          coalesce(nullif(x ->> 'luogo_id', '')::uuid, m.luogo_id),
          nullif(x ->> 'ritrovo_testo', ''),
          case when x ? 'posti' then nullif(x ->> 'posti', '')::int else m.posti end,
          m.istruttori_occupano_posti, m.aperto_ospiti, o.apertura, o.chiusura, p_stato, m.istruttore_id,
          case when m.gruppo_alternativo is null then null
               else md5(v_lun::text || '|' || lower(btrim(m.gruppo_alternativo)))::uuid end,
          false, m.locandina_path, v_vis, isc__socio_staff())
  returning id into v_id;

  if m.messaggio_modello is not null then
    update isc_eventi set messaggio = isc__compila_messaggio(m.messaggio_modello, v_id) where id = v_id;
  end if;
  return v_id;
end $$;

-- "Pubblica settimana" (subito) ora usa lo stesso nucleo
create or replace function public.isc_pubblica_settimana(p_lunedi date, p_scelte jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  x   jsonb;
  m   isc_modelli;
  v_n int := 0;
begin
  perform isc__richiedi_admin();
  if extract(isodow from p_lunedi) <> 1 then raise exception 'La settimana deve iniziare di lunedì'; end if;
  for x in select * from jsonb_array_elements(coalesce(p_scelte, '[]'::jsonb)) loop
    select * into m from isc_modelli where id = (x ->> 'modello_id')::uuid;
    if not found then continue; end if;
    if isc__crea_da_modello(m.id, p_lunedi + (m.giorno_settimana - 1), x, 'pubblicato', false) is not null then
      v_n := v_n + 1;
    end if;
  end loop;
  perform isc__log('pubblica_settimana', null, jsonb_build_object('settimana', p_lunedi, 'eventi', v_n));
  return jsonb_build_object('creati', v_n);
end $$;

-- "Programma il mese": anteprima di modelli × date e uscite del mese
create or replace function public.isc_anteprima_mese(p_mese date)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v_ini date := date_trunc('month', p_mese)::date;
  v_fin date := (date_trunc('month', p_mese) + interval '1 month - 1 day')::date;
begin
  perform isc__richiedi_admin();
  return jsonb_build_object(
    'allenamenti', coalesce((
      select jsonb_agg(jsonb_build_object(
               'modello_id', m.id, 'nome', m.nome, 'data', g.d, 'ora_inizio', to_char(m.ora_inizio, 'HH24:MI'),
               'luogo', l.nome, 'posti', m.posti, 'spuntato', m.spuntato_di_default,
               'ha_locandina', m.locandina_path is not null, 'ha_messaggio', m.messaggio_modello is not null,
               'evento', case when ev.id is null then null else jsonb_build_object(
                 'id', ev.id, 'stato', ev.stato, 'visibile_dal', ev.visibile_dal,
                 'locandina', ev.locandina_path is not null, 'messaggio', ev.messaggio is not null) end)
             order by g.d, m.ora_inizio, m.ordine)
        from (select d::date as d from generate_series(v_ini, v_fin, interval '1 day') d) g
        join isc_modelli m on m.attivo and m.giorno_settimana = extract(isodow from g.d)
        left join isc_luoghi l on l.id = m.luogo_id
        left join isc_eventi ev on ev.modello_id = m.id and ev.settimana = g.d - (extract(isodow from g.d)::int - 1)), '[]'::jsonb),
    'uscite', coalesce((
      select jsonb_agg(jsonb_build_object('id', e.id, 'titolo', e.titolo, 'data_inizio', e.data_inizio, 'stato', e.stato,
                                          'visibile_dal', e.visibile_dal, 'locandina', e.locandina_path is not null,
                                          'messaggio', e.messaggio is not null) order by e.data_inizio)
        from isc_eventi e
       where e.tipo = 'uscita' and e.evento_padre_id is null
         and e.data_inizio >= v_ini::timestamp at time zone 'Europe/Rome'
         and e.data_inizio < (v_fin + 1)::timestamp at time zone 'Europe/Rome'), '[]'::jsonb));
end $$;

-- Prepara le bozze del mese: p_scelte = [{modello_id, data, ora_inizio?, posti?, luogo_id?, ritrovo_testo?}]
create or replace function public.isc_prepara_mese(p_scelte jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare x jsonb; v_n int := 0;
begin
  perform isc__richiedi_admin();
  for x in select * from jsonb_array_elements(coalesce(p_scelte, '[]'::jsonb)) loop
    if (x ->> 'data')::date < (now() at time zone 'Europe/Rome')::date then continue; end if;
    if isc__crea_da_modello((x ->> 'modello_id')::uuid, (x ->> 'data')::date, x, 'bozza', true) is not null then
      v_n := v_n + 1;
    end if;
  end loop;
  perform isc__log('prepara_mese', null, jsonb_build_object('bozze', v_n));
  return jsonb_build_object('create', v_n);
end $$;

-- Approva/pubblica: p_subito = true → esce adesso (A); false → esce all'orario impostato (B)
create or replace function public.isc_pubblica_eventi(p_ids uuid[], p_subito boolean)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_n int;
begin
  perform isc__richiedi_admin();
  update isc_eventi
     set stato = 'pubblicato',
         visibile_dal = case when p_subito or visibile_dal is null then now() else visibile_dal end,
         avvisato_il = case when p_subito or visibile_dal is null or visibile_dal <= now() then now() else avvisato_il end
   where id = any (p_ids) and stato in ('bozza', 'pubblicato');
  get diagnostics v_n = row_count;
  perform isc__log('pubblica_eventi', null, jsonb_build_object('eventi', v_n, 'subito', p_subito));
  return jsonb_build_object('pubblicati', v_n);
end $$;

-- Post appena usciti, non ancora condivisi su WhatsApp
create or replace function public.isc_da_condividere()
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  perform isc__richiedi_admin();
  return coalesce((
    select jsonb_agg(isc__evento_json(e) order by coalesce(e.visibile_dal, e.creato_il))
      from isc_eventi e
     where isc__visibile(e) and e.stato in ('pubblicato', 'in_arrivo') and e.condiviso_il is null
       and coalesce(e.visibile_dal, e.creato_il) > now() - interval '3 days'
       and e.data_inizio > now()), '[]'::jsonb);
end $$;

create or replace function public.isc_segna_condiviso(p_evento uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  perform isc__richiedi_admin();
  update isc_eventi set condiviso_il = now() where id = p_evento;
end $$;

-- ---------------------------------------------------------------------
-- Funzioni esistenti aggiornate con la visibilità programmata
-- ---------------------------------------------------------------------
create or replace function public.isc__evento_json(e public.isc_eventi)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'id', e.id, 'tipo', e.tipo, 'titolo', e.titolo, 'tipo_attivita', e.tipo_attivita,
    'descrizione', e.descrizione, 'messaggio', e.messaggio, 'data_inizio', e.data_inizio, 'data_fine', e.data_fine,
    'luogo', (select jsonb_build_object('id', l.id, 'nome', l.nome, 'indirizzo', l.indirizzo,
                                        'lat', l.lat, 'lng', l.lng)
                from isc_luoghi l where l.id = e.luogo_id),
    'ritrovo_testo', e.ritrovo_testo, 'posti', e.posti, 'aperto_ospiti', e.aperto_ospiti,
    'quota_testo', e.quota_testo,
    'apertura_iscrizioni', e.apertura_iscrizioni, 'chiusura_iscrizioni', e.chiusura_iscrizioni,
    'visibile_dal', e.visibile_dal, 'visibile_fino', e.visibile_fino, 'condiviso_il', e.condiviso_il,
    'iscrizioni_aperte', e.stato = 'pubblicato'
                         and (e.visibile_dal is null or now() >= e.visibile_dal)
                         and (e.apertura_iscrizioni is null or now() >= e.apertura_iscrizioni)
                         and (e.chiusura_iscrizioni is null or now() < e.chiusura_iscrizioni)
                         and now() < e.data_inizio,
    'stato', e.stato, 'motivo_annullamento', e.motivo_annullamento,
    'gruppo_alternativo', e.gruppo_alternativo,
    'ripensamento_attivo', e.ripensamento_attivo,
    'ripensamento_minuti', coalesce(e.ripensamento_minuti, isc__imp_int('ripensamento_uscite_minuti', 1440)),
    'locandina_path', e.locandina_path,
    'istruttore', (select isc__nome_breve(s.nome, s.cognome) from isc_soci s where s.id = e.istruttore_id),
    'conteggi', isc__conteggi(e.id))
$$;

create or replace function public.isc_elenco_eventi(p_dal date default null, p_al date default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v_dal date := coalesce(p_dal, (now() at time zone 'Europe/Rome')::date);
begin
  if auth.uid() is null then raise exception 'Sessione mancante: ricarica la pagina'; end if;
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

create or replace function public.isc_partecipanti(p_evento uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare e isc_eventi;
begin
  if not exists (select 1 from isc__miei_soci()) and isc__mio_ospite() is null and not isc_e_staff() then
    raise exception 'Telefono non riconosciuto';
  end if;
  select * into e from isc_eventi where id = p_evento;
  if not found or (not isc_e_staff() and not (isc__visibile(e) or isc__iscritto_io(e.id))) then
    raise exception 'Evento non trovato';
  end if;

  return coalesce((
    select jsonb_agg(jsonb_build_object(
             'nome', coalesce(isc__nome_breve(so.nome, so.cognome), isc__nome_breve(o.nome, o.cognome)),
             'ospite', s.ospite_id is not null, 'ruolo', s.ruolo, 'stato', s.stato,
             'posizione', s.posizione, 'sospeso', s.sospeso)
           order by case s.stato when 'istruttore' then 0 when 'confermato' then 1 else 2 end, s.posizione)
      from isc__stati(p_evento) s
      left join isc_soci so on so.id = s.socio_id
      left join isc_ospiti o on o.id = s.ospite_id), '[]'::jsonb);
end $$;

create or replace function public.isc_iscriviti(p_evento uuid, p_ruolo text default 'camminatore',
                                                p_socio uuid default null, p_sposta boolean default false)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_socio  uuid;
  v_osp    uuid;
  v_ruolo  text := 'camminatore';
  e        isc_eventi;
  v_altro  uuid;
  v_titolo text;
begin
  select p.socio_id, p.ospite_id into v_socio, v_osp from isc__persona(p_socio) p;

  select * into e from isc_eventi where id = p_evento for update;
  if not found or e.stato <> 'pubblicato' or not isc__visibile(e) then
    raise exception 'Iscrizioni non disponibili per questo evento';
  end if;
  if e.apertura_iscrizioni is not null and now() < e.apertura_iscrizioni then
    raise exception 'Le iscrizioni aprono %',
      to_char(e.apertura_iscrizioni at time zone 'Europe/Rome', '"il" DD/MM "alle" HH24:MI');
  end if;
  if (e.chiusura_iscrizioni is not null and now() >= e.chiusura_iscrizioni) or now() >= e.data_inizio then
    raise exception 'Le iscrizioni sono chiuse';
  end if;
  if v_osp is not null and not e.aperto_ospiti then raise exception 'Questo evento è riservato ai soci'; end if;

  if p_ruolo = 'istruttore' then
    if v_socio is null or not exists (select 1 from isc_soci where id = v_socio and ruolo = 'istruttore') then
      raise exception 'Solo gli istruttori possono iscriversi come istruttore/accompagnatore';
    end if;
    v_ruolo := 'istruttore';
  end if;

  perform isc__pulisci(p_evento);

  if e.gruppo_alternativo is not null then
    select i.evento_id, ev.titolo into v_altro, v_titolo
      from isc_iscrizioni i join isc_eventi ev on ev.id = i.evento_id
     where ev.gruppo_alternativo = e.gruppo_alternativo and ev.id <> e.id
       and ((v_socio is not null and i.socio_id = v_socio) or (v_osp is not null and i.ospite_id = v_osp))
       and (i.stato = 'attiva' or (i.stato = 'in_sospeso' and i.sospesa_fino_il > now()))
     limit 1;
    if v_altro is not null then
      if not p_sposta then
        raise exception 'ALTERNATIVO:%', v_titolo using hint = v_altro::text;
      end if;
      perform isc__cancella(v_altro, v_socio, v_osp);
    end if;
  end if;

  perform isc__iscrivi(p_evento, v_socio, v_osp, v_ruolo, null);
  if v_osp is not null then update isc_ospiti set ultimo_evento_il = e.data_inizio where id = v_osp; end if;

  return isc__mio(p_evento, v_socio, v_osp) || jsonb_build_object('conteggi', isc__conteggi(p_evento));
end $$;

-- Salite dalla lista d'attesa + avviso all'admin quando un post programmato esce
create or replace function public.isc__prepara_notifiche()
returns void language plpgsql security definer set search_path = public as $$
declare e record; r record;
begin
  for e in select * from isc_eventi
            where stato = 'pubblicato' and data_inizio > now() and data_inizio < now() + interval '45 days' loop
    perform isc__pulisci(e.id);
    for r in select s.stato, s.socio_id, s.ospite_id, i.id as iid, i.stato_notificato
               from isc__stati(e.id) s join isc_iscrizioni i on i.id = s.iscrizione_id loop
      if r.stato_notificato = 'attesa' and r.stato = 'confermato' then
        insert into isc_notifiche (destinatari, socio_id, ospite_id, titolo, corpo, url, tag)
        values ('persona', r.socio_id, r.ospite_id, '🎉 Si è liberato un posto: ci sei!',
                e.titolo || ' · ' || to_char(e.data_inizio at time zone 'Europe/Rome', 'DD/MM "alle" HH24:MI'),
                '#/evento/' || e.id, 'posto-' || e.id);
      end if;
      if r.stato_notificato is distinct from r.stato then
        update isc_iscrizioni set stato_notificato = r.stato where id = r.iid;
      end if;
    end loop;
  end loop;

  with usciti as (
    update isc_eventi set avvisato_il = now()
     where stato = 'pubblicato' and visibile_dal is not null and avvisato_il is null
       and visibile_dal <= now() and visibile_dal > now() - interval '1 day'
    returning id, titolo
  )
  insert into isc_notifiche (destinatari, titolo, corpo, url, tag)
  select 'admin', '📤 Post uscito: ' || u.titolo, 'Ora puoi condividerlo nel gruppo WhatsApp', '#/admin', 'uscito-' || u.id
    from usciti u;
end $$;

-- Le righe degli eventi non ancora usciti non sono visibili ai soci
drop policy if exists isc_eventi_sel on public.isc_eventi;
create policy isc_eventi_sel on public.isc_eventi for select to authenticated
  using ((stato <> 'bozza' and (visibile_dal is null or visibile_dal <= now())) or (select public.isc_e_staff()));

-- ---------------------------------------------------------------------
-- Almanacco del giorno
-- ---------------------------------------------------------------------
create table public.isc_almanacco (
  id               uuid primary key default gen_random_uuid(),
  tipo             text not null default 'detto' check (tipo in ('detto', 'curiosita', 'ricorrenza', 'altro')),
  titolo           text,
  testo            text not null,
  significato      text,
  fonte            text,
  mese             smallint check (mese between 1 and 12),        -- ricorrenza fissa (es. "accadde oggi")
  giorno           smallint check (giorno between 1 and 31),
  data_programmata date,                                           -- B: esce in quel giorno
  stato            text not null default 'bozza' check (stato in ('proposta', 'bozza', 'approvato', 'scartato')),
  proposto_da      uuid references public.isc_soci(id) on delete set null,
  creato_il        timestamptz not null default now(),
  approvato_il     timestamptz,
  ultimo_mostrato  date
);
create table public.isc_almanacco_giorni (
  giorno       date primary key,
  almanacco_id uuid not null references public.isc_almanacco(id) on delete cascade,
  modo         text not null
);
alter table public.isc_almanacco        enable row level security;
alter table public.isc_almanacco_giorni enable row level security;
create policy isc_almanacco_admin on public.isc_almanacco for all to authenticated
  using ((select public.isc_e_admin())) with check ((select public.isc_e_admin()));
grant select, insert, update, delete on public.isc_almanacco to authenticated;

create or replace function public.isc__almanacco_json(a public.isc_almanacco)
returns jsonb language sql stable set search_path = public as $$
  select jsonb_build_object('id', a.id, 'tipo', a.tipo, 'titolo', a.titolo, 'testo', a.testo,
                            'significato', a.significato, 'fonte', a.fonte)
$$;

-- Il contenuto di oggi: scelto a mano (A) › programmato (B) › ricorrenza › rotazione
create or replace function public.isc_almanacco_oggi()
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_oggi date := (now() at time zone 'Europe/Rome')::date;
  a      isc_almanacco;
  v_modo text;
begin
  if auth.uid() is null then return null; end if;
  select al.* into a from isc_almanacco_giorni g join isc_almanacco al on al.id = g.almanacco_id
   where g.giorno = v_oggi and al.stato = 'approvato';
  if found then return isc__almanacco_json(a); end if;

  select * into a from isc_almanacco where stato = 'approvato' and data_programmata = v_oggi order by creato_il limit 1;
  v_modo := 'programmato';
  if not found then
    select * into a from isc_almanacco
     where stato = 'approvato' and data_programmata is null
       and mese = extract(month from v_oggi) and giorno = extract(day from v_oggi)
     order by ultimo_mostrato nulls first limit 1;
    v_modo := 'ricorrenza';
  end if;
  if not found and isc__imp_txt('almanacco_rotazione', 'true') = 'true' then
    select * into a from isc_almanacco
     where stato = 'approvato' and data_programmata is null and mese is null
     order by ultimo_mostrato nulls first, random() limit 1;
    v_modo := 'rotazione';
  end if;
  if not found then return null; end if;

  insert into isc_almanacco_giorni (giorno, almanacco_id, modo) values (v_oggi, a.id, v_modo)
  on conflict (giorno) do update set almanacco_id = excluded.almanacco_id, modo = excluded.modo;
  update isc_almanacco set ultimo_mostrato = v_oggi where id = a.id;
  return isc__almanacco_json(a);
end $$;

-- A: pubblica adesso (sostituisce quello di oggi)
create or replace function public.isc_almanacco_pubblica_oggi(p_id uuid)
returns void language plpgsql security definer set search_path = public as $$
declare v_oggi date := (now() at time zone 'Europe/Rome')::date;
begin
  perform isc__richiedi_admin();
  update isc_almanacco set stato = 'approvato', approvato_il = coalesce(approvato_il, now()), ultimo_mostrato = v_oggi
   where id = p_id and stato <> 'scartato';
  if not found then raise exception 'Contenuto non trovato'; end if;
  insert into isc_almanacco_giorni (giorno, almanacco_id, modo) values (v_oggi, p_id, 'manuale')
  on conflict (giorno) do update set almanacco_id = excluded.almanacco_id, modo = 'manuale';
end $$;

-- Proposta di un socio (va in "Proposte", da approvare)
create or replace function public.isc_almanacco_proponi(p_tipo text, p_titolo text, p_testo text, p_significato text)
returns void language plpgsql security definer set search_path = public as $$
declare v_socio uuid := (select s from isc__miei_soci() s limit 1);
begin
  if v_socio is null then raise exception 'Solo i soci riconosciuti possono proporre'; end if;
  if btrim(coalesce(p_testo, '')) = '' then raise exception 'Scrivi il testo'; end if;
  if char_length(p_testo) > 1500 or char_length(coalesce(p_significato, '')) > 1500 then raise exception 'Testo troppo lungo'; end if;
  if (select count(*) from isc_almanacco where proposto_da = v_socio and creato_il > now() - interval '1 day') >= 5 then
    raise exception 'Hai già fatto 5 proposte oggi: grazie! Riprova domani';
  end if;
  insert into isc_almanacco (tipo, titolo, testo, significato, stato, proposto_da, fonte)
  values (case when p_tipo in ('detto', 'curiosita', 'ricorrenza', 'altro') then p_tipo else 'altro' end,
          nullif(btrim(coalesce(p_titolo, '')), ''), btrim(p_testo), nullif(btrim(coalesce(p_significato, '')), ''),
          'proposta', v_socio,
          'Proposto da ' || (select isc__nome_breve(nome, cognome) from isc_soci where id = v_socio));
end $$;

insert into public.isc_impostazioni (chiave, valore, pubblica, descrizione)
values ('almanacco_rotazione', 'true', false, 'Almanacco: se in un giorno non c''è niente di programmato, mostra a rotazione uno dei contenuti approvati')
on conflict (chiave) do nothing;

-- Permessi
do $$
declare f record;
begin
  for f in select p.oid::regprocedure as sig, p.proname
             from pg_proc p join pg_namespace n on n.oid = p.pronamespace
            where n.nspname = 'public' and p.proname like 'isc%' and p.proname <> 'isc_ping' loop
    execute format('revoke all on function %s from public, anon, authenticated', f.sig);
    if f.proname not like 'isc\_\_%' or f.proname in ('isc__miei_soci', 'isc__mio_ospite') then
      execute format('grant execute on function %s to authenticated', f.sig);
    end if;
  end loop;
end $$;
grant execute on function public.isc__prendi_notifiche(int), public.isc__push_scadute(text[]),
                          public.isc__segreti_push() to service_role;
