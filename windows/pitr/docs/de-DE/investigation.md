# Wenn der Managementkanal fehlt: Windows PITR im On-Premises-Lab untersucht

> Deutsche Übersetzung und Langfassung von [`../en-US/investigation.md`](../en-US/investigation.md), zuletzt synchronisiert am 1. Oktober 2026. Die englische Fassung ist technisch maßgeblich.

**Eine technische Spurensuche von einem dokumentierten CSP über gescheiterte Provisioning- und WMI-Versuche bis zu einem reversiblen PowerShell-Experiment.**

> **Wichtiger Hinweis:** Dieser Artikel beschreibt ein technisches Experiment mit undokumentierten Windows-Interna. Das Verfahren ist nicht von Microsoft unterstützt, nicht für Produktionssysteme geeignet und kann sich mit jedem Windows-Update ändern. Registry-Änderungen, geplante Tasks und VSS-Schattenkopien können Speicherplatz belegen oder vorhandene Wiederherstellungspunkte beeinflussen. Alle Tests gehören auf entbehrliche Laborsysteme mit belastbarem Backup.

## Kurzfassung

Windows Point-in-Time Restore, kurz PITR, wird über den Recovery Configuration Service Provider dokumentiert. In einer reinen On-Premises-Umgebung fehlten uns jedoch alle üblichen Transportwege:

- kein MDM-Dienst,
- keine passende WMI-Bridge-Klasse,
- kein von Windows Configuration Designer akzeptierter `Recovery`-Knoten,
- und damit kein funktionierendes Provisioning Package.

Die Untersuchung führte vom dokumentierten CSP über WMI, ICD und lokale Provider-Registrierungen bis zu `PITR.dll`, internen Registry-Prioritäten und dem Microsoft-Task `PITRTask`. Das Ergebnis ist kein neuer unterstützter Bereitstellungsweg, sondern ein reversibles PowerShell-Laborexperiment, das PITR-Werte lokal setzt und Windows anschließend seine eigenen Synchronisationsarbeiten ausführen lässt.

## Warum diese Untersuchung interessant ist

Der konkrete Anwendungsfall ist PITR. Die übertragbare Fragestellung ist größer: Was tun wir, wenn eine Windows-Funktion dokumentiert und lokal implementiert ist, aber der in unserer Umgebung verfügbare Managementkanal sie nicht erreicht?

Die Untersuchung zeigt drei Dinge, die auch über PITR hinaus relevant sind:

1. **Dokumentation beweist nicht die Verfügbarkeit jedes Transportwegs.** Ein CSP kann existieren, obwohl WCD ihn nicht paketieren kann und die WMI Bridge keine passende Klasse anbietet.
2. **Negative Ergebnisse sind Architekturwissen.** Der Fehler `WBEM_E_PROVIDER_NOT_CAPABLE` erklärte, dass die WMI Bridge ihre unterstützten Abbildungen selbst kontrolliert. Weitere MOF-Varianten wären damit keine sinnvolle Strategie gewesen.
3. **Undokumentierte Experimente brauchen Engineering-Disziplin.** Read-only-Probes, Baseline-Backups, Rollback, CMTrace-Logging, `ShouldProcess` und nicht-invasive Pester-Tests waren Teil der Lösung, nicht nachträgliche Dekoration.

Der Wert dieses Experiments liegt deshalb nicht nur darin, dass PITR im Lab aktiviert werden konnte. Wertvoller ist die nachvollziehbare Methode, mit der aus einer nicht funktionierenden Bereitstellung ein belastbares Komponentenmodell entstand.

## Testkontext

Die Beobachtungen stammen aus einem Labortest vom 1. Oktober 2026. Untersucht wurden Windows-Komponenten aus der Buildfamilie `26100` sowie ICD `10.0.26100.9457`. Dateipfade, CLSIDs, Registry-Namen und Verhalten sind Momentaufnahmen dieses Systems. Abweichende oder spätere Builds müssen neu validiert werden.

Die verwendeten Artefakte waren:

- `Generate-PITR-PPKG.ps1` für den gescheiterten ICD-Versuch,
- `Test-PITR-WmiBridgeHack.ps1` für die reversible MOF-Prüfung,
- `Test-PITR-InternalApi.ps1` für den read-only Interface-Test,
- `Set-PITR-LocalHack.ps1` für das lokale Experiment,
- `Set-PITR-LocalHack.Tests.ps1` für die nicht-invasiven Pester-Tests.

## Die Ausgangslage

Ziel war es, PITR auf einem Windows-Gerät in einer vollständig lokalen Umgebung zu untersuchen. Cloud-Management und MDM standen nicht zur Verfügung. Dokumentiert ist der folgende CSP-Pfad:

```text
./Device/Vendor/MSFT/Recovery/PointInTimeRestore
```

Darunter befinden sich die Einstellungen:

- `EnablePointInTimeRestore`
- `SetMaxDiskUsage`
- `SetRestorePointFrequency`
- `SetRestorePointRetention`

Auf den ersten Blick lag die Annahme nahe, daraus mit Windows Configuration Designer ein Provisioning Package zu erstellen. Genau dort begann die eigentliche Reise.

## Versuch 1: Ein Provisioning Package

Ein PowerShell-Skript erzeugte eine Customizations-XML und übergab sie an ICD, den Kommandozeilenteil von Windows Configuration Designer. Verwendet wurde ICD `10.0.26100.9457`.

Die Paketgenerierung scheiterte reproduzierbar:

```text
Recovery is not a valid child node for /
```

ICD beendete den Vorgang mit Exitcode `100`. Der dokumentierte CSP existierte zwar im Betriebssystem, war aber nicht Bestandteil des von dieser ICD-Version akzeptierten Provisioning-Katalogs.

Das war die erste wichtige Erkenntnis:

> Die Existenz eines CSP bedeutet nicht automatisch, dass Windows Configuration Designer diesen CSP auch als Provisioning-Knoten anbietet.

Ein XML-Knoten lässt sich nicht allein dadurch nutzbar machen, dass seine URI bekannt ist. ICD validiert gegen seinen Katalog und verwirft unbekannte Knoten vor der Paketerstellung.

## CSP und WMI Bridge sind nicht dasselbe

Als Nächstes lag die WMI Bridge nahe. Viele MDM-Einstellungen lassen sich lokal über Klassen im Namespace `root\cimv2\mdm\dmmap` ansprechen. Dabei ist jedoch eine architektonische Unterscheidung entscheidend:

```mermaid
flowchart LR
    A[MDM-Dienst] --> B[OMA-DM / CSP]
    C[Lokales PowerShell oder WMI] --> D[WMI Bridge]
    D --> B
    B --> E[Recovery-CSP-Provider]
    E --> F[Windows PITR-Implementierung]
```

Der CSP verwendet nicht die WMI Bridge. Die Bridge ist lediglich ein optionaler lokaler Adapter auf ausgewählte CSP-Knoten. Fehlt eine passende Bridge-Klasse, kann der CSP trotzdem vollständig vorhanden und über MDM nutzbar sein.

Auf dem untersuchten System existierte keine passende PITR-Klasse in `root\cimv2\mdm\dmmap`.

## Versuch 2: Eine eigene WMI-Bridge-Klasse

Wir testeten zwei naheliegende Zuordnungen:

```text
MDM_PointInTimeRestore
  -> ./Vendor/MSFT/PointInTimeRestore

MDM_Recovery_PointInTimeRestore
  -> ./Vendor/MSFT/Recovery/PointInTimeRestore
```

Dafür wurden experimentelle MOF-Klassen registriert und nach dem Versuch wieder entfernt. Beide Varianten endeten mit:

```text
0x80041024 (WBEM_E_PROVIDER_NOT_CAPABLE)
```

Das Ergebnis war aufschlussreicher als ein einfaches „Klasse nicht gefunden“. Der Provider `DMWmiBridgeProv` akzeptiert nicht beliebige MOF-Klassen. Er besitzt eine eigene interne Liste unterstützter Abbildungen.

