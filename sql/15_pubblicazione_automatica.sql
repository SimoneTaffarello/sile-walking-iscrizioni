-- =====================================================================
-- Sile Walking · App iscrizioni · 15 · Pubblicazione automatica della settimana
-- Ogni settimana, nel giorno e all'ora scelti (default domenica 12:00, ora italiana),
-- l'app crea gli allenamenti della settimana successiva dai modelli spuntati di default,
-- con locandina e messaggio del modello. Se la settimana è già stata preparata a mano
-- (Programma la settimana / il mese) non fa nulla. Agli amministratori arriva una notifica per condividerla su WhatsApp.
-- Impostazioni (Area coordinatore → Impostazioni): pubblica_auto_attiva, pubblica_auto_giorno, pubblica_auto_ora.
-- =====================================================================

insert into public.isc_impostazioni (chiave, valore, pubblica, descrizione) values
  ('pubblica_auto_attiva', 'true',      false, 'Pubblica da sola la settimana successiva'),
  ('pubblica_auto_giorno', '"7"',       false, 'Giorno della pubblicazione automatica (1 = lunedì … 7 = domenica)'),
  ('pubblica_auto_ora',    '"12:00"',   false, 'Ora della pubblicazione automatica (HH:MM, ora italiana)'),
  ('pubblica_auto_ultima', '""',        false, 'Ultima settimana pubblicata in automatico (lunedì), per non ripetere')
on conflict (chiave) do nothing;

create or replace function public.isc__pubblica_auto()
returns void language plpgsql security definer set search_path = public as $$
declare
  v_qui  timestamp := now() at time zone 'Europe/Rome';
  v_ora  text := isc__imp_txt('pubblica_auto_ora', '12:00');
  v_lun  date;
  m      isc_modelli;
  v_n    int := 0;
begin
  if isc__imp_txt('pubblica_auto_attiva', 'false') <> 'true' then return; end if;
  if extract(isodow from v_qui) <> isc__imp_int('pubblica_auto_giorno', 7) then return; end if;
  if v_ora !~ '^\d{1,2}:\d{2}$' then v_ora := '12:00'; end if;
  if v_qui::time < v_ora::time then return; end if;

  v_lun := (v_qui::date - (extract(isodow from v_qui)::int - 1)) + 7;   -- lunedì della settimana successiva
  if isc__imp_txt('pubblica_auto_ultima', '') = v_lun::text then return; end if;   -- già fatta
  update isc_impostazioni set valore = to_jsonb(v_lun::text) where chiave = 'pubblica_auto_ultima';
  -- la settimana è già stata preparata a mano (Programma la settimana / il mese): non si tocca
  if exists (select 1 from isc_eventi where settimana = v_lun and modello_id is not null) then return; end if;

  for m in select * from isc_modelli where attivo and spuntato_di_default order by giorno_settimana, ora_inizio, ordine loop
    if isc__crea_da_modello(m.id, v_lun + (m.giorno_settimana - 1), '{}'::jsonb, 'pubblicato', false) is not null then
      v_n := v_n + 1;
    end if;
  end loop;

  perform isc__log('pubblica_settimana_auto', null, jsonb_build_object('settimana', v_lun, 'eventi', v_n));
  if v_n > 0 then
    insert into isc_notifiche (destinatari, titolo, corpo, url, tag)
    values ('admin', '📤 Settimana pubblicata',
            v_n || ' allenamenti dal ' || to_char(v_lun, 'DD/MM') || ': condividili nel gruppo WhatsApp',
            '#/admin', 'settimana-' || v_lun);
  end if;
end $$;

revoke all on function public.isc__pubblica_auto() from public, anon, authenticated;

-- Controllo ogni 10 minuti (la funzione esce subito se non è il momento)
select cron.schedule('isc-pubblica-settimana', '*/10 * * * *', $$ select public.isc__pubblica_auto() $$);
