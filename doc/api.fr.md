# Référence de l'API

*Version française de [api.md](api.md). En cas de divergence, la version anglaise fait foi.*

Tout passe par le singleton `HopcastFlutter.instance`.

Il n'y a **aucun transport à choisir** : les SDK natifs fonctionnent dans un seul mode
automatique (Bluetooth LE + Wi-Fi pair-à-pair), et `build()` vérifie les exigences
d'intégration ([ci-dessous](#exigences-dintégration-060)).

```dart
import 'package:hopcast_flutter/hopcast_flutter.dart';
final hopcast = HopcastFlutter.instance;
```

Constantes de premier niveau :

| Constante | Valeur | Notes |
|---|---|---|
| `kHopcastDefaultServiceId` | `'hopcast'` | Espace de noms de découverte par défaut — à surcharger par app. |
| `kHopcastFlutterVersion` | `'0.7.2'` | Version du package. |
| `kHopcastDefaultBluetoothMaxFileBytes` | `262144` | Plafond Bluetooth natif par défaut (256 Kio par envoi). |
| `kHopcastMaxBluetoothMaxFileBytes` | `2097152` | Borne supérieure de `build(bluetoothMaxFileBytes:)`. |
| `kHopcastMaxAppBytes` | `24000` | Plus grande charge utile de `sendBytes`. |

---

## `HopcastFlutter`

### Méthodes

| Méthode | Description |
|---|---|
| `Future<void> build({required String deviceId, String serviceId = 'hopcast', HopcastMode mode = HopcastMode.offlineOnly, HopcastOnlineConfig? onlineConfig, bool autoDisconnectAfterTransfer = true, int? bluetoothMaxFileBytes, bool? backgroundWifiUpgrade, bool keepSharingInBackground = false, @Deprecated HopcastOfflineTransport? offlineTransport})` | Construit le SDK natif et **vérifie les exigences d'intégration** : s'il en manque une, le moteur ne démarre pas et `integrationError()` la nomme (`build` lui-même ne lève pas d'exception dans ce cas ; voir `buildOrThrow`). **Idempotent** (une instance native par processus jusqu'à `release`). `deviceId` = nom annoncé aux pairs (unique par appareil ; en mode online/hybride le SDK annonce `deviceUuid` et transporte `deviceId` comme `HopcastPeerInfo.alias`) ; `serviceId` = espace de noms de découverte (iOS : `_<serviceId>._tcp` dans `NSBonjourServices`) ; `mode`/`onlineConfig` = voir [Mode en ligne](#mode-en-ligne). `autoDisconnectAfterTransfer` : **Android uniquement**, effectif avec le transport de migration déprécié `androidNearby`. Autres options : voir [ci-dessous](#ajouts-060). |
| `Future<void> buildOrThrow({…same parameters…})` | **0.6.0.** Identique à `build`, puis lève une `HopcastIntegrationException` nommant chaque exigence manquante. |
| `Future<HopcastIntegrationException?> integrationError()` | **0.6.0.** Exigences d'intégration manquantes détectées par le dernier `build`, ou `null`. |
| `Future<void> provision({required String sdkKey, required String userId})` | **Enrôlement en ligne unique de l'appareil** — à appeler après `build`, typiquement juste après la connexion à votre app. Persiste l'identité de l'appareil dans le stockage sécurisé de la plateforme (Keystore/Keychain) ; elle reste ensuite valide hors ligne indéfiniment et sert aux modes hors ligne comme en ligne. **Idempotent** : réussit immédiatement sans réseau tant qu'une identité existe. Tant qu'il n'a pas réussi une fois, le SDK est **inerte**. Lève `HopcastIdentityException` (une `PlatformException`, code `PROVISION_FAILED` / `NOT_BUILT`), ou `PlatformException` `BAD_ARGS`. |
| `Future<bool> isProvisioned()` | Indique si une identité d'appareil est déjà persistée. `false` ⇒ appeler `provision` (une fois, en ligne). |
| `Future<bool> isDisabled()` | **0.7.2.** `true` une fois la clé SDK de ce build révoquée par le backend (kill switch, voir `sdkDisabled`). Persisté d'un lancement à l'autre ; seul un `provision` avec une **nouvelle** clé SDK réactive le SDK. Android : `false` avant `build`. |
| `Future<void> clearIdentity()` | Supprime l'identité persistée — le SDK redevient inerte jusqu'au prochain `provision`. La séquence `clearIdentity()` → `provision(…)` ré-enrôle sous un autre `sdkKey`/`userId` sur les deux plateformes. |
| `Future<String> deviceUuid()` | `device_id` attribué par le backend (`"unknown"` tant que non provisionné). |
| `Future<HopcastMode> mode()` | Mode avec lequel le SDK a été construit. |
| `Future<List<String>> getRequiredPermissions()` | Android : permissions d'exécution nécessaires à ce niveau d'API. iOS : les clés `Info.plist` exigées par le SDK. |
| `Future<List<String>> missingPermissions()` | **0.6.0.** Permissions d'exécution Android pas encore accordées par l'utilisateur (vide = toutes accordées) ; ce n'est pas une erreur d'intégration. Toujours vide sur iOS. |
| `Future<bool> requestPermissions()` | Demande les permissions manquantes (Android) ; `true` une fois toutes accordées. `true` au mieux sur iOS (le système demande à la première utilisation). |
| `Future<void> startSharing()` | Démarre l'annonce + la découverte (continues tant qu'actives) — l'interrupteur du mode hors ligne (natif `enableOfflineMode`). Sans effet en `onlineOnly`, tant que non provisionné et tant que `integrationError()` est défini. |
| `Future<void> stopSharing()` | Arrête l'annonce/la découverte et ferme les connexions. |
| `Future<bool> isWifiEnabled()` | Android : `true` si le Wi-Fi est activé (nécessaire pour les gros fichiers entre téléphones Android). `true` au mieux sur iOS. |
| `Future<String?> sendFiles({required List<String> endpointIds, required List<String> filePaths, String? metadata})` | **Déprécié (0.6.0)** — utiliser `trySendFiles`. Envoie des fichiers aux pairs ; renvoie un identifiant de lot, ou `null` si rien n'a pu être envoyé. Trop gros pour le Bluetooth sans Wi-Fi possible → un identifiant, puis `transferFailed(tooLargeForBluetooth)` + `failed` par destinataire. |
| `Future<void> acceptTransfer(String transferId)` | Accepte une invitation entrante (récepteur). |
| `Future<void> rejectTransfer(String transferId)` | Refuse une invitation entrante (récepteur). |
| `Future<void> release()` | Libère le SDK et les ressources natives (efface `integrationError()` ; iOS : oublie la configuration conservée pour le build anticipé). Rappeler `build` pour réutiliser. |

