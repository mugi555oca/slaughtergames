# Umzug: Supabase Cloud → eigener VPS

Stand 2026-11-27. Grund: Die Gratis-Instanz (430 MB RAM) lagert ständig aus und
hängt 5–30 s. Der VPS hat zehnmal so viel RAM.

## Ausgangslage

| | Supabase Cloud (heute) | VPS `crypto-schaden-vps` (89.22.105.103) |
|---|---|---|
| RAM | 430 MB, swappt ~29 GB/Tag | 4 GB, 3,2 GB frei |
| CPU | geteilt | 2 Kerne, Last < 1 |
| Platte | – | 99 GB, **9,9 GB frei** (alte CMS-Images 52 GB + Build-Cache 29 GB) |
| Sonst | – | Debian 12, Docker 29, Apache + certbot, sudo ohne Passwort |

Daten der App: 18 MB DB, 23 Nutzer, 660 Fotos (90 MB, Bucket `gallery`), 2 Avatare.
Genutzt: Postgres (pg_cron, pg_net, vault), Auth, PostgREST, Realtime, Storage,
Edge Functions `push` + `admin-users`.

Auf dem VPS läuft produktiv das Crypto-Schaden-CMS (Next.js + 2× Postgres in
Docker). **Das darf nicht leiden.** Darum: harte Speichergrenze für Supabase,
eigenes Docker-Netz, eigene Ports nur auf 127.0.0.1, nichts am CMS ändern.

## Zielbild

- `https://api.slaughtergames.at` → Apache (SSL, certbot) → Kong `127.0.0.1:8100`
- Supabase-Selfhost (offizielles `docker compose`), **abgespeckt**:
  - behalten: `db`, `kong`, `auth`, `rest`, `realtime`, `storage`, `functions`, `meta`
  - weglassen: `analytics`/`vector` (Logflare, frisst ~0,5–1 GB), `supavisor`,
    `imgproxy` (keine Bild-Transformationen genutzt)
  - `studio` (Dashboard) nur bei Bedarf starten, per SSH-Tunnel, nicht öffentlich
- Speichergrenzen in `docker-compose.override.yml`: alle zusammen max. ~1,5 GB
  (db 600 MB, Rest je 64–256 MB)
- Ordner: `/srv/slaughtergames-supabase` (gehört `adminops`)

## Schritte

### 0. Vorbereitung (du)
- [ ] DNS bei cloudpit: `A  api.slaughtergames.at → 89.22.105.103`
- [ ] Termin für ~15 min Downtime festlegen (nicht während eines Weeklys)

### 1. Platz schaffen (nur mit OK – CMS-Server!)
- Vorher: Liste aller Images + welche laufen, sichern als Textdatei.
- `docker builder prune` (Build-Cache, ~29 GB) – betrifft keine laufenden Container.
- Alte CMS-Images löschen, **behalten:** die 3 aktiv genutzten + je 1 Vorgänger
  pro production/staging (für Rollback). Erwartet: 20–40 GB frei.
- Danach prüfen: alle 5 CMS-Container weiter `healthy`, cms.crypto-schaden.at lädt.

### 2. Supabase auf dem VPS aufsetzen (App läuft weiter auf Cloud)
- Supabase-Docker-Repo (fester Release-Tag) nach `/srv/slaughtergames-supabase`.
- `.env` mit neuen Secrets (Postgres-Passwort, JWT-Secret, anon/service-Key,
  Dashboard-Passwort) – nur auf dem VPS, **nie ins Git**.
- Override: Dienste weglassen, Speichergrenzen, Ports nur `127.0.0.1`.
- `docker compose up -d`, Gesundheit prüfen, RAM messen (Ziel < 1,5 GB).

### 3. Apache + SSL
- Module `proxy proxy_http proxy_wstunnel headers` aktivieren (falls aus).
- Neuer vHost `api.slaughtergames.at.conf` (eigene Datei, CMS-Configs unberührt),
  WebSocket-Weiterleitung für `/realtime/v1/`.
- `certbot --apache -d api.slaughtergames.at`, `apache2ctl configtest` vor jedem Reload.

### 4. Probelauf mit Kopie der Daten
- `pg_dump` aus der Cloud: Schemas `public`, `auth`, `storage` (+ cron-Jobs).
  Ohne `vault` (verschlüsselt mit Cloud-Schlüssel, lässt sich nicht mitnehmen).
