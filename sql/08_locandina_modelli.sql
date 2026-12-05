-- =====================================================================
-- Sile Walking · App iscrizioni · 08 · Locandina di default sui modelli
-- La locandina del modello viene copiata su ogni allenamento pubblicato
-- da quel modello; sulla singola data si può poi sostituire.
-- =====================================================================

alter table public.isc_modelli add column if not exists locandina_path text;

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
                            gruppo_alternativo, ripensamento_attivo, locandina_path, creato_da)
    values ('allenamento', m.id, p_lunedi, m.nome, m.tipo_attivita, o.inizio, o.fine,
            coalesce(nullif(x ->> 'luogo_id', '')::uuid, m.luogo_id),
            nullif(x ->> 'ritrovo_testo', ''),
            case when x ? 'posti' then nullif(x ->> 'posti', '')::int else m.posti end,
            m.istruttori_occupano_posti, m.aperto_ospiti, o.apertura, o.chiusura, 'pubblicato',
            m.istruttore_id,
            case when m.gruppo_alternativo is null then null
                 else md5(p_lunedi::text || '|' || lower(btrim(m.gruppo_alternativo)))::uuid end,
            false, m.locandina_path, isc__socio_staff());
    v_n := v_n + 1;
  end loop;

  perform isc__log('pubblica_settimana', null, jsonb_build_object('settimana', p_lunedi, 'eventi', v_n));
  return jsonb_build_object('creati', v_n);
end $$;

revoke all on function public.isc_pubblica_settimana(date, jsonb) from public, anon;
grant execute on function public.isc_pubblica_settimana(date, jsonb) to authenticated;
