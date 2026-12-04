-- =====================================================================
-- Sile Walking · App iscrizioni · 07
-- 1) Keep-alive: una funzione minima chiamata ogni giorno da GitHub Actions
--    per evitare che il progetto gratuito vada in pausa.
-- 2) Importazione: i membri dello staff assenti dal file NON vengono
--    disattivati (altrimenti un file incompleto chiuderebbe fuori l'admin).
-- =====================================================================

create table public.isc_keep_alive (
  id bigint generated always as identity primary key,
  il timestamptz not null default now()
);
alter table public.isc_keep_alive enable row level security;
revoke all on public.isc_keep_alive from anon, authenticated;

create or replace function public.isc_ping()
returns timestamptz language sql security definer set search_path = public as $$
  delete from isc_keep_alive where il < now() - interval '7 days';
  insert into isc_keep_alive default values returning il;
$$;
revoke all on function public.isc_ping() from public, anon, authenticated;
grant execute on function public.isc_ping() to anon;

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

  -- soci attivi assenti dal file (lo staff non viene mai disattivato in automatico)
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

revoke all on function public.isc__import_valuta(jsonb) from public, anon, authenticated;
