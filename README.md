# Spotlight Plus

Native macOS-Menüleisten-App mit einer Favoritenleiste neben Apples Spotlight. Entwickelt auf macOS 26, Mindestversion macOS 14. Keine externen Pakete, keine Netzwerkzugriffe.

## Starten

1. `bash scripts/build.sh` baut `build/Spotlight Plus.app` und prüft die Tastaturregeln.
2. Die App im Finder öffnen. Für dauerhafte Nutzung vorher an einen festen Ort verschieben, beispielsweise `~/Applications`.
3. Unter **Systemeinstellungen → Datenschutz & Sicherheit → Bedienungshilfen** Spotlight Plus erlauben. Die App benötigt diese Freigabe für Fenstererkennung und das Abfangen der Favoritenkürzel. Falls macOS die App nach der Freigabe nicht aktiviert, einmal beenden und erneut öffnen.
4. Über **App hinzufügen** bis zu neun Apps wählen und mit den Pfeilen sortieren.
5. Spotlight wie gewohnt öffnen. Bei sichtbarem Spotlight startet ⌘1 die erste App, ⌘2 die zweite usw. Die Leiste lässt sich auch anklicken.

Die Einstellungen sind über das Lupensymbol in der Menüleiste erreichbar. Zum automatischen Start kann die App in macOS unter **Allgemein → Anmeldeobjekte** hinzugefügt werden.

## Optionales Finder-Add-on

Unter **Einstellungen → Finder** lässt sich das Add-on unabhängig von der Spotlight-Leiste aktivieren. Es ist zunächst ausgeschaltet. Ein Hauptschalter deaktiviert alle Finder-Aktionen; **Neue Datei …** und **Ordner öffnen in** lassen sich zusätzlich einzeln ausschalten. Die Einstellungen bleiben nach einem Neustart erhalten.

1. Die neu gebaute App an einen festen Ort verschieben und dort starten. Nicht mehrere Kopien parallel verwenden.
2. Im Finder-Tab **Finder-Erweiterungen öffnen …** wählen. In macOS **Spotlight Plus Finder** aktivieren (unter macOS 26: Allgemein → Anmeldeobjekte & Erweiterungen; ggf. nach Kategorie → Finder).
3. **Finder-Add-on aktivieren** einschalten. Spotlight Plus muss laufen; die Finder-Funktionen benötigen keine Bedienungshilfen-Freigabe.
4. Im Finder auf die freie Fläche eines Ordners oder auf einen einzelnen Ordner rechtsklicken.

**Neue Datei …** erscheint ohne Icon. Die Position der Erweiterungseinträge bestimmt macOS; eine Platzierung direkt neben dem systemeigenen „Neuer Ordner“ ist über Finder Sync nicht möglich. Ein kompakter Dialog mit leerem Namensfeld und dem Platzhalter „Untitled.txt“ fragt nach einem Dateinamen mit beliebiger Endung und erstellt eine leere Datei. Bestehende Dateien werden nicht überschrieben. Der Dialog schließt sich danach, ohne ein Finder-Fenster zu öffnen oder die Auswahl zu verändern. Unter **Einstellungen → Finder** zeigt **Zuletzt erstellt anzeigen** auf Wunsch die zuletzt erfolgreich erstellte Datei an. Der Verweis bleibt nur für die laufende App-Sitzung im Arbeitsspeicher. Nach einem App-Neustart ist der Button ausgegraut, bis wieder eine Datei erfolgreich erstellt wurde; abgebrochene oder fehlgeschlagene Erstellungen ersetzen den Verweis nicht.

**Ordner öffnen in** übergibt den Ordner an die gewählte App. Installiertes Ghostty und Visual Studio Code werden beim ersten Start vorgeschlagen. Weitere Apps lassen sich separat von den Spotlight-Favoriten hinzufügen; sie müssen das Öffnen von Ordnern unterstützen. Ghostty erhält den Ordner über sein natives macOS-Verzeichnis-Öffnen, ohne Shell-Befehle oder zusätzliche CLI-Installation.

Die Erweiterung gilt für echte Verzeichnisse. Virtuelle Finder-Ansichten wie „Zuletzt benutzt“, Mehrfachauswahlen und App-Pakete bieten diese Aktionen nicht an. Andere Finder-/Cloud-Erweiterungen können beeinflussen, welche Menüs macOS zeigt. Änderungen gelten beim nächsten Öffnen des Kontextmenüs. Beim Beenden der App werden die Menüs deaktiviert; nach einem Absturz läuft ihre Freigabe spätestens nach 15 Sekunden ab.

### Aufbau und Prüfung

- `Sources/FinderAddon.swift`: Einstellungen, Dateidialog und Öffnen von Ordnern in der Haupt-App.
- `Sources/FinderProtocol.swift`: Konfiguration, Nachrichtenformat und sichere Dateierstellung.
- `FinderExtension/`: eingebettete, sandboxed Finder-Sync-Erweiterung. Sie sendet nur die gewählte Aktion; Dateioperationen führt die Haupt-App aus.
- Einstellungen werden über lokale Distributed Notifications abgeglichen. Dafür sind weder App-Group-Provisioning noch Netzwerkzugriff nötig.
- `bash scripts/build.sh` baut und signiert App und Erweiterung lokal und prüft die vorhandenen Spotlight-Regeln sowie die Finder-Schalter, Nachrichten und Dateierstellung einschließlich Überschreibschutz.

Für einen manuellen Funktionstest einen beschreibbaren Testordner öffnen: neue Datei erstellen, ohne dass ein weiteres Finder-Fenster geöffnet wird, denselben Namen erneut versuchen, den Ordner in Ghostty/VS Code öffnen, anschließend beide Funktionsschalter und den Hauptschalter einzeln testen. Die macOS-Freigabe der Erweiterung erfolgt separat vom Build.
