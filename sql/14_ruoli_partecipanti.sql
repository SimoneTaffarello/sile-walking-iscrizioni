-- =====================================================================
-- Sile Walking · App iscrizioni · 14 · Istruttori, accompagnatori e soci
-- 1. Nuovo ruolo "accompagnatore" nell'anagrafica (Socio / Accompagnatore / Istruttore).
-- 2. Come nel sondaggio WhatsApp: istruttori e accompagnatori hanno la loro spunta
--    (iscrizione con ruolo 'istruttore' = "come istruttore/accompagnatore"); l'etichetta viene dall'anagrafica.
-- 3. I nomi dei partecipanti arrivano anche nell'elenco eventi (per vederli senza aprire l'evento).
-- 4. Impostazione nomi_partecipanti: abbreviati (Mario R., default) o completi (Mario Rossi).
-- 5. Numeri per la Giunta: istruttori e accompagnatori contati a parte.
-- Le iscrizioni esistenti restano valide.
-- =====================================================================

-- Ruolo in anagrafica: si aggiunge "accompagnatore"
do $$
declare c text;
begin
  for c in select conname from pg_constraint
            where conrelid = 'public.isc_soci'::regclass and contype = 'c' and pg_get_constraintdef(oid) like '%ruolo%' loop
    execute format('alter table public.isc_soci drop constraint %I', c);
  end loop;
end $$;
alter table public.isc_soci add constraint isc_soci_ruolo_check check (ruolo in ('socio', 'accompagnatore', 'istruttore'));

insert into public.isc_impostazioni (chiave, valore, pubblica, descrizione) values
  ('nomi_partecipanti', '"abbreviati"', true, 'Come i soci vedono i nomi degli iscritti: abbreviati (Mario R.) o completi (Mario Rossi)')
on conflict (chiave) do nothing;

-- Nome mostrato ai soci secondo l'impostazione
create or replace function public.isc__nome_visibile(p_nome text, p_cognome text)
returns text language sql stable security definer set search_path = public as $$
  select case when p_nome is null then null
              when isc__imp_txt('nomi_partecipanti', 'abbreviati') = 'completi' then btrim(p_nome || ' ' || coalesce(p_cognome, ''))
              else isc__nome_breve(p_nome, p_cognome) end
$$;

-- Partecipanti di un evento come li vedono i soci.
-- guida = 'istruttore' / 'accompagnatore' per chi ha usato la spunta di istruttori e accompagnatori
create or replace function public.isc__partecipanti_json(p_evento uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'nome', coalesce(isc__nome_visibile(so.nome, so.cognome), isc__nome_visibile(o.nome, o.cognome)),
           'ospite', s.ospite_id is not null, 'ruolo', s.ruolo,
           'guida', case when s.ruolo = 'istruttore' then case when so.ruolo = 'accompagnatore' then 'accompagnatore' else 'istruttore' end end,
           'stato', s.stato, 'posizione', s.posizione, 'sospeso', s.sospeso)
         order by case when s.stato = 'attesa' then 2 when s.ruolo = 'istruttore' then 0 else 1 end,
                  case when so.ruolo = 'istruttore' then 0 else 1 end, s.posizione), '[]'::jsonb)
    from isc__stati(p_evento) s
    left join isc_soci so on so.id = s.socio_id
    left join isc_ospiti o on o.id = s.ospite_id
$$;

