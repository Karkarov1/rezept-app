# Mein Haushalt – Flutter Web-App

## Projektstand

Die bisherige Version 0.4.0 enthält Rezeptbuch, Wochenplanung, Einkauf und Vorrat.
**Achtung:** Die Haushaltsfunktionen der Version 0.4.0 benötigen noch das frühere Synology-FastAPI-Backend. Dieses Backend wurde deaktiviert/entfernt. Die geplante Offline-First-Neufassung ist **noch nicht implementiert**.

### Entwicklung

Flutter-Quellcode liegt jetzt direkt in `lib/` und `test/`. Für die Web-App wird das Flutter-Web-Gerüst in CI bei Bedarf generiert.

```bash
flutter create --project-name rezept_app --platforms=web .
flutter pub get
flutter test
flutter run -d chrome
```

Der GitHub-Actions-Workflow `.github/workflows/deploy.yml` testet Pull Requests und veröffentlicht auf `main` die GitHub-Pages-Web-App.

### Sicherheit und Daten

- Vor Änderungen, Cache-Löschungen oder Neuinstallationen lokale Rezeptdaten als JSON exportieren.
- Die frühere PostgreSQL-Sicherung ist **kein direkt importierbares App-Backup**.
- Keine Passwörter, API-Tokens, Benutzer-Sessions oder persönliche Backups in Git committen.
- Die überarbeiteten Offline-First-Funktionen und der vollständige ZIP-Export aller App-Daten sind noch geplant.

### Geplant

Offline-First, optionaler NAS-Abgleich, vollständiges Backup/Restore, Rezeptbilder, OCR mit Tesseract.js, Statistik ab 2027, Mindestbestände, Haushaltsaufgaben und neues Branding.