> Eine MOF-Definition erweitert die Fähigkeiten der WMI Bridge nicht. Sie beschreibt nur eine Klasse; der Provider muss deren Zuordnung selbst unterstützen.

Damit war auch dieser Weg geschlossen.

## Wo verarbeitet Windows den Recovery-CSP?

Die lokale Provider-Registrierung zeigte auf zwei CLSIDs:

```text
Recovery:
{75a51d14-fad5-4455-ad77-6dce0579ebb3}

Veralteter PITR-Alias:
{174652c6-7f4f-4bfe-ae3b-0ded0558e4e0}
```

Beide führten zu:

```text
C:\Windows\System32\RemoteRemediationCSP.dll
```

Das bestätigte, dass der CSP lokal implementiert war. Es fehlte nicht die PITR-Funktion, sondern ein für unsere Umgebung erreichbarer Konfigurationskanal.

## Ein vorsichtiger Blick in PITR.dll

Unter `C:\Windows\System32\OOBE\PITR.dll` fanden sich zwei interessante Exporte:

```text
GetPITRInterface_Internal
GetSettingsInterface_Internal
```

Eine vorsichtige Analyse der Aufrufstellen ergab folgende Sequenz:

```text
GetPITRInterface_Internal(NULL, 1, out base)
GetSettingsInterface_Internal(base, 2, out settings)
```

Beide Aufrufe lieferten im Test `HRESULT 0`. Die erhaltenen Interfaces wurden anschließend nur freigegeben. Der VTable-Zeiger ließ sich zu Analysezwecken auslesen, Methoden wurden aber bewusst nicht aufgerufen.

Warum diese Zurückhaltung? Bei undokumentierten COM-ähnlichen Interfaces reichen ein falscher Methodenslot oder eine falsche Signatur für Speicherfehler oder Prozessabstürze. Der erfolgreiche Interface-Abruf bewies die Existenz einer internen API, machte sie aber noch nicht zu einem verantwortbaren Konfigurationsweg.

## Der entscheidende Fund: Registry-Prioritäten

Weitere Analyse führte zu diesem Schlüssel:

```text
HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Setup\Recovery\PITR\Settings
```

Die Basisnamen der Einstellungen waren:

```text
Active
SnapshotInterval
MaxTimespan
MaxGlobalSize
```

Zusätzlich fanden sich Prioritätssuffixe:

```text
_Default
_DISM
_GPO
_CSP
_UX
```

Die Namen deuten auf unterschiedliche Konfigurationsquellen hin:

| Suffix | Vermutete Quelle | Einordnung |
|---|---|---|
| `_Default` | Windows-Standardwert | Fallback, wenn keine höher priorisierte Quelle einen Wert vorgibt. |
| `_DISM` | Deployment Image Servicing and Management | Werte, die während Image-Servicing oder Betriebssystembereitstellung gesetzt werden können. |
| `_GPO` | Group Policy | Die Benennung deutet darauf hin, dass Gruppenrichtlinien im internen Prioritätsmodell zumindest als mögliche Konfigurationsquelle berücksichtigt wurden. |
| `_CSP` | Configuration Service Provider | Über den Recovery-CSP verwaltete Werte, typischerweise aus einem MDM-Kanal. |
| `_UX` | User Experience | Lokal über die Windows-Einstellungsoberfläche gepflegte Werte. |

Besonders interessant ist `_GPO`: Zum Zeitpunkt des Experiments war kein dokumentierter oder im Lab nachgewiesener GPO-Konfigurationsweg für PITR vorhanden. Der Suffix zeigt jedoch, dass die Implementierung eine solche Quelle in ihrem internen Modell offenbar zumindest berücksichtigt. Das könnte eine reservierte Architekturentscheidung, unvollständig ausgelieferte Funktionalität oder Vorbereitung für eine mögliche spätere Nutzung sein. Daraus lässt sich weder ableiten, dass GPO-Unterstützung tatsächlich implementiert ist, noch dass Microsoft sie zukünftig bereitstellen wird.

