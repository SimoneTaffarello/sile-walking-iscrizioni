-- =====================================================================
-- Sile Walking · App iscrizioni · 05 · Correzioni dopo il collaudo
-- 1) l'orario di priorità usa l'orologio reale (clock_timestamp), così due
--    operazioni nella stessa transazione non risultano "simultanee"
-- 2) nome abbreviato nullo se mancano nome e cognome (ospiti in elenco)
-- =====================================================================

alter table public.isc_iscrizioni alter column priorita_il set default clock_timestamp();

create or replace function public.isc__nome_breve(p_nome text, p_cognome text)
returns text language sql immutable set search_path = public as $$
  select case when p_nome is null and p_cognome is null then null
              else btrim(initcap(btrim(coalesce(p_nome, ''))) || ' ' || upper(left(btrim(coalesce(p_cognome, '')), 1)) || '.') end
$$;

create or replace function public.isc__iscrivi(p_evento uuid, p_socio uuid, p_ospite uuid, p_ruolo text, p_attore uuid)
returns void language plpgsql security definer set search_path = public as $$
declare
  r isc_iscrizioni;
begin
  select * into r from isc_iscrizioni
   where evento_id = p_evento
     and ((p_socio is not null and socio_id = p_socio) or (p_ospite is not null and ospite_id = p_ospite));

  if not found then
    insert into isc_iscrizioni (evento_id, socio_id, ospite_id, ruolo, creata_da, priorita_il)
    values (p_evento, p_socio, p_ospite, p_ruolo, p_attore, clock_timestamp());
  elsif r.stato = 'attiva' then
    update isc_iscrizioni set ruolo = p_ruolo, priorita_il = clock_timestamp()
     where id = r.id and ruolo <> p_ruolo;
  elsif r.stato = 'in_sospeso' and r.ruolo = p_ruolo then
    update isc_iscrizioni set stato = 'attiva', sospesa_il = null, sospesa_fino_il = null where id = r.id;
  else
    update isc_iscrizioni
       set stato = 'attiva', ruolo = p_ruolo, priorita_il = clock_timestamp(),
           cancellata_il = null, sospesa_il = null, sospesa_fino_il = null
     where id = r.id;
  end if;
end $$;

revoke all on function public.isc__nome_breve(text, text) from public, anon, authenticated;
revoke all on function public.isc__iscrivi(uuid, uuid, uuid, text, uuid) from public, anon, authenticated;
