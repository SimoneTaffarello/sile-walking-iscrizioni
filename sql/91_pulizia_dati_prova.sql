-- =====================================================================
-- Sile Walking · App iscrizioni · 91 · Rimozione dei dati di prova
-- Da lanciare prima dell'avvio reale. Tocca solo i record marcati PROVA.
-- =====================================================================

delete from public.isc_avvisi   where titolo like '[PROVA]%';
delete from public.isc_eventi   where titolo like '[PROVA]%';                 -- giorni, foto, iscrizioni a cascata
delete from public.isc_modelli  where nome like '[PROVA]%';
delete from public.isc_luoghi   where note = 'PROVA';
delete from public.isc_staff    where socio_id in (select id from public.isc_soci where id_esterno like 'PROVA-%');
delete from public.isc_iscrizioni where socio_id in (select id from public.isc_soci where id_esterno like 'PROVA-%');
delete from public.isc_soci     where id_esterno like 'PROVA-%';            -- dispositivi a cascata