### Streams

| Stream | Émet |
|---|---|
| `Stream<List<HopcastNeighbor>> neighbors` | Un **instantané complet** des appareils proches à chaque changement (liste vide = personne à portée). Soi-même exclu ; dédoublonné par `endpointId` ; un abonné tardif reçoit immédiatement le dernier instantané. |
| `Stream<Map> transfers` | Les maps d'événements de transfert **brutes** (contrat wire exact). Chacune a une clé `type` + des champs propres au type — voir le tableau ci-dessous. |
| `Stream<HopcastTransferEvent> transferEvents` | Surcouche typée pratique au-dessus de `transfers`. |
| `Stream<HopcastOnlineEvent> onlineEvents` | Événements du mode en ligne (`EventChannel("hopcast/online")`). |
| `Stream<HopcastTransferHandoff> transferHandoffs` | Résumés des transferts orchestrés (`EventChannel("hopcast/handoffs")`). |
| `Stream<List<HopcastPeer>> peers` | 0.6.0 — voisins **avec leurs capacités** (`EventChannel("hopcast/peers")`). |
| `Stream<HopcastAppBytes> appBytes` | 0.6.0 — petits messages des pairs (`EventChannel("hopcast/appBytes")`). |
| `Stream<HopcastPendingPayload> pendingPayloads` | 0.6.0 — récepteur : « une grosse charge utile vous attend » (réveil Bluetooth) (`EventChannel("hopcast/pendingPayloads")`). iOS : les avis reçus avant que Dart n'écoute sont rejoués (≤ 32). |
| `Stream<HopcastOutgoingPendingPayload> outgoingPendingPayloads` | **0.6.0** — émetteur : « cet envoi attend le Wi-Fi avec ce destinataire » (`EventChannel("hopcast/outgoingPendingPayloads")`). |
| `Stream<HopcastSdkDisabledReason> sdkDisabled` | **0.7.2** — kill switch : émet **une fois** quand le SDK natif s'éteint durablement parce que le client a révoqué la clé SDK (`403 {"error":"sdk key revoked"}` au refresh du jeton) (`EventChannel("hopcast/sdkDisabled")`). Une notification arrivée avant l'écoute Dart est rejouée au premier abonné ; aux lancements suivants rien n'est émis, lire `isDisabled()`. Ensuite tout appel est un no-op silencieux. |

