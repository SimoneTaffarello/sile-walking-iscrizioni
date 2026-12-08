# Sile Walking · Iscrizioni

App (PWA) per le iscrizioni agli allenamenti e alle uscite di **Sile Walking – ASD Albaredo Insieme**.

- App: <https://simonetaffarello.github.io/sile-walking-iscrizioni/>
- Database: Supabase, progetto `silewalking-iscrizioni` (organizzazione Sile Walking, UE – Irlanda)

## Come è fatta

| File | Cosa contiene |
|---|---|
| `index.html` | Tutta l'app: schede Notizie / Allenamenti / Uscite / Profilo e area coordinatore |
| `manifest.json`, `service-worker.js`, `icons/` | Installazione sulla schermata Home e funzionamento senza rete |
| `sql/` | Database: tabelle, funzioni, regole di sicurezza (da eseguire in ordine) |
| `.github/workflows/keep-alive.yml` | Una chiamata al giorno per non far andare in pausa il progetto gratuito |

La logica dei posti (lista d'attesa, "Ci sto pensando", gruppi "o l'uno o l'altro") sta **nel database**,
nelle funzioni `isc_*`: due iscrizioni nello stesso istante non possono superare i posti.

Nel codice c'è solo la chiave **pubblica** di Supabase. Le regole di sicurezza (RLS) decidono chi vede cosa:
un socio vede solo il proprio profilo e i nomi abbreviati degli altri iscritti ("Mario R.").

## Ricreare il database da zero

Nel pannello Supabase → SQL Editor, eseguire in ordine:

1. `01_tabelle.sql`
2. `02_funzioni.sql`
3. `03_rls_storage.sql`
4. `04_impostazioni_iniziali.sql`
5. `05_correzioni_priorita_nomi.sql`
6. `06_permessi_tabelle.sql`
7. `07_keepalive_protezione_staff.sql`
8. `08_locandina_modelli.sql`
9. `09_chat_notifiche_compleanni_statistiche.sql`
10. `10_chat_archivio.sql`
11. `11_programmazione_almanacco.sql`
12. `12_blocchi_app.sql` (interruttori Notizie / Chat / Almanacco, spenti all'inizio)
13. `13_link_accesso.sql` (link d'accesso personale; chi non è riconosciuto non legge nulla)
14. `14_ruoli_partecipanti.sql` (accompagnatori, nomi dei partecipanti negli elenchi, nomi completi impostabili)
15. `15_pubblicazione_automatica.sql` (la settimana successiva esce da sola, default domenica 12:00)

Facoltativi: `90_dati_prova.sql` (dati finti marcati `[PROVA]`) e `91_pulizia_dati_prova.sql` (li rimuove).

Impostazioni di Supabase → Authentication → Sign In / Providers:
- **Allow anonymous sign-ins**: attivo (i soci entrano senza password)
- **Email → Confirm email**: disattivato (lo staff crea email e password dall'app)

## Primo amministratore

Il primo amministratore si inserisce una volta dal SQL Editor (nome e telefono reali):

```sql
with s as (
  insert into isc_soci (nome, cognome, telefono, ruolo) values ('Nome', 'Cognome', '333 1234567', 'istruttore')
  returning id
)
insert into isc_staff (socio_id, ruolo) select id, 'admin' from s;
```

Poi, dall'app: farsi riconoscere col numero → Profilo → Accesso coordinatori → "Primo accesso dello staff".
