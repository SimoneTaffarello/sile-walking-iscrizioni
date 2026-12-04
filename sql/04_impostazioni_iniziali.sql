-- =====================================================================
-- Sile Walking · App iscrizioni · 04 · Impostazioni iniziali
-- Tutte modificabili dall'area coordinatore.
-- =====================================================================

insert into public.isc_impostazioni (chiave, valore, pubblica, descrizione) values
  ('ripensamento_uscite_minuti', '1440',          true,  'Uscite: per quanti minuti "Ci sto pensando" trattiene il posto (tetto: chiusura iscrizioni)'),
  ('modalita_verifica',          '"ibrida"',      false, 'ibrida = primo telefono attivo subito, i successivi da approvare · approvazione_sempre'),
  ('ospiti_ammessi',             'true',          true,  'Se falso nessun ospite può registrarsi, nemmeno alle uscite aperte'),
  ('nome_mostrato',              '"abbreviato"',  false, 'Come mostrare il nome quando si cerca il numero: abbreviato (Mario R.) o completo'),
  ('tentativi_max_ora',          '5',             false, 'Ricerche del numero consentite per dispositivo ogni ora'),
  ('stagione_corrente',          '"2026/27"',     true,  'Stagione associativa in corso'),
  ('giorni_inattivita',          '60',            false, 'Statistiche: soci senza presenze da questo numero di giorni'),
  ('pubblicazione_automatica',   '{"attiva": false, "giorno": 7, "ora": "12:00"}', false, '[V2] Pubblicazione automatica della settimana seguente'),
  ('link_app',                   '"https://simonetaffarello.github.io/sile-walking-iscrizioni/"', true, 'Indirizzo pubblico dell''app, usato nei messaggi WhatsApp'),
  ('contatti',                   '"Sile Walking – ASD Albaredo Insieme"', true, 'Testo dei contatti mostrato nelle informazioni utili'),
  ('testo_regole',               '""',            true,  'Regole del gruppo'),
  ('testo_privacy',              '""',            true,  'Informativa privacy mostrata nell''app')
on conflict (chiave) do nothing;
