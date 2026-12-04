-- =====================================================================
-- Sile Walking · App iscrizioni · 90 · DATI DI PROVA (tutti finti)
-- Soci con id_esterno 'PROVA-..', eventi e avvisi con titolo '[PROVA] ..'.
-- Si rimuovono con 91_pulizia_dati_prova.sql
-- Numeri di telefono finti: +39 300 000 00xx
-- =====================================================================

do $$
declare
  v_lun   date := (date_trunc('week', (now() at time zone 'Europe/Rome')::date + 7))::date;  -- lunedì prossimo
  v_dom   date := v_lun + 6;
  l_alb   uuid; l_ist uuid; l_mad uuid;
  m       record;
  o       record;
  v_usc   uuid; v_usc2 uuid;
  v_istr  uuid;
  s       record;
  k       int := 0;
begin
  -- Soci finti
  insert into isc_soci (nome, cognome, telefono, stagione, ruolo, id_esterno, note) values
    ('Marco',   'Rossi',     '300 000 0001', '2026/27', 'socio',      'PROVA-01', 'PROVA'),
    ('Luigi',   'Galli',     '300 000 0002', '2026/27', 'istruttore', 'PROVA-02', 'PROVA'),
    ('Roberta', 'Fabbri',    '300 000 0003', '2026/27', 'socio',      'PROVA-03', 'PROVA'),
    ('Anna',    'Bianchi',   '300 000 0004', '2026/27', 'socio',      'PROVA-04', 'PROVA'),
    ('Paolo',   'Conti',     '300 000 0005', '2026/27', 'socio',      'PROVA-05', 'PROVA'),
    ('Sara',    'De Luca',   '300 000 0006', '2026/27', 'socio',      'PROVA-06', 'PROVA'),
    ('Gino',    'Esposito',  '300 000 0007', '2026/27', 'socio',      'PROVA-07', 'PROVA'),
    ('Elena',   'Ferri',     '300 000 0008', '2026/27', 'socio',      'PROVA-08', 'PROVA'),
    ('Mario',   'Ricci',     '300 000 0009', '2026/27', 'socio',      'PROVA-09', 'PROVA'),
    ('Lucia',   'Testa',     '300 000 0010', '2026/27', 'socio',      'PROVA-10', 'PROVA'),
    ('Franco',  'Villa',     '300 000 0011', '2026/27', 'socio',      'PROVA-11', 'PROVA'),
    ('Giulia',  'Moretti',   '300 000 0012', '2026/27', 'socio',      'PROVA-12', 'PROVA'),
    ('Carlo',   'Marini',    '300 000 0013', '2026/27', 'socio',      'PROVA-13', 'PROVA'),
    -- coppia che condivide il telefono
    ('Teresa',  'Lombardi',  '300 000 0014', '2026/27', 'socio',      'PROVA-14', 'PROVA'),
    ('Bruno',   'Lombardi',  '300 000 0014', '2026/27', 'socio',      'PROVA-15', 'PROVA');

  select id into v_istr from isc_soci where id_esterno = 'PROVA-02';

  -- Luoghi (senza coordinate: si aggiungono dall'area coordinatore)
  insert into isc_luoghi (nome, indirizzo, ordine, note) values ('[PROVA] Campo di Albaredo', 'Albaredo, Vedelago (TV)', 1, 'PROVA') returning id into l_alb;
  insert into isc_luoghi (nome, indirizzo, ordine, note) values ('[PROVA] Istrana', 'Istrana (TV)', 2, 'PROVA') returning id into l_ist;
  insert into isc_luoghi (nome, indirizzo, ordine, note) values ('[PROVA] Madonna dell''Albera', 'Madonna dell''Albera', 3, 'PROVA') returning id into l_mad;

  -- Modelli ricorrenti
  insert into isc_modelli (nome, giorno_settimana, ora_inizio, durata_minuti, luogo_id, tipo_attivita, posti,
                           istruttore_id, apertura_giorni_prima, apertura_ora, chiusura_giorni_prima, chiusura_ora,
                           gruppo_alternativo, ordine) values
    ('[PROVA] Tecnica in campo',      1, '18:30', 60, l_alb, 'Tecnica in campo', 15, v_istr, null, null, 0, null,    null,  1),
    ('[PROVA] Camminata serale',      1, '20:00', 90, l_alb, 'Camminata',        25, v_istr, null, null, 0, null,    null,  2),
    ('[PROVA] Mercoledì in cammino',  3, '20:00', 90, l_ist, 'Camminata',        25, v_istr, null, null, 0, null,    'mer', 3),
    ('[PROVA] Mercoledì tecnica',     3, '20:00', 90, l_ist, 'Tecnica in campo', 15, v_istr, null, null, 0, null,    'mer', 4),
    ('[PROVA] Allenamento del sabato',6, '09:00', 120, l_mad, 'Camminata',       30, v_istr, null, null, 1, '21:00', null,  5);

  -- Settimana prossima pubblicata (come farebbe "Pubblica settimana")
  for m in select * from isc_modelli where nome like '[PROVA]%' loop
    select * into o from isc__orari_modello(v_lun, m.giorno_settimana, m.ora_inizio, m.durata_minuti,
                                            m.apertura_giorni_prima, m.apertura_ora, m.chiusura_giorni_prima, m.chiusura_ora);
    insert into isc_eventi (tipo, modello_id, settimana, titolo, tipo_attivita, data_inizio, data_fine, luogo_id,
                            posti, apertura_iscrizioni, chiusura_iscrizioni, stato, istruttore_id, gruppo_alternativo)
    values ('allenamento', m.id, v_lun, m.nome, m.tipo_attivita, o.inizio, o.fine, m.luogo_id,
            m.posti, o.apertura, o.chiusura, 'pubblicato', m.istruttore_id,
            case when m.gruppo_alternativo is null then null
                 else md5(v_lun::text || '|' || m.gruppo_alternativo)::uuid end);
  end loop;

  -- Uscita domenicale: 10 posti, aperta agli ospiti, con "Ci sto pensando"
  insert into isc_eventi (tipo, titolo, descrizione, data_inizio, data_fine, luogo_id, ritrovo_testo, posti,
                          aperto_ospiti, quota_testo, apertura_iscrizioni, chiusura_iscrizioni, stato,
                          istruttore_id, ripensamento_attivo)
  values ('uscita', '[PROVA] Uscita sul Sile',
          'Anello lungo il Sile con sosta al mulino. Percorso pianeggiante, adatto a tutti.',
          (v_dom + time '08:30') at time zone 'Europe/Rome', (v_dom + time '13:00') at time zone 'Europe/Rome',
          l_mad, 'Parcheggio della chiesa', 10, true, 'Gratuita',
          now() - interval '1 day', ((v_dom - 1) + time '20:00') at time zone 'Europe/Rome', 'pubblicato',
          v_istr, true)
  returning id into v_usc;

  insert into isc_eventi_giorni (evento_id, giorno, orari, percorso, km, dislivello_m, pranzo, cosa_portare)
  values (v_usc, v_dom, 'Ritrovo 8:30 · partenza 8:45 · rientro 12:30', 'Anello del Sile', 12, 20,
          'Al sacco', 'Bastoncini, acqua, giacca antivento');

  -- 12 iscritti: 10 confermati e 2 in attesa
  for s in select id from isc_soci where id_esterno like 'PROVA-%' and id_esterno <> 'PROVA-01' order by id_esterno limit 12 loop
    k := k + 1;
    insert into isc_iscrizioni (evento_id, socio_id, priorita_il) values (v_usc, s.id, now() - make_interval(mins => 200 - k));
  end loop;

  -- Uscita di due giorni "in arrivo" (iscrizioni non ancora aperte)
  insert into isc_eventi (tipo, titolo, descrizione, data_inizio, data_fine, ritrovo_testo, posti, quota_testo,
                          apertura_iscrizioni, chiusura_iscrizioni, stato, ripensamento_attivo)
  values ('uscita', '[PROVA] Due giorni in Cansiglio', 'Weekend con pernottamento in rifugio.',
          ((v_dom + 27) + time '07:00') at time zone 'Europe/Rome', ((v_dom + 28) + time '18:00') at time zone 'Europe/Rome',
          'Da definire', 20, 'Indicativa 90 € (mezza pensione)',
          ((v_lun + 7) + time '20:00') at time zone 'Europe/Rome', ((v_dom + 20) + time '20:00') at time zone 'Europe/Rome',
          'in_arrivo', true)
  returning id into v_usc2;

  insert into isc_eventi_giorni (evento_id, giorno, titolo, orari, percorso, km, dislivello_m, pranzo, cosa_portare) values
    (v_usc2, v_dom + 27, 'Giorno 1', 'Partenza 7:00 in auto', 'Pian Cansiglio – Rifugio', 14, 450, 'Al sacco', 'Bastoncini, ricambio, sacco lenzuolo'),
    (v_usc2, v_dom + 28, 'Giorno 2', 'Colazione 8:00', 'Anello del Bosco', 10, 300, 'In rifugio', '');

  -- Bacheca
  insert into isc_avvisi (titolo, testo, categoria, in_evidenza, scade_il) values
    ('[PROVA] Cena sociale di Natale', 'Venerdì 18 dicembre alle 20:00. Iscrizioni entro il 12.', 'avviso', true, now() + interval '14 days'),
    ('[PROVA] Nuovo ritrovo del sabato', 'Da gennaio il ritrovo del sabato cambierà: vedi la scheda dell''allenamento.', 'avviso', false, now() + interval '30 days'),
    ('[PROVA] Regole del gruppo', 'Puntualità al ritrovo. Avvisa se non vieni. Bastoncini e scarpe adatte.', 'info_utile', false, null);
end $$;
