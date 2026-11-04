# hopcast_flutter 0.6.0 — notes de version et migration

*2026-11-04 · version précédente : 0.4.1. English version:
[`RELEASE_NOTES-0.6.0.md`](RELEASE_NOTES-0.6.0.md).*

Cœurs natifs : iOS **HopcastKit 0.6.0** (était 0.4.1), Android
**`fr.hopcast:sdk-hopcast-android:0.6.0`** (était 0.5.2).

## Points forts

- **Un seul mode automatique, rien à choisir.** Bluetooth LE pour la
  découverte, le réveil, les messages et les petits fichiers ; le SDK bascule
  silencieusement en Wi-Fi pair à pair pour les gros fichiers entre téléphones
  de même plateforme (iPhone : Network.framework / AWDL ; Android : Wi-Fi
  Direct, Wi-Fi Aware en repli). Les téléphones se trouvent et se relient en
  arrière-plan et, sur iOS, après que le système a terminé l'app (relance
  Bluetooth).
- **iPhone ↔ Android** en Bluetooth LE : découverte, messages (`sendBytes`) et
  fichiers jusqu'au plafond Bluetooth (256 Kio par défaut). Pas de Wi-Fi entre
  iPhone et Android : un fichier plus gros est refusé avec une raison précise.
- **Le SDK impose ses exigences.** `build()` vérifie l'`Info.plist` iOS (usage
  Bluetooth, modes d'arrière-plan Bluetooth, usage du réseau local, service
  Bonjour) et, sur Android, le niveau d'API, les permissions du manifeste
  fusionné et un service de premier plan `connectedDevice`. S'il manque quoi que
  ce soit, le moteur ne démarre pas et `integrationError()` nomme chaque élément
  (`buildOrThrow()` lève une `HopcastIntegrationException`). Aucun repli
  silencieux.
- **Le SDK propose, l'app décide.** `peers` / `peerInfo()` donnent, pour chaque
  voisin, la plateforme, les liens, le plus gros fichier envoyable maintenant
  (`maxFileBytes`), si un plus gros peut attendre le Wi-Fi (`canUpgradeToWifi`),
  l'état de premier plan et le nom humain (`alias`). `trySendFiles` rend des
  refus typés ; les échecs portent des raisons typées. Compresser sous le
  plafond, attendre le Wi-Fi, envoyer à moins de destinataires, annuler :
  décisions de l'app.
- **« Trop gros pour le Bluetooth » est toujours explicite** : en amont
  (`refused(tooLargeForBluetooth)`), via le `sendFiles` déprécié (id +
  `transferFailed(tooLargeForBluetooth)`), et après le départ
  (`HopcastTransferErrorReason.tooLargeForBluetooth` quand le Wi-Fi du
  destinataire est coupé ou que le Wi-Fi est perdu).
- **Les gros contenus attendent le Wi-Fi** entre téléphones de même
  plateforme : le destinataire est réveillé (`pendingPayloads`), l'expéditeur
  est prévenu (`outgoingPendingPayloads`).
- **Construction native anticipée sur iOS** : le plugin reconstruit le SDK au
  lancement à partir de la dernière configuration ; une relance Bluetooth en
  arrière-plan est donc traitée avant que Dart ne tourne, et les avis de réveil
  et invitations reçus entre-temps sont rejoués vers Dart.

## Corrigé

- **Android, Bluetooth LE** (`sdk-hopcast-android` 0.6.0 natif) : un fichier ne
  reste plus bloqué à 100 % avant d'échouer au bout de 10 s. L'émetteur garde au
  plus 16 Kio d'avance sur le dernier PONG. Aucun changement du format sur le fil.

## Une seule API Dart pour les deux plateformes

