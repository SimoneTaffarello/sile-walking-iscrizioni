-- =====================================================================
-- Sile Walking · App iscrizioni · 02 · Funzioni
-- Il browser non scrive mai direttamente iscrizioni e dispositivi:
-- passa da queste funzioni, che controllano identità, finestre e posti.
-- =====================================================================

-- ---------------------------------------------------------------------
-- Utilità
-- ---------------------------------------------------------------------

-- Telefono in formato +39...  (accetta spazi, trattini, 0039, numeri arrivati da Excel)
create or replace function public.isc__norm_tel(p text)
returns text language plpgsql immutable set search_path = public as $$
declare
  raw text := btrim(coalesce(p, ''));
  d   text;
begin
  raw := regexp_replace(raw, '\.0+$', '');          -- 3331234567.0 da Excel
  d := regexp_replace(raw, '[^0-9]', '', 'g');
  if length(d) < 6 then return null; end if;
  if left(raw, 1) = '+' then return '+' || d; end if;
  if left(d, 2) = '00' then return '+' || substr(d, 3); end if;
  if left(d, 2) = '39' and length(d) >= 11 then return '+' || d; end if;
  return '+39' || d;
end $$;

-- "Mario R."
create or replace function public.isc__nome_breve(p_nome text, p_cognome text)
returns text language sql immutable set search_path = public as $$
  select btrim(initcap(btrim(coalesce(p_nome, ''))) || ' ' || upper(left(btrim(coalesce(p_cognome, '')), 1)) || '.')
$$;

create or replace function public.isc__imp(p_chiave text)
returns jsonb language sql stable security definer set search_path = public as $$
  select valore from isc_impostazioni where chiave = p_chiave
$$;

