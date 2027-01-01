# iCloud-Sync einrichten und testen

Was synchronisiert wird und nach welchen Regeln, steht in [UC-008](use_cases/UC-008-synchronize-library.md).

## Einmalig einrichten

1. Das Projekt in Xcode öffnen, Target **Feedlet → Signing & Capabilities**. Xcode registriert die Capabilities
   iCloud (CloudKit) und Push Notifications sowie den Container `iCloud.ch.martinelli.feedlet` beim Team. Falls der
   Container rot ist, auf das Aktualisieren-Symbol klicken oder ihn mit **+** anlegen.
2. Die App einmal aus Xcode starten, einen Feed abonnieren und einen Artikel lesen und markieren. Dabei entstehen in der
   Development-Umgebung die Record Types `Subscription` und `ArticleState`.

## Vor dem Release

In der [CloudKit Console](https://icloud.developer.apple.com) beim Container **Deploy Schema Changes** ausführen.
TestFlight- und App-Store-Builds sehen nur Production. Ohne diesen Schritt funktioniert der Sync dort nicht. Felder
können danach ergänzt, aber nicht mehr geändert oder gelöscht werden.

## Testen

Builds aus Xcode und von `./build.sh` oder `./install.sh` verwenden die Development-Umgebung, TestFlight und App Store
verwenden Production. Beide Geräte müssen in derselben Umgebung sein, sonst sehen sie einander nicht. Am besten auf
echten Geräten mit demselben Apple Account testen; im Simulator kommen Änderungen oft erst nach einer Aktualisierung an.

| Prüfung | Erwartet |
|---|---|
| Feed auf dem Mac abonnieren | Erscheint auf dem iPhone, Artikel werden geladen |
| Artikel auf dem iPhone lesen und markieren | Auf dem Mac gelesen und markiert |
| Im Flugmodus lesen, danach wieder verbinden | Änderung kommt nachträglich an |
| Feed auf dem iPhone abbestellen | Verschwindet auf dem Mac |
| Update von 1.0 auf beiden Geräten mit verschiedenen Feeds | Beide haben alle Feeds |