| Concept | Dart (`HopcastFlutter.instance`) | iOS (HopcastKit) | Android (`HopcastSDK`) |
|---|---|---|---|
| Construire en vérifiant les exigences | `build()`, `buildOrThrow()` | `build()`, `buildOrThrow()` | idem |
| Exigences manquantes | `integrationError()` → `HopcastIntegrationException` | `integrationError` → `HopcastIntegrationError` | `integrationError` → `HopcastIntegrationException` |
| Permissions d'exécution à demander | `missingPermissions()`, `requestPermissions()` | — (invites système) | `getMissingPermissions()` |
| Liens utilisés (diagnostic) | `offlineTransport()` (`bluetoothAndWifi` = automatique) | `offlineTransport` | idem |
| Plafond Bluetooth | `build(bluetoothMaxFileBytes:)` | `setBluetoothMaxFileBytes` | idem |
| Récupération Wi-Fi en arrière-plan | `build(backgroundWifiUpgrade:)` (iOS seulement) | `setBackgroundWifiUpgrade` | — |
| Partage en arrière-plan | `build(keepSharingInBackground:)` (Android seulement) | modes d'arrière-plan Info.plist | service de premier plan `connectedDevice` |
| Voisins + capacités | flux `peers`, `peerInfo()` → `HopcastPeerInfo` (`canUpgradeToWifi`, `alias`) | `PeerLinksListener`, `peerInfo(endpointId:)` | idem |
| Connectés maintenant | `connectedPeers()` | `connectedPeers` | idem |
| Envoi typé | `trySendFiles()` → `HopcastSendFilesResult` | `trySendFiles` → `SendFilesResult` | idem |
| Refus | `HopcastSendRefusalReason` `notReady`, `sourceUnreadable`, `noConnectedRecipient`, `tooLargeForBluetooth` | `SendRefusalReason` | idem (`UPPER_SNAKE`) |
| Annuler | `cancelTransfer()` | `cancelTransfer(transferId:)` | idem |
| Petits messages | `sendBytes()`, `appBytes` | `sendBytes`, `setOnAppBytesReceivedListener` | idem |
| Destinataire : contenu en attente du Wi-Fi | `pendingPayloads` → `HopcastPendingPayload` | `PendingPayloadListener.onPendingPayload` | idem |
| Expéditeur : envoi en attente du Wi-Fi | `outgoingPendingPayloads` → `HopcastOutgoingPendingPayload` | `onOutgoingPendingPayload` | idem |
| États | événements `stateChanged`, `HopcastTransferState` | `onTransferStateChanged`, `TransferState` | idem |
| Raisons d'échec | `HopcastTransferErrorReason` (`errorReason`, dont `tooLargeForBluetooth`) | `TransferErrorReason` | idem (+ `STALLED`) |

Les valeurs transmises sur les canaux de plateforme utilisent les noms de cas
Swift sur les deux plateformes (`tooLargeForBluetooth`, `connectionTimeout`…).

## Exigences d'intégration (vérifiées par `build()`)

| iOS (`Info.plist`) | Android |
|---|---|
| `NSBluetoothAlwaysUsageDescription` (non vide) | niveau d'API de l'appareil ≥ 26 |
| `UIBackgroundModes` = `bluetooth-central` + `bluetooth-peripheral` | les permissions du manifeste fusionné du SDK (ne pas les retirer) |
| `NSLocalNetworkUsageDescription` (non vide) | un `<service>` avec `android:foregroundServiceType="connectedDevice"` (par ex. `fr.hopcast.sdk.service.HopcastService`) |
| `NSBonjourServices` = `_<serviceId>._tcp` | permissions d'exécution : pas une erreur d'intégration, voir `missingPermissions()` |

Détails et extraits prêts à copier : [integration.fr.md](integration.fr.md).

## Limites

- Fichiers en Bluetooth : **256 Kio par envoi** (somme des fichiers) par
  défaut, 0…2 Mio avec `bluetoothMaxFileBytes` ; plafond effectif = le plus
  petit des deux côtés (`HopcastPeerInfo.maxFileBytes`). 7 à 20 s pour
  256 Kio. Le bourrage de bout en bout ajouté par l'app compte.
- iPhone ↔ Android : **pas de Wi-Fi**, les fichiers plus gros sont refusés avec
  `tooLargeForBluetooth`.