- Einspielen, dann neu setzen:
  - Vault: `push_hook_url` → `https://api.slaughtergames.at/functions/v1/push`,
    `push_hook_secret` (Wert aus der Cloud übernehmen, nicht anzeigen)
  - cron-Jobs `sg-meetup-reminders`, `sg-cron-cleanup` (Timer-Job plant sich selbst)
- Fotos: alle Objekte aus Bucket `gallery` + `avatars` per Storage-API kopieren,
  Anzahl + Größe vergleichen. 2 Avatar-URLs mit `supabase.co` umschreiben.
- Edge Functions `push` + `admin-users` deployen.
  - **VAPID-Keys:** Lassen sich aus der Cloud nicht auslesen. Kurz eine
    Hilfsfunktion mit Einmal-Token deployen, die den Schlüssel liefert, direkt
    in die VPS-`.env` schreiben, Funktion sofort löschen. Ohne die alten Keys
    müssten alle Push neu erlauben.
- Testen über eine lokale Kopie der Seite mit neuer API-Adresse: Login,
  Weekly-Runde, Ergebnis eintragen (Push kommt?), Chat live, Foto-Upload,
  Termine, Lifecounter. Last + RAM beobachten.

### 5. Umschalten (Downtime ~15 min)
- Hinweis im Chat vorab.
- Cloud schreibgeschützt setzen (Rolle `authenticated` → nur lesen), finaler
  `pg_dump` (nur Änderungen seit Probelauf sind klein) + neue Fotos nachziehen.
- `tournament-app/js/config.js`: `SUPABASE_URL` + `SUPABASE_ANON_KEY` neu,
  CSP/`sw.js` falls Domain dort steht, deployen (Netlify).
- **Alle müssen sich einmal neu anmelden** (neues JWT-Secret). Passwörter
  bleiben gleich (Hash wandert mit) → Rufname + „timewalk“.
- Smoke-Test live, Push-Test an mich.

### 6. Nachsorge
- Nächtliches Backup: `pg_dump` + Storage-Ordner, 14 Tage aufheben, zusätzlich
  wöchentlich auf deinen Rechner/Dropbox ziehen.
- Updates: Supabase-Images monatlich, nur nach Release-Notes.
- Supabase-Cloud-Projekt **1 Woche** pausiert lassen als Rückfall, dann löschen
  (deine Entscheidung).
- HANDOVER.md + Memory aktualisieren (neue Admin-Wege: `supabase db query`
  gibt es dann nicht mehr → `ssh … docker exec … psql`).

## Stand 2026-11-27 (Probelauf)

- [x] 1. Docker aufgeräumt: 73 alte CMS-Images + Build-Cache weg, 77 GB frei.
      Behalten: production/staging `15664a…` (laufen) + Vorgänger `13ceded…`/`860330…`.
      Listen vorher: `~/sg-migration/images-before.txt`. CMS geprüft: läuft.
- [x] 2. Supabase self-hosted `self-hosted/v0.8.5` in `/srv/slaughtergames-supabase`
      (Compose-Projekt `slaughtergames`, Override `docker-compose.sg.yml`:
      ohne studio/supavisor/imgproxy, Speichergrenzen, Gateway nur `127.0.0.1:8100`).
      Secrets in `.env` (chmod 600), inkl. VAPID + PUSH_HOOK_SECRET aus der Cloud.
      RAM gesamt ~1,1 GB.
- [x] 3. Apache: `/etc/apache2/sites-available/slaughtergames-api.conf` (HTTP→HTTPS, WebSocket, Proxy auf 8100), `proxy_wstunnel` aktiviert, certbot-Zertifikat (Renew-Dry-Run ok).
- [x] 4. Daten: Rollen, Schema, Daten (auth/public/storage) eingespielt;
      `auth.custom_oauth_providers` hatte 2 neuere Spalten (leer) → entfernt.
      Vault neu (`push_hook_url` = `http://kong:8000/functions/v1/push`), cron-Jobs neu,
      662 Dateien (92 MB) kopiert, 2 Avatar-URLs auf `api.slaughtergames.at`.
      Functions `push` + `admin-users` laufen.
- Getestet (über SSH-Tunnel): Startseite gegen VPS (Abfragen 55–140 ms),
  Realtime SUBSCRIBED, Auth (Testnutzer anlegen/login/refresh/RLS/löschen),
  Push an Admin zugestellt (alte VAPID-Keys gehen).