---

## Exigences d'intégration (0.6.0)

Le SDK impose ses exigences et ne se dégrade jamais silencieusement. `build()` les
vérifie ; s'il en manque une, le moteur appareil-à-appareil ne démarre pas.

| Type | Contenu |
|---|---|
| `HopcastIntegrationException` (`implements Exception`) | `missing` (`List<HopcastIntegrationRequirement>`, jamais vide), `message` (texte natif). Renvoyée par `integrationError()`, levée par `buildOrThrow()`. `toString()` liste chaque élément. |
| `HopcastIntegrationRequirement` | `kind`, `name` (clé / mode / service / permission / classe de service), `type` (type de service de premier plan), `requiredApiLevel`, `actualApiLevel`, `description` (texte natif). `toString()` est lisible, p. ex. `Info.plist: UIBackgroundModes must contain bluetooth-peripheral`. |
| `HopcastIntegrationRequirementKind` | iOS : `infoPlistKey` (`NSBluetoothAlwaysUsageDescription`, `NSLocalNetworkUsageDescription`), `backgroundMode` (`bluetooth-central`, `bluetooth-peripheral`), `bonjourService` (`_<serviceId>._tcp`). Android : `manifestPermission` (`android.permission.…`), `foregroundService` (`fr.hopcast.sdk.service.HopcastService`, `connectedDevice`), `minApiLevel` (26). `unknown`. |

Tant qu'elle est définie : `startSharing` / `enableOnlineMode` ne font rien, `trySendFiles`
renvoie `refused(notReady)`, `sendFiles` renvoie `null`, `connectedPeers()` est
vide ; le provisionnement continue de fonctionner. Les permissions d'exécution Android pas encore accordées
ne sont **pas** une erreur d'intégration (`missingPermissions()`).

---

## Ajouts 0.6.0

Mêmes noms et même sens que les SDK natifs 0.6.0 (iOS `HopcastKit`, Android
`sdk-hopcast-android`). **Le SDK propose, l'app décide** : les capacités et les
résultats précis sont remontés ; compresser, attendre le Wi-Fi, annuler sont des
décisions de l'app.

Liens choisis par le SDK :

| Paire | Découverte, `sendBytes`, fichiers ≤ plafond | Fichiers plus gros |
|---|---|---|
| iPhone ↔ iPhone | Bluetooth LE (Wi-Fi quand un canal est ouvert) | Network.framework (AWDL) : l'envoi attend le Wi-Fi, le pair est réveillé via Bluetooth |
| Android ↔ Android (API 29+) | Bluetooth LE (Wi-Fi quand un canal est ouvert) | Wi-Fi Direct (repli Wi-Fi Aware), sans dialogue utilisateur |
| iPhone ↔ Android | Bluetooth LE | aucun : refusé d'emblée (`tooLargeForBluetooth`) |

### Méthodes