- `sendBytes` : ≤ 24 000 octets. 8 liens Bluetooth simultanés. Un envoi en
  attente du Wi-Fi vit 10 min (`connectionTimeout` à l'expiration).
- iOS : pas de Wi-Fi pair à pair soutenu en arrière-plan (seulement une fenêtre
  d'environ 25 s sur un réveil Bluetooth). Une app fermée de force n'est pas
  relancée par le Bluetooth tant que l'utilisateur ne l'ouvre pas.
- Android : API 26 à 28 en Bluetooth seul (`canUpgradeToWifi == false`) ; le
  fonctionnement en arrière-plan exige le service de premier plan
  `connectedDevice` démarré depuis une activité visible et
  `keepSharingInBackground: true`. Balayer la tâche arrête `HopcastService`.
- Le lien Bluetooth n'est pas chiffré (protocole v1) ; les trames Wi-Fi Direct
  / Aware ne passent pas par TLS. Chiffrez de bout en bout les contenus privés.
- Les annonces Android utilisent l'identifiant d'entreprise de test du
  Bluetooth SIG `0xFFFF` (provisoire, SDK natif).

## Migrer depuis 0.4.x

1. Passer la `ref` git à `0.6.0`. L'API Dart 0.4.x compile toujours ; dépréciés
   (avertissements) : `sendFiles` → `trySendFiles`,
   `HopcastTransferEvent.reason` / `HopcastTransferOutcome.reason` →
   `errorReason`.
2. **Ajouter les exigences ci-dessus.** iOS : les entrées `Info.plist` (0.4.x
   ne demandait que celles du réseau local). Android : déclarer le service de
   premier plan `connectedDevice` et monter le `minSdk` de l'app à 26. Sans
   elles rien ne démarre : vérifiez avec `buildOrThrow()`.
3. **Les téléphones 0.6.0 ne voient pas les téléphones 0.4.x** (0.4.x :
   MultipeerConnectivity sur iOS, Nearby Connections sur Android). Pendant un
   déploiement mixte uniquement, utilisez la trappe dépréciée
   `build(offlineTransport: …)` : `HopcastOfflineTransport.iosNetworkAndMultipeer`
   (ou `iosMultipeer`, plus `_<serviceId>._udp` dans `NSBonjourServices`) sur
   les iPhone, `HopcastOfflineTransport.androidNearby` sur les téléphones
   Android. Ces valeurs renoncent au Bluetooth (pas d'arrière-plan, pas
   d'iPhone ↔ Android). Retirez l'option dès que tous les téléphones sont en
   0.6.0.
4. **Résolution de la dépendance Android** : l'AAR vient de
   `https://raw.githubusercontent.com/Hopcast/hopcast-sdk-android/main/maven`
   (injecté par le plugin). Le manifeste fusionné gagne
   `FOREGROUND_SERVICE_CONNECTED_DEVICE`, `CHANGE_NETWORK_STATE` et des entrées
   `uses-feature` optionnelles ; les apps ciblant l'API 34+ déclarent l'usage
   du service de premier plan `connectedDevice` dans la Play Console.
5. **Invitations refusées** : l'expéditeur reçoit désormais, pour ce
   destinataire, `stateChanged(failed)` + `transferFailed` avec
   `errorReason == invitationRejected` (0.4.x : annulé). Un destinataire qui part
   en cours d'envoi reçoit toujours `failed` + `peerDisconnected`. Mettez à jour
   le code d'UI qui traitait « annulé » comme « refusé » ; `wasRejected` suit
   déjà.
6. Préférez `trySendFiles` et gérez `tooLargeForBluetooth` ; lisez
   `peer.info?.maxFileBytes` / `canUpgradeToWifi` avant d'envoyer un média.
   Affichez `peer.label`.
7. Suivez le résultat par destinataire d'un envoi `trySendFiles` avec
   `stateChanged` (`finished` / `cancelled` / `failed`). Le couple
   `bulkStarted` / `bulkFinished` ne reste que pour `sendFiles`.
8. Les énumérations du plugin peuvent gagner des valeurs dans les versions
   mineures : une valeur inconnue devient `unknown` (ou `null` pour
   `HopcastOfflineTransport.parse` et les liens) ; gardez une branche de repli
   dans vos `switch`.
