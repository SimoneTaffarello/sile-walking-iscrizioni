-- =====================================================================
-- Sile Walking · App iscrizioni · 09
-- Chat degli eventi, notifiche push, compleanni, statistiche.
-- I segreti NON stanno in questo file: si creano a parte nel Vault del database
--   select vault.create_secret('<stringa casuale>',            'isc_cron_secret');
--   select vault.create_secret('<chiave VAPID privata>',       'isc_vapid_private');
--   select vault.create_secret('<chiave VAPID pubblica>',      'isc_vapid_public');
--   select vault.create_secret('mailto:<email associazione>', 'isc_vapid_subject');
-- La Edge Function isc-push (supabase/functions/isc-push) li legge con isc__segreti_push().
-- La chiave VAPID pubblica va anche in index.html (CFG.vapid).
-- =====================================================================

create extension if not exists pg_cron;
create extension if not exists pg_net;

alter table public.isc_soci   add column if not exists data_nascita date;
alter table public.isc_avvisi add column if not exists notificato_il timestamptz;

-- ---------------------------------------------------------------------
-- Chat degli eventi
-- ---------------------------------------------------------------------
create table public.isc_messaggi (
  id         uuid primary key default gen_random_uuid(),
  evento_id  uuid not null references public.isc_eventi(id) on delete cascade,
  socio_id   uuid references public.isc_soci(id) on delete set null,
  ospite_id  uuid references public.isc_ospiti(id) on delete set null,
  autore     text not null,                       -- "Mario R."
  da_staff   boolean not null default false,
  testo      text check (testo is null or char_length(testo) <= 2000),
  foto_path  text,
  risposta_a uuid references public.isc_messaggi(id) on delete set null,
  eliminato  boolean not null default false,
  creato_il  timestamptz not null default now()
);
create index isc_messaggi_evento_idx on public.isc_messaggi (evento_id, creato_il);

create table public.isc_chat_letture (
  auth_uid  uuid not null references auth.users(id) on delete cascade,
  evento_id uuid not null references public.isc_eventi(id) on delete cascade,
  letto_il  timestamptz not null default now(),
  primary key (auth_uid, evento_id)
);

alter table public.isc_messaggi     enable row level security;
alter table public.isc_chat_letture enable row level security;

