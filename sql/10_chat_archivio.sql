-- =====================================================================
-- Sile Walking · App iscrizioni · 10 · Chat in archivio (non si cancellano)
-- - nessuna pulizia automatica di messaggi e foto
-- - 7 giorni dopo la fine dell'evento la chat passa in archivio: si legge, non si scrive
-- - ogni messaggio può essere eliminato solo da chi l'ha scritto
-- - soci inattivi dopo 120 giorni (4 mesi)
-- =====================================================================

drop function if exists public.isc__chat_vecchie_foto();
drop function if exists public.isc__chat_pulisci();

create or replace function public.isc__chat_archiviata(p_evento uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce((select coalesce(e.data_fine, e.data_inizio) < now() - interval '7 days'
                     from isc_eventi e where e.id = p_evento), true)
$$;

create or replace function public.isc__cron_giorno()
returns void language plpgsql security definer set search_path = public as $$
declare v_nomi text;
begin
  select string_agg(s.nome || ' ' || s.cognome, ', ' order by s.cognome) into v_nomi
    from isc_soci s where s.attivo and s.data_nascita is not null
     and isc__prossimo_compleanno(s.data_nascita) = (now() at time zone 'Europe/Rome')::date;
  if v_nomi is not null then
    insert into isc_notifiche (destinatari, titolo, corpo, url, tag)
    values ('admin', '🎂 Compleanni di oggi', v_nomi, '#/admin', 'compleanni');
  end if;
  delete from isc_notifiche where creato_il < now() - interval '30 days';   -- solo la coda tecnica delle notifiche
end $$;

create or replace function public.isc_chat_elimina(p_messaggio uuid)
returns void language plpgsql security definer set search_path = public as $$
declare m isc_messaggi;
begin
  select * into m from isc_messaggi where id = p_messaggio;
  if not found then raise exception 'Messaggio non trovato'; end if;
  if not (m.socio_id in (select isc__miei_soci())
          or (m.ospite_id is not null and m.ospite_id = isc__mio_ospite())) then
    raise exception 'Puoi eliminare solo i tuoi messaggi';
  end if;
  update isc_messaggi set eliminato = true, testo = null where id = p_messaggio;
end $$;

create or replace function public.isc_chat_elenco()
returns jsonb language sql stable security definer set search_path = public as $$
  with ev as (
    select e.* from isc_eventi e
     where e.stato in ('pubblicato', 'annullato', 'in_arrivo')
       and isc_puo_chat(e.id)
       and (coalesce(e.data_fine, e.data_inizio) > now() - interval '7 days'
            or exists (select 1 from isc_messaggi m where m.evento_id = e.id))
  ), x as (
    select e.id, e.titolo, e.tipo, e.data_inizio, e.locandina_path,
      coalesce(e.data_fine, e.data_inizio) < now() - interval '7 days' as archiviata,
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

-- Nessun messaggio nuovo nelle chat in archivio
create or replace function public.isc__chat_non_archiviata()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if isc__chat_archiviata(new.evento_id) then raise exception 'Questa chat è in archivio: si può solo leggere'; end if;
  return new;
end $$;
drop trigger if exists isc_messaggi_archivio on public.isc_messaggi;
create trigger isc_messaggi_archivio before insert on public.isc_messaggi
  for each row execute function public.isc__chat_non_archiviata();

revoke all on function public.isc__chat_archiviata(uuid), public.isc__cron_giorno(),
                       public.isc__chat_non_archiviata() from public, anon, authenticated;
revoke all on function public.isc_chat_elimina(uuid), public.isc_chat_elenco() from public, anon;
grant execute on function public.isc_chat_elimina(uuid), public.isc_chat_elenco() to authenticated;

update public.isc_impostazioni set valore = '120' where chiave = 'giorni_inattivita';