Wichtig ist die Beweisgrenze: Die Suffixnamen wurden in der lokalen Implementierung gefunden. Im Laufzeittest validiert wurde nur das Zusammenspiel von `_CSP` und `_UX`, einschließlich der höheren Priorität von `_CSP` und der sichtbaren Managed-Semantik. Die genaue vollständige Rangfolge sowie funktionierende Schreibwege für `_Default`, `_DISM` und `_GPO` wurden in diesem Experiment nicht untersucht. Ihre Beschreibung ist daher eine aus Benennung und Windows-Architektur abgeleitete Einordnung, keine dokumentierte PITR-Schnittstellenzusage oder Produkt-Roadmap.

Für das Experiment waren vor allem zwei Ebenen wichtig:

- `_UX` repräsentiert lokal durch die Benutzeroberfläche verwaltete Werte.
- `_CSP` repräsentiert verwaltete Werte mit höherer Priorität.

Sind beide vorhanden, gewinnt `_CSP`. Die Windows-Einstellungsseite zeigt dann sinngemäß an, dass Einstellungen von der Organisation verwaltet werden, und deaktiviert die entsprechenden Bedienelemente.

Beispielwerte sehen so aus:

```text
Active_CSP
SnapshotInterval_CSP
MaxTimespan_CSP
MaxGlobalSize_CSP
```

Das erklärte nicht nur die Speicherung, sondern auch die Managed-Semantik der UI.

## Registry-Werte allein reichen nicht

Das reine Schreiben der Werte war noch keine vollständige Lösung. Windows besitzt den geplanten Task:

```text
\Microsoft\Windows\Setup\PITRTask
```

Der Task verwendet den COM-Handler:

```text
{093CB270-C282-4C22-B2EA-7D2BF1C30BBF}
```

Die Implementierung liegt in:

```text
C:\Windows\System32\OOBE\PITRTask.dll
```

Die Analyse und Laufzeitbeobachtung zeigten, dass dieser Task die eigentliche Synchronisation übernimmt. Er liest PITR-Einstellungen, arbeitet mit VSS, passt Speichergrenzen an und plant seine nächste Ausführung.

Daraus entstand das Grundprinzip des Laborskripts:

1. Bestehenden Zustand sichern.
2. Werte auf der gewählten Prioritätsebene schreiben.
3. Den vorhandenen Microsoft-Task aktivieren.
4. Den Task ausführen lassen.
5. Zustand, Task und VSS-Ergebnis prüfen.

Das Skript ersetzt den Windows-Task ausdrücklich nicht.

## Hindernis: Der Task blieb in der Warteschlange

Ein normaler Start des Tasks führte zunächst nur zum Status `Queued`. Ursache waren seine Ausführungsbedingungen, insbesondere Leerlaufbedingungen.

Über die Task-Scheduler-COM-API ließ sich der vorhandene Task mit `RunEx` und Flag `2` starten:

```powershell
$registeredTask.RunEx($null, 2, 0, $null)
```

Flag `2` entspricht `TASK_RUN_IGNORE_CONSTRAINTS`. Auch das ist nur für kontrollierte Labortests sinnvoll, weil damit bewusst die vom Task definierten Startbedingungen übergangen werden.

## Ein gefährlicher früher Fehler

Die erste Skriptfassung verwendete beim vorhandenen Registry-Schlüssel:

```powershell
New-Item -Path $settingsPath -Force
```

Das wirkte zunächst harmlos, entfernte in diesem Kontext aber vorhandene `_UX`-Werte. Der Fehler wurde korrigiert: Der Schlüssel wird nur noch erstellt, wenn er wirklich fehlt.

```powershell
if (-not (Test-Path $settingsPath)) {
    New-Item -Path $settingsPath -Force | Out-Null
}
```

Außerdem wurde die Baseline-Sicherung repariert. Der ursprüngliche lokale Zustand lautete:

```text
Active_UX=0
SnapshotInterval_UX=1440
MaxTimespan_UX=4320
MaxGlobalSize_UX=19507
```

Diese Episode war eine wichtige Erinnerung: Bei undokumentierten Registry-Strukturen ist ein funktionierender Rollback keine Komfortfunktion, sondern Voraussetzung für jeden weiteren Test.

## VSS: Ein zweites Sicherheitsproblem

