# hopcast_flutter

**Device-to-device (D2D) file sharing for Flutter — Android & iOS.**

*English below · [Version française plus bas](#en-français).*

AirDrop-style peer-to-peer file sharing between nearby phones. Discovery and
transfers are **fully offline** (no server in the data path). There is **no
transport to choose**: the SDK runs one automatic mode — Bluetooth LE for
discovery, wake-up, messages and small files, and a silent switch to
peer-to-peer Wi-Fi for large files. In the default offline mode
the only network touchpoints are a **one-time online device enrollment**
(`provision`, at first login) and **deferred exchange reports**, queued locally
and uploaded opportunistically when connectivity returns. An optional **online
mode** lets the Hopcast backend orchestrate D2D transfers (see below).

The proprietary core ships as **hardened binaries** (an Android AAR resolved
from Hopcast's public Maven repository, an iOS XCFramework vendored in this
package). You integrate against a thin, typed Dart
facade and never see the SDK internals.

---

## Features

- **Offline peer-to-peer** — no backend in the data path; transfers work with no
  internet (after the one-time enrollment).
- **One automatic mode** — Bluetooth LE for discovery, wake-up, messages and
  small files; peer-to-peer Wi-Fi for large files between phones of the same
  platform (iPhone: Network.framework / AWDL; Android: Wi-Fi Direct), switched
  on by the SDK. **iPhone ↔ Android over Bluetooth** (files up to the Bluetooth
  cap, 256 KiB by default). Works in the background and, on iOS, after the
  system terminated the app (Bluetooth relaunch).
- **The SDK imposes its requirements** — `build()` checks your `Info.plist` /
  manifest; if anything is missing the engine does not start and
  `integrationError()` (or `buildOrThrow()`) names every missing item. No silent
  fallback.
- **The SDK proposes, the app decides** — per-peer capabilities (`peers`:
  platform, links, `maxFileBytes`, `canUpgradeToWifi`, `alias`), typed send
  refusals (`trySendFiles` → `tooLargeForBluetooth`…), typed failure reasons,
  "waiting for Wi-Fi" notices on both sides, `cancelTransfer`, small messages
  (`sendBytes` / `appBytes`).
- **Exchange reporting** — every transfer is journaled on-device and reported to
  the Hopcast backend when the device comes back online (offline-first, durable).
- **Multi-file, multi-peer** sends with per-file and per-peer progress.
- **Online mode (optional)** — `onlineOnly` / `hybrid`: the backend pushes
  instructions and the SDK executes the D2D transfers itself.
- **Manual acceptance** — every incoming transfer surfaces an invitation your
  app approves or declines.
- **Binary-only core** — hardened AAR + XCFramework, no SDK source shipped.

## Support matrix

| | Android | iOS |
|---|---|---|
| Device-to-device engine | API 26+ (Android 8.0); large files over Wi-Fi Direct on API 29+ | iOS 15+ |
| Native core | `fr.hopcast:sdk-hopcast-android:0.6.0` (Maven) | `HopcastKit.xcframework` 0.6.0 (vendored) |
| Required by `build()` | SDK manifest permissions (merged), a `connectedDevice` foreground service | `NSBluetoothAlwaysUsageDescription`, `NSLocalNetworkUsageDescription`, `UIBackgroundModes` `bluetooth-central` + `bluetooth-peripheral`, `NSBonjourServices` `_<serviceId>._tcp` |
| Registration | Automatic (plugin loader) | Automatic (plugin loader), early native build on launch |

| Pair | Discovery, messages, files ≤ cap | Larger files |
|---|---|---|
| iPhone ↔ iPhone | Bluetooth LE | Wi-Fi (the send waits for Wi-Fi, peer woken over Bluetooth) |
| Android ↔ Android (API 29+) | Bluetooth LE | Wi-Fi Direct (Wi-Fi Aware fallback), no user dialog |
| iPhone ↔ Android | Bluetooth LE | **refused**: `tooLargeForBluetooth`, your app decides (compress, give up) |

## Install

Add the package to your app's `pubspec.yaml` as a git dependency, pinned to a
release tag:

```yaml
dependencies:
  hopcast_flutter:
    git:
      url: https://github.com/Hopcast/hopcast-sdk-flutter
      ref: 0.6.0
```

Then run `flutter pub get`. The plugin auto-registers on both platforms — no
`MainActivity` / `AppDelegate` wiring needed.

Platform setup is **mandatory** (the SDK checks it): `Info.plist` entries on
iOS, the `connectedDevice` foreground service on Android — see the
**[Integration guide](doc/integration.md)**. Minified (R8) Android release
builds need **no Hopcast-specific rule**: the SDK AAR ships its own consumer rules.

### Getting your SDK key

Your SDK key (`pk_live_…`) is obtained from your Hopcast account management
console at **https://console.hopcast.io**. It is designed to be embedded in your
app and can be revoked at any time from the console.

## Quick start

```dart
import 'package:hopcast_flutter/hopcast_flutter.dart';

final hopcast = HopcastFlutter.instance;

// 1. Build the SDK (idempotent). deviceId = the name peers see; serviceId
//    scopes discovery (iOS: `_<serviceId>._tcp` in NSBonjourServices). No
//    transport to choose. A missing Info.plist / manifest entry is a build
//    problem: buildOrThrow names it, and the engine does not start.
try {
  await hopcast.buildOrThrow(deviceId: 'My-Phone', serviceId: 'myapp');
} on HopcastIntegrationException catch (e) {
  debugPrint('Hopcast integration incomplete: ${e.missing}');
  return;
}

// 2. Android runtime permissions the user has not granted yet (empty on iOS,
//    which prompts by itself on first use).
if ((await hopcast.missingPermissions()).isNotEmpty) {
  await hopcast.requestPermissions();
}

// 3. One-time device enrollment (needs connectivity the first time — typically
//    right after your app login). Until it succeeds once, the SDK is inert.
if (!await hopcast.isProvisioned()) {
  await hopcast.provision(sdkKey: 'pk_live_YOUR_KEY', userId: user.id);
}

// 4. Start advertising + discovery, and watch nearby devices with what each
//    one can do right now (platform, links, largest sendable size, Wi-Fi).
await hopcast.startSharing();
hopcast.peers.listen((peers) {
  // Update your UI with peer.label. Resolve endpointId right before sending.
});

// 5. Send files: a typed result tells you why nothing was sent.
final r = await hopcast.trySendFiles(
  endpointIds: [peer.endpointId],
  filePaths: ['/path/to/photo.jpg'],
);
if (r.refusalReason == HopcastSendRefusalReason.tooLargeForBluetooth) {
  // iPhone ↔ Android (no Wi-Fi between them): your decision — recompress
  // under peer.info?.maxFileBytes, or give up.
} else if (r.isStarted) {
  // Outcome per recipient on transferEvents (stateChanged: finished /
  // cancelled / failed + transferFailed.errorReason). Above the Bluetooth cap
  // with a same-platform peer the send waits for Wi-Fi
  // (outgoingPendingPayloads). Cancel any time:
  // await hopcast.cancelTransfer(r.transferId!);
}

// 6. Receive: approve invitations and collect completed files.
hopcast.transferEvents.listen((e) async {
  if (e.type == HopcastTransferType.invitation) {
    await hopcast.acceptTransfer(e.transferId!); // or rejectTransfer
  } else if (e.type == HopcastTransferType.fileCompleted) {
    print('Received: ${e.localPath}');
  }
});
// "A large file waits for you" (Bluetooth wake): post a local notification.
hopcast.pendingPayloads.listen((p) { /* notify */ });
```

### Online mode (optional)

```dart
await hopcast.buildOrThrow(
  deviceId: 'My-Phone',
  serviceId: 'myapp',
  mode: HopcastMode.hybrid,                    // or onlineOnly
  onlineConfig: const HopcastOnlineConfig(),   // production broker by default
);
// …provision as above, then:
hopcast.onlineEvents.listen((e) { /* cloudReady / cloudDisconnected / … */ });
hopcast.transferHandoffs.listen((h) { /* orchestrated transfer finished */ });
await hopcast.enableOnlineMode();

// Forward FCM (e.g. from firebase_messaging):
FirebaseMessaging.onMessage.listen((m) => hopcast.handleFcmMessage(m.data));
FirebaseMessaging.instance.onTokenRefresh.listen(hopcast.handleFcmToken);
```

In online / hybrid mode peers advertise their backend id: show `peer.label`
(the human name, `HopcastPeerInfo.alias`). See
[Integration guide §6](doc/integration.md#6-online-mode-optional).

## What's new in 0.6.0

Released 2026-11-04. Native SDKs 0.6.0 (iOS HopcastKit, Android
`sdk-hopcast-android`):

- **One automatic mode, nothing to choose**. `build(offlineTransport:)` is
  deprecated, kept only as a migration escape hatch for a mixed rollout with
  plugin 0.4.x phones.
- **Integration requirements enforced**: `integrationError()`,
  `buildOrThrow()`, `HopcastIntegrationException` / `HopcastIntegrationRequirement`;
  Android runtime permissions via `missingPermissions()`.
- **Typed outcomes**: `peers` / `peerInfo()` (with `canUpgradeToWifi` and
  `alias`), `trySendFiles()` → `HopcastSendFilesResult`,
  `HopcastTransferErrorReason` (with `tooLargeForBluetooth`),
  `stateChanged` events, `cancelTransfer()`, `sendBytes()` / `appBytes`,
  `pendingPayloads`, `outgoingPendingPayloads`.
- iOS: the plugin rebuilds the SDK natively on launch from the last
  configuration, so a **Bluetooth background relaunch** is handled even before
  Dart runs.
- Android Bluetooth LE fix: a file no longer stays at 100 % and then
  fails after 10 s.

The 0.4.x Dart API still compiles (deprecated: `sendFiles`,
`HopcastTransferEvent.reason`, `HopcastTransferOutcome.reason`). **Read the
[release notes and migration guide](doc/RELEASE_NOTES-0.6.0.md)**: new mandatory
`Info.plist` / manifest entries, 0.6.0 phones do not see 0.4.x phones.

## Documentation

English · [Français](#documentation-en-français)

- **[Integration guide](doc/integration.md)** — requirements, Android & iOS
  setup, permissions, `Info.plist`, Gradle, `serviceId`, migration.
- **[API reference](doc/api.md)** — every class, method and stream, plus the full
  transfer-event table.
- **[Platform notes](doc/platform_notes.md)** — platform-specific behaviour:
  iPhone ↔ Android, background, received-file locations.
- **[Lifecycle & best practices](doc/lifecycle.md)** — idempotent build, early
  build on iOS, volatile endpointIds, `release()`.
- **[Troubleshooting](doc/troubleshooting.md)** — integration errors,
  permissions, no discovery, refused sends.
- **[Snippets](doc/snippets.md)** — copy-paste discovery / send / receive.
- **[Release notes 0.6.0 + migration](doc/RELEASE_NOTES-0.6.0.md)** · [CHANGELOG](CHANGELOG.md).

A fully runnable demo lives in **[`example/`](example/)** — integration check,
live neighbours with capabilities, multi-select send with progress, "too large
for Bluetooth" handling, incoming-invitation dialog, and a minimal trust policy.

## Support

contact@hopcast.io — © Hopcast. Proprietary, see [LICENSE](LICENSE).

---

## En français

**Partage de fichiers d'appareil à appareil (D2D) pour Flutter — Android et iOS.**

Partage pair à pair façon AirDrop entre téléphones proches. Découverte et
transferts **hors ligne** (aucun serveur dans le chemin des données) ; seuls
l'enrôlement initial (`provision`, une fois, en ligne) et les rapports d'échange
différés touchent le réseau. **Aucun transport à choisir** : le SDK fonctionne
dans un mode automatique unique — Bluetooth LE pour la découverte, le réveil,
les messages et les petits fichiers, bascule silencieuse en Wi-Fi pair à pair
pour les gros fichiers. Le cœur propriétaire est livré en binaires durcis (AAR
Android depuis Maven, XCFramework `HopcastKit` iOS).

### Fonctionnalités

- **Mode automatique unique** : Bluetooth LE + Wi-Fi pair à pair entre
  téléphones de même plateforme (iPhone : Network.framework / AWDL ; Android :
  Wi-Fi Direct). **iPhone ↔ Android en Bluetooth** (fichiers jusqu'au plafond
  Bluetooth, 256 Kio par défaut). Fonctionne en arrière-plan et, sur iOS, après
  que le système a terminé l'app (relance Bluetooth).
- **Le SDK impose ses exigences** : `build()` vérifie l'`Info.plist` / le
  manifeste ; s'il manque quelque chose, le moteur ne démarre pas et
  `integrationError()` (ou `buildOrThrow()`) nomme chaque élément manquant.
  Aucun repli silencieux.
- **Le SDK propose, l'app décide** : capacités de chaque voisin (`peers` :
  plateforme, liens, `maxFileBytes`, `canUpgradeToWifi`, `alias`), refus typés
  (`trySendFiles` → `tooLargeForBluetooth`…), raisons d'échec typées, avis
  « en attente du Wi-Fi » des deux côtés, `cancelTransfer`, petits messages
  (`sendBytes` / `appBytes`).
- Rapports d'échange différés, envois multi-fichiers / multi-destinataires,
  mode en ligne optionnel, acceptation manuelle des transferts.

### Matrice de compatibilité

| | Android | iOS |
|---|---|---|
| Moteur appareil à appareil | API 26+ ; gros fichiers en Wi-Fi Direct à partir de l'API 29 | iOS 15+ |
| Exigé par `build()` | permissions du manifeste du SDK (fusionnées), un service de premier plan `connectedDevice` | `NSBluetoothAlwaysUsageDescription`, `NSLocalNetworkUsageDescription`, `UIBackgroundModes` `bluetooth-central` + `bluetooth-peripheral`, `NSBonjourServices` `_<serviceId>._tcp` |

| Paire | Découverte, messages, fichiers ≤ plafond | Fichiers plus gros |
|---|---|---|
| iPhone ↔ iPhone | Bluetooth LE | Wi-Fi (l'envoi attend le Wi-Fi, le pair est réveillé en Bluetooth) |
| Android ↔ Android (API 29+) | Bluetooth LE | Wi-Fi Direct (repli Wi-Fi Aware), sans dialogue |
| iPhone ↔ Android | Bluetooth LE | **refusé** : `tooLargeForBluetooth`, l'app décide (compresser, renoncer) |

### Installation

Dépendance git épinglée sur une étiquette de version (`ref: 0.6.0`, voir plus
haut), puis `flutter pub get`. L'enregistrement est automatique sur les deux
plateformes. La configuration plateforme est **obligatoire** (vérifiée par le
SDK) : voir le **[guide d'intégration](doc/integration.fr.md)**. La clé SDK
(`pk_live_…`) s'obtient sur **https://console.hopcast.io**.

### Démarrage rapide

```dart
final hopcast = HopcastFlutter.instance;

// 1. Construire le SDK. Aucun transport à choisir. Une entrée Info.plist /
//    manifeste manquante est un problème de build : buildOrThrow la nomme.
try {
  await hopcast.buildOrThrow(
    deviceId: 'Mon-Téléphone',
    serviceId: 'monapp', // iOS : `_monapp._tcp` dans NSBonjourServices
  );
} on HopcastIntegrationException catch (e) {
  debugPrint('Intégration Hopcast incomplète : ${e.missing}');
  return;
}

// 2. Permissions d'exécution Android pas encore accordées (vide sur iOS).
if ((await hopcast.missingPermissions()).isNotEmpty) {
  await hopcast.requestPermissions();
}

// 3. Enrôlement unique (réseau nécessaire la première fois).
if (!await hopcast.isProvisioned()) {
  await hopcast.provision(sdkKey: 'pk_live_VOTRE_CLE', userId: user.id);
}

// 4. Découverte, avec les capacités de chaque voisin.
await hopcast.startSharing();
hopcast.peers.listen((voisins) { /* UI : voisin.label */ });

// 5. Envoi avec résultat typé.
final r = await hopcast.trySendFiles(
    endpointIds: [voisin.endpointId], filePaths: [chemin]);
if (r.refusalReason == HopcastSendRefusalReason.tooLargeForBluetooth) {
  // iPhone ↔ Android : recompresser sous voisin.info?.maxFileBytes, ou renoncer.
}
```

### Nouveautés 0.6.0

Publiée le 2026-11-04. SDK natifs 0.6.0 (iOS HopcastKit, Android
`sdk-hopcast-android`).

- **Mode automatique unique** : `build(offlineTransport:)` est déprécié, conservé
  uniquement comme trappe de migration pendant un déploiement mixte avec des
  téléphones en plugin 0.4.x.
- **Exigences d'intégration imposées** : `integrationError()`, `buildOrThrow()`,
  `HopcastIntegrationException` / `HopcastIntegrationRequirement` ; permissions
  d'exécution Android via `missingPermissions()`.
- `HopcastPeerInfo.canUpgradeToWifi` et `.alias` (`HopcastPeer.label`),
  `outgoingPendingPayloads`, `HopcastTransferErrorReason.tooLargeForBluetooth`.
- iOS : le plugin reconstruit le SDK en natif au lancement à partir de la
  dernière configuration, une relance Bluetooth en arrière-plan est donc gérée
  avant même que Dart ne tourne.
- Correctif Android Bluetooth LE : un fichier ne reste plus bloqué à 100 %
  avant d'échouer au bout de 10 s.

L'API Dart 0.4.x compile toujours. **Lire les
[notes de version et la migration](doc/RELEASE_NOTES-0.6.0.fr.md)** : nouvelles
entrées obligatoires `Info.plist` / manifeste, les téléphones 0.6.0 ne voient
pas les téléphones 0.4.x.

### Documentation en français

- **[Guide d'intégration](doc/integration.fr.md)** — exigences, configuration
  Android et iOS, permissions, `Info.plist`, Gradle, `serviceId`, migration.
- **[Référence de l'API](doc/api.fr.md)** — classes, méthodes, flux et
  événements de transfert.
- **[Notes plateformes](doc/platform_notes.fr.md)** — iPhone ↔ Android,
  arrière-plan, emplacement des fichiers reçus.
- **[Dépannage](doc/troubleshooting.fr.md)** — erreurs d'intégration,
  permissions, aucune découverte, envois refusés.
- **[Notes de version 0.6.0 + migration](doc/RELEASE_NOTES-0.6.0.fr.md)**.
- Cycle de vie et extraits de code : [lifecycle.md](doc/lifecycle.md),
  [snippets.md](doc/snippets.md) (en anglais).
