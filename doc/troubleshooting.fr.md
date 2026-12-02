# Dépannage

*Version française de [troubleshooting.md](troubleshooting.md). En cas de divergence, la version anglaise fait foi.*

## Rien ne fonctionne : `integrationError()` / `HopcastIntegrationException`

Depuis la 0.6.0, le SDK refuse de démarrer son moteur quand il manque à l'app
une exigence d'intégration, et nomme chacune d'elles (`e.missing`) :

| Élément manquant | Correction |
|---|---|
| `Info.plist: NSBluetoothAlwaysUsageDescription` / `NSLocalNetworkUsageDescription` | ajoutez la clé avec un texte non vide |
| `Info.plist: UIBackgroundModes must contain bluetooth-central` / `bluetooth-peripheral` | ajoutez les deux modes d'arrière-plan (aucun entitlement nécessaire) |
| `Info.plist: NSBonjourServices must contain _<serviceId>._tcp` | ajoutez `_<serviceId>._tcp` avec le `serviceId` exact passé à `build()` |
| `AndroidManifest: a <service> with android:foregroundServiceType="connectedDevice"` | déclarez `fr.hopcast.sdk.service.HopcastService` (ou typez votre propre service de premier plan) — [integration.fr.md](integration.fr.md) |
| `AndroidManifest: permission android.permission.…` | retirez le `tools:node="remove"` qui la supprime |
| `Android API level 26 (device runs …)` | l'appareil est trop ancien pour le moteur appareil à appareil ; définissez `minSdk 26` pour l'exclure du store |

Puis reconstruisez et relancez (la vérification a lieu au `build()`). Symptômes
tant que l'erreur est présente : `startSharing()` ne fait rien, `trySendFiles`
renvoie `refused(notReady)`, aucun voisin. Utilisez `buildOrThrow()` en
développement pour que le problème ne puisse pas passer inaperçu.

## Aucun appareil n'est découvert

- **Appareil non provisionné.** Depuis la 0.3.0, le SDK est **inerte** tant que
  `provision()` n'a pas réussi une fois sur l'appareil : `startSharing()` ne fait
  rien, silencieusement (un avertissement apparaît dans les logs natifs). Vérifiez
  `isProvisioned()` et appelez `provision(sdkKey: …, userId: …)` en ligne.
- **Erreur d'intégration.** Voir ci-dessus : vérifiez `integrationError()`.
- **`serviceId` différent.** Les deux appareils doivent construire avec le **même** `serviceId`.
- **Versions mélangées.** Un téléphone 0.6.0 ne voit ni un téléphone avec le
  plugin 0.4.x, ni un téléphone 0.6.0 construit avec un transport de migration
  déprécié. Vérifiez `offlineTransport()` des deux côtés : `bluetoothAndWifi`
  partout. Pendant un déploiement mixte, voir [integration.fr.md](integration.fr.md).
- **`startSharing()` non appelé** (ou l'app Android est en arrière-plan sans
  `keepSharingInBackground`).
- **Autorisations non accordées** (Android). `missingPermissions()` doit être vide :
  sans les autorisations Bluetooth (« Appareils à proximité ») / localisation, pas
  de découverte.
- **Demande Bluetooth refusée sur iOS.** Un état d'exécution, pas une erreur
  d'intégration : le SDK tourne et ne trouve personne. Réactivez-la dans
  Réglages iOS → votre app → Bluetooth (et Réseau local pour les gros fichiers).