-- Può partecipare alla chat: staff, oppure iscritto (non cancellato) all'evento
create or replace function public.isc_puo_chat(p_evento uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select isc_e_staff() or exists (
    select 1 from isc_iscrizioni i
     where i.evento_id = p_evento and i.stato <> 'cancellata'
       and (i.socio_id in (select isc__miei_soci())
            or (i.ospite_id is not null and i.ospite_id = isc__mio_ospite())))
$$;

create or replace function public.isc_puo_chat_file(p_nome text)
returns boolean language plpgsql stable security definer set search_path = public as $$
declare v uuid;
begin
  if split_part(p_nome, '/', 1) <> 'chat' then return false; end if;
  begin v := split_part(p_nome, '/', 2)::uuid; exception when others then return false; end;
  return isc_puo_chat(v);
end $$;

create policy isc_messaggi_sel on public.isc_messaggi for select to authenticated
  using ((select public.isc_puo_chat(evento_id)));
grant select on public.isc_messaggi to authenticated;

-- tempo reale
alter publication supabase_realtime add table public.isc_messaggi;

-- foto della chat: bucket privato, visibile solo a chi partecipa alla chat
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('isc-chat', 'isc-chat', false, 3145728, array['image/webp', 'image/jpeg', 'image/png'])
on conflict (id) do nothing;
create policy isc_chat_sel on storage.objects for select to authenticated
  using (bucket_id = 'isc-chat' and public.isc_puo_chat_file(name));
create policy isc_chat_ins on storage.objects for insert to authenticated
  with check (bucket_id = 'isc-chat' and public.isc_puo_chat_file(name));

-- ---------------------------------------------------------------------
-- Notifiche push
-- ---------------------------------------------------------------------
create table public.isc_push (
  id        uuid primary key default gen_random_uuid(),
  auth_uid  uuid not null references auth.users(id) on delete cascade,
  endpoint  text not null unique,
  p256dh    text not null,
  auth      text not null,
  creato_il timestamptz not null default now()
);
create index isc_push_uid_idx on public.isc_push (auth_uid);

create table public.isc_notifiche (
  id           bigint generated always as identity primary key,
  destinatari  text not null default 'persona' check (destinatari in ('persona', 'tutti', 'admin')),
  socio_id     uuid references public.isc_soci(id) on delete cascade,
  ospite_id    uuid references public.isc_ospiti(id) on delete cascade,
  titolo       text not null,
  corpo        text,
  url          text,
  tag          text,
  creato_il    timestamptz not null default now(),
  preso_il     timestamptz
);
create index isc_notifiche_coda_idx on public.isc_notifiche (id) where preso_il is null;

alter table public.isc_push      enable row level security;
alter table public.isc_notifiche enable row level security;
-- nessuna politica: accesso solo tramite funzioni

create or replace function public.isc_push_registra(p_endpoint text, p_p256dh text, p_auth text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'Sessione mancante'; end if;
  insert into isc_push (auth_uid, endpoint, p256dh, auth) values (auth.uid(), p_endpoint, p_p256dh, p_auth)
  on conflict (endpoint) do update set auth_uid = auth.uid(), p256dh = excluded.p256dh, auth = excluded.auth;
end $$;

create or replace function public.isc_push_rimuovi(p_endpoint text)
returns void language sql security definer set search_path = public as $$
  delete from isc_push where endpoint = p_endpoint and auth_uid = auth.uid()
$$;

create or replace function public.isc__accoda_iscritti(p_evento uuid, p_titolo text, p_corpo text, p_url text, p_tag text,
                                                       p_escludi_socio uuid default null, p_escludi_ospite uuid default null)
returns void language sql security definer set search_path = public as $$
  insert into isc_notifiche (destinatari, socio_id, ospite_id, titolo, corpo, url, tag)
  select 'persona', x.socio_id, x.ospite_id, p_titolo, p_corpo, p_url, p_tag
  from (
    select i.socio_id, i.ospite_id from isc_iscrizioni i
     where i.evento_id = p_evento and i.stato <> 'cancellata'
    union
    select e.istruttore_id, null from isc_eventi e where e.id = p_evento and e.istruttore_id is not null
  ) x
  where (x.socio_id is null or x.socio_id is distinct from p_escludi_socio)
    and (x.ospite_id is null or x.ospite_id is distinct from p_escludi_ospite)
    -- una notifica in coda per persona e argomento basta (niente valanghe dalla chat)
    and not exists (select 1 from isc_notifiche q
                     where q.preso_il is null and q.tag = p_tag
                       and q.socio_id is not distinct from x.socio_id and q.ospite_id is not distinct from x.ospite_id)
$$;

-- Prende in carico le notifiche in coda e restituisce un invio per ogni dispositivo destinatario
create or replace function public.isc__prendi_notifiche(p_limite int default 200)
returns table (notifica_id bigint, endpoint text, p256dh text, chiave_auth text, titolo text, corpo text, url text, tag text)
language plpgsql security definer set search_path = public as $$
#variable_conflict use_column
declare v_ids bigint[];
begin
  select array_agg(q.id) into v_ids
    from (select n.id from isc_notifiche n where n.preso_il is null order by n.id limit p_limite for update skip locked) q;
  if v_ids is null then return; end if;
  update isc_notifiche n set preso_il = now() where n.id = any (v_ids);
  return query
  with n as (select * from isc_notifiche z where z.id = any (v_ids)),
  dest as (
    select n.id as nid, d.auth_uid from n join isc_dispositivi d on d.socio_id = n.socio_id and d.stato = 'attivo'
     where n.destinatari = 'persona' and n.socio_id is not null
    union
    select n.id, o.auth_uid from n join isc_ospiti o on o.id = n.ospite_id
     where n.destinatari = 'persona' and o.auth_uid is not null
    union
    select n.id, p.auth_uid from n cross join isc_push p where n.destinatari = 'tutti'
    union
    select n.id, d.auth_uid from n
      join isc_staff st on st.attivo and st.ruolo = 'admin'
      join isc_dispositivi d on d.socio_id = st.socio_id and d.stato = 'attivo'
     where n.destinatari = 'admin'
  )
  select distinct n.id, p.endpoint, p.p256dh, p.auth, n.titolo, n.corpo, n.url, n.tag
    from dest join n on n.id = dest.nid join isc_push p on p.auth_uid = dest.auth_uid;
end $$;

create or replace function public.isc__push_scadute(p_endpoint text[])
returns void language sql security definer set search_path = public as $$
  delete from isc_push where endpoint = any (p_endpoint)
$$;

-- Salite dalla lista d'attesa: confronta lo stato attuale con l'ultimo notificato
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
end $$;

-- ---------------------------------------------------------------------
-- Funzioni della chat
-- ---------------------------------------------------------------------
create or replace function public.isc_chat_invia(p_evento uuid, p_testo text, p_foto text default null,
                                                 p_risposta_a uuid default null, p_socio uuid default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  e       isc_eventi;
  v_socio uuid;
  v_osp   uuid;
  v_nome  text;
  v_testo text := nullif(btrim(coalesce(p_testo, '')), '');
  v_id    uuid;
begin
  if not isc_puo_chat(p_evento) then raise exception 'Per scrivere in questa chat devi essere iscritto'; end if;
  select * into e from isc_eventi where id = p_evento;
  if not found or e.stato = 'bozza' then raise exception 'Evento non trovato'; end if;
  if v_testo is null and p_foto is null then raise exception 'Messaggio vuoto'; end if;
  if p_foto is not null and p_foto not like 'chat/' || p_evento || '/%' then raise exception 'Foto non valida'; end if;

  -- chi scrive: il socio indicato, oppure quello iscritto, oppure lo staff, oppure l'ospite
  if p_socio is not null then
    if not p_socio = any (array(select isc__miei_soci())) then raise exception 'Socio non collegato a questo telefono'; end if;
    v_socio := p_socio;
  else
    select i.socio_id into v_socio from isc_iscrizioni i
     where i.evento_id = p_evento and i.stato <> 'cancellata' and i.socio_id in (select isc__miei_soci()) limit 1;
    if v_socio is null then v_socio := isc__socio_staff(); end if;
    if v_socio is null then v_socio := (select s from isc__miei_soci() s limit 1); end if;
    if v_socio is null then v_osp := isc__mio_ospite(); end if;
  end if;
  if v_socio is null and v_osp is null then raise exception 'Telefono non riconosciuto'; end if;

  if (select count(*) from isc_messaggi m
       where m.creato_il > now() - interval '1 minute'
         and ((v_socio is not null and m.socio_id = v_socio) or (v_osp is not null and m.ospite_id = v_osp))) >= 10 then
    raise exception 'Stai scrivendo troppo in fretta: aspetta un momento';
  end if;

  select coalesce((select isc__nome_breve(nome, cognome) from isc_soci where id = v_socio),
                  (select isc__nome_breve(nome, cognome) || ' (ospite)' from isc_ospiti where id = v_osp))
    into v_nome;

  insert into isc_messaggi (evento_id, socio_id, ospite_id, autore, da_staff, testo, foto_path, risposta_a)
  values (p_evento, v_socio, v_osp, v_nome, isc_e_staff(), v_testo, p_foto, p_risposta_a)
  returning id into v_id;

  perform isc__accoda_iscritti(p_evento, '💬 ' || e.titolo,
                               v_nome || ': ' || coalesce(left(v_testo, 120), '📷 Foto'),
                               '#/chat/' || p_evento, 'chat-' || p_evento, v_socio, v_osp);
  return jsonb_build_object('id', v_id);
end $$;

create or replace function public.isc_chat_elimina(p_messaggio uuid)
returns void language plpgsql security definer set search_path = public as $$
declare m isc_messaggi;
begin
  select * into m from isc_messaggi where id = p_messaggio;
  if not found then raise exception 'Messaggio non trovato'; end if;
  if not (isc_e_staff()
          or m.socio_id in (select isc__miei_soci())
          or (m.ospite_id is not null and m.ospite_id = isc__mio_ospite())) then
    raise exception 'Puoi eliminare solo i tuoi messaggi';
  end if;
  update isc_messaggi set eliminato = true, testo = null where id = p_messaggio;
end $$;

create or replace function public.isc_chat_letto(p_evento uuid)
returns void language sql security definer set search_path = public as $$
  insert into isc_chat_letture (auth_uid, evento_id, letto_il) values (auth.uid(), p_evento, now())
  on conflict (auth_uid, evento_id) do update set letto_il = now()
$$;

-- Le mie chat: eventi recenti o futuri a cui partecipo, con ultimo messaggio e non letti
create or replace function public.isc_chat_elenco()
returns jsonb language sql stable security definer set search_path = public as $$
  with ev as (
    select e.* from isc_eventi e
     where e.stato in ('pubblicato', 'annullato', 'in_arrivo')
       and coalesce(e.data_fine, e.data_inizio) > now() - interval '30 days'
       and isc_puo_chat(e.id)
  ), x as (
    select e.id, e.titolo, e.tipo, e.data_inizio, e.locandina_path,
      (select jsonb_build_object('autore', m.autore, 'testo', case when m.eliminato then 'Messaggio eliminato' else coalesce(m.testo, '📷 Foto') end, 'creato_il', m.creato_il)
         from isc_messaggi m where m.evento_id = e.id order by m.creato_il desc limit 1) as ultimo,
      (select count(*) from isc_messaggi m
        where m.evento_id = e.id and not m.eliminato
          and m.creato_il > coalesce((select l.letto_il from isc_chat_letture l where l.auth_uid = auth.uid() and l.evento_id = e.id), '-infinity')
          and (m.socio_id is null or m.socio_id not in (select isc__miei_soci()))
          and (m.ospite_id is null or m.ospite_id is distinct from isc__mio_ospite())) as non_letti
    from ev e
  )
  select coalesce(jsonb_agg(to_jsonb(x) order by coalesce((x.ultimo ->> 'creato_il')::timestamptz, x.data_inizio) desc), '[]'::jsonb)
    from x
   where x.ultimo is not null or x.data_inizio > now() - interval '1 day'
$$;

-- ---------------------------------------------------------------------
-- Annullamento: avviso in bacheca + notifica agli iscritti
-- ---------------------------------------------------------------------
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

  perform isc__accoda_iscritti(p_evento, '❌ Annullato: ' || e.titolo,
    to_char(e.data_inizio at time zone 'Europe/Rome', 'DD/MM "alle" HH24:MI') || coalesce(' · ' || nullif(btrim(p_motivo), ''), ''),
    '#/evento/' || p_evento, 'annullato-' || p_evento);

  perform isc__log('annulla_evento', p_evento, jsonb_build_object('motivo', p_motivo));
end $$;

-- Notizia inviata anche come notifica a tutti (una volta sola)
create or replace function public.isc_notifica_avviso(p_avviso uuid)
returns void language plpgsql security definer set search_path = public as $$
declare a isc_avvisi;
begin
  perform isc__richiedi_admin();
  select * into a from isc_avvisi where id = p_avviso;
  if not found then raise exception 'Avviso non trovato'; end if;
  if a.notificato_il is not null then raise exception 'La notifica per questo avviso è già stata inviata'; end if;
  insert into isc_notifiche (destinatari, titolo, corpo, url, tag)
  values ('tutti', '📣 ' || a.titolo, left(coalesce(a.testo, ''), 140), '#/notizie', 'avviso-' || a.id);
  update isc_avvisi set notificato_il = now() where id = p_avviso;
end $$;

-- ---------------------------------------------------------------------
-- Compleanni
-- ---------------------------------------------------------------------
create or replace function public.isc__compleanno_in(d date, anno int)
returns date language sql immutable set search_path = public as $$
  select make_date(anno, extract(month from d)::int,
                   case when extract(month from d) = 2 and extract(day from d) = 29
                             and not ((anno % 4 = 0 and anno % 100 <> 0) or anno % 400 = 0) then 28
                        else extract(day from d)::int end)
$$;

create or replace function public.isc__prossimo_compleanno(d date)
returns date language sql stable set search_path = public as $$
  with o as (select (now() at time zone 'Europe/Rome')::date as oggi)
  select case when d is null then null
              when isc__compleanno_in(d, extract(year from o.oggi)::int) >= o.oggi then isc__compleanno_in(d, extract(year from o.oggi)::int)
              else isc__compleanno_in(d, extract(year from o.oggi)::int + 1) end
  from o
$$;

create or replace function public.isc_compleanni(p_giorni int default 14)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  perform isc__richiedi_staff();
  return coalesce((
    select jsonb_agg(jsonb_build_object(
             'nome', s.nome, 'cognome', s.cognome, 'giorno', to_char(isc__prossimo_compleanno(s.data_nascita), 'DD/MM'),
             'fra_giorni', isc__prossimo_compleanno(s.data_nascita) - (now() at time zone 'Europe/Rome')::date,
             'anni', extract(year from isc__prossimo_compleanno(s.data_nascita))::int - extract(year from s.data_nascita)::int)
           order by isc__prossimo_compleanno(s.data_nascita), s.cognome)
      from isc_soci s
     where s.attivo and s.data_nascita is not null
       and isc__prossimo_compleanno(s.data_nascita) - (now() at time zone 'Europe/Rome')::date between 0 and p_giorni), '[]'::jsonb);
end $$;

-- ---------------------------------------------------------------------
-- Statistiche
-- ---------------------------------------------------------------------
-- Presenze: se per l'evento è stato fatto l'appello contano i presenti, altrimenti gli iscritti confermati
create or replace function public.isc__presenze(p_dal timestamptz, p_al timestamptz)
returns table (evento_id uuid, data_inizio timestamptz, tipo text, socio_id uuid, ospite_id uuid, ruolo text)
language sql stable security definer set search_path = public as $$
  with ev as (
    select e.* from isc_eventi e
     where e.stato = 'pubblicato' and e.evento_padre_id is null
       and e.data_inizio >= p_dal and e.data_inizio < p_al and e.data_inizio <= now()
  ), app as (
    select i.evento_id, bool_or(i.presente is not null) as fatto
      from isc_iscrizioni i where i.evento_id in (select id from ev) group by i.evento_id
  )
  select e.id, e.data_inizio, e.tipo, i.socio_id, i.ospite_id, i.ruolo
    from ev e
    join isc_iscrizioni i on i.evento_id = e.id
    left join app a on a.evento_id = e.id
   where (coalesce(a.fatto, false) and i.presente is true)
      or (not coalesce(a.fatto, false)
          and exists (select 1 from isc__stati(e.id) s where s.iscrizione_id = i.id and s.stato in ('confermato', 'istruttore')))
$$;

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
          'istruttori', (select count(*) from pres p where p.evento_id = e.id and p.ruolo = 'istruttore'),
          'appello', exists (select 1 from isc_iscrizioni i where i.evento_id = e.id and i.presente is not null))
        order by e.data_inizio) from ev e), '[]'::jsonb),
      'mesi', coalesce((select jsonb_agg(m order by m ->> 'mese', m ->> 'tipo') from (
          select jsonb_build_object('mese', q.mese, 'tipo', q.tipo, 'eventi', count(*),
                   'camminatori', sum(q.cam), 'ospiti', sum(q.osp), 'istruttori', sum(q.ist)) as m
            from (select to_char(e.data_inizio at time zone 'Europe/Rome', 'YYYY-MM') as mese, e.tipo,
                         (select count(*) from pres p where p.evento_id = e.id and p.ruolo = 'camminatore' and p.socio_id is not null) as cam,
                         (select count(*) from pres p where p.evento_id = e.id and p.ospite_id is not null) as osp,
                         (select count(*) from pres p where p.evento_id = e.id and p.ruolo = 'istruttore') as ist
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
                   'ultima', to_char(max(p.data_inizio) at time zone 'Europe/Rome', 'YYYY-MM-DD')) as c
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

-- ---------------------------------------------------------------------
-- Lavori pianificati
-- ---------------------------------------------------------------------
create or replace function public.isc__chiama_push(p_corpo jsonb)
returns void language plpgsql security definer set search_path = public as $$
declare v_seg text;
begin
  select decrypted_secret into v_seg from vault.decrypted_secrets where name = 'isc_cron_secret';
  if v_seg is null then return; end if;
  perform net.http_post(
    url := 'https://qzdjirywldtzryngszer.supabase.co/functions/v1/isc-push',
    body := p_corpo,
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-cron-secret', v_seg),
    timeout_milliseconds := 20000);
end $$;

create or replace function public.isc__cron_minuto()
returns void language plpgsql security definer set search_path = public as $$
begin
  perform isc__prepara_notifiche();
  if exists (select 1 from isc_notifiche where preso_il is null) then
    perform isc__chiama_push('{"azione":"invia"}'::jsonb);
  end if;
end $$;

create or replace function public.isc__cron_giorno()
returns void language plpgsql security definer set search_path = public as $$
declare v_nomi text;
begin
  -- compleanni di oggi: promemoria agli amministratori
  select string_agg(s.nome || ' ' || s.cognome, ', ' order by s.cognome) into v_nomi
    from isc_soci s where s.attivo and s.data_nascita is not null
     and isc__prossimo_compleanno(s.data_nascita) = (now() at time zone 'Europe/Rome')::date;
  if v_nomi is not null then
    insert into isc_notifiche (destinatari, titolo, corpo, url, tag)
    values ('admin', '🎂 Compleanni di oggi', v_nomi, '#/admin', 'compleanni');
  end if;
  -- pulizie
  delete from isc_notifiche where creato_il < now() - interval '30 days';
  perform isc__chiama_push('{"azione":"pulizia"}'::jsonb);
end $$;

-- Chat da pulire (eventi finiti da più di 30 giorni): foto da togliere, poi messaggi da cancellare
create or replace function public.isc__chat_vecchie_foto()
returns table (path text) language sql stable security definer set search_path = public as $$
  select m.foto_path from isc_messaggi m join isc_eventi e on e.id = m.evento_id
   where m.foto_path is not null and coalesce(e.data_fine, e.data_inizio) < now() - interval '30 days'
$$;
create or replace function public.isc__chat_pulisci()
returns int language plpgsql security definer set search_path = public as $$
declare n int;
begin
  delete from isc_messaggi m using isc_eventi e
   where e.id = m.evento_id and coalesce(e.data_fine, e.data_inizio) < now() - interval '30 days';
  get diagnostics n = row_count;
  delete from isc_chat_letture l using isc_eventi e
   where e.id = l.evento_id and coalesce(e.data_fine, e.data_inizio) < now() - interval '30 days';
  return n;
end $$;

-- ---------------------------------------------------------------------
-- isc_io: aggiunge il totale dei messaggi non letti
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
    'chat_non_letti', (select coalesce(sum((x ->> 'non_letti')::int), 0) from jsonb_array_elements(isc_chat_elenco()) x),
    'impostazioni', coalesce((select jsonb_object_agg(chiave, valore) from isc_impostazioni where pubblica), '{}'::jsonb));
end $$;

-- ---------------------------------------------------------------------
-- Importazione: anche la data di nascita
-- ---------------------------------------------------------------------
create or replace function public.isc__data_testo(p text)
returns date language plpgsql stable set search_path = public as $$
declare t text := btrim(coalesce(p, '')); m text[]; a int;
begin
  if t = '' then return null; end if;
  m := regexp_match(t, '^(\d{4})-(\d{1,2})-(\d{1,2})');
  if m is not null then return make_date(m[1]::int, m[2]::int, m[3]::int); end if;
  m := regexp_match(t, '^(\d{1,2})[/.\-](\d{1,2})[/.\-](\d{2,4})$');
  if m is not null then
    a := m[3]::int;
    if a < 100 then a := a + case when a <= (extract(year from now())::int % 100) then 2000 else 1900 end; end if;
    return make_date(a, m[2]::int, m[1]::int);
  end if;
  raise exception 'data non valida';
exception when others then
  raise exception 'Data non valida: %', t;
end $$;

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
    if lower(coalesce(x ->> 'ruolo', '')) in ('socio', 'istruttore') then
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

create or replace function public.isc_import_applica(p_righe jsonb, p_nome_file text default null, p_disattiva boolean default true)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v   record;
  n_new int := 0; n_mod int := 0; n_ria int := 0; n_dis int := 0; n_err int := 0;
begin
  perform isc__richiedi_admin();

  for v in select * from isc__import_valuta(p_righe) loop
    if v.esito = 'nuovo' then
      insert into isc_soci (nome, cognome, telefono, email, stagione, id_esterno, ruolo, data_nascita)
      values (v.dati ->> 'nome', v.dati ->> 'cognome', v.dati ->> 'telefono', v.dati ->> 'email',
              v.dati ->> 'stagione', v.dati ->> 'id_esterno', coalesce(v.dati ->> 'ruolo', 'socio'),
              (v.dati ->> 'data_nascita')::date);
      n_new := n_new + 1;
    elsif v.esito in ('modificato', 'riattivato') then
      update isc_soci set
        nome         = v.dati ->> 'nome',
        cognome      = v.dati ->> 'cognome',
        telefono     = case when v.dati ? 'telefono'     then v.dati ->> 'telefono'     else telefono end,
        email        = case when v.dati ? 'email'        then v.dati ->> 'email'        else email end,
        stagione     = case when v.dati ? 'stagione'     then v.dati ->> 'stagione'     else stagione end,
        id_esterno   = case when v.dati ? 'id_esterno'   then v.dati ->> 'id_esterno'   else id_esterno end,
        ruolo        = case when v.dati ? 'ruolo'        then v.dati ->> 'ruolo'        else ruolo end,
        data_nascita = case when v.dati ? 'data_nascita' then (v.dati ->> 'data_nascita')::date else data_nascita end,
        attivo       = true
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
-- Permessi
-- ---------------------------------------------------------------------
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
-- usate dalla Edge Function con la chiave di servizio
grant execute on function public.isc__prendi_notifiche(int), public.isc__push_scadute(text[]),
                          public.isc__chat_vecchie_foto(), public.isc__chat_pulisci() to service_role;

-- Lavori pianificati
select cron.schedule('isc-ogni-minuto', '* * * * *', $$ select public.isc__cron_minuto() $$);
select cron.schedule('isc-ogni-giorno', '0 7 * * *', $$ select public.isc__cron_giorno() $$);

-- Lettura dei segreti per la Edge Function (solo chiave di servizio)
create or replace function public.isc__segreti_push()
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_object_agg(name, decrypted_secret) from vault.decrypted_secrets
   where name in ('isc_cron_secret', 'isc_vapid_private', 'isc_vapid_public', 'isc_vapid_subject')
$$;
revoke all on function public.isc__segreti_push() from public, anon, authenticated;
grant execute on function public.isc__segreti_push() to service_role;
