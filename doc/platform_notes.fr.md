# Notes par plateforme

*Version française de [platform_notes.md](platform_notes.md). En cas de divergence, la version anglaise fait foi.*

L'API Dart est identique sur les deux plateformes, et les deux exécutent le même
mode automatique (Bluetooth LE + Wi-Fi pair à pair), mais les technologies Wi-Fi
et les règles de l'OS diffèrent. Cette page documente le comportement propre à
chaque plateforme que votre app peut observer.

---

## Identité provisionnée (les deux plateformes)

L'identité de l'appareil créée par `provision()` est stockée dans le stockage
sécurisé de la plateforme. Elle survit aux redémarrages de l'app et au mode
avion — une identité par téléphone, pas de réenrôlement aux lancements
suivants. Tant que l'appareil n'est pas provisionné, le SDK est inerte : chaque
appel D2D ne fait rien, silencieusement. Vérifiez `isProvisioned()` quand « rien
ne se passe ». Le reporting des échanges est entièrement automatique — aucun
travail côté Dart n'est nécessaire.

---

## Exigences d'intégration (les deux plateformes) — 0.6.0

Le SDK ne se dégrade jamais silencieusement : une entrée `Info.plist` manquante
(iOS) ou un élément de manifeste / niveau d'API manquant (Android) maintient le
moteur éteint et est signalé par `integrationError()` / `buildOrThrow()` avec
chaque élément manquant ([integration.fr.md](integration.fr.md)).

---

## Liens et multiplateforme (iPhone ↔ Android) — 0.6.0

Il n'y a pas de transport à choisir : le SDK choisit le lien par voisin et par envoi.

| Paire | Découverte, `sendBytes`, fichiers ≤ plafond | Fichiers plus gros |
|---|---|---|
| iPhone ↔ iPhone | Bluetooth LE (Wi-Fi quand un canal est ouvert) | Wi-Fi (Network.framework / AWDL) : l'envoi attend le Wi-Fi, le voisin est réveillé par Bluetooth |
| Android ↔ Android (API 29+) | Bluetooth LE (Wi-Fi quand un canal est ouvert) | Wi-Fi Direct (repli Wi-Fi Aware), négocié par Bluetooth, sans dialogue utilisateur |
| iPhone ↔ Android | Bluetooth LE uniquement | **refusé** avec `tooLargeForBluetooth` (pas de Wi-Fi entre iPhone et Android) |

**Le SDK propose, l'app décide.** Le plafond Bluetooth (256 Kio par envoi par
défaut, somme des fichiers, configurable de 0 à 2 Mio avec `bluetoothMaxFileBytes`,
effectif = min des deux côtés) est indiqué par voisin par `peers` /
`peerInfo().maxFileBytes`, et `canUpgradeToWifi` dit ce qui se passe au-delà :

- `true` (même plateforme, Wi-Fi possible) : `trySendFiles` démarre et l'envoi
  **attend le Wi-Fi** — l'émetteur reçoit `outgoingPendingPayloads`, le récepteur
  `pendingPayloads` ; le fichier part quand le canal Wi-Fi s'ouvre (≤ 10 min,
  puis `connectionTimeout`). Si le Wi-Fi devient impossible entre-temps (Wi-Fi
  du destinataire coupé, Wi-Fi perdu) : `transferFailed(tooLargeForBluetooth)`.
- `false` (iPhone ↔ Android, Wi-Fi coupé, Android API < 29) : `trySendFiles` est
  refusé avec `HopcastSendRefusalReason.tooLargeForBluetooth` — rien n'est
  créé et aucun événement ne suit. Compressez le média sous le plafond, envoyez
  uniquement aux autres destinataires, ou renoncez : c'est à l'app de décider.

Si vous chiffrez et complétez (padding) de bout en bout, dimensionnez le texte
clair pour que le **chiffré complété** reste sous le plafond. 256 Kio prennent
7 à 20 s en Bluetooth.

Le lien Bluetooth n'est pas chiffré (protocole v1) ; Network.framework utilise
TLS-PSK ; les trames Wi-Fi Direct / Aware ne sont pas protégées par TLS.
Chiffrez de bout en bout dans l'app les contenus privés.

**Nom affiché.** En mode en ligne / hybride, un téléphone annonce son identifiant
d'appareil backend : affichez `HopcastPeer.label` (`alias ?? displayName`). Quand
l'app d'un voisin est relancée, son entrée périmée disparaît en ~3 s.

Il n'existe pas de chemin point d'accès Android → Wi-Fi iPhone : il ne fait pas
partie de l'API publique native.

### Relance en arrière-plan sur iOS (Bluetooth)

