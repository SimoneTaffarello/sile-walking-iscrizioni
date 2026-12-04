-- =====================================================================
-- Sile Walking · App iscrizioni · 01 · Tabelle
-- Progetto Supabase: nws2026 · tutte le tabelle hanno prefisso isc_
-- =====================================================================

-- Impostazioni modificabili dall'area coordinatore -----------------------
create table public.isc_impostazioni (
  chiave        text primary key,
  valore        jsonb not null,
  pubblica      boolean not null default false,  -- leggibile dai soci
  descrizione   text,
  aggiornato_il timestamptz not null default now()
);

-- Anagrafica soci ---------------------------------------------------------
create table public.isc_soci (
  id             uuid primary key default gen_random_uuid(),
  nome           text not null,
  cognome        text not null,
  telefono       text,                 -- normalizzato +39...; non unico (coppie che condividono il telefono)
  email          text,
  stagione       text,
  ruolo          text not null default 'socio' check (ruolo in ('socio','istruttore')),
  attivo         boolean not null default true,
  id_esterno     text unique,          -- codice Golee / tessera, se disponibile
  note           text,
  creato_il      timestamptz not null default now(),
  aggiornato_il  timestamptz not null default now(),
  disattivato_il timestamptz
);
create index isc_soci_telefono_idx on public.isc_soci (telefono);

-- Dispositivi riconosciuti (sessione Supabase Auth -> socio) ---------------
create table public.isc_dispositivi (
  id             uuid primary key default gen_random_uuid(),
  auth_uid       uuid not null references auth.users(id) on delete cascade,
  socio_id       uuid not null references public.isc_soci(id) on delete cascade,
  stato          text not null default 'attivo' check (stato in ('attivo','in_attesa','revocato')),
  descrizione    text,
  creato_il      timestamptz not null default now(),
  approvato_da   uuid references public.isc_soci(id) on delete set null,
  approvato_il   timestamptz,
  ultimo_accesso timestamptz,
  unique (auth_uid, socio_id)
);
create index isc_dispositivi_socio_idx on public.isc_dispositivi (socio_id);

-- Ospiti (non soci) ---------------------------------------------------------
create table public.isc_ospiti (
  id               uuid primary key default gen_random_uuid(),
  auth_uid         uuid unique references auth.users(id) on delete set null,
  nome             text not null,
  cognome          text not null,
  telefono         text not null,
  creato_il        timestamptz not null default now(),
  ultimo_evento_il timestamptz
);

-- Staff -----------------------------------------------------------------------
create table public.isc_staff (
  socio_id    uuid primary key references public.isc_soci(id) on delete cascade,
  ruolo       text not null check (ruolo in ('admin','istruttore')),
  attivo      boolean not null default true,
  nominato_da uuid references public.isc_soci(id) on delete set null,
  nominato_il timestamptz not null default now()
);

-- Tentativi di riconoscimento (limite anti-abuso) ---------------------------------
create table public.isc_tentativi (
  id        bigint generated always as identity primary key,
  auth_uid  uuid,
  telefono  text,
  creato_il timestamptz not null default now()
);
create index isc_tentativi_uid_idx on public.isc_tentativi (auth_uid, creato_il);

-- Luoghi -------------------------------------------------------------------------
create table public.isc_luoghi (
  id        uuid primary key default gen_random_uuid(),
  nome      text not null,
  indirizzo text,
  lat       numeric(9,6),
  lng       numeric(9,6),
  note      text,
  attivo    boolean not null default true,
  ordine    int not null default 0
);

-- Modelli di allenamento ricorrenti --------------------------------------------------
create table public.isc_modelli (
  id                        uuid primary key default gen_random_uuid(),
  nome                      text not null,
  giorno_settimana          smallint not null check (giorno_settimana between 1 and 7), -- 1 = lunedì
  ora_inizio                time not null,
  durata_minuti             int not null default 90,
  luogo_id                  uuid references public.isc_luoghi(id),
  tipo_attivita             text,             -- es. camminata, tecnica in campo
  posti                     int check (posti is null or posti >= 0),
  istruttore_id             uuid references public.isc_soci(id) on delete set null,
  apertura_giorni_prima     int,              -- null = apre alla pubblicazione
  apertura_ora              time,
  chiusura_giorni_prima     int not null default 0,
  chiusura_ora              time,             -- null = chiude all'inizio
  spuntato_di_default       boolean not null default true,
  aperto_ospiti             boolean not null default false,
  istruttori_occupano_posti boolean not null default false,
  gruppo_alternativo        text,             -- stessa etichetta = ci si iscrive a uno solo
  ordine                    int not null default 0,
  attivo                    boolean not null default true
);

