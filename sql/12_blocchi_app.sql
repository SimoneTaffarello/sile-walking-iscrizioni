-- =====================================================================
-- Sile Walking · App iscrizioni · 12 · Parti dell'app accese un po' alla volta
-- Tre interruttori (Area coordinatore → Impostazioni). All'inizio sono spenti:
-- i soci vedono solo Allenamenti, Uscite e Profilo. Si accendono quando il gruppo è pronto.
-- Solo nuove righe nelle impostazioni: nessuna tabella cambia.
-- =====================================================================

insert into public.isc_impostazioni (chiave, valore, pubblica, descrizione) values
  ('blocco_notizie',   'false', true, 'Soci: mostra la scheda Notizie (bacheca e avvisi)'),
  ('blocco_chat',      'false', true, 'Soci: mostra la Chat degli eventi'),
  ('blocco_almanacco', 'false', true, 'Soci: mostra l''almanacco dentro le Notizie')
on conflict (chiave) do nothing;