- **Radios coupées.** Activez le Bluetooth (sur les deux).
- Laissez quelques secondes — rappeler `startSharing()` (par exemple en rouvrant
  l'écran de partage) est sans risque et rafraîchit la découverte.

## Les autorisations sont toujours refusées (Android)

- L'utilisateur a peut-être choisi « Ne plus demander ». Renvoyez-le vers les
  paramètres de l'app.
- Sur Android 12+, la localisation doit être activée au niveau du système pour
  que le scan BLE donne des résultats sur certaines surcouches constructeur.
- Comparez `missingPermissions()` / `getRequiredPermissions()` avec ce que votre
  écran de consentement demande réellement.

## Échec du build : « requires core library desugaring »

Activez le core library desugaring dans l'app hôte — voir
[integration.fr.md](integration.fr.md).

## Échec du build : `META-INF` en double / erreurs de packaging (Android)

Ajoutez le bloc de packaging `excludes` / `pickFirsts` — voir
[integration.fr.md](integration.fr.md).

## Échec du build : impossible de résoudre `fr.hopcast:sdk-hopcast-android`

Depuis la 0.6.0, le SDK provient du dépôt Maven public
`https://raw.githubusercontent.com/Hopcast/hopcast-sdk-android/main/maven`,
injecté dans tous les projets par le `build.gradle` du plugin (la 0.4.x
l'embarquait dans `android/repo/`). Vérifiez l'accès réseau à
`raw.githubusercontent.com`. Si la résolution échoue encore, assurez-vous que le
`settings.gradle` de votre app n'impose **pas**
`RepositoriesMode.FAIL_ON_PROJECT_REPOS` (le modèle Flutter par défaut ne le fait
pas), ou déclarez vous-même le dépôt dans `dependencyResolutionManagement`.
Pour tester un SDK natif construit localement : construisez avec `HOPCAST_MAVEN_LOCAL=1`
après `publishToMavenLocal` dans le dépôt du SDK Android.

## iOS : « requires a higher minimum iOS deployment version »

Définissez `platform :ios, '15.0'` dans `ios/Podfile` (et passez la cible de
déploiement de Runner à ≥ 15.0), puis `pod install` — voir
[integration.fr.md](integration.fr.md).

## Les gros fichiers sont lents, attendent ou échouent

- **Au-delà du plafond Bluetooth, même plateforme.** L'envoi attend le Wi-Fi
  (`outgoingPendingPayloads` chez l'émetteur, `pendingPayloads` chez le récepteur).
  Un iPhone récepteur en arrière-plan le récupère dans une fenêtre de ~25 s ou à
  son retour au premier plan ; après 10 min : `connectionTimeout`.
- **`transferFailed(tooLargeForBluetooth)` après le démarrage.** Le destinataire
  n'a pas pu activer le Wi-Fi (Wi-Fi coupé sur Android, Wi-Fi perdu). Demandez à
  l'utilisateur d'activer le Wi-Fi, ou réduisez le fichier sous le plafond.
- **Les fichiers sous le plafond sont lents.** C'est le Bluetooth : 256 Kio
  prennent 7 à 20 s. Réduisez la charge utile, ou réservez les gros médias aux
  voisins de la même plateforme.
- **Android : point d'accès mobile actif.** Wi-Fi Direct peut être indisponible
  tant que le point d'accès Wi-Fi est actif.
- **Android 13+ sans `NEARBY_WIFI_DEVICES`.** Wi-Fi Direct / Aware ne peut pas
  s'activer : vérifiez `missingPermissions()`.

## Build release Android : les transferts n'aboutissent jamais / plantage dans les builds R8

`ClassCastException … LinkedTreeMap`, `Can't find '[toLeakAwareBuffer]'`, ou des
transferts qui ne se terminent jamais dans un build minifié : le plugin ≤ 0.4.0
(SDK 0.5.1) n'était pas robuste à la passe R8 de l'app. Passez à la 0.4.1
(SDK 0.5.2) et retirez toute règle propre à Hopcast ajoutée comme contournement —
aucune n'est nécessaire.

## Le récepteur ne reçoit jamais le fichier

- L'invitation n'a jamais été acceptée. Avec la politique MANUAL, rien n'est reçu
  avant `acceptTransfer`. Vérifiez que votre gestionnaire d'invitations s'exécute
  (écoutez `transferEvents` avant de partager).
- La charge utile attend le Wi-Fi (`pendingPayloads`) : l'invitation arrive une
  fois le canal Wi-Fi ouvert. Sur iOS, une notification reçue alors que Dart
  n'écoutait pas (relance en arrière-plan) est rejouée au premier écouteur.
- Cherchez un résultat `bulkFinished` avec `status: FAILED` et examinez son `reason`.

## Rien d'envoyé — `trySendFiles` refusé

La raison du refus explique pourquoi ; rien n'a été créé et aucun événement ne suit :

- `notReady` — non construit / non provisionné / libéré.
- `sourceUnreadable` — aucun fichier lisible aux chemins donnés.
- `notReady` également tant que `integrationError()` est présent.
- `noConnectedRecipient` — aucun destinataire connecté **ni connu** (résolvez à
  nouveau les `endpointId` à partir du dernier instantané de `peers`). Depuis la
  0.7.2, un destinataire découvert mais pas encore relié ne le provoque plus :
  le SDK le connecte lui-même (voir ci-dessous).
- `tooLargeForBluetooth` — un destinataire n'est joignable qu'en Bluetooth, aucun
  Wi-Fi ne peut s'établir avec lui (`canUpgradeToWifi == false` : iPhone ↔ Android,
  Wi-Fi coupé, Android API < 29) et la taille totale dépasse
  `peerInfo().maxFileBytes`. Réduisez la charge utile sous le plafond (padding
  compris) ou envoyez uniquement aux autres destinataires.

## Envoi démarré, puis un destinataire échoue en `connectionTimeout`

Depuis la 0.7.2 (SDK natifs 0.7.2, les deux plateformes), `trySendFiles`
connecte lui-même un destinataire découvert mais pas encore relié et attend la
liaison 25 s au plus. Un destinataire toujours pas relié reçoit alors
`transferFailed` avec `HopcastTransferErrorReason.connectionTimeout` et
`stateChanged(failed)` ; les autres destinataires sont servis. Causes
habituelles : le pair est sorti de portée ou suspendu, Bluetooth coupé de son
côté. Affichez l'échec et proposez de réessayer. Un envoi mixte (destinataires
connectés + pas encore reliés) peut retarder les connectés jusqu'à 25 s :
envoyez en appels séparés si cela compte, ou préparez la liaison avec
`inviteNeighbors`. Ne lisez pas `isStarted` comme « le pair est connecté » : le
transfert peut encore attendre la liaison.

## Rien d'envoyé — `sendFiles` a renvoyé `null` (API dépréciée)

`null` signifie que les entrées étaient invalides (aucun fichier **lisible et non
vide**, aucun destinataire) ou que le SDK n'est pas prêt. Vérifiez que les chemins
existent et que `endpointIds` est non vide et fraîchement résolu. Trop gros pour
le Bluetooth ne donne pas `null` : un identifiant est renvoyé, puis
`transferFailed(tooLargeForBluetooth)` par destinataire.

## Mode en ligne : jamais `cloudReady`

- Plugin 0.4.0 sur Android : le SDK 0.5.1 embarqué omettait
  `io.netty:netty-codec-http` (le transport WebSocket). Corrigé en 0.4.1 — retirez
  toute dépendance `netty-codec-http` manuelle ajoutée comme contournement.
- Construit avec `HopcastMode.offlineOnly` (par défaut) ? Les appels en ligne ne
  font rien — passez `mode: HopcastMode.hybrid` / `onlineOnly` à `build()` (le
  premier `build()` du processus l'emporte ; `release()` d'abord pour le changer).
- Pas encore provisionné ? `enableOnlineMode()` est rejoué après un `provision()`
  réussi, mais rien ne se passe avant.
- Vérifiez que `deviceUuid()` ne vaut pas `"unknown"`, et que l'appareil peut
  joindre le broker (`wss://mqtt.hopcast.io/mqtt` sauf surcharge).

## `provision` lève `HopcastIdentityException`

- `error == server` → examinez `statusCode` (401/403 : mauvaise `sdkKey`).
- `error == transport` → pas de connectivité ; réessayez une fois en ligne.
- `error == notBuilt` → appelez d'abord `build()`.
- `error == sdkDisabled` (0.7.2) → la clé SDK embarquée dans ce build a été
  révoquée (kill switch) : aucun appel réseau n'est fait. Seul un build avec une
  **nouvelle** clé réactive le SDK.

## Plus rien ne se passe alors que tout fonctionnait (kill switch)

Depuis la 0.7.2 : si le client a révoqué sa clé SDK, le SDK natif s'est éteint
durablement (ni session cloud, ni appareil à appareil, ni reporting ; chaque
appel est un no-op silencieux). `isDisabled()` renvoie `true` et `sdkDisabled` a
émis `sdkKeyRevoked` une fois. Le SDK découvre la révocation au refresh du jeton
(sur un `401`, et au démarrage du SDK / au retour du réseau si le JWT stocké est
expiré) : un téléphone révoqué qui touche le réseau est éteint en 24 h environ,
moteur hors-ligne compris. Publiez un build avec une nouvelle clé SDK.
