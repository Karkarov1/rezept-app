# Mein Haushalt

Offline-First Flutter-Web-App für Vorrat, Rezeptbuch und Wochenplanung.

## Stand

- Rezepte und Haushaltsdaten werden lokal in **IndexedDB** gespeichert, ohne NAS-Verbindung.
- Beim ersten Start werden bisherige lokale Rezepte aus SharedPreferences importiert. Vorherige lokale Rezeptdaten bleiben als Rückfallebene bestehen.
- Frühere NAS-Haushaltsdaten sind nur insoweit vorhanden, wie sie auf dem jeweiligen Gerät lokal als Wochen-Snapshot zwischengespeichert waren. Die entfernte NAS-Datenbank wird nicht abgefragt. Für vollständige historische Daten wurde die PostgreSQL-Sicherung separat aufbewahrt.
- **Komplettbackup:** Rezeptbuch → Datensicherung → Backup erstellen; ZIP enthält alle lokalen Datensätze, Buchungen und Rezeptbilder mit SHA-256-Prüfsumme. Backup laden bietet zunächst eine Vorschau und einen Bestätigungsdialog.
- Ein alter Rezepte-JSON-Export wird weiterhin unterstützt; er überschreibt beim Import nur Rezepte, nicht den übrigen lokalen Haushalt.
- Jede Geräteinstallation hat weiterhin ihren eigenen Datenbestand. Ein neuer geräteübergreifender NAS-Abgleich ist **noch nicht implementiert**.
- Haushaltsaufgaben sind in der App fälligkeitsbasiert; systemweite Push-Erinnerungen im Hintergrund fehlen noch.
- Kassenzettel-OCR (Tesseract.js), Mindestbestände, Preisvergleiche und weiterführende Statistiken sind als weitere Funktionen vorgesehen.

## Entwicklungsumgebung

```bash
flutter create --project-name rezept_app --platforms=web .
flutter pub get
flutter test
flutter run -d chrome
```

GitHub Actions testet Änderungen im Pull Request, baut die Web-App und veröffentlicht nur bei Push auf `main` via GitHub Pages.

**Vor einer Browserdaten-Löschung oder Neuinstallation unbedingt das vollständige Backup herunterladen und die Wiederherstellung testen.**

Keine Zugangsdaten, Sitzungen oder private Backups in Git committen.
