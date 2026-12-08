# Spotlight Plus

Native macOS-Menüleisten-App mit einer Favoritenleiste neben Apples Spotlight. Entwickelt auf macOS 26, Mindestversion macOS 14. Keine externen Pakete, keine Netzwerkzugriffe.

## Starten

1. `bash scripts/build.sh` baut `build/Spotlight Plus.app` und prüft die Tastaturregeln.
2. Die App im Finder öffnen. Für dauerhafte Nutzung vorher an einen festen Ort verschieben, beispielsweise `~/Applications`.
3. Unter **Systemeinstellungen → Datenschutz & Sicherheit → Bedienungshilfen** Spotlight Plus erlauben. Die App benötigt diese Freigabe für Fenstererkennung und das Abfangen der Favoritenkürzel. Falls macOS die App nach der Freigabe nicht aktiviert, einmal beenden und erneut öffnen.
4. Über **App hinzufügen** bis zu neun Apps wählen und mit den Pfeilen sortieren.
5. Spotlight wie gewohnt öffnen. Bei sichtbarem Spotlight startet ⌘1 die erste App, ⌘2 die zweite usw. Die Leiste lässt sich auch anklicken.

**Darstellung:** Unter **Einstellungen → Spotlight → Darstellung der Leiste** lässt sich zwischen **Original** (dunkles Violett, immer dunkel) und **macOS** wählen. Der macOS-Stil nutzt unter macOS 26 Liquid Glass wie Spotlight, sonst das Systemmaterial, und folgt dem Hell- und Dunkelmodus. Die Umstellung wirkt sofort und bleibt nach einem Neustart erhalten; Standard ist Original.

Die Einstellungen sind über das Lupensymbol in der Menüleiste erreichbar. Zum automatischen Start kann die App in macOS unter **Allgemein → Anmeldeobjekte** hinzugefügt werden.

## Optionales Finder-Add-on

Unter **Einstellungen → Finder** lässt sich das Add-on unabhängig von der Spotlight-Leiste aktivieren. Es ist zunächst ausgeschaltet. Ein Hauptschalter deaktiviert alle Finder-Aktionen; **Neue Datei …** und **Ordner öffnen in** lassen sich zusätzlich einzeln ausschalten. Die Einstellungen bleiben nach einem Neustart erhalten.

1. Die neu gebaute App an einen festen Ort verschieben und dort starten. Nicht mehrere Kopien parallel verwenden.
2. Im Finder-Tab **Finder-Erweiterungen öffnen …** wählen. In macOS **Spotlight Plus Finder** aktivieren (unter macOS 26: Allgemein → Anmeldeobjekte & Erweiterungen; ggf. nach Kategorie → Finder).
3. **Finder-Add-on aktivieren** einschalten. Spotlight Plus muss laufen; das direkte Umbenennen benötigt zusätzlich die Bedienungshilfen-Freigabe; Dialog und Ordner-Öffnen funktionieren ohne sie.
4. Im Finder auf die freie Fläche eines Ordners oder auf einen einzelnen Ordner rechtsklicken.

**Neue Datei** erscheint ohne Icon. Die Position der Erweiterungseinträge bestimmt macOS; eine Platzierung direkt neben dem systemeigenen „Neuer Ordner“ ist über Finder Sync nicht möglich. Standardmäßig wird eine leere **Neue Datei.txt** im gewählten Ordner erstellt, im Finder ausgewählt und zum direkten Umbenennen markiert. Der gesamte Name einschließlich Endung lässt sich ersetzen. Bei bestehenden Namen wird eine freie Nummer ergänzt; Dateien, Ordner und Symlinks werden nicht überschrieben. Escape beendet das Umbenennen und lässt die bereits erstellte Datei bestehen, wie beim nativen „Neuer Ordner“.

Unter **Einstellungen → Finder → Dateinamen direkt im Finder bearbeiten** lässt sich dieser Modus ausschalten. Dann fragt **Neue Datei …** wie bisher in einem kompakten Dialog nach dem Namen, jetzt mit vollständig leerem Feld ohne Platzhalter. Leere Eingaben (auch reine Leerzeichen) schließen den Dialog ohne Fehlermeldung und ohne Datei. Der Dialogmodus öffnet kein Finder-Fenster und verändert die Auswahl nicht.

Direktes Umbenennen benötigt die Bedienungshilfen-Freigabe von Spotlight Plus; ohne sie wird automatisch der Dialog verwendet. Die App wartet auf die Auswahl der neu erstellten Datei und löst das Umbenennen nur bei passendem Finder-Fokus aus. Bei einem Fokuswechsel oder wenn Finder die Auswahl nicht rechtzeitig bereitstellt, bleibt die Datei bestehen und kann mit Return manuell umbenannt werden. Für einen Ordner, der noch nicht geöffnet ist, kann Finder ein Fenster öffnen.

**Zuletzt erstellt anzeigen** findet die zuletzt erfolgreich erstellte Datei auch nach dem Umbenennen wieder. Der Verweis bleibt nur für die laufende App-Sitzung im Arbeitsspeicher; abgebrochene oder fehlgeschlagene Erstellungen ersetzen ihn nicht.

**Ordner öffnen in** übergibt den Ordner an die gewählte App. Installiertes Ghostty und Visual Studio Code werden beim ersten Start vorgeschlagen. Weitere Apps lassen sich separat von den Spotlight-Favoriten hinzufügen; sie müssen das Öffnen von Ordnern unterstützen. Ghostty erhält den Ordner über sein natives macOS-Verzeichnis-Öffnen, ohne Shell-Befehle oder zusätzliche CLI-Installation.

Die Erweiterung gilt für echte Verzeichnisse. Virtuelle Finder-Ansichten wie „Zuletzt benutzt“, Mehrfachauswahlen und App-Pakete bieten diese Aktionen nicht an. Andere Finder-/Cloud-Erweiterungen können beeinflussen, welche Menüs macOS zeigt. Änderungen gelten beim nächsten Öffnen des Kontextmenüs. Beim Beenden der App werden die Menüs deaktiviert; nach einem Absturz läuft ihre Freigabe spätestens nach 15 Sekunden ab.

### Aufbau und Prüfung

- `Sources/FinderAddon.swift`: Einstellungen, Dateidialog und Öffnen von Ordnern in der Haupt-App.
- `Sources/FinderProtocol.swift`: Konfiguration, Nachrichtenformat und sichere Dateierstellung.
- `FinderExtension/`: eingebettete, sandboxed Finder-Sync-Erweiterung. Sie sendet nur die gewählte Aktion; Dateioperationen führt die Haupt-App aus.
- Einstellungen werden über lokale Distributed Notifications abgeglichen. Dafür sind weder App-Group-Provisioning noch Netzwerkzugriff nötig.
- `bash scripts/build.sh` baut und signiert App und Erweiterung lokal und prüft die vorhandenen Spotlight-Regeln sowie die Finder-Schalter, Nachrichten und Dateierstellung einschließlich Überschreibschutz.

Für einen manuellen Funktionstest einen beschreibbaren Testordner öffnen: neue Datei erstellen, ohne dass ein weiteres Finder-Fenster geöffnet wird, denselben Namen erneut versuchen, den Ordner in Ghostty/VS Code öffnen, anschließend beide Funktionsschalter und den Hauptschalter einzeln testen. Die macOS-Freigabe der Erweiterung erfolgt separat vom Build.
