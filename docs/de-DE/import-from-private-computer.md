# Skripte von einem anderen Rechner übernehmen

> Kanonische englische Fassung: [Import Scripts From Another Computer](../en-US/import-from-private-computer.md)  
> Zuletzt synchronisiert: 1. Oktober 2026

Dieser Ablauf sichert eigene Endpoint-Engineering-Arbeiten im persönlichen privaten Repository, ohne versehentlich fremde Pakete, Zugangsdaten, Kundendaten oder nicht unterstützten Code als Produktionsanleitung zu übernehmen.

## Privaten Rechner vorbereiten

1. Git und GitHub CLI mit dem persönlichen GitHub-Konto anmelden.
2. Das persönliche Repository klonen oder aktualisieren:

   ```powershell
   git clone https://github.com/ckweb1/endpoint-engineering-lab.git
   code endpoint-engineering-lab
   ```

   Bei einem vorhandenen Clone zuerst `git pull --ff-only origin main` ausführen.
3. In VS Code über **File > Add Folder to Workspace** den Ordner mit den alten Skripten hinzufügen. Der Ordner bleibt außerhalb des Git-Repositorys, damit ungeprüfte Dateien nicht versehentlich committed werden.
4. Copilot Chat öffnen, `/` eingeben und **Assess Private Scripts** aus der Prompt-Liste des Repositorys auswählen.

Der Prompt inventarisiert den zusätzlichen Workspace-Ordner ausschließlich lesend. Kandidaten dürfen dabei nicht ausgeführt, verändert, kopiert, gestaged, committed oder veröffentlicht werden.

## Bewertung prüfen

Copilot liefert eine priorisierte Tabelle zu Urheberschaft, Sensitivität, technischer Qualität, vorgeschlagenem Ziel, notwendiger Bereinigung und Empfehlung.

Material wird abgelehnt oder isoliert, wenn:

- Urheberschaft oder Weitergaberecht unklar sind,
- es aus einem Downloadpaket oder fremden Repository stammt,
- es Zugangsdaten, Mandanten-/Kundenkennungen, interne URLs, Produktionsexporte oder Logs enthält,
- Rollback und Nebenwirkungen nicht erklärt werden können,
- es von privater Infrastruktur abhängt, die nicht durch dokumentierte Parameter ersetzt werden kann.

Die Ablage im privaten Repository bedeutet nicht, dass das Material öffentlich veröffentlicht werden darf. Öffentliche Sichtbarkeit, Releases und externe Veröffentlichung benötigen immer eine eigene ausdrückliche Entscheidung.

## Freigegebenen Kandidaten übernehmen

Nach Prüfung der Bewertung wird Copilot der Name des zu importierenden Kandidaten genannt. Copilot folgt `.github/copilot-instructions.md` und soll:

1. nur den freigegebenen Quellcode in den engsten passenden Plattformbereich kopieren,
2. rechnerspezifische Annahmen entfernen und legitime Konfiguration parametrisieren,
3. ein englisches README mit Voraussetzungen, Nebenwirkungen, Supportgrenze, Validierung und Rollback ergänzen,
4. fokussierte, nicht invasive Tests hinzufügen,
5. die Änderung auf Secrets und Umgebungsdaten prüfen,
6. vor dem Commit den finalen Diff und verbleibende Risiken zeigen.

Ein kompletter Altbestand wird nicht allein aus Bequemlichkeit importiert.

## Validieren und sichern

Vor dem Commit werden die relevanten Tests und Repository-Prüfungen ausgeführt. Ein Commit enthält nur einen Kandidaten oder eine eng zusammengehörige Skriptgruppe.

Zuerst zum persönlichen Repository pushen:

```powershell
git push origin main
```

Wenn persönlicher und Microsoft-Remote eingerichtet sind:

```powershell
.\tools\Sync-GitRemotes.ps1 -WhatIf
.\tools\Sync-GitRemotes.ps1
```

Der persönliche `origin` bleibt die maßgebliche Quelle. Ein fehlender oder nicht erreichbarer Microsoft-Spiegel darf die Sicherung der persönlichen Kopie nicht blockieren.