create or replace function public.isc_partecipanti(p_evento uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare e isc_eventi;
begin
  if not isc__riconosciuto() then raise exception 'Telefono non riconosciuto'; end if;
  select * into e from isc_eventi where id = p_evento;
  if not found or (not isc_e_staff() and not (isc__visibile(e) or isc__iscritto_io(e.id))) then
    raise exception 'Evento non trovato';
  end if;
  return isc__partecipanti_json(p_evento);
end $$;


-- Persone di questo telefono: anche gli accompagnatori hanno la seconda spunta
create or replace function public.isc__miei(p_evento uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(x.j), '[]'::jsonb) from (
    select jsonb_build_object('socio_id', s.id, 'nome', s.nome, 'istruttore', s.ruolo in ('istruttore', 'accompagnatore'), 'ruolo_socio', s.ruolo)
           || isc__mio(p_evento, s.id, null) as j
      from isc_soci s where s.id in (select isc__miei_soci())
    union all
    select jsonb_build_object('ospite_id', o.id, 'nome', o.nome, 'istruttore', false)
           || isc__mio(p_evento, null, o.id)
      from isc_ospiti o
     where o.auth_uid = auth.uid() and not exists (select 1 from isc__miei_soci())
  ) x
$$;

-- Iscrizione: la spunta "istruttore/accompagnatore" vale per entrambi i ruoli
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
    if v_socio is null or not exists (select 1 from isc_soci where id = v_socio and ruolo in ('istruttore', 'accompagnatore')) then
      raise exception 'Solo istruttori e accompagnatori possono usare questa spunta';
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

-- Area coordinatore: anche il ruolo in anagrafica
create or replace function public.isc_iscritti_completi(p_evento uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v_tel boolean;
begin
  perform isc__richiedi_staff();
  v_tel := isc_e_admin() or exists (select 1 from isc_eventi
                                     where id = p_evento and istruttore_id in (select isc__miei_soci()));
  return coalesce((
    select jsonb_agg(jsonb_build_object(
             'iscrizione_id', i.id, 'socio_id', i.socio_id, 'ospite', i.ospite_id is not null,
             'nome', coalesce(so.nome, o.nome), 'cognome', coalesce(so.cognome, o.cognome),
             'telefono', case when v_tel then coalesce(so.telefono, o.telefono) end,
             'ruolo', i.ruolo, 'ruolo_socio', so.ruolo, 'stato', coalesce(s.stato, 'cancellata'), 'posizione', s.posizione,
             'sospeso', coalesce(s.sospeso, false), 'sospesa_fino_il', s.sospesa_fino_il,
             'priorita_il', i.priorita_il, 'cancellata_il', i.cancellata_il, 'presente', i.presente,
             'da_staff', i.creata_da is not null)
           order by case coalesce(s.stato, 'cancellata') when 'istruttore' then 0 when 'confermato' then 1
                                                         when 'attesa' then 2 else 3 end,
                    s.posizione, coalesce(so.cognome, o.cognome))
      from isc_iscrizioni i
      left join isc__stati(p_evento) s on s.iscrizione_id = i.id
      left join isc_soci so on so.id = i.socio_id
      left join isc_ospiti o on o.id = i.ospite_id
     where i.evento_id = p_evento), '[]'::jsonb);
end $$;

-- Elenco eventi: con i partecipanti (nomi già pronti per le schede)
create or replace function public.isc_elenco_eventi(p_dal date default null, p_al date default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v_dal date := coalesce(p_dal, (now() at time zone 'Europe/Rome')::date);
begin
  if auth.uid() is null then raise exception 'Sessione mancante: ricarica la pagina'; end if;
  if not isc__riconosciuto() then raise exception 'Telefono non riconosciuto'; end if;
  return coalesce((
    select jsonb_agg(isc__evento_json(e) || jsonb_build_object('miei', isc__miei(e.id), 'partecipanti', isc__partecipanti_json(e.id)) order by e.data_inizio)
      from isc_eventi e
     where e.evento_padre_id is null
       and e.stato in ('in_arrivo', 'pubblicato', 'annullato')
       and (isc__visibile(e) or isc__iscritto_io(e.id))
       and coalesce(e.data_fine, e.data_inizio) >= (v_dal::timestamp at time zone 'Europe/Rome')
       and (p_al is null or e.data_inizio < ((p_al + 1)::timestamp at time zone 'Europe/Rome'))
  ), '[]'::jsonb);
end $$;

-- Importazione Excel: accetta anche "accompagnatore"
create or replace function public.isc__import_valuta(p_righe jsonb)
returns table (riga int, esito text, socio_id uuid, dati jsonb, differenze jsonb, messaggio text)
language plpgsql stable security definer set search_path = public as $$
declare
  x       jsonb;
  v_idx   int;
  v_dati  jsonb;
  v_nome  text;
  v_cogn  text;
  v_tel   text;
  v_ide   text;
  v_nasc  date;
  v_s     isc_soci;
  v_n     int;
  v_diff  jsonb;
  v_chiavi text[] := '{}';
  v_presi uuid[] := '{}';
  v_k     text;
  c       text;
begin
  for x, v_idx in select t.v, t.i::int from jsonb_array_elements(coalesce(p_righe, '[]'::jsonb)) with ordinality t(v, i) loop
    riga := v_idx; socio_id := null; differenze := null; messaggio := null;

    v_nome := btrim(coalesce(x ->> 'nome', ''));
    v_cogn := btrim(coalesce(x ->> 'cognome', ''));
    v_tel  := isc__norm_tel(x ->> 'telefono');
    v_ide  := nullif(btrim(coalesce(x ->> 'id_esterno', '')), '');

    v_dati := jsonb_build_object('nome', v_nome, 'cognome', v_cogn);
    if x ? 'telefono'   then v_dati := v_dati || jsonb_build_object('telefono', v_tel); end if;
    if x ? 'email'      then v_dati := v_dati || jsonb_build_object('email', nullif(lower(btrim(coalesce(x ->> 'email', ''))), '')); end if;
    if x ? 'stagione'   then v_dati := v_dati || jsonb_build_object('stagione', nullif(btrim(coalesce(x ->> 'stagione', '')), '')); end if;
    if v_ide is not null then v_dati := v_dati || jsonb_build_object('id_esterno', v_ide); end if;
    if lower(coalesce(x ->> 'ruolo', '')) in ('socio', 'accompagnatore', 'istruttore') then
      v_dati := v_dati || jsonb_build_object('ruolo', lower(x ->> 'ruolo'));
    end if;
    dati := v_dati;

    if v_nome = '' or v_cogn = '' then
      esito := 'errore'; messaggio := 'Nome o cognome mancante'; return next; continue;
    end if;
    if btrim(coalesce(x ->> 'telefono', '')) <> '' and (v_tel is null or v_tel !~ '^\+[0-9]{8,15}$') then
      esito := 'errore'; messaggio := 'Telefono non valido'; return next; continue;
    end if;
    if x ? 'data_nascita' then
      begin
        v_nasc := isc__data_testo(x ->> 'data_nascita');
      exception when others then
        esito := 'errore'; messaggio := 'Data di nascita non valida: ' || coalesce(x ->> 'data_nascita', ''); return next; continue;
      end;
      v_dati := v_dati || jsonb_build_object('data_nascita', v_nasc);
      dati := v_dati;
    end if;
    v_k := coalesce('E:' || v_ide, 'N:' || lower(v_nome) || '|' || lower(v_cogn) || '|' || coalesce(v_tel, ''));
    if v_k = any (v_chiavi) then
      esito := 'errore'; messaggio := 'Riga doppia nel file'; return next; continue;
    end if;
    v_chiavi := v_chiavi || v_k;

    v_s := null;
    if v_ide is not null then
      select * into v_s from isc_soci s where s.id_esterno = v_ide;
    end if;
    if v_s.id is null then
      select count(*) into v_n from isc_soci s
       where lower(s.nome) = lower(v_nome) and lower(s.cognome) = lower(v_cogn);
      if v_n = 1 then
        select * into v_s from isc_soci s where lower(s.nome) = lower(v_nome) and lower(s.cognome) = lower(v_cogn);
      elsif v_n > 1 then
        esito := 'errore'; messaggio := 'Più soci con lo stesso nome: correggi a mano'; return next; continue;
      end if;
    end if;
    if v_s.id is null and v_tel is not null then
      select * into v_s from isc_soci s
       where s.telefono = v_tel and lower(s.cognome) = lower(v_cogn) limit 1;
    end if;

    if v_s.id is null then
      esito := 'nuovo';
      if v_tel is null then messaggio := 'Senza telefono: non potrà riconoscersi nell''app'; end if;
      return next; continue;
    end if;

    if v_s.id = any (v_presi) then
      esito := 'errore'; messaggio := 'Due righe per lo stesso socio'; return next; continue;
    end if;
    v_presi := v_presi || v_s.id;
    socio_id := v_s.id;

    v_diff := '{}'::jsonb;
    foreach c in array array['nome', 'cognome', 'telefono', 'email', 'stagione', 'id_esterno', 'ruolo', 'data_nascita'] loop
      if v_dati ? c and (v_dati ->> c) is distinct from (to_jsonb(v_s) ->> c) then
        v_diff := v_diff || jsonb_build_object(c, jsonb_build_object('prima', to_jsonb(v_s) -> c, 'dopo', v_dati -> c));
      end if;
    end loop;
    differenze := v_diff;

    if not v_s.attivo then esito := 'riattivato';
    elsif v_diff <> '{}'::jsonb then esito := 'modificato';
    else esito := 'invariato';
    end if;
    return next;
  end loop;

  for v_s in select * from isc_soci s where s.attivo and not (s.id = any (v_presi)) order by s.cognome, s.nome loop
    riga := null; socio_id := v_s.id; differenze := null;
    if exists (select 1 from isc_staff st where st.socio_id = v_s.id and st.attivo) then
      esito := 'staff_assente'; messaggio := 'Membro dello staff: resta attivo';
    else
      esito := 'da_disattivare'; messaggio := null;
    end if;
    dati := jsonb_build_object('nome', v_s.nome, 'cognome', v_s.cognome, 'telefono', v_s.telefono);
    return next;
  end loop;
end $$;

-- Numeri per la Giunta: accompagnatori contati a parte
create or replace function public.isc_statistiche(p_dal date, p_al date)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v_dal timestamptz := p_dal::timestamp at time zone 'Europe/Rome';
  v_al  timestamptz := (p_al + 1)::timestamp at time zone 'Europe/Rome';
  v_gg  int := isc__imp_int('giorni_inattivita', 60);
begin
  perform isc__richiedi_admin();
  return (
    with pres as (select * from isc__presenze(v_dal, v_al)),
    tutte as (select * from isc__presenze('-infinity', now())),
    ev as (
      select e.* from isc_eventi e
       where e.stato = 'pubblicato' and e.evento_padre_id is null
         and e.data_inizio >= v_dal and e.data_inizio < v_al and e.data_inizio <= now()
    )
    select jsonb_build_object(
      'giorni_inattivita', v_gg,
      'eventi', coalesce((select jsonb_agg(jsonb_build_object(
          'data', to_char(e.data_inizio at time zone 'Europe/Rome', 'YYYY-MM-DD HH24:MI'), 'titolo', e.titolo, 'tipo', e.tipo,
          'luogo', (select l.nome from isc_luoghi l where l.id = e.luogo_id),
          'camminatori', (select count(*) from pres p where p.evento_id = e.id and p.ruolo = 'camminatore' and p.socio_id is not null),
          'ospiti', (select count(*) from pres p where p.evento_id = e.id and p.ospite_id is not null),
          'istruttori', (select count(*) from pres p join isc_soci s on s.id = p.socio_id where p.evento_id = e.id and p.ruolo = 'istruttore' and s.ruolo <> 'accompagnatore'),
          'accompagnatori', (select count(*) from pres p join isc_soci s on s.id = p.socio_id where p.evento_id = e.id and p.ruolo = 'istruttore' and s.ruolo = 'accompagnatore'),
          'appello', exists (select 1 from isc_iscrizioni i where i.evento_id = e.id and i.presente is not null))
        order by e.data_inizio) from ev e), '[]'::jsonb),
      'mesi', coalesce((select jsonb_agg(m order by m ->> 'mese', m ->> 'tipo') from (
          select jsonb_build_object('mese', q.mese, 'tipo', q.tipo, 'eventi', count(*),
                   'camminatori', sum(q.cam), 'ospiti', sum(q.osp), 'istruttori', sum(q.ist), 'accompagnatori', sum(q.acc)) as m
            from (select to_char(e.data_inizio at time zone 'Europe/Rome', 'YYYY-MM') as mese, e.tipo,
                         (select count(*) from pres p where p.evento_id = e.id and p.ruolo = 'camminatore' and p.socio_id is not null) as cam,
                         (select count(*) from pres p where p.evento_id = e.id and p.ospite_id is not null) as osp,
                         (select count(*) from pres p join isc_soci s on s.id = p.socio_id where p.evento_id = e.id and p.ruolo = 'istruttore' and s.ruolo <> 'accompagnatore') as ist,
                         (select count(*) from pres p join isc_soci s on s.id = p.socio_id where p.evento_id = e.id and p.ruolo = 'istruttore' and s.ruolo = 'accompagnatore') as acc
                    from ev e) q
           group by q.mese, q.tipo) z), '[]'::jsonb),
      'camminatori', coalesce((select jsonb_agg(c order by (c ->> 'presenze')::int desc, c ->> 'cognome') from (
          select jsonb_build_object('cognome', s.cognome, 'nome', s.nome, 'presenze', count(*),
                   'allenamenti', count(*) filter (where p.tipo = 'allenamento'), 'uscite', count(*) filter (where p.tipo = 'uscita'),
                   'ultima', to_char(max(p.data_inizio) at time zone 'Europe/Rome', 'YYYY-MM-DD')) as c
            from pres p join isc_soci s on s.id = p.socio_id where p.ruolo = 'camminatore' group by s.id) z), '[]'::jsonb),
      'istruttori', coalesce((select jsonb_agg(c order by (c ->> 'presenze')::int desc, c ->> 'cognome') from (
          select jsonb_build_object('cognome', s.cognome, 'nome', s.nome, 'presenze', count(*),
                   'allenamenti', count(*) filter (where p.tipo = 'allenamento'), 'uscite', count(*) filter (where p.tipo = 'uscita'),
                   'ruolo', s.ruolo, 'ultima', to_char(max(p.data_inizio) at time zone 'Europe/Rome', 'YYYY-MM-DD')) as c
            from pres p join isc_soci s on s.id = p.socio_id where p.ruolo = 'istruttore' group by s.id) z), '[]'::jsonb),
      'inattivi', coalesce((select jsonb_agg(c order by c ->> 'ultima' nulls first, c ->> 'cognome') from (
          select jsonb_build_object('cognome', s.cognome, 'nome', s.nome, 'telefono', s.telefono, 'ruolo', s.ruolo,
                   'ultima', to_char(u.ultima at time zone 'Europe/Rome', 'YYYY-MM-DD'),
                   'giorni', case when u.ultima is null then null else extract(day from now() - u.ultima)::int end) as c
            from isc_soci s
            left join lateral (select max(t.data_inizio) as ultima from tutte t where t.socio_id = s.id) u on true
           where s.attivo and coalesce(s.note, '') <> 'PROVA'
             and (u.ultima is null or u.ultima < now() - make_interval(days => v_gg))) z), '[]'::jsonb)
    ));
end $$;


-- Avviso agli amministratori quando un telefono chiede di entrare (resta in attesa di approvazione)
create or replace function public.isc__avviso_telefono()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.stato = 'in_attesa' and (tg_op = 'INSERT' or old.stato is distinct from 'in_attesa') then
    insert into isc_notifiche (destinatari, titolo, corpo, url, tag)
    select 'admin', '📱 Telefono da approvare',
           s.nome || ' ' || s.cognome || ' chiede di entrare nell''app', '#/admin/telefoni', 'telefono-' || new.id
      from isc_soci s where s.id = new.socio_id;
  end if;
  return new;
end $$;
drop trigger if exists isc_dispositivi_avviso on public.isc_dispositivi;
create trigger isc_dispositivi_avviso after insert or update of stato on public.isc_dispositivi
  for each row execute function public.isc__avviso_telefono();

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