Beim Umschalten: Daten seit dem Probelauf fehlen auf dem VPS → finaler
Daten-Dump ersetzt public/auth/storage-Daten (Tabellen leeren, `data.sql`
neu einspielen, Vault/cron bleiben), neue Fotos nachkopieren.

Admin-Zugriff danach: `ssh crypto-schaden-vps`, dann
`sudo docker exec -it supabase-db psql -U supabase_admin -d postgres`.
Studio bei Bedarf: `sudo docker compose --profile studio up -d studio` +
`ssh -L 3100:127.0.0.1:3100 crypto-schaden-vps` → http://localhost:3100.

## Umgeschaltet 2026-11-27

- Cloud schreibgeschützt (`revoke insert, update, delete, truncate` auf public für anon/authenticated + `storage.objects`).
- Finaler Daten-Dump eingespielt (Tabellen geleert, Trigger aus), alle 662 Dateien neu synchronisiert.
- `config.js` + preconnects → `https://api.slaughtergames.at`, live seit Commit `3a1f85f`.
- Backup: `/etc/cron.d/slaughtergames-backup` 03:30 → `/srv/slaughtergames-backups` (DB täglich 14 Tage, Fotos sonntags 21 Tage), Log `/var/log/slaughtergames-backup.log`.
- Offen: Cloud nach 1 Woche (ab 04.12.) pausieren/löschen – Entscheidung Mugi. Backups wöchentlich auf eigenen Rechner ziehen.

## Nachtrag 2026-12-03: fehlende Storage-Regeln

Profilbild-Upload scheiterte mit „new row violates row-level security policy“.
Ursache: Der Schema-Dump (`supabase db dump`) lässt die Plattform-Schemas
(`auth`, `storage`, `realtime`, `cron`, `vault`, …) aus – **auch eigene Objekte
darin**. Gefehlt haben die 14 Policies auf `storage.objects` (Buckets avatars,
blog, chat, gallery) und der Trigger `on_auth_user_created_profile` auf
`auth.users`. Aus der Cloud übernommen, getestet (Upload eigener Ordner ok,
fremder Ordner abgelehnt, Löschen ok, Profil per Trigger angelegt).
Realtime-Publikation und Funktionen in den System-Schemas verglichen: identisch.
Lehre für künftige Umzüge: Policies/Trigger auf Plattform-Schemas extra
exportieren (`pg_policies`, `pg_trigger` nach Schema filtern).

## Rückfall

Bis Schritt 5 läuft alles weiter auf der Cloud – jederzeit abbrechbar.
Nach Schritt 5: `config.js` zurück auf Cloud-URL + Cloud wieder beschreibbar (`grant all on all tables in schema public to anon, authenticated; grant insert, update, delete on storage.objects to anon, authenticated;`)
(Änderungen seit Umschalten gehen dann verloren bzw. müssen per Dump zurück).

## Aufwand

Schritt 1–4: ein Nachmittag ohne Ausfall. Schritt 5: 15 min. Du musst nur
DNS setzen, OKs geben und den Termin wählen.

## Nebenbefund (korrigiert)

Das CMS hat doch ein Backup: systemd-Timer `crypto-schaden-backup` (nächtlich, DB + Uploads, Prüfsummen) und einen monatlichen Restore-Test. Ich hatte zuerst nur cron angeschaut. Eine Aufbewahrungsgrenze gibt es aber nicht: `data/production/backups` hat schon 12 GB (192 DB-Dumps seit 14.08.) und wächst pro Nacht um ~160 MB. Kopie auf den PC: `C:\Users\Mugi\Backups\crypto-schaden-cms\backup-holen.cmd`.

Seit 2026-12-03 räumt `/etc/cron.d/cms-backup-retention` (04:15) auf. Das Skript `/usr/local/sbin/cms-backup-retention` löscht nur nächtliche Sets (`cms-/uploads-/SHA256SUMS-<JJJJMMTTThhmmssZ>`), die älter als 30 Tage sind. Benannte Sicherungen wie `pre-release-*` oder `incident-*` und die Unterordner bleiben. Wenn weniger als 7 jüngere Sets da sind, löscht es nichts. Mit `-n` zeigt es nur an, was es löschen würde. Log: `/var/log/cms-backup-retention.log`. Beim ersten Lauf wurden 88 Sets (4,2 GB) gelöscht, danach waren es 9,1 GB, vor allem 60 `pre-release`-Sets.
