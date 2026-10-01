# Windows Point-in-Time Restore ohne MDM? Eine Reise durch CSP, WMI, Registry und ein wenig Reverse Engineering

> Deutsche Übersetzung und redaktionelle Fassung von [`../en-US/blog.md`](../en-US/blog.md), zuletzt synchronisiert am 1. Oktober 2026. Die englische Fassung ist technisch maßgeblich.

Hallo, mein Name ist Christian Kielhorn.

Manchmal beginnt eine technische Untersuchung mit einer eigentlich ganz einfachen Frage. In diesem Fall war es sinngemäß:

> Können wir Windows Point-in-Time Restore auch in einer reinen On-Premises-Umgebung konfigurieren, wenn wir weder MDM noch einen passenden lokalen Managementkanal haben?

Nun ja. Mein erster Gedanke war: Der CSP ist dokumentiert, also bauen wir ein Provisioning Package und sind in wenigen Minuten fertig.

Spoiler: Waren wir nicht.

Dafür wurde aus der vermeintlich kleinen Konfigurationsaufgabe eine interessante Reise durch Windows Configuration Designer, die WMI Bridge, lokale CSP-Provider, `PITR.dll`, Registry-Prioritäten, Task Scheduler und VSS.

Dieser Beitrag beschreibt diese Reise Schritt für Schritt. Nicht als unterstützte Lösung und schon gar nicht als Produktionsanleitung, sondern als technisches Experiment für ein isoliertes Lab.

> **Wichtiger Hinweis:** Das hier beschriebene Verfahren verwendet undokumentierte Windows-Implementierungsdetails. Es ist nicht von Microsoft unterstützt, kann sich mit jedem Windows-Update ändern und gehört ausschließlich auf entbehrliche Laborsysteme mit funktionierendem Backup. Registry-Änderungen und PITR können VSS-Schattenkopien erstellen, verändern oder löschen und erheblichen Speicherplatz belegen.

## Die Ausgangslage

Der aktuelle Zustand war schnell beschrieben:

- ein Windows-Gerät aus der Buildfamilie `26100`,
- kein MDM-Dienst,
- keine Cloud-Abhängigkeit gewünscht,
- keine passende PITR-Klasse in der WMI Bridge,
- und zunächst auch kein funktionierendes Provisioning Package.

Der gewünschte Zustand war ebenso einfach:

- PITR im Lab aktivieren,
- Wiederherstellungspunkt-Frequenz und Aufbewahrung konfigurieren,
- ein Speicherlimit setzen,
- und das Ganze vollständig nachvollziehbar und rückgängig machbar halten.

Microsoft dokumentiert dafür den Recovery CSP:

```text
./Device/Vendor/MSFT/Recovery/PointInTimeRestore
```

Mit diesen Einstellungen:

```text
EnablePointInTimeRestore
SetMaxDiskUsage
SetRestorePointFrequency
SetRestorePointRetention
```

Das sah zunächst ziemlich gut aus.

## Versuch Nummer 1: Windows Configuration Designer

Wenn ein CSP dokumentiert ist und kein MDM zur Verfügung steht, liegt ein Provisioning Package nahe. Also erzeugte mein erstes PowerShell-Skript eine Customizations-XML und übergab sie an ICD, den Kommandozeilenteil von Windows Configuration Designer.

Im Lab verwendete ich ICD `10.0.26100.9457`.

Das Ergebnis:

```text
Recovery is not a valid child node for /
```

Exitcode `100`. Ende der Vorstellung.

Oder besser gesagt: Ende des ersten Versuchs.

Der Recovery CSP war zwar im Betriebssystem vorhanden, aber der `Recovery`-Knoten gehörte nicht zum Katalog dieser ICD-Version. Und ICD validiert seine XML gegen genau diesen Katalog.

Die erste wichtige Erkenntnis war damit:

> Ein dokumentierter CSP ist nicht automatisch ein von Windows Configuration Designer unterstützter Provisioning-Knoten.

Nur weil ich die URI kenne, kann ich sie nicht beliebig in eine WCD-XML eintragen. Das Provisioning Package war damit vorerst vom Tisch.

> **Bildvorschlag 1:** Konsolenausgabe von ICD mit `Recovery is not a valid child node for /` und Exitcode `100`.

## Dann eben WMI?

Viele CSP-Einstellungen lassen sich lokal über die WMI Bridge im Namespace `root\cimv2\mdm\dmmap` ansprechen. Also suchte ich dort nach einer passenden PITR-Klasse.

Ich fand keine.