-- Eventi: allenamenti e uscite -------------------------------------------------------
create table public.isc_eventi (
  id                        uuid primary key default gen_random_uuid(),
  tipo                      text not null check (tipo in ('allenamento','uscita')),
  modello_id                uuid references public.isc_modelli(id) on delete set null,
  evento_padre_id           uuid references public.isc_eventi(id) on delete cascade,
  settimana                 date,             -- lunedì della settimana (allenamenti da modello)
  titolo                    text not null,
  tipo_attivita             text,
  descrizione               text,
  data_inizio               timestamptz not null,
  data_fine                 timestamptz,
  luogo_id                  uuid references public.isc_luoghi(id),
  ritrovo_testo             text,
  posti                     int check (posti is null or posti >= 0),
  istruttori_occupano_posti boolean not null default false,
  aperto_ospiti             boolean not null default false,
  quota_testo               text,
  apertura_iscrizioni       timestamptz,
  chiusura_iscrizioni       timestamptz,
  stato                     text not null default 'bozza'
                            check (stato in ('bozza','in_arrivo','pubblicato','annullato')),
  motivo_annullamento       text,
  annullato_il              timestamptz,
  istruttore_id             uuid references public.isc_soci(id) on delete set null,
  gruppo_alternativo        uuid,
  ripensamento_attivo       boolean not null default false,
  ripensamento_minuti       int check (ripensamento_minuti is null or ripensamento_minuti > 0),
  appello_attivo            boolean not null default false,
  appello_chiuso            boolean not null default false,
  locandina_path            text,
  creato_da                 uuid references public.isc_soci(id) on delete set null,
  creato_il                 timestamptz not null default now(),
  aggiornato_il             timestamptz not null default now(),
  unique (modello_id, settimana)
);
create index isc_eventi_data_idx on public.isc_eventi (data_inizio);

create table public.isc_eventi_giorni (
  id           uuid primary key default gen_random_uuid(),
  evento_id    uuid not null references public.isc_eventi(id) on delete cascade,
  giorno       date not null,
  titolo       text,
  orari        text,
  percorso     text,
  km           numeric(5,1),
  dislivello_m int,
  pranzo       text,
  cosa_portare text,
  note         text,
  unique (evento_id, giorno)
);

create table public.isc_eventi_foto (
  id         uuid primary key default gen_random_uuid(),
  evento_id  uuid not null references public.isc_eventi(id) on delete cascade,
  path       text not null,
  ordine     int not null default 0,
  didascalia text
);
create index isc_eventi_foto_evento_idx on public.isc_eventi_foto (evento_id);

-- Iscrizioni (mai cancellate: servono allo storico) -------------------------------------
create table public.isc_iscrizioni (
  id               uuid primary key default gen_random_uuid(),
  n                bigint generated always as identity,  -- spareggio a parità di orario
  evento_id        uuid not null references public.isc_eventi(id) on delete cascade,
  socio_id         uuid references public.isc_soci(id),
  ospite_id        uuid references public.isc_ospiti(id) on delete cascade,
  ruolo            text not null default 'camminatore' check (ruolo in ('camminatore','istruttore')),
  priorita_il      timestamptz not null default now(),
  stato            text not null default 'attiva' check (stato in ('attiva','in_sospeso','cancellata')),
  sospesa_il       timestamptz,
  sospesa_fino_il  timestamptz,
  cancellata_il    timestamptz,
  presente         boolean,
  stato_notificato text,
  creata_da        uuid references public.isc_soci(id) on delete set null,
  creata_il        timestamptz not null default now(),
  aggiornata_il    timestamptz not null default now(),
  check ((socio_id is null) <> (ospite_id is null)),
  unique (evento_id, socio_id),
  unique (evento_id, ospite_id)
);
create index isc_iscrizioni_socio_idx on public.isc_iscrizioni (socio_id);
create index isc_iscrizioni_ospite_idx on public.isc_iscrizioni (ospite_id);

-- Bacheca -------------------------------------------------------------------------------
create table public.isc_avvisi (
  id            uuid primary key default gen_random_uuid(),
  titolo        text not null,
  testo         text,
  immagine_path text,
  categoria     text not null default 'avviso' check (categoria in ('avviso','info_utile')),
  in_evidenza   boolean not null default false,
  pubblica_dal  timestamptz not null default now(),
  scade_il      timestamptz,
  evento_id     uuid references public.isc_eventi(id) on delete set null,
  invia_push    boolean not null default false,
  ordine        int not null default 0,
  creato_da     uuid references public.isc_soci(id) on delete set null,
  creato_il     timestamptz not null default now(),
  aggiornato_il timestamptz not null default now()
);

-- Registri -----------------------------------------------------------------------------------
create table public.isc_importazioni (
  id           uuid primary key default gen_random_uuid(),
  eseguita_il  timestamptz not null default now(),
  nome_file    text,
  nuovi        int not null default 0,
  modificati   int not null default 0,
  riattivati   int not null default 0,
  disattivati  int not null default 0,
  eseguita_da  uuid references public.isc_soci(id) on delete set null
);

create table public.isc_registro (
  id        bigint generated always as identity primary key,
  il        timestamptz not null default now(),
  socio_id  uuid references public.isc_soci(id) on delete set null,   -- chi ha fatto l'azione
  azione    text not null,
  evento_id uuid references public.isc_eventi(id) on delete set null,
  dettagli  jsonb
);

-- Aggiornamento automatico di aggiornato_il ------------------------------------------------------
create or replace function public.isc__tocca()
returns trigger language plpgsql set search_path = '' as $$
begin
  if tg_table_name = 'isc_iscrizioni' then
    new.aggiornata_il := now();
  else
    new.aggiornato_il := now();
  end if;
  return new;
end $$;

create trigger isc_soci_tocca       before update on public.isc_soci       for each row execute function public.isc__tocca();
create trigger isc_eventi_tocca     before update on public.isc_eventi     for each row execute function public.isc__tocca();
create trigger isc_avvisi_tocca     before update on public.isc_avvisi     for each row execute function public.isc__tocca();
create trigger isc_iscrizioni_tocca before update on public.isc_iscrizioni for each row execute function public.isc__tocca();
create trigger isc_impost_tocca     before update on public.isc_impostazioni for each row execute function public.isc__tocca();