iOS relance en arrière-plan une app terminée pour un événement Bluetooth
(restauration d'état CoreBluetooth ; pas après une fermeture forcée par
l'utilisateur), et HopcastKit doit alors être construit pendant le lancement.
**Le plugin le fait nativement** (0.6.0) : à chaque lancement, il reconstruit
le SDK à partir de la configuration du dernier `build()` Dart réussi avant que
Dart ne s'exécute, relance le partage s'il était actif et que l'appareil est
provisionné, et conserve les notifications `pendingPayloads` et les invitations
de transfert reçues avant que Dart n'écoute, pour les rejouer au premier
écouteur. Détails et désactivation : [lifecycle.md](lifecycle.md#ios-early-build-on-launch).

---

## iOS

### Comportement en arrière-plan

| État de l'app | Bluetooth (découverte, liens, `sendBytes`, fichiers ≤ plafond) | Wi-Fi pair à pair | Gros fichier entrant |
|---|---|---|---|
| Premier plan | oui | oui | reçu par Wi-Fi |
| Arrière-plan / écran verrouillé | oui (découverte plus lente) | pas de Wi-Fi durable ; une fenêtre de ~25 s sur un réveil Bluetooth (`backgroundWifiUpgrade`, actif par défaut) | `pendingPayloads` une fois (postez une notification) ; récupéré dans la fenêtre ou au retour au premier plan |
| Terminée par le système | oui : relancée en arrière-plan par Bluetooth (construction anticipée) | comme en arrière-plan | comme en arrière-plan |
| Fermée de force par l'utilisateur | non, jusqu'à ce que l'utilisateur ouvre l'app | non | non |

Les minuteurs ne tournent pas pendant la suspension : renvoyez vos propres
messages non acquittés sur les changements de `peers` / au retour au premier
plan, jamais uniquement sur un minuteur.

### Premier envoi à un nouveau voisin

`trySendFiles` rend la main aussitôt sur les deux plateformes. En mode
automatique, les voisins sont reliés par Bluetooth d'eux-mêmes ; un
destinataire découvert mais pas encore relié (ou, avec un transport de
migration déprécié comme `iosMultipeer` / `iosNetworkAndMultipeer`, tout
destinataire pas encore connecté) est connecté **par le SDK natif lui-même**
depuis la 0.7.2 (SDK natifs 0.7.2, iOS comme Android) : l'envoi est `started`
et attend la liaison, 25 s au plus pour tous les destinataires de l'appel
ensemble ; un destinataire toujours pas relié échoue alors seul avec
`transferFailed(connectionTimeout)` + `failed`, les autres sont servis.
`noConnectedRecipient` n'est renvoyé que si aucun destinataire n'est connecté
ni connu (`endpointId` inconnus / perdus). Inutile d'appeler `inviteNeighbors`
avant d'envoyer ; il reste utile pour préparer une liaison à l'avance. Jusqu'à
la 0.6.0, le pont iOS invitait et attendait (~25 s) lui-même avant d'appeler le
SDK ; ce contournement a disparu. Le `sendFiles` déprécié renvoie toujours
immédiatement son identifiant de lot et se connecte en arrière-plan.

### Événements de lot

Le couple `bulkStarted … bulkFinished` est délivré sur les deux plateformes :
`bulkStarted` juste après le `sendFiles` (déprécié), `bulkFinished` une fois que chaque destinataire
atteint un état terminal (au plus tard ~90 s après un envoi bloqué), avec
les `outcomes` par voisin.

### `startSharing()` répété

Rappeler `startSharing()` à tout moment est sans risque et rafraîchit la
découverte — par exemple quand l'utilisateur rouvre votre écran de partage.

### `requestPermissions` / `missingPermissions` / `isWifiEnabled`

iOS n'expose aucune API pour demander explicitement les autorisations Bluetooth /
« Réseau local » ni pour lire l'état du Wi-Fi : `requestPermissions()` et
`isWifiEnabled()` renvoient `true` au mieux, `missingPermissions()` est vide.
Les demandes sont affichées par le système à la première utilisation (premier
`startSharing()`).

### Emplacement des fichiers reçus

Les fichiers reçus arrivent dans
`<Application Support>/hopcast_inbox/…` ; c'est ce chemin absolu que
rapporte `fileCompleted.localPath`. Déplacez-les / copiez-les rapidement si vous
les voulez ailleurs.

---

## Android

### AAR binaire — ne pas retraiter

L'AAR est livré déjà correctement configuré. Ne le **retraitez pas** (strip,
shrink ou reconditionnement) : cela peut casser le SDK et dégrader fortement le
débit D2D. Intégrez-le tel quel. La passe R8 de votre propre app ne pose pas de
problème : les règles consommateur de l'AAR la couvrent, aucune règle Hopcast
n'est nécessaire dans votre app.

### Service de premier plan et arrière-plan

`build()` exige un service de premier plan `connectedDevice` déclaré dans votre
manifeste (le `HopcastService` du SDK ou le vôtre). Découverte + annonce tournent
tant que l'app est au premier plan et s'arrêtent en arrière-plan, sauf si vous
construisez avec `keepSharingInBackground: true` **et** démarrez ce service depuis
une activité visible une fois les autorisations Bluetooth accordées. Balayer la
tâche arrête `HopcastService`. API 26–28 : Bluetooth uniquement
(`canUpgradeToWifi` vaut `false`).

### Wi-Fi Direct et état du Wi-Fi

Les gros fichiers entre téléphones Android passent par Wi-Fi Direct (Wi-Fi Aware
en repli), négocié par Bluetooth, sans dialogue système (API 29+). Le récepteur
doit avoir le Wi-Fi activé : sinon l'émetteur reçoit
`transferFailed(tooLargeForBluetooth)`. `isWifiEnabled()` permet à l'app d'inciter
l'utilisateur. Avec le point d'accès Wi-Fi (partage de connexion) actif, Wi-Fi
Direct peut être indisponible.

### `autoDisconnectAfterTransfer`

N'a d'effet qu'avec le transport de migration déprécié `androidNearby` (un seul
lien Nearby à la fois, libéré après chaque envoi par défaut). Le mode automatique
conserve ses liens Bluetooth (jusqu'à 8) et active le Wi-Fi pour chaque gros envoi.

### Le partage suit le cycle de vie de l'app

Découverte + annonce tournent en continu tant que l'app est au premier plan et
s'arrêtent en arrière-plan (libérant Bluetooth/Wi-Fi), sauf si
`keepSharingInBackground` est défini (voir ci-dessus). Rappeler `startSharing()`
à tout moment est sans risque.

### Emplacement des fichiers reçus

Les fichiers reçus arrivent dans `filesDir/hopcast_inbox/…` ; c'est ce chemin
absolu que rapporte `fileCompleted.localPath`.

---

## Transport et performances (les deux plateformes)

- La découverte, le réveil, les messages et les fichiers jusqu'au plafond
  Bluetooth passent par Bluetooth LE (256 Kio en 7 à 20 s) ; les fichiers plus
  gros passent par Wi-Fi pair à pair entre téléphones de la même plateforme,
  activé par le SDK.
- Les gros fichiers exigent le Wi-Fi activé sur les deux appareils (Android) ;
  sinon ils sont refusés ou échouent avec `tooLargeForBluetooth`.
- Jusqu'à 8 liens Bluetooth simultanés ; un envoi en attente de Wi-Fi est conservé 10 min.

## Mode en ligne (les deux plateformes)

- API exposée = le dénominateur commun des deux SDK natifs (nommage iOS).
  Les extras propres à Android du SDK natif ne sont **pas** exposés : les champs
  supplémentaires de `TransferHandoff` (`sessionId`, `peerDeviceId`, `startedAt`,
  `completedAt`), l'ancien écouteur de handoff unique (chaque transfert, y compris
  ceux déclenchés par l'utilisateur), `provision(context, …)` avant le build,
  l'auto-sync / `ContentProvider`, `NeighborArrivalListener`, l'écouteur d'état
  Wi-Fi, le trust store et `sessionId`, `activeTransfers`, `isTransferInProgress`,
  `disconnect` et `runProtocolSelfCheck()` : le SDK iOS n'a pas d'équivalent, donc
  le plugin ne les expose pas. Depuis la 0.6.0, les deux SDK partagent
  `connectedPeers` et le canal d'octets applicatifs (`sendBytes` / `appBytes`),
  qui sont exposés ; le `getMissingPermissions()` d'Android est exposé sous le
  nom `missingPermissions()` (vide sur iOS).
- N'appelez pas `declareNeed` tant qu'un de vos propres envois est en cours
  (attendez son `bulkFinished`) : la livraison orchestrée entrerait en concurrence
  pour l'unique lien D2D. Sur Android, le SDK 0.5.2 met en file les envois
  orchestrés par voisin et ne démonte jamais un lien encore utilisé, mais les
  séquencer dans l'app garde un comportement prévisible sur les deux plateformes.
- `transferHandoffs` ne transporte que les transferts orchestrés (`instructionId`
  est toujours renseigné), sur les deux plateformes.
- En mode en ligne / hybride, le SDK annonce aux voisins son `deviceUuid` backend
  au lieu de `deviceId` (qui voyage comme `HopcastPeerInfo.alias` ; affichez
  `HopcastPeer.label`). Sur iOS, le nom annoncé est figé au moment du `build()`
  (avant le provisionnement, c'est un UUID par installation) : si vous construisez
  avant le premier `provision`, faites `release()` + `build()` une fois ensuite
  pour que les voisins voient le `device_id`. Android le résout à la demande.
- **Android :** tant que le mode en ligne est activé, le bridge garde les radios
  allumées quand l'app passe en arrière-plan (au lieu d'arrêter le partage) ; en
  `onlineOnly`, le cycle de vie de l'app ne pilote pas du tout le partage.
- `HopcastOnlineConfig.isSecondaryFcm` vaut `true` par défaut en Dart sur les deux
  plateformes (le défaut Android natif est `false`), ce qui correspond à la
  configuration habituelle de `firebase_messaging`.