Der erste geplante Testwert für die maximale Belegung lag bei 10 GB. Das System verwendete zu diesem Zeitpunkt jedoch bereits etwa 18,2 GB für Schattenkopien. Eine Reduktion auf 10 GB hätte vorhandene Snapshots löschen können.

Für den Test wurde deshalb eine Grenze von 30 GB gewählt:

```text
30720 MB
```

Nach der Taskausführung bestätigten die Logs:

- ein Snapshot wurde erstellt,
- der Task plante sich erfolgreich neu,
- die VSS-Grenze wurde auf 30720 MB gesetzt.

Die allgemeine Regel lautet:

> Vor jeder Änderung der PITR-Speichergrenze muss die aktuelle VSS-Belegung geprüft werden. Eine niedrigere Grenze kann Wiederherstellungspunkte entfernen.

## Aus dem Experiment wird ein reversibles Skript

Aus den ersten manuellen Tests entstand `Set-PITR-LocalHack.ps1`. Der Name ist absichtlich deutlich: Es handelt sich um einen lokalen Hack für Lab und Validierung, nicht um ein unterstütztes Verwaltungswerkzeug.

Das Skript bietet vier Modi:

### Query

```powershell
.\Set-PITR-LocalHack.ps1 -Mode Query
```

Zeigt UX- und CSP-Werte, Taskstatus, Trigger sowie VSS-Speicherinformationen an.

### Apply als lokale UX-Konfiguration

```powershell
.\Set-PITR-LocalHack.ps1 `
  -Mode Apply `
  -MaxDiskUsageMB 30720 `
  -RestorePointFrequencyMinutes 1440 `
  -RestorePointRetentionMinutes 4320 `
  -ForceTaskRun `
  -Confirm:$false
```

Ohne `-Managed` schreibt das Skript `_UX`-Werte.

### Apply als verwaltete CSP-Konfiguration

```powershell
.\Set-PITR-LocalHack.ps1 `
  -Mode Apply `
  -Managed `
  -MaxDiskUsageMB 30720 `
  -RestorePointFrequencyMinutes 1440 `
  -RestorePointRetentionMinutes 4320 `
  -ForceTaskRun `
  -Confirm:$false