create or replace function public.isc__imp_int(p_chiave text, p_default int)
returns int language sql stable security definer set search_path = public as $$
  select coalesce((select (valore #>> '{}')::int from isc_impostazioni where chiave = p_chiave), p_default)
$$;

create or replace function public.isc__imp_txt(p_chiave text, p_default text)
returns text language sql stable security definer set search_path = public as $$
  select coalesce((select valore #>> '{}' from isc_impostazioni where chiave = p_chiave), p_default)
$$;

-- Normalizza i dati dei soci a ogni scrittura (anche dalle modifiche fatte a mano)
create or replace function public.isc__soci_norm()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  new.nome := btrim(new.nome);
  new.cognome := btrim(new.cognome);
  new.telefono := isc__norm_tel(new.telefono);
  new.email := nullif(lower(btrim(coalesce(new.email, ''))), '');
  if new.attivo and new.disattivato_il is not null then new.disattivato_il := null; end if;
  if not new.attivo and new.disattivato_il is null then new.disattivato_il := now(); end if;
  return new;
end $$;

create trigger isc_soci_norm before insert or update on public.isc_soci
  for each row execute function public.isc__soci_norm();

-- ---------------------------------------------------------------------
-- Identità corrente
-- ---------------------------------------------------------------------

-- true se la sessione è anonima (o assente): lo staff deve aver fatto login con password
create or replace function public.isc__anonimo()
returns boolean language sql stable set search_path = public as $$
  select coalesce((auth.jwt() ->> 'is_anonymous')::boolean, true)
$$;

-- soci collegati e attivi su questo dispositivo/account
create or replace function public.isc__miei_soci()
returns setof uuid language sql stable security definer set search_path = public as $$
  select d.socio_id
  from isc_dispositivi d join isc_soci s on s.id = d.socio_id
  where d.auth_uid = auth.uid() and d.stato = 'attivo' and s.attivo
$$;

create or replace function public.isc__mio_ospite()
returns uuid language sql stable security definer set search_path = public as $$
  select id from isc_ospiti where auth_uid = auth.uid()
$$;

create or replace function public.isc__ruolo_staff()
returns text language sql stable security definer set search_path = public as $$
  select case when isc__anonimo() then null else (
    select case when bool_or(st.ruolo = 'admin') then 'admin' else 'istruttore' end
    from isc_staff st
    where st.attivo and st.socio_id in (select isc__miei_soci())
    having count(*) > 0)
  end
$$;

create or replace function public.isc_e_staff()
returns boolean language sql stable security definer set search_path = public as $$
  select isc__ruolo_staff() is not null
$$;

create or replace function public.isc_e_admin()
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce(isc__ruolo_staff() = 'admin', false)
$$;

create or replace function public.isc__socio_staff()
returns uuid language sql stable security definer set search_path = public as $$
  select st.socio_id from isc_staff st
  where not isc__anonimo() and st.attivo and st.socio_id in (select isc__miei_soci())
  order by (st.ruolo = 'admin') desc
  limit 1
$$;

create or replace function public.isc__richiedi_admin()
returns void language plpgsql stable security definer set search_path = public as $$
begin
  if not isc_e_admin() then raise exception 'Funzione riservata agli amministratori'; end if;
end $$;

create or replace function public.isc__richiedi_staff()
returns void language plpgsql stable security definer set search_path = public as $$
begin
  if not isc_e_staff() then raise exception 'Funzione riservata allo staff'; end if;
end $$;

-- Per chi si sta operando: il socio indicato (se collegato), l'unico socio collegato, oppure l'ospite
create or replace function public.isc__persona(p_socio uuid, out socio_id uuid, out ospite_id uuid)
language plpgsql stable security definer set search_path = public as $$
declare
  v_soci uuid[] := array(select isc__miei_soci());
begin
  if p_socio is not null then
    if p_socio = any (v_soci) then socio_id := p_socio; return; end if;
    raise exception 'Questo socio non è collegato al tuo telefono';
  end if;
  if cardinality(v_soci) = 1 then socio_id := v_soci[1]; return; end if;
  if cardinality(v_soci) > 1 then raise exception 'Indica per chi stai facendo l''operazione'; end if;
  ospite_id := isc__mio_ospite();
  if ospite_id is null then raise exception 'Telefono non riconosciuto: inserisci il tuo numero'; end if;
end $$;

create or replace function public.isc__log(p_azione text, p_evento uuid, p_dettagli jsonb)
returns void language sql security definer set search_path = public as $$
  insert into isc_registro (socio_id, azione, evento_id, dettagli)
  values (isc__socio_staff(), p_azione, p_evento, p_dettagli)
$$;

-- ---------------------------------------------------------------------
-- Posti: lo stato si calcola, non si salva
-- ---------------------------------------------------------------------

-- "Ci sto pensando" scaduti -> cancellati (alla data di scadenza)
create or replace function public.isc__pulisci(p_evento uuid)
returns void language sql security definer set search_path = public as $$
  update isc_iscrizioni
     set stato = 'cancellata', cancellata_il = sospesa_fino_il
   where evento_id = p_evento and stato = 'in_sospeso' and sospesa_fino_il <= now()
$$;

-- Stato calcolato di ogni iscrizione viva: confermato / attesa / istruttore (fuori dai posti)
create or replace function public.isc__stati(p_evento uuid)
returns table (iscrizione_id uuid, socio_id uuid, ospite_id uuid, ruolo text, stato text,
               posizione int, sospeso boolean, sospesa_fino_il timestamptz, priorita_il timestamptz)
language sql stable security definer set search_path = public as $$
  with ev as (
    select e.posti, e.istruttori_occupano_posti from isc_eventi e where e.id = p_evento
  ), vive as (
    select i.*, (i.ruolo = 'camminatore' or ev.istruttori_occupano_posti) as occupa, ev.posti as posti_ev
    from isc_iscrizioni i cross join ev
    where i.evento_id = p_evento
      and (i.stato = 'attiva' or (i.stato = 'in_sospeso' and i.sospesa_fino_il > now()))
  ), ord as (
    select v.*, (row_number() over (partition by v.occupa order by v.priorita_il, v.n))::int as rn
    from vive v
  )
  select o.id, o.socio_id, o.ospite_id, o.ruolo,
         case when not o.occupa then 'istruttore'
              when o.posti_ev is null or o.rn <= o.posti_ev then 'confermato'
              else 'attesa' end,
         case when o.occupa and o.posti_ev is not null and o.rn > o.posti_ev then o.rn - o.posti_ev else o.rn end,
         o.stato = 'in_sospeso', o.sospesa_fino_il, o.priorita_il
  from ord o
$$;

create or replace function public.isc__conteggi(p_evento uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'confermati', count(*) filter (where s.stato = 'confermato'),
    'attesa',     count(*) filter (where s.stato = 'attesa'),
    'istruttori', count(*) filter (where s.stato = 'istruttore'),
    'in_sospeso', count(*) filter (where s.sospeso and s.stato = 'confermato'),
    'sospeso_fino_min', min(s.sospesa_fino_il) filter (where s.sospeso and s.stato = 'confermato'))
  from isc__stati(p_evento) s
$$;

-- Lo stato di una persona su un evento
create or replace function public.isc__mio(p_evento uuid, p_socio uuid, p_ospite uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(
    (select jsonb_build_object('stato', s.stato, 'posizione', s.posizione, 'sospeso', s.sospeso,
                               'sospesa_fino_il', s.sospesa_fino_il, 'ruolo', s.ruolo)
       from isc__stati(p_evento) s
      where (p_socio is not null and s.socio_id = p_socio) or (p_ospite is not null and s.ospite_id = p_ospite)),
    jsonb_build_object('stato', 'non_iscritto'))
$$;

-- Le persone di questo dispositivo (soci collegati, oppure l'ospite) con il loro stato sull'evento
create or replace function public.isc__miei(p_evento uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(x.j), '[]'::jsonb) from (
    select jsonb_build_object('socio_id', s.id, 'nome', s.nome, 'istruttore', s.ruolo = 'istruttore')
           || isc__mio(p_evento, s.id, null) as j
      from isc_soci s where s.id in (select isc__miei_soci())
    union all
    select jsonb_build_object('ospite_id', o.id, 'nome', o.nome, 'istruttore', false)
           || isc__mio(p_evento, null, o.id)
      from isc_ospiti o
     where o.auth_uid = auth.uid() and not exists (select 1 from isc__miei_soci())
  ) x
$$;

create or replace function public.isc__evento_json(e public.isc_eventi)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'id', e.id, 'tipo', e.tipo, 'titolo', e.titolo, 'tipo_attivita', e.tipo_attivita,
    'descrizione', e.descrizione, 'data_inizio', e.data_inizio, 'data_fine', e.data_fine,
    'luogo', (select jsonb_build_object('id', l.id, 'nome', l.nome, 'indirizzo', l.indirizzo,
                                        'lat', l.lat, 'lng', l.lng)
                from isc_luoghi l where l.id = e.luogo_id),
    'ritrovo_testo', e.ritrovo_testo, 'posti', e.posti, 'aperto_ospiti', e.aperto_ospiti,
    'quota_testo', e.quota_testo,
    'apertura_iscrizioni', e.apertura_iscrizioni, 'chiusura_iscrizioni', e.chiusura_iscrizioni,
    'iscrizioni_aperte', e.stato = 'pubblicato'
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

-- ---------------------------------------------------------------------
-- Riconoscimento
-- ---------------------------------------------------------------------

create or replace function public.isc_io()
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then return jsonb_build_object('sessione', false); end if;

  update isc_dispositivi set ultimo_accesso = now()
   where auth_uid = auth.uid() and (ultimo_accesso is null or ultimo_accesso < now() - interval '1 hour');

  return jsonb_build_object(
    'sessione', true,
    'anonimo', isc__anonimo(),
    'soci', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', s.id, 'nome', s.nome, 'cognome', s.cognome, 'ruolo', s.ruolo, 'stagione', s.stagione,
               'stato_dispositivo', d.stato,
               'altri_in_attesa', (select count(*) from isc_dispositivi d2
                                    where d2.socio_id = s.id and d2.auth_uid <> auth.uid() and d2.stato = 'in_attesa'))
             order by s.nome)
        from isc_dispositivi d join isc_soci s on s.id = d.socio_id
       where d.auth_uid = auth.uid() and d.stato <> 'revocato' and s.attivo), '[]'::jsonb),
    'ospite', (select jsonb_build_object('id', o.id, 'nome', o.nome, 'cognome', o.cognome)
                 from isc_ospiti o where o.auth_uid = auth.uid()),
    'staff', isc__ruolo_staff(),
    'impostazioni', coalesce((select jsonb_object_agg(chiave, valore) from isc_impostazioni where pubblica), '{}'::jsonb));
end $$;

-- Cerca il socio dal numero (con limite di tentativi)
create or replace function public.isc_cerca_socio(p_telefono text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_tel   text := isc__norm_tel(p_telefono);
  v_n     int;
  v_breve boolean := isc__imp_txt('nome_mostrato', 'abbreviato') = 'abbreviato';
begin
  if auth.uid() is null then raise exception 'Sessione mancante: ricarica la pagina'; end if;

  select count(*) into v_n from isc_tentativi
   where auth_uid = auth.uid() and creato_il > now() - interval '1 hour';
  if v_n >= isc__imp_int('tentativi_max_ora', 5) then
    raise exception 'Troppi tentativi: riprova tra un''ora o chiedi al coordinatore';
  end if;
  insert into isc_tentativi (auth_uid, telefono) values (auth.uid(), v_tel);
  delete from isc_tentativi where creato_il < now() - interval '7 days';

  if v_tel is null then raise exception 'Numero non valido'; end if;

  return coalesce((
    select jsonb_agg(jsonb_build_object(
             'id', s.id,
             'nome', case when v_breve then isc__nome_breve(s.nome, s.cognome) else s.nome || ' ' || s.cognome end,
             'iniziali', upper(left(s.nome, 1) || left(s.cognome, 1)),
             'stagione', s.stagione) order by s.nome)
      from isc_soci s where s.telefono = v_tel and s.attivo), '[]'::jsonb);
end $$;

-- "Sono io": collega il dispositivo a uno o più soci con quel numero (es. coppie con un telefono solo)
create or replace function public.isc_collega_dispositivo(p_telefono text, p_soci uuid[], p_descrizione text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_tel  text := isc__norm_tel(p_telefono);
  v_mod  text := isc__imp_txt('modalita_verifica', 'ibrida');
  v_id   uuid;
  v_prec text;
  v_stato text;
begin
  if auth.uid() is null then raise exception 'Sessione mancante: ricarica la pagina'; end if;
  if p_soci is null or cardinality(p_soci) = 0 then raise exception 'Scegli il tuo nome'; end if;

  foreach v_id in array p_soci loop
    if not exists (select 1 from isc_soci where id = v_id and telefono = v_tel and attivo) then
      raise exception 'Numero e nome non corrispondono';
    end if;

    select stato into v_prec from isc_dispositivi where auth_uid = auth.uid() and socio_id = v_id;

    if v_prec = 'attivo' then
      v_stato := 'attivo';
    elsif v_prec is not null then
      v_stato := 'in_attesa';                               -- revocato o già in attesa
    elsif v_mod = 'approvazione_sempre' then
      v_stato := 'in_attesa';
    elsif exists (select 1 from isc_dispositivi
                   where socio_id = v_id and auth_uid <> auth.uid() and stato = 'attivo') then
      v_stato := 'in_attesa';                               -- secondo telefono sullo stesso socio
    else
      v_stato := 'attivo';
    end if;

    insert into isc_dispositivi (auth_uid, socio_id, stato, descrizione)
    values (auth.uid(), v_id, v_stato, left(p_descrizione, 200))
    on conflict (auth_uid, socio_id) do update
      set stato = excluded.stato, descrizione = excluded.descrizione;
  end loop;

  return isc_io();
end $$;

-- "Non sono io / esci": scollega questo dispositivo
create or replace function public.isc_scollega()
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  delete from isc_dispositivi where auth_uid = auth.uid();
  update isc_ospiti set auth_uid = null where auth_uid = auth.uid();
  return isc_io();
end $$;

create or replace function public.isc_registra_ospite(p_nome text, p_cognome text, p_telefono text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_tel text := isc__norm_tel(p_telefono);
begin
  if auth.uid() is null then raise exception 'Sessione mancante: ricarica la pagina'; end if;
  if isc__imp_txt('ospiti_ammessi', 'true') <> 'true' then raise exception 'Al momento le iscrizioni sono riservate ai soci'; end if;
  if exists (select 1 from isc__miei_soci()) then raise exception 'Sei già riconosciuto come socio'; end if;
  if btrim(coalesce(p_nome, '')) = '' or btrim(coalesce(p_cognome, '')) = '' then raise exception 'Scrivi nome e cognome'; end if;
  if v_tel is null then raise exception 'Numero non valido'; end if;

  insert into isc_ospiti (auth_uid, nome, cognome, telefono)
  values (auth.uid(), btrim(p_nome), btrim(p_cognome), v_tel)
  on conflict (auth_uid) do update
    set nome = excluded.nome, cognome = excluded.cognome, telefono = excluded.telefono;

  return isc_io();
end $$;

-- ---------------------------------------------------------------------
-- Lettura per i soci
-- ---------------------------------------------------------------------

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
       and coalesce(e.data_fine, e.data_inizio) >= (v_dal::timestamp at time zone 'Europe/Rome')
       and (p_al is null or e.data_inizio < ((p_al + 1)::timestamp at time zone 'Europe/Rome'))
  ), '[]'::jsonb);
end $$;

create or replace function public.isc_evento(p_evento uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  e isc_eventi;
begin
  if auth.uid() is null then raise exception 'Sessione mancante: ricarica la pagina'; end if;
  select * into e from isc_eventi where id = p_evento;
  if not found or (e.stato = 'bozza' and not isc_e_staff()) then raise exception 'Evento non trovato'; end if;

  return isc__evento_json(e) || jsonb_build_object(
    'miei', isc__miei(e.id),
    'giorni', coalesce((select jsonb_agg(to_jsonb(g) - 'evento_id' order by g.giorno)
                          from isc_eventi_giorni g where g.evento_id = e.id), '[]'::jsonb),
    'foto', coalesce((select jsonb_agg(jsonb_build_object('path', f.path, 'didascalia', f.didascalia) order by f.ordine)
                        from isc_eventi_foto f where f.evento_id = e.id), '[]'::jsonb));
end $$;

-- Partecipanti con nome abbreviato: l'unico modo per un socio di vedere gli altri iscritti
create or replace function public.isc_partecipanti(p_evento uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not exists (select 1 from isc__miei_soci()) and isc__mio_ospite() is null and not isc_e_staff() then
    raise exception 'Telefono non riconosciuto';
  end if;
  if not exists (select 1 from isc_eventi where id = p_evento and stato <> 'bozza') then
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
         and coalesce(e.data_fine, e.data_inizio) >= now() - interval '12 hours'), '[]'::jsonb));
end $$;

-- ---------------------------------------------------------------------
-- Iscrizioni
-- ---------------------------------------------------------------------

create or replace function public.isc__cancella(p_evento uuid, p_socio uuid, p_ospite uuid)
returns void language sql security definer set search_path = public as $$
  update isc_iscrizioni
     set stato = 'cancellata', cancellata_il = now(), sospesa_il = null, sospesa_fino_il = null
   where evento_id = p_evento and stato <> 'cancellata'
     and ((p_socio is not null and socio_id = p_socio) or (p_ospite is not null and ospite_id = p_ospite))
$$;

-- Nucleo comune: crea o riattiva l'iscrizione
create or replace function public.isc__iscrivi(p_evento uuid, p_socio uuid, p_ospite uuid, p_ruolo text, p_attore uuid)
returns void language plpgsql security definer set search_path = public as $$
declare
  r isc_iscrizioni;
begin
  select * into r from isc_iscrizioni
   where evento_id = p_evento
     and ((p_socio is not null and socio_id = p_socio) or (p_ospite is not null and ospite_id = p_ospite));

  if not found then
    insert into isc_iscrizioni (evento_id, socio_id, ospite_id, ruolo, creata_da)
    values (p_evento, p_socio, p_ospite, p_ruolo, p_attore);
  elsif r.stato = 'attiva' then
    -- cambio di ruolo = nuova posizione in fila (non si scavalca chi aspetta)
    update isc_iscrizioni set ruolo = p_ruolo, priorita_il = now()
     where id = r.id and ruolo <> p_ruolo;
  elsif r.stato = 'in_sospeso' and r.ruolo = p_ruolo then
    -- "Ci sono" dopo "Ci sto pensando": riprende il suo posto
    update isc_iscrizioni set stato = 'attiva', sospesa_il = null, sospesa_fino_il = null where id = r.id;
  else
    -- dopo una cancellazione: in fondo alla fila
    update isc_iscrizioni
       set stato = 'attiva', ruolo = p_ruolo, priorita_il = now(),
           cancellata_il = null, sospesa_il = null, sospesa_fino_il = null
     where id = r.id;
  end if;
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

  -- un'iscrizione alla volta per evento: due richieste nello stesso istante non si sovrappongono
  select * into e from isc_eventi where id = p_evento for update;
  if not found or e.stato <> 'pubblicato' then raise exception 'Iscrizioni non disponibili per questo evento'; end if;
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

  -- mercoledì cammino/tecnica: una sola delle due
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

-- "Mi cancello": definitivo e immediato
create or replace function public.isc_mi_cancello(p_evento uuid, p_socio uuid default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_socio uuid;
  v_osp   uuid;
  e       isc_eventi;
begin
  select p.socio_id, p.ospite_id into v_socio, v_osp from isc__persona(p_socio) p;
  select * into e from isc_eventi where id = p_evento for update;
  if not found then raise exception 'Evento non trovato'; end if;
  if now() >= e.data_inizio and e.stato <> 'annullato' then
    raise exception 'L''evento è già iniziato: avvisa il coordinatore';
  end if;

  perform isc__pulisci(p_evento);
  perform isc__cancella(p_evento, v_socio, v_osp);

  return isc__mio(p_evento, v_socio, v_osp) || jsonb_build_object('conteggi', isc__conteggi(p_evento));
end $$;

-- "Ci sto pensando": il posto resta trattenuto fino a min(adesso + ripensamento, chiusura iscrizioni)
create or replace function public.isc_ci_sto_pensando(p_evento uuid, p_socio uuid default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_socio uuid;
  v_osp   uuid;
  e       isc_eventi;
  r       isc_iscrizioni;
  v_fino  timestamptz;
begin
  select p.socio_id, p.ospite_id into v_socio, v_osp from isc__persona(p_socio) p;
  select * into e from isc_eventi where id = p_evento for update;
  if not found or e.stato <> 'pubblicato' then raise exception 'Evento non disponibile'; end if;
  if not e.ripensamento_attivo then raise exception 'Per questo evento puoi solo confermare o cancellarti'; end if;

  perform isc__pulisci(p_evento);

  select * into r from isc_iscrizioni
   where evento_id = p_evento
     and ((v_socio is not null and socio_id = v_socio) or (v_osp is not null and ospite_id = v_osp));
  if not found or r.stato = 'cancellata' then raise exception 'Non risulti iscritto'; end if;
  if r.stato = 'in_sospeso' then raise exception 'Ci stai già pensando'; end if;

  v_fino := least(now() + make_interval(mins => coalesce(e.ripensamento_minuti, isc__imp_int('ripensamento_uscite_minuti', 1440))),
                  coalesce(e.chiusura_iscrizioni, e.data_inizio));
  if v_fino <= now() then
    raise exception 'Le iscrizioni sono chiuse: puoi solo confermare o cancellarti';
  end if;

  update isc_iscrizioni set stato = 'in_sospeso', sospesa_il = now(), sospesa_fino_il = v_fino where id = r.id;

  return isc__mio(p_evento, v_socio, v_osp) || jsonb_build_object('conteggi', isc__conteggi(p_evento));
end $$;

-- "Ci sono" dopo "Ci sto pensando"
create or replace function public.isc_ci_sono(p_evento uuid, p_socio uuid default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_socio uuid;
  v_osp   uuid;
  r       isc_iscrizioni;
begin
  select p.socio_id, p.ospite_id into v_socio, v_osp from isc__persona(p_socio) p;
  perform 1 from isc_eventi where id = p_evento for update;
  perform isc__pulisci(p_evento);

  select * into r from isc_iscrizioni
   where evento_id = p_evento
     and ((v_socio is not null and socio_id = v_socio) or (v_osp is not null and ospite_id = v_osp));
  if not found or r.stato <> 'in_sospeso' then
    raise exception 'Il tempo per ripensarci è scaduto: puoi iscriverti di nuovo (in fondo alla fila)';
  end if;

  update isc_iscrizioni set stato = 'attiva', sospesa_il = null, sospesa_fino_il = null where id = r.id;

  return isc__mio(p_evento, v_socio, v_osp) || jsonb_build_object('conteggi', isc__conteggi(p_evento));
end $$;

-- ---------------------------------------------------------------------
-- Staff
-- ---------------------------------------------------------------------

create or replace function public.isc__orari_modello(p_lunedi date, p_giorno int, p_ora time, p_durata int,
                                                    p_ap_gg int, p_ap_ora time, p_ch_gg int, p_ch_ora time)
returns table (data date, inizio timestamptz, fine timestamptz, apertura timestamptz, chiusura timestamptz)
language sql stable set search_path = public as $$
  select x.d,
         (x.d + p_ora) at time zone 'Europe/Rome',
         ((x.d + p_ora) at time zone 'Europe/Rome') + make_interval(mins => p_durata),
         case when p_ap_gg is null then null
              else ((x.d - p_ap_gg) + coalesce(p_ap_ora, time '00:00')) at time zone 'Europe/Rome' end,
         ((x.d - p_ch_gg) + coalesce(p_ch_ora, p_ora)) at time zone 'Europe/Rome'
  from (select p_lunedi + (p_giorno - 1) as d) x
$$;

-- "Programma la settimana": i modelli con le spunte e gli eventi già pubblicati
create or replace function public.isc_anteprima_settimana(p_lunedi date)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  perform isc__richiedi_admin();
  if extract(isodow from p_lunedi) <> 1 then raise exception 'La settimana deve iniziare di lunedì'; end if;

  return coalesce((
    select jsonb_agg(jsonb_build_object(
             'modello_id', m.id, 'nome', m.nome, 'giorno_settimana', m.giorno_settimana, 'data', o.data,
             'ora_inizio', to_char(m.ora_inizio, 'HH24:MI'), 'luogo_id', m.luogo_id, 'luogo', l.nome,
             'tipo_attivita', m.tipo_attivita, 'posti', m.posti, 'spuntato', m.spuntato_di_default,
             'apertura', o.apertura, 'chiusura', o.chiusura, 'gruppo_alternativo', m.gruppo_alternativo,
             'evento_id', ev.id, 'evento_stato', ev.stato)
           order by m.giorno_settimana, m.ora_inizio, m.ordine)
      from isc_modelli m
      left join isc_luoghi l on l.id = m.luogo_id
      cross join lateral isc__orari_modello(p_lunedi, m.giorno_settimana, m.ora_inizio, m.durata_minuti,
                                            m.apertura_giorni_prima, m.apertura_ora,
                                            m.chiusura_giorni_prima, m.chiusura_ora) o
      left join isc_eventi ev on ev.modello_id = m.id and ev.settimana = p_lunedi
     where m.attivo), '[]'::jsonb);
end $$;

-- "Pubblica settimana": p_scelte = [{modello_id, ora_inizio?, posti?, luogo_id?, ritrovo_testo?}, ...]
create or replace function public.isc_pubblica_settimana(p_lunedi date, p_scelte jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  x     jsonb;
  m     isc_modelli;
  o     record;
  v_ora time;
  v_n   int := 0;
begin
  perform isc__richiedi_admin();
  if extract(isodow from p_lunedi) <> 1 then raise exception 'La settimana deve iniziare di lunedì'; end if;

  for x in select * from jsonb_array_elements(coalesce(p_scelte, '[]'::jsonb)) loop
    select * into m from isc_modelli where id = (x ->> 'modello_id')::uuid and attivo;
    if not found then continue; end if;
    if exists (select 1 from isc_eventi where modello_id = m.id and settimana = p_lunedi) then continue; end if;

    v_ora := coalesce(nullif(x ->> 'ora_inizio', '')::time, m.ora_inizio);
    select * into o from isc__orari_modello(p_lunedi, m.giorno_settimana, v_ora, m.durata_minuti,
                                            m.apertura_giorni_prima, m.apertura_ora,
                                            m.chiusura_giorni_prima, m.chiusura_ora);

    insert into isc_eventi (tipo, modello_id, settimana, titolo, tipo_attivita, data_inizio, data_fine,
                            luogo_id, ritrovo_testo, posti, istruttori_occupano_posti, aperto_ospiti,
                            apertura_iscrizioni, chiusura_iscrizioni, stato, istruttore_id,
                            gruppo_alternativo, ripensamento_attivo, creato_da)
    values ('allenamento', m.id, p_lunedi, m.nome, m.tipo_attivita, o.inizio, o.fine,
            coalesce(nullif(x ->> 'luogo_id', '')::uuid, m.luogo_id),
            nullif(x ->> 'ritrovo_testo', ''),
            case when x ? 'posti' then nullif(x ->> 'posti', '')::int else m.posti end,
            m.istruttori_occupano_posti, m.aperto_ospiti, o.apertura, o.chiusura, 'pubblicato',
            m.istruttore_id,
            case when m.gruppo_alternativo is null then null
                 else md5(p_lunedi::text || '|' || lower(btrim(m.gruppo_alternativo)))::uuid end,
            false, isc__socio_staff());
    v_n := v_n + 1;
  end loop;

  perform isc__log('pubblica_settimana', null, jsonb_build_object('settimana', p_lunedi, 'eventi', v_n));
  return jsonb_build_object('creati', v_n);
end $$;

-- Iscritti con nomi completi (telefoni: admin sempre, istruttore solo se referente)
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
             'ruolo', i.ruolo, 'stato', coalesce(s.stato, 'cancellata'), 'posizione', s.posizione,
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

create or replace function public.isc_iscrivi_per_conto(p_evento uuid, p_socio uuid, p_ruolo text default 'camminatore')
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  e isc_eventi;
begin
  perform isc__richiedi_admin();
  select * into e from isc_eventi where id = p_evento for update;
  if not found or e.stato not in ('pubblicato', 'in_arrivo') then raise exception 'Evento non disponibile'; end if;
  if not exists (select 1 from isc_soci where id = p_socio and attivo) then raise exception 'Socio non trovato o non attivo'; end if;
  if p_ruolo not in ('camminatore', 'istruttore') then raise exception 'Ruolo non valido'; end if;

  perform isc__pulisci(p_evento);
  perform isc__iscrivi(p_evento, p_socio, null, p_ruolo, isc__socio_staff());
  perform isc__log('iscrivi_per_conto', p_evento, jsonb_build_object('socio_id', p_socio, 'ruolo', p_ruolo));
  return isc__mio(p_evento, p_socio, null);
end $$;

create or replace function public.isc_cancella_per_conto(p_iscrizione uuid)
returns void language plpgsql security definer set search_path = public as $$
declare
  r isc_iscrizioni;
begin
  perform isc__richiedi_admin();
  select * into r from isc_iscrizioni where id = p_iscrizione;
  if not found then raise exception 'Iscrizione non trovata'; end if;
  perform 1 from isc_eventi where id = r.evento_id for update;
  perform isc__cancella(r.evento_id, r.socio_id, r.ospite_id);
  perform isc__log('cancella_per_conto', r.evento_id, jsonb_build_object('iscrizione_id', p_iscrizione));
end $$;

create or replace function public.isc_segna_presenza(p_iscrizione uuid, p_presente boolean)
returns void language plpgsql security definer set search_path = public as $$
declare
  v_evento uuid;
begin
  perform isc__richiedi_staff();
  select evento_id into v_evento from isc_iscrizioni where id = p_iscrizione;
  if v_evento is null then raise exception 'Iscrizione non trovata'; end if;
  if not isc_e_admin() and not exists (select 1 from isc_eventi
                                        where id = v_evento and istruttore_id in (select isc__miei_soci())) then
    raise exception 'Puoi fare l''appello solo degli eventi di cui sei referente';
  end if;
  update isc_iscrizioni set presente = p_presente where id = p_iscrizione;
end $$;

-- Annullamento con un tocco: stato + avviso in evidenza in bacheca
create or replace function public.isc_annulla_evento(p_evento uuid, p_motivo text)
returns void language plpgsql security definer set search_path = public as $$
declare
  e isc_eventi;
begin
  perform isc__richiedi_admin();
  select * into e from isc_eventi where id = p_evento for update;
  if not found then raise exception 'Evento non trovato'; end if;
  if e.stato = 'annullato' then return; end if;

  update isc_eventi set stato = 'annullato', motivo_annullamento = nullif(btrim(p_motivo), ''), annullato_il = now()
   where id = p_evento;

  insert into isc_avvisi (titolo, testo, categoria, in_evidenza, scade_il, evento_id, creato_da)
  values ('Annullato: ' || e.titolo || ' di ' ||
            to_char(e.data_inizio at time zone 'Europe/Rome', 'DD/MM "alle" HH24:MI'),
          nullif(btrim(p_motivo), ''), 'avviso', true,
          coalesce(e.data_fine, e.data_inizio) + interval '12 hours', e.id, isc__socio_staff());

  perform isc__log('annulla_evento', p_evento, jsonb_build_object('motivo', p_motivo));
end $$;

-- ---------------------------------------------------------------------
-- Importazione soci da Excel/CSV (righe già lette nel browser)
-- p_righe = [{nome, cognome, telefono?, email?, stagione?, id_esterno?, ruolo?}, ...]
-- Abbinamento: 1) id_esterno  2) nome+cognome  3) telefono+cognome
-- ---------------------------------------------------------------------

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
    if lower(coalesce(x ->> 'ruolo', '')) in ('socio', 'istruttore') then
      v_dati := v_dati || jsonb_build_object('ruolo', lower(x ->> 'ruolo'));
    end if;
    dati := v_dati;

    -- errori di riga
    if v_nome = '' or v_cogn = '' then
      esito := 'errore'; messaggio := 'Nome o cognome mancante'; return next; continue;
    end if;
    if btrim(coalesce(x ->> 'telefono', '')) <> '' and (v_tel is null or v_tel !~ '^\+[0-9]{8,15}$') then
      esito := 'errore'; messaggio := 'Telefono non valido'; return next; continue;
    end if;
    v_k := coalesce('E:' || v_ide, 'N:' || lower(v_nome) || '|' || lower(v_cogn) || '|' || coalesce(v_tel, ''));
    if v_k = any (v_chiavi) then
      esito := 'errore'; messaggio := 'Riga doppia nel file'; return next; continue;
    end if;
    v_chiavi := v_chiavi || v_k;

    -- abbinamento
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
    foreach c in array array['nome', 'cognome', 'telefono', 'email', 'stagione', 'id_esterno', 'ruolo'] loop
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

  -- soci attivi assenti dal file
  for v_s in select * from isc_soci s where s.attivo and not (s.id = any (v_presi)) order by s.cognome, s.nome loop
    riga := null; esito := 'da_disattivare'; socio_id := v_s.id; differenze := null; messaggio := null;
    dati := jsonb_build_object('nome', v_s.nome, 'cognome', v_s.cognome, 'telefono', v_s.telefono);
    return next;
  end loop;
end $$;

create or replace function public.isc_import_anteprima(p_righe jsonb)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  perform isc__richiedi_admin();
  return jsonb_build_object(
    'righe', coalesce((select jsonb_agg(to_jsonb(v) order by v.esito, v.riga) from isc__import_valuta(p_righe) v), '[]'::jsonb),
    'conteggi', coalesce((select jsonb_object_agg(t.esito, t.n)
                            from (select v.esito, count(*) as n from isc__import_valuta(p_righe) v group by v.esito) t),
                         '{}'::jsonb));
end $$;

-- Applica tutto in un'unica transazione. Le righe con errore vengono saltate.
-- I soci assenti dal file vengono solo disattivati (mai cancellati), se p_disattiva = true.
create or replace function public.isc_import_applica(p_righe jsonb, p_nome_file text default null, p_disattiva boolean default true)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v   record;
  n_new int := 0; n_mod int := 0; n_ria int := 0; n_dis int := 0; n_err int := 0;
begin
  perform isc__richiedi_admin();

  for v in select * from isc__import_valuta(p_righe) loop
    if v.esito = 'nuovo' then
      insert into isc_soci (nome, cognome, telefono, email, stagione, id_esterno, ruolo)
      values (v.dati ->> 'nome', v.dati ->> 'cognome', v.dati ->> 'telefono', v.dati ->> 'email',
              v.dati ->> 'stagione', v.dati ->> 'id_esterno', coalesce(v.dati ->> 'ruolo', 'socio'));
      n_new := n_new + 1;
    elsif v.esito in ('modificato', 'riattivato') then
      update isc_soci set
        nome       = v.dati ->> 'nome',
        cognome    = v.dati ->> 'cognome',
        telefono   = case when v.dati ? 'telefono'   then v.dati ->> 'telefono'   else telefono end,
        email      = case when v.dati ? 'email'      then v.dati ->> 'email'      else email end,
        stagione   = case when v.dati ? 'stagione'   then v.dati ->> 'stagione'   else stagione end,
        id_esterno = case when v.dati ? 'id_esterno' then v.dati ->> 'id_esterno' else id_esterno end,
        ruolo      = case when v.dati ? 'ruolo'      then v.dati ->> 'ruolo'      else ruolo end,
        attivo     = true
      where id = v.socio_id;
      if v.esito = 'riattivato' then n_ria := n_ria + 1; else n_mod := n_mod + 1; end if;
    elsif v.esito = 'da_disattivare' and p_disattiva then
      update isc_soci set attivo = false where id = v.socio_id;
      n_dis := n_dis + 1;
    elsif v.esito = 'errore' then
      n_err := n_err + 1;
    end if;
  end loop;

  insert into isc_importazioni (nome_file, nuovi, modificati, riattivati, disattivati, eseguita_da)
  values (p_nome_file, n_new, n_mod, n_ria, n_dis, isc__socio_staff());

  return jsonb_build_object('nuovi', n_new, 'modificati', n_mod, 'riattivati', n_ria,
                            'disattivati', n_dis, 'saltati_per_errore', n_err);
end $$;

-- ---------------------------------------------------------------------
-- Permessi di esecuzione
-- ---------------------------------------------------------------------
do $$
declare f record;
begin
  for f in select p.oid::regprocedure as sig, p.proname
             from pg_proc p join pg_namespace n on n.oid = p.pronamespace
            where n.nspname = 'public' and p.proname like 'isc%' loop
    execute format('revoke all on function %s from public, anon, authenticated', f.sig);
    -- le funzioni "isc_" (senza doppio trattino) sono quelle chiamabili dall'app;
    -- isc__miei_soci e isc__mio_ospite servono alle politiche RLS
    if f.proname not like 'isc\_\_%' or f.proname in ('isc__miei_soci', 'isc__mio_ospite') then
      execute format('grant execute on function %s to authenticated', f.sig);
    end if;
  end loop;
end $$;