| Méthode | Description |
|---|---|
| `build(offlineTransport: HopcastOfflineTransport?)` | **Déprécié (0.6.0).** Laisser à `null` : le mode automatique. Échappatoire de migration uniquement, pendant un déploiement mixte avec des téléphones en plugin 0.4.x (`androidNearby`, `iosNetworkAndMultipeer`, `iosMultipeer` ; ils renoncent au Bluetooth) — voir [integration.fr.md §7](integration.fr.md). |
| `build(bluetoothMaxFileBytes: int?)` | Plafond Bluetooth, 0…2 097 152 (par défaut 262 144 ; `0` = jamais de fichiers via Bluetooth). Lève `ArgumentError` hors plage. |
| `build(backgroundWifiUpgrade: bool?)` | **iOS uniquement** — récupération Wi-Fi dans une fenêtre d'arrière-plan d'environ 25 s lors d'un réveil Bluetooth (défaut natif `true`). |
| `build(keepSharingInBackground: bool)` | **Android uniquement** — maintient l'annonce/la découverte en arrière-plan (démarre le service de premier plan `connectedDevice`). Défaut `false`. |
| `Future<HopcastOfflineTransport?> offlineTransport()` | Diagnostic : `bluetoothAndWifi` = le mode automatique ; toute autre valeur = un transport de migration déprécié. `null` avant `build`. |
| `Future<HopcastSendFilesResult> trySendFiles({required List<String> endpointIds, required List<String> filePaths, String? metadata, bool? disconnectAfterTransfer})` | Envoi typé : `isStarted` + `transferId`, ou `isRefused` + `refusalReason` (`HopcastSendRefusalReason`). Un refus ne crée rien et n'émet aucun événement. Au-delà du plafond Bluetooth : démarré et **attend le Wi-Fi** quand le pair a `canUpgradeToWifi` (`outgoingPendingPayloads`), refusé `tooLargeForBluetooth` sinon. Retour immédiat. **Depuis la 0.7.2** (SDK natifs 0.7.2, les deux plateformes), le SDK connecte lui-même un destinataire découvert mais pas encore relié : l'envoi est `started`, attend la liaison (≤ 25 s, tous les destinataires de l'appel attendent ensemble), et un destinataire toujours pas relié échoue seul avec `transferFailed(connectionTimeout)` + `failed`. `noConnectedRecipient` uniquement quand aucun destinataire n'est connecté ni connu (ids inconnus / perdus). `tooLargeForBluetooth` est décidé immédiatement pour les destinataires connectés, après la liaison pour les autres (alors `transferFailed(tooLargeForBluetooth)`). `disconnectAfterTransfer` est Android uniquement. |
| `Future<void> cancelTransfer(String transferId)` | Annule un transfert dans n'importe quel état, pour tous les destinataires, depuis l'un ou l'autre côté ; ensuite uniquement `stateChanged(cancelled)` par destinataire. Identifiant inconnu / terminé : sans effet. Accepte aussi un identifiant de lot hérité de `sendFiles`. |
| `Future<HopcastPeerInfo?> peerInfo(String endpointId)` | Capacités actuelles d'un voisin (`null` si inconnu, ou avec un transport de migration). |
| `Future<List<HopcastNeighbor>> connectedPeers()` | Voisins avec un lien établi à cet instant. |
| `Future<void> inviteNeighbors(List<String> endpointIds)` | Demande de connexion. Le mode automatique relie les voisins via Bluetooth de lui-même, et depuis la 0.7.2 `trySendFiles` connecte seul les destinataires découverts non reliés : inutile d'inviter avant d'envoyer des fichiers. Reste utile pour préparer une liaison à l'avance (l'envoi démarre alors aussitôt) ou avant `sendBytes` (qui n'atteint que les voisins connectés), et nécessaire avec un transport de migration. |
| `Future<bool> sendBytes({required List<String> endpointIds, required Uint8List bytes})` | Petit message ≤ 24 000 octets vers les pairs connectés ; `false` si aucun connecté / trop gros. Reçu sur `appBytes`. |

### Types

| Type | Contenu |
|---|---|
| `HopcastOfflineTransport` | Diagnostic / échappatoire de migration dépréciée. `bluetoothAndWifi` = **le mode automatique** (iOS `.networkAndBluetooth` / Android `BLE_WIFI_DIRECT` ; `isAutomatic`). Migration : `androidNearby` (Android `NEARBY`, atteint les téléphones Android 0.5.2 / plugin 0.4.x), `iosNetworkAndMultipeer` (`.both`) et `iosMultipeer` (atteignent les iPhone 0.4.1 / plugin 0.4.x). Labo uniquement : `bluetooth`, `androidBleWifiAware`, `iosNetwork`. `reachesOtherPlatform`, `usesBluetooth`. |
| `HopcastPeer` | `neighbor` (`endpointId`, `displayName`) + `info` (`HopcastPeerInfo?`), `platform`, **`label`** (`info?.alias ?? displayName`, le nom à afficher). |
| `HopcastPeerInfo` | `platform` (`HopcastPeerPlatform` `ios`/`android`/`unknown`), `links` (`Set<HopcastPeerLink>` `wifi`/`bluetooth`), `wifiCapabilities` (`wifi:nw`, `wifi:p2p`, `wifi:aware`), `maxFileBytes` (`int?`, `null` = pas de limite, un canal Wi-Fi est ouvert ; via Bluetooth `min(local cap, peer cap)`), `isForeground`, **`canUpgradeToWifi`** (`true` = un envoi au-delà de `maxFileBytes` attend le Wi-Fi ; `false` = refusé `tooLargeForBluetooth` : iPhone ↔ Android, Wi-Fi désactivé, Android API < 29), **`alias`** (nom lisible quand `displayName` est un identifiant technique, modes online / hybride ; sinon `null`) ; helpers `hasWifi`, `hasBluetooth`, `fits(totalBytes)`, `wouldBeRefused(totalBytes)`. |
| `HopcastSendFilesResult` | `.started(transferId)` / `.refused(reason)` ; `isStarted`, `isRefused`, `transferId`, `refusalReason`. |
| `HopcastSendRefusalReason` | `notReady`, `sourceUnreadable`, `noConnectedRecipient` (depuis la 0.7.2 : aucun destinataire connecté **ni connu** ; un destinataire découvert non relié ne le déclenche plus), `tooLargeForBluetooth`, `unknown`. |
| `HopcastTransferErrorReason` | `peerDisconnected`, `invitationRejected`, `sourceUnreadable`, `storageFailure`, `payloadFailure`, **`tooLargeForBluetooth`** (trop gros pour le Bluetooth et aucun Wi-Fi possible, constaté après le démarrage — Wi-Fi du destinataire désactivé, Wi-Fi perdu — ou `sendFiles` hérité), `cancelled`, `connectionTimeout` (le canal Wi-Fi attendu ne s'est jamais établi en 10 min, ou — depuis la 0.7.2 — un destinataire découvert non relié ne l'a pas été dans les 25 s suivant l'envoi), `stalled` (transport de migration Android Nearby), `backendError`, `controlChannelError`, `unknown`. Sur `HopcastTransferEvent.errorReason` et `HopcastTransferOutcome.errorReason`. |
| `HopcastTransferState` | `idle`, `invited`, `accepted`, `inProgress`, `finished`, `cancelled`, `failed`, `unknown` ; `isTerminal`. |
| `HopcastAppBytes` | `from` (`HopcastNeighbor`), `bytes` (`Uint8List`). |
| `HopcastPendingPayload` | Côté récepteur. `transferId`, `sender`, `totalBytes`, `fileCount`, `mimeType`, `customMetadata` (`Uint8List?`, ≤ 2 048 octets), `preferredWifi` (`nw`/`p2p`/`aware`), `expiresAt` (`DateTime`), `upgrade` (`HopcastPendingUpgrade` `inProgress`/`deferredUntilForeground`/`unavailable`). Délivré une fois par identifiant de transfert ; l'`invitation` suit via Wi-Fi. |
| `HopcastSdkDisabledReason` | **0.7.2.** Raison de l'extinction du SDK : `sdkKeyRevoked`, `unknown`. |
| `HopcastOutgoingPendingPayload` | **0.6.0.** Côté émetteur. `transferId`, `recipient` (`HopcastNeighbor`), `expiresAt` (10 min après l'envoi ; ensuite `connectionTimeout`), `upgrade` (`inProgress` jusqu'à la réponse du destinataire, puis éventuellement `deferredUntilForeground`). Une fois par (transfert, destinataire), à nouveau sur `deferredUntilForeground`. |

### Événements de transfert (ajouts)

| `type` / champ | Notes |
|---|---|
| `stateChanged` | **Nouveau.** Changement d'état par destinataire : `transferId`, `isReceiver`, `state` (`HopcastTransferState`), `peerName`, `endpointId`. Issues terminales d'un envoi `trySendFiles` : `finished`, `cancelled`, `failed` (précédé de `transferFailed` avec la raison typée). |
| `endpointId` | **Nouveau** sur `invitation`, `transferProgress`, `fileProgress`, `fileCompleted`, `fileFailed`, `transferFailed`, `stateChanged`. |
| `reasonCode` / `errorReason` | **Nouvelle** raison multiplateforme (`peerDisconnected`…) sur `fileFailed` / `transferFailed` et dans les issues de `bulkFinished`. L'ancienne chaîne `reason` (orthographe de la plateforme) est **dépréciée** mais toujours renseignée. |

Changement de comportement côté émetteur (natif 0.6.0, tous transports) : un destinataire qui
refuse l'invitation se termine désormais en `failed` + `transferFailed(invitationRejected)`
(auparavant `cancelled`), et un destinataire qui part en cours d'envoi obtient toujours `failed` +
`transferFailed(peerDisconnected)`. Sur iOS, l'issue `bulkFinished` héritée d'un
destinataire annulé vaut désormais `CANCELLED` (auparavant `PAYLOADFAILURE`).

---

## `HopcastNeighbor`

| Champ | Type | Notes |
|---|---|---|
| `endpointId` | `String` | Identifiant de transport opaque et **volatil** — à passer à `trySendFiles`. Change entre les sessions ; **ne jamais le persister**. |
| `displayName` | `String` | Le nom annoncé par le pair (le `deviceId` avec lequel il a fait son build). |

---

## Événements de transfert

Chaque événement porte `type` (voir `HopcastTransferType`), `transferId` (String) et
`isReceiver` (bool). Champs supplémentaires selon le type :

| `type` | Champs supplémentaires |
|---|---|
| `invitation` | `senderName` (String), `fileCount` (int), `totalBytes` (int), `meta` (String?) — **côté récepteur** ; répondre avec `acceptTransfer`/`rejectTransfer` |
| `bulkStarted` | `totalPeers` (int), `totalFiles` (int) — côté émetteur |
| `transferProgress` | `bytesTransferred` (int), `totalBytes` (int), `peerName` (String) |
| `fileProgress` | `fileName` (String), `bytesTransferred` (int), `totalBytes` (int), `peerName` (String) |
| `fileCompleted` | `fileName` (String), `localPath` (String — **chemin absolu du fichier reçu**), `fileIndex` (int), `fileTotal` (int), `peerName` (String) |
| `fileFailed` | `fileName` (String), `reason` (String), `peerName` (String) |
| `transferFailed` | `reason` (String), `peerName` (String) |
| `bulkFinished` | `outcomes` : liste de `{ peerName, status, reason? }` |
| `unknown` | — (non mappé ; à ignorer) |

> `reason` / `status` sont les **noms d'enum** du SDK natif (p. ex. `PEERDISCONNECTED`,
> `INVITATIONREJECTED`, `SUCCESS`, `FAILED`). Traitez-les comme des chaînes opaques et prévoyez
> une branche par défaut.

### `HopcastTransferType` (enum)

`invitation`, `bulkStarted`, `transferProgress`, `fileProgress`, `fileCompleted`,
`fileFailed`, `transferFailed`, `bulkFinished`, `unknown`.

### `HopcastTransferEvent`

Vue typée d'une map d'événement. Les champs reflètent le tableau ci-dessus
(`type`, `isReceiver`, `transferId`, `peerName`, `fileName`, `localPath`,
`reason`, `bytesTransferred`, `totalBytes`, `fileIndex`, `fileTotal`,
`totalPeers`, `totalFiles`, `senderName`, `fileCount`, `meta`, `outcomes`).

Getters pratiques :

| Getter | Signification |
|---|---|
| `isInvitation` / `isFileCompleted` / `isBulkFinished` / `isFailed` | raccourcis de type |
| `progressFraction` | `bytesTransferred / totalBytes` dans `[0,1]`, ou `null` si indéterminé |
| `anyOutcomeSuccess` | au moins un destinataire a réussi (`bulkFinished`) |
| `wasRejected` | le transfert a été refusé / l'émetteur bloqué |

### `HopcastTransferOutcome`

Une entrée de `bulkFinished.outcomes`.

| Champ | Type | Notes |
|---|---|---|
| `peerName` | `String` | nom affiché du destinataire |
| `status` | `String` | `SUCCESS` ou `FAILED` |
| `reason` | `String?` | raison de l'échec quand `FAILED` |
| `isSuccess` | `bool` | `status == 'SUCCESS'` |

---

## Une séquence d'événements typique

**Émetteur** (`sendFiles` vers 1 pair, 2 fichiers) :

```
bulkStarted → transferProgress* → fileProgress* → fileCompleted (×2) → bulkFinished
```

**Récepteur** (après acceptation d'une `invitation`) :

```
invitation → (acceptTransfer) → transferProgress* → fileProgress* → fileCompleted (×2)
```

---

## Mode en ligne

Disponible lorsque le SDK est construit avec `HopcastMode.onlineOnly` ou `HopcastMode.hybrid`
(+ `HopcastOnlineConfig`), une fois provisionné. Sinon, chaque appel est sans effet
côté natif.

| Méthode | Description |
|---|---|
| `Future<void> enableOnlineMode()` | Ouvre la session cloud (présence, instructions, acks) ; démarre aussi les radios. Idempotent. Rejoué automatiquement après un `provision` réussi s'il avait été demandé avant. |
| `Future<void> disableOnlineMode()` | Ferme la session cloud ; le partage hors ligne continue s'il était actif. |
| `Future<void> reportDownloadedFile({required HopcastInfraType infraType, required List<String> contentIds})` | `has/new` — cet appareil détient désormais les contenus (téléchargés par l'app, ou déjà stockés). |
| `Future<void> reportRemovedFile(List<String> contentIds)` | `has/remove` — contenus supprimés localement. |
| `Future<String?> declareNeed({required String contentId, required int ttlSeconds})` | `needs/new` — demande au backend de livrer le contenu en D2D. Renvoie le `needId`, ou `null`. Évitez de l'appeler pendant qu'un de vos propres `sendFiles` est encore en cours (attendez `bulkFinished`). |
| `Future<void> cancelNeed(String needId)` | `needs/cancel`. |
| `Future<void> handleFcmMessage(Map<String, dynamic> data)` | Transmet un message de données FCM brut (les messages inconnus sont ignorés). |
| `Future<void> handleFcmToken(String token)` | Transmet un jeton FCM rafraîchi. |

### `HopcastMode` (enum)

`offlineOnly` (défaut) · `onlineOnly` · `hybrid`.

### `HopcastOnlineConfig`

| Champ | Type | Défaut | Notes |
|---|---|---|---|
| `brokerUrl` | `String?` | `null` ⇒ `wss://mqtt.hopcast.io/mqtt` | À surcharger pour la préproduction uniquement. |
| `isSecondaryFcm` | `bool` | `true` | L'app possède FCM (p. ex. `firebase_messaging`) et transmet via `handleFcm*`. |
| `runAsService` | `bool` | `false` | Intention de service de premier plan Android ; sans effet sur iOS. |

### `HopcastInfraType` (enum)

`d2d` · `wifi` · `cellular` · `stored` (wire `already_stored`).

### `HopcastOnlineEvent`

| `type` (`HopcastOnlineEventType`) | Champ | Callback natif |
|---|---|---|
| `filesToBeDownloaded` | `fileIds` | `onFilesToBeDownloaded` |
| `cloudReady` | `deviceUuid` | `onCloudReady` (peut se répéter après des reconnexions) |
| `cloudDisconnected` | — | `onCloudDisconnected` (le SDK réessaie de lui-même) |
| `cloudError` | `reason` | `onCloudError` |

### `HopcastTransferHandoff`

Émis à la fin de chaque transfert **orchestré** (les transferts `sendFiles`
déclenchés par l'utilisateur ne sont pas remontés ici).

| Champ | Type | Notes |
|---|---|---|
| `instructionId` | `String` | Instruction backend exécutée. |
| `status` | `HopcastHandoffStatus` | `success` / `failure`. |
| `reason` | `String?` | Cause de l'échec (camelCase, p. ex. `peerDisconnected`). |
| `bytesTotal` | `int?` | Σ des octets applicatifs du point de vue de cet appareil ; `null` si non mesurable. |
| `files` | `List<HopcastHandoffFile>?` | `fileId`, `bytes`, `direction` (`download` / `upload`). |

---

## `HopcastIdentityException`

Levée par `provision`. Étend `PlatformException` (`code` = `PROVISION_FAILED`
ou `NOT_BUILT`).

| Champ | Type | Notes |
|---|---|---|
| `error` | `HopcastIdentityError` | `server`, `invalidResponse`, `notProvisioned`, `transport`, `notBuilt`, `sdkDisabled` (0.7.2 : la clé SDK a été révoquée, aucun appel réseau), `unknown`. |
| `statusCode` | `int?` | Statut HTTP quand `error == server`. |