```

Mit `-Managed` schreibt es `_CSP`-Werte. Die Einstellungsseite zeigt danach die Managed-Semantik.

### Restore

```powershell
.\Set-PITR-LocalHack.ps1 -Mode Restore -Managed -Confirm:$false
```

Restore rekonstruiert die gesicherten Registry-Werte und die vollständige Taskdefinition. UX und CSP verwenden grundsätzlich getrennte Backupnamen, damit eine Baseline nicht versehentlich überschrieben wird.

### Purge

Purge ist bewusst von Restore getrennt. Restore stellt einen bekannten Ausgangszustand wieder her; Purge löscht ausgewählte Werte unabhängig von der Baseline.

Nur `_UX` entfernen:

```powershell
.\Set-PITR-LocalHack.ps1 -Mode Purge -Confirm:$false
```

Nur `_CSP` entfernen:

```powershell
.\Set-PITR-LocalHack.ps1 -Mode Purge -Managed -Confirm:$false
```

Beide Ebenen entfernen:

```powershell
.\Set-PITR-LocalHack.ps1 -Mode Purge -AllSettingLevels -Confirm:$false
```

Purge verändert weder die Taskdefinition noch VSS-Snapshots. Nach einem CSP-Purge werden noch vorhandene UX-Werte wieder wirksam. `-AllSettingLevels` entfernt alle acht UX- und CSP-Werte.

## Backup- und Logging-Konzept

Vor `Apply` legt das Skript eine CLIXML-Baseline an. Existiert bereits eine Baseline, wird sie nicht überschrieben. Gesichert werden:

- Existenz, Typ und Wert der relevanten Registry-Einträge,
- die vollständige XML-Definition des Microsoft-PITR-Tasks.

Die Protokollierung verwendet das CMTrace-Format. Das Logverzeichnis wird in dieser Reihenfolge gewählt:

1. `C:\Windows\CCM\Logs`
2. `C:\Windows\Logs`
3. `%ProgramData%\Microsoft\IntuneManagementExtension\Logs`
4. `%ProgramData%\Microsoft Scout\Logs`

Ein explizites `-LogPath` überschreibt diese Auswahl.

## Tests ohne Eingriff in das System

Das zugehörige Pester-Testskript verändert weder Registry noch Task Scheduler oder VSS. Es prüft unter anderem:

- PowerShell-Syntax und Comment-Based Help,
- gültige Modi und Parameter,
- Versions- und Haftungshinweise,
- Schutz vor erneutem Anlegen eines vorhandenen Schlüssels,
- Baseline- und Task-XML-Sicherung,
- UX-, CSP- und All-Purge-Semantik,
- Ausschluss von Task- und VSS-Operationen im Purge-Code,
- CMTrace-Format und Logverzeichnis-Priorität.

Der zuletzt ausgeführte Stand umfasste 18 erfolgreiche Tests.

```powershell
Invoke-Pester .\Set-PITR-LocalHack.Tests.ps1 -Output Detailed
```

Diese Tests beweisen nicht, dass eine zukünftige Windows-Version dieselben Interna verwendet. Sie schützen aber vor Regressionen innerhalb des Skripts und vor einigen besonders riskanten Fehlern.

## Was wir tatsächlich bewiesen haben

Auf dem untersuchten Windows-Build ließ sich zeigen:

1. Der Recovery-CSP ist lokal implementiert.
2. ICD kann den Recovery-Knoten trotzdem ablehnen.
3. Eine fehlende WMI-Bridge-Klasse lässt sich nicht durch beliebige MOF-Registrierung ergänzen.
4. PITR verwendet lokale Registry-Werte mit mehreren Prioritätsebenen.
5. `_CSP` besitzt gegenüber `_UX` die erwartete Managed-Priorität.
6. Der vorhandene Microsoft-PITR-Task übernimmt entscheidende VSS- und Zeitplanarbeiten.
7. Ein lokales, reversibles Laborexperiment ist technisch möglich.

Nicht bewiesen wurde, dass dieser Weg supportfähig, updatefest oder für eine breite Bereitstellung geeignet ist.

## Warum daraus kein Produktionsverfahren wird

Mehrere Gründe sprechen gegen den produktiven Einsatz:

- Die Registry-Struktur ist undokumentiert.
- Prioritäten und interne APIs können sich ändern.
- Der Task und seine COM-Implementierung sind Betriebssystemdetails.
- Es gibt keinen unterstützten Compliance- oder Reporting-Kanal.
- VSS-Auswirkungen können Datenwiederherstellungspläne beeinträchtigen.
- Eine erfolgreiche Laborausführung ist keine Supportzusage.

Für Produktion bleibt ein dokumentierter MDM-Weg die richtige Wahl, sobald der verwendete Dienst und die Zielversion den Recovery-CSP unterstützen.

## Fazit

Wir starteten mit einem scheinbar einfachen Ziel: einen dokumentierten CSP ohne Cloud lokal konfigurieren. Der direkte Weg über ein Provisioning Package scheiterte am ICD-Katalog. Die WMI Bridge bot keine passende Klasse und ließ sich nicht per MOF erweitern. Erst die Untersuchung des lokalen Providers, von `PITR.dll`, Registry-Prioritäten und `PITRTask` erklärte, wie die Komponenten zusammenspielen.

Das wichtigste Ergebnis ist nicht der Registry-Schreibbefehl. Es ist das Architekturverständnis:

- CSP, Provisioning und WMI Bridge sind verschiedene Ebenen.
- Ein vorhandener CSP garantiert keinen lokalen Adapter.
- PITR besteht aus Konfiguration **und** nachgelagerter Windows-Tasklogik.
- Undokumentierte Experimente brauchen Baseline, Rollback, Logging und automatisierte Sicherheitstests, bevor der erste Wert geschrieben wird.

Genau in diesem Rahmen kann das Skript nützlich sein: als nachvollziehbares, reversibles Experiment in einer isolierten Laborumgebung.