An dieser Stelle ist eine kleine Architekturabgrenzung wichtig. Ein CSP verwendet nicht die WMI Bridge. Die WMI Bridge ist lediglich ein möglicher lokaler Adapter auf ausgewählte CSP-Knoten.

![Architekturdiagramm: MDM und WMI Bridge als unterschiedliche Zugangswege zum Recovery CSP](../assets/01-csp-wmi-architecture.png)

Das bedeutet: Der Recovery CSP kann vollständig vorhanden und über MDM erreichbar sein, obwohl Windows lokal keine passende WMI-Bridge-Klasse bereitstellt.

Für unser On-Premises-Szenario war das natürlich etwas unpraktisch.

## Können wir die WMI-Klasse nicht einfach selbst bauen?

Das war die nächste naheliegende Frage.

Wir testeten zwei mögliche Mappings:

```text
MDM_PointInTimeRestore
  -> ./Vendor/MSFT/PointInTimeRestore

MDM_Recovery_PointInTimeRestore
  -> ./Vendor/MSFT/Recovery/PointInTimeRestore
```

Die experimentellen MOF-Klassen wurden nur für den Test registriert und danach wieder entfernt. Beide Varianten endeten mit demselben Ergebnis:

```text
0x80041024 (WBEM_E_PROVIDER_NOT_CAPABLE)
```

Das war ärgerlich, aber gleichzeitig sehr hilfreich.

Der Fehler zeigte, dass `DMWmiBridgeProv` nicht jede beliebige MOF-Klasse akzeptiert. Der Provider besitzt offenbar eine eigene interne Zuordnung der unterstützten Klassen und CSP-Pfade.

Oder etwas einfacher gesagt:

> Eine MOF-Datei beschreibt eine Klasse. Sie bringt dem WMI-Bridge-Provider aber keine neue Fähigkeit bei.

Weitere Variationen derselben MOF-Idee hätten uns deshalb wahrscheinlich nur weitere Varianten desselben Fehlers geliefert.

## Wo landet der Recovery CSP eigentlich?

Wenn WCD und WMI Bridge nicht weiterhelfen, bleibt die Frage: Wo verarbeitet Windows diese Einstellung intern?

Die lokale CSP-Registrierung führte zu zwei CLSIDs:

```text
Recovery
{75a51d14-fad5-4455-ad77-6dce0579ebb3}

Veralteter PITR-Alias
{174652c6-7f4f-4bfe-ae3b-0ded0558e4e0}
```

Beide verwiesen auf:

```text
C:\Windows\System32\RemoteRemediationCSP.dll
```

Das bestätigte etwas Wichtiges: Die Funktion fehlte nicht. Der Recovery CSP war lokal implementiert. Uns fehlte lediglich ein erreichbarer Konfigurationskanal.

Und genau ab diesem Punkt wurde die Untersuchung interessanter.

## Ein vorsichtiger Blick in PITR.dll

Unter folgendem Pfad fand sich die PITR-Implementierung:

```text
C:\Windows\System32\OOBE\PITR.dll
```

Die DLL exportierte unter anderem:

```text
GetPITRInterface_Internal
GetSettingsInterface_Internal
```

Nach Analyse der Aufrufstellen ergab sich diese Sequenz:

```text
GetPITRInterface_Internal(NULL, 1, out base)
GetSettingsInterface_Internal(base, 2, out settings)
```

Beide Aufrufe lieferten im Test `HRESULT 0`.

Das war der Punkt, an dem man leicht übermütig werden könnte. Ein Interface-Zeiger war vorhanden und sogar die VTable ließ sich auslesen. Trotzdem habe ich keine unbekannten Methoden aufgerufen.

Warum nicht?

Bei einem undokumentierten COM-ähnlichen Interface reichen ein falscher Methodenslot, ein falscher Parametertyp oder eine falsche Calling Convention für einen Prozessabsturz oder Speicherfehler. Der erfolgreiche Interface-Test bewies, dass eine interne API existiert. Er machte sie aber nicht automatisch zu einem sicheren Konfigurationsweg.

Manchmal ist die beste Reverse-Engineering-Entscheidung, an der richtigen Stelle aufzuhören.

## Der Fund, der alles zusammenbrachte

Die weitere Analyse führte zu diesem Registry-Pfad:

```text
HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Setup\Recovery\PITR\Settings
```

Dort verwendet PITR vier Basisnamen:

```text
Active
SnapshotInterval
MaxTimespan
MaxGlobalSize
```

Interessanter wurden die Suffixe, die sich in der Implementierung fanden:

```text
_Default
_DISM
_GPO
_CSP
_UX
```

Diese Namen sehen sehr nach unterschiedlichen Konfigurationsquellen aus:

| Suffix | Wahrscheinliche Quelle | Einordnung |
|---|---|---|
| `_Default` | Windows-Standardwert | Fallback, wenn keine andere Quelle einen Wert vorgibt. |
| `_DISM` | Deployment Image Servicing and Management | Offenbar für Image-Servicing oder Bereitstellung berücksichtigt. |
| `_GPO` | Group Policy | Gruppenrichtlinien scheinen im internen Prioritätsmodell zumindest als mögliche Quelle vorgesehen zu sein. |
| `_CSP` | Configuration Service Provider | Verwaltete Werte aus dem Recovery CSP, typischerweise über MDM. |
| `_UX` | User Experience | Lokal über die Windows-Einstellungsoberfläche gepflegte Werte. |

Besonders `_GPO` ist interessant. Zum Zeitpunkt des Tests gab es keinen dokumentierten oder im Lab nachgewiesenen GPO-Konfigurationsweg für PITR. Der Name zeigt aber, dass die Implementierung diese Quelle in ihrem Modell offenbar zumindest berücksichtigt.

Ist das eine reservierte Architekturentscheidung? Unvollständig ausgelieferte Funktionalität? Oder Vorbereitung für eine mögliche spätere Nutzung?

Wir wissen es nicht. Und aus einem String in einer DLL lässt sich weder eine fertige Funktion noch eine Microsoft-Roadmap ableiten.

Praktisch getestet wurden deshalb nur `_CSP` und `_UX`:

- `_UX` repräsentierte die lokal editierbaren Einstellungen.
- `_CSP` verhielt sich wie eine verwaltete Quelle mit höherer Priorität.

Wenn beide vorhanden waren, gewann `_CSP`. Die Windows-Einstellungsseite zeigte anschließend sinngemäß „von Ihrer Organisation verwaltet“ und deaktivierte die Bedienelemente.

Das war unser erster sichtbarer Beweis, dass wir nicht nur irgendwelche Registry-Werte gefunden hatten, sondern tatsächlich das von Windows verwendete Prioritätsmodell.

> **Bildvorschlag 2:** Registry Editor mit den vier `_CSP`-Werten und parallel die deaktivierte PITR-Einstellungsseite mit Managed-Hinweis.

## Nur Registry schreiben? Leider nein

Natürlich hätte ich jetzt einfach vier Werte schreiben und den Erfolg erklären können. Aber die Registry war nur ein Teil des Ablaufs.

Windows besitzt bereits diesen geplanten Task:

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

Die Beobachtung des Tasks zeigte, dass er die PITR-Einstellungen liest, mit VSS arbeitet, Speichergrenzen aktualisiert und seine nächste Ausführung plant.

Damit entstand das eigentliche Modell:

![Architekturdiagramm: PITR-Quellen, priorisierte Registry-Werte, PITRTask, VSS und Zeitplan](../assets/02-pitr-configuration-model.png)

Die Registry definiert die Konfiguration. Der Microsoft-Task setzt die notwendigen Folgeaktionen um.

## Warum blieb der Task auf Queued stehen?

Der erste normale Start von `PITRTask` sah zunächst nicht besonders erfolgreich aus. Der Task blieb auf `Queued` stehen.

Der Grund waren seine Ausführungsbedingungen, insbesondere die Leerlaufbedingungen. Für den kontrollierten Labortest ließ sich der vorhandene Task über die Task-Scheduler-COM-API starten:

```powershell
$registeredTask.RunEx($null, 2, 0, $null)
```

Flag `2` entspricht `TASK_RUN_IGNORE_CONSTRAINTS`.

Das umgeht bewusst die normalen Startbedingungen und gehört deshalb nicht in einen unkontrollierten Rollout. Im Lab half es uns aber zu prüfen, ob der Task mit den neuen Einstellungen tatsächlich arbeitet.

> **Bildvorschlag 3:** Task Scheduler mit `PITRTask`, Triggern, Status `Ready`, letztem Ergebnis `0` und geplanter nächster Ausführung.

## Der Moment, in dem aus einem Fehler eine Sicherheitsfunktion wurde

Eine frühe Skriptfassung enthielt diese Zeile:

```powershell
New-Item -Path $settingsPath -Force
```

Der Registry-Schlüssel existierte bereits. Trotzdem entfernte dieser Aufruf in unserem Test die vorhandenen `_UX`-Werte.

Nicht gut.

Glücklicherweise hatten wir den ursprünglichen Zustand ermittelt:

```text
Active_UX=0
SnapshotInterval_UX=1440
MaxTimespan_UX=4320
MaxGlobalSize_UX=19507
```

