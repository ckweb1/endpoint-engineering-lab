# Endpoint Engineering Lab

> [!CAUTION]
> Experimentell und nicht unterstützt. Inhalte dieses Repositorys können undokumentiertes Plattformverhalten verwenden und sind ausschließlich für isolierte Laborsysteme vorgesehen, sofern ein Thema nicht ausdrücklich etwas anderes angibt.

Eine plattformorientierte Sammlung von Endpoint-Engineering-Untersuchungen, Skripten, Tests und Dokumentation für Windows, Microsoft Intune, Windows 365 und macOS.

Die kanonische Dokumentationssprache ist Englisch. Gepflegte Übersetzungen verwenden Sprachkennungen wie `README.de-DE.md` oder `docs/de-DE/`.

## Bereiche

| Plattform | Bereich | Status |
|---|---|---|
| Windows | [Point-in-Time Restore](windows/pitr/) | Aktive Lab-Untersuchung |
| Windows | [Intune Remediations](windows/intune/remediations/) | Aktiv; erstes validiertes Paket verfügbar |
| Windows | [Intune-Administrationsskripte](windows/intune/scripts/) | Aktiv; Microsoft-Graph-Gerätegruppenhelfer verfügbar |
| Windows | [Windows 365](windows/windows-365/) | Struktur vorbereitet |
| macOS | [Intune Remediations](macos/intune/remediations/) | Struktur vorbereitet |
| Gemeinsam | [Plattformübergreifende Inhalte](shared/) | Struktur vorbereitet |
| Vorlagen | [Kundeneigenes Projekt-Repository](templates/customer-engagement-repository/) | Zur Anpassung bereit |

## Sprachmodell

- `README.md` und `docs/en-US/` sind maßgeblich.
- `README.de-DE.md` und `docs/de-DE/` enthalten gepflegte deutsche Übersetzungen.
- Code, Parameter, Logs und maschinenlesbare Ausgabe bleiben Englisch.
- Benutzertexte in PowerShell können später über `Import-LocalizedData` und Ressourcen unter `en-US/*.psd1` sowie `de-DE/*.psd1` lokalisiert werden.

Weitere Details stehen in [LOCALIZATION.md](LOCALIZATION.md).

## Synchronisierung

Das Repository wird mit einem persönlichen und einem Microsoft-Remote gepflegt. Das persönliche Repository ist die langfristige Quelle; das private Microsoft-Repository dient als zusätzlicher Spiegel. Der Sync-Helfer pusht zuerst zum persönlichen Remote.

```powershell
# Beide Pushes vorab anzeigen
.\tools\Sync-GitRemotes.ps1 -WhatIf

# Sauberen aktuellen Branch zuerst persönlich, dann zu Microsoft pushen
.\tools\Sync-GitRemotes.ps1
```

Der Helfer erstellt keine Commits und stoppt bei uncommitteten Änderungen. Scheitert der persönliche Push, wird abgebrochen. Ein später nicht mehr erreichbarer Microsoft-Remote erzeugt nur eine Warnung, nachdem die persönliche Kopie gesichert wurde.

Beide GitHub-Konten müssen zuvor mit GitHub CLI angemeldet sein (`gh auth login`). Der Helfer aktiviert für jeden Remote das passende Konto und lässt nach Abschluss das persönliche Konto aktiv.

## Von einem anderen Rechner arbeiten

Die Anleitung [Skripte von einem anderen Rechner übernehmen](docs/de-DE/import-from-private-computer.md) beschreibt die sichere Bewertung und Ablage älterer Skripte. Nach dem Hinzufügen des Altbestands als weiteren VS-Code-Workspace-Ordner wird zuerst **Assess Private Scripts** aus der Copilot-Prompt-Liste ausgeführt.

## Aktuelle Projekte

Das erste vollständige Thema ist [Windows PITR](windows/pitr/): eine ausdrücklich nicht unterstützte Lab-Untersuchung zur lokalen Konfiguration von Point-in-Time Restore ohne verfügbares MDM, passende WMI-Bridge-Klasse oder unterstützten WCD-Katalogknoten.

[IPv4 gegenüber IPv6 bevorzugen](windows/intune/remediations/prefer-ipv4-over-ipv6/) ist das erste produktionsorientierte Intune-Remediations-Paket. Es implementiert die dokumentierte Windows-Präfixrichtlinie mit nicht invasiven Tests sowie ausdrücklichen Neustart- und Rollback-Hinweisen.

[Primary-User-Geräte synchronisieren](windows/intune/scripts/sync-primary-user-devices/)
ist ein additives Microsoft-Graph-Hilfsskript. Es erstellt oder verwendet eine
statische Entra-ID-Gerätegruppe und fügt Geräte hinzu, deren Intune Primary
User Mitglied einer konfigurierten Quellgruppe ist.

Diese Übersetzung basiert auf dem englischen Root-README vom 14. Oktober 2026.