Der Code wurde korrigiert:

```powershell
if (-not (Test-Path $settingsPath)) {
    New-Item -Path $settingsPath -Force | Out-Null
}
```

Und aus diesem Fehler entstand eine feste Anforderung für alle weiteren Schritte:

- Baseline vor der Änderung sichern,
- vorhandene Baseline niemals automatisch überschreiben,
- Wert, Typ und ursprüngliche Existenz jedes Eintrags speichern,
- vollständige Task-XML sichern,
- und einen getesteten Restore anbieten.

Reverse Engineering ohne Rollback ist keine Untersuchung. Es ist Glücksspiel.

## Noch eine Überraschung: das VSS-Limit

Für den ersten Test wollte ich ein Speicherlimit von 10 GB verwenden. Das klang für ein Lab zunächst vernünftig.

Dann zeigte die Prüfung, dass VSS bereits ungefähr 18,2 GB verwendete.

Ein Limit von 10 GB hätte vorhandene Schattenkopien löschen können. Also verwendeten wir für den Versuch 30 GB:

```text
30720 MB
```

Nach der Taskausführung zeigten die Logs:

- ein neuer Snapshot wurde erstellt,
- die VSS-Grenze wurde auf 30720 MB gesetzt,
- und der PITR-Task plante seine nächste Ausführung erfolgreich.

Die Lektion daraus ist einfach:

> Vor einer Reduktion des PITR-Speicherlimits immer die aktuelle VSS-Belegung prüfen. Ein kleinerer Wert ist keine kosmetische Einstellung.

> **Bildvorschlag 4:** CMTrace-Auszug mit Snapshot-ID, aktualisiertem VSS-Limit und erfolgreicher Neuplanung des Tasks.

## Aus den Einzelschritten wird ein Laborskript

Aus den manuellen Versuchen entstand schließlich `Set-PITR-LocalHack.ps1`.

Der Name ist bewusst direkt. Das Skript soll nicht wie ein unterstütztes Verwaltungsprodukt wirken. Es ist ein reversibles Werkzeug für genau dieses Laborexperiment.

### Zustand abfragen

```powershell
.\Set-PITR-LocalHack.ps1 -Mode Query
```

`Query` zeigt UX- und CSP-Werte, Taskstatus, Trigger und VSS-Speicherinformationen.

### Lokale UX-Werte setzen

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

### Managed-Verhalten über CSP-Werte testen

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

Mit `-Managed` werden `_CSP`-Werte geschrieben. Diese Variante erzeugte im Lab den sichtbaren Managed-Hinweis in den Windows-Einstellungen.

### Ausgangszustand wiederherstellen

```powershell
.\Set-PITR-LocalHack.ps1 -Mode Restore -Managed -Confirm:$false
```

`Restore` verwendet die zuvor erzeugte CLIXML-Baseline und registriert auch die gesicherte Taskdefinition wieder.

### Werte gezielt entfernen

Nur `_UX`:

```powershell
.\Set-PITR-LocalHack.ps1 -Mode Purge -Confirm:$false
```

Nur `_CSP`:

```powershell
.\Set-PITR-LocalHack.ps1 -Mode Purge -Managed -Confirm:$false
```

Beide Ebenen:

```powershell
.\Set-PITR-LocalHack.ps1 -Mode Purge -AllSettingLevels -Confirm:$false
```

`Purge` verändert weder Taskdefinition noch VSS-Snapshots. Werden nur `_CSP`-Werte entfernt, fallen noch vorhandene `_UX`-Werte wieder durch und werden wirksam.

## Logging gehört dazu

Das Skript schreibt CMTrace-kompatible Logs. Das Zielverzeichnis wird in dieser Reihenfolge ausgewählt:

1. `C:\Windows\CCM\Logs`
2. `C:\Windows\Logs`
3. `%ProgramData%\Microsoft\IntuneManagementExtension\Logs`
4. `%ProgramData%\Microsoft Scout\Logs`

Ein explizites `-LogPath` hat Vorrang.

Das klingt vielleicht nach einem kleinen Detail. Bei einem Experiment mit Registry, Task Scheduler und VSS ist ein nachvollziehbares Log aber der Unterschied zwischen „es scheint funktioniert zu haben“ und „ich kann erklären, was passiert ist“.

## Und natürlich: Pester

Nach dem frühen Registry-Fehler wollte ich nicht mehr allein auf manuelle Disziplin vertrauen.

Die Pester-Suite prüft deshalb unter anderem:

- Syntax und Comment-Based Help,
- erlaubte Modi und Parameter,
- Disclaimer und Versionsinformation,
- Baseline- und Task-XML-Sicherung,
- UX-, CSP- und All-Purge-Semantik,
- dass Purge weder Task Scheduler noch VSS anfasst,
- CMTrace-Format und Logpfad-Priorität.

```powershell
Invoke-Pester .\Set-PITR-LocalHack.Tests.ps1 -Output Detailed
```

Der aktuelle Stand:

```text
Tests Passed: 18
Tests Failed: 0
```

Die Tests verändern keine realen PITR-Werte, keine Tasks und keine VSS-Schattenkopien.

> **Bildvorschlag 5:** Pester-Ausgabe mit 18 erfolgreichen Tests.

## Was hat am Ende funktioniert?

Im untersuchten Lab konnten wir folgendes beobachten:

- Der Recovery CSP war lokal implementiert.
- ICD kann diesen CSP trotzdem nicht als Provisioning-Knoten akzeptieren.
- Die WMI Bridge ließ sich nicht durch eine selbst registrierte MOF-Klasse erweitern.
- PITR verwendet Registry-Werte mit mehreren Quell- und Prioritätssuffixen.
- `_CSP` hatte gegenüber `_UX` die erwartete Managed-Priorität.
- Die Windows-Einstellungsseite zeigte die Konfiguration als organisationsverwaltet.
- Der vorhandene `PITRTask` erzeugte einen Snapshot, setzte das VSS-Limit und plante sich neu.
- Backup, Restore und Purge ließen sich in einem reversiblen Skript zusammenfassen.

Das ist ein funktionierendes Laborexperiment. Es ist kein neuer unterstützter On-Premises-Managementkanal.

## Was ich aus der Reise mitnehme

Anfangs wollte ich eigentlich nur einen CSP lokal setzen.

Am Ende war die wichtigste Erkenntnis nicht der Registry-Pfad und auch nicht das PowerShell-Skript. Es war das Zusammenspiel der Komponenten:

- Ein CSP kann vorhanden sein, obwohl WCD und WMI Bridge keinen Zugang anbieten.
- Provisioning, WMI Bridge und CSP sind unterschiedliche Ebenen.
- Registry-Werte allein bilden PITR nicht vollständig ab.
- Der vorhandene Microsoft-Task übernimmt entscheidende VSS- und Planungsarbeiten.
- Negative Testergebnisse können wertvoller sein als der nächste Workaround.
- Undokumentierte Experimente brauchen von Anfang an Backup, Rollback, Logging und Tests.

Oder anders gesagt: Aus den geplanten fünf Minuten wurde etwas mehr Arbeit. Dafür wissen wir jetzt deutlich genauer, wie Windows PITR intern zusammenspielt.

Happy lab testing.

## Bild- und Veröffentlichungsplan

Für eine Veröffentlichung würde ich fünf reale Screenshots ergänzen:

1. **ICD-Fehler:** `Recovery is not a valid child node for /`.
2. **Managed-Ergebnis:** PITR-Einstellungsseite mit deaktivierten Controls und Organisationshinweis.
3. **Registry und Task:** `_CSP`-Werte sowie `PITRTask` mit erfolgreichem Ergebnis.
4. **CMTrace:** Snapshot-Erstellung, VSS-Limit und Task-Neuplanung.
5. **Pester:** 18 erfolgreiche, nicht-invasive Tests.

Die beiden Architekturdiagramme liegen bereits als hochauflösende PNG-Dateien im Ordner `docs/assets` vor. Für Microsoft Tech Community müssen sie in den Medienbereich des Beitrags hochgeladen und die lokalen Markdown-Pfade anschließend durch die erzeugten Bild-URLs ersetzt werden. Sensible Gerätenamen, Benutzernamen, Snapshot-IDs und andere Umgebungsdaten sollten vor Veröffentlichung unkenntlich gemacht werden.

## Disclaimer

The sample scripts are not supported under any Microsoft standard support program or service. The sample scripts are provided **AS IS** without warranty of any kind. Microsoft further disclaims all implied warranties including, without limitation, any implied warranties of merchantability or fitness for a particular purpose. The entire risk arising out of the use or performance of the sample scripts and documentation remains with you. In no event shall Microsoft, its authors, or anyone else involved in the creation, production, or delivery of the scripts be liable for any damages whatsoever arising out of the use of or inability to use the sample scripts or documentation.

Dieses Experiment verwendet undokumentierte Windows-Implementierungsdetails. Es ist ausschließlich für isolierte Laborsysteme vorgesehen und darf nicht als unterstützte Produktkonfiguration oder als Aussage über zukünftige Microsoft-Funktionen verstanden werden.
