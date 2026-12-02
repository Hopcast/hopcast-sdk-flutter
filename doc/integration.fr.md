# Guide d'intégration — Android & iOS

*Version française de [integration.md](integration.md). En cas de divergence, la version anglaise fait foi.*

Ce guide couvre tout ce qu'une application hôte doit configurer pour utiliser `hopcast_flutter`.
Pour la surface complète de l'API, voir [api.fr.md](api.fr.md) ; pour le comportement propre
à chaque plateforme, voir [platform_notes.fr.md](platform_notes.fr.md). Version anglaise :
[integration.md](integration.md).

**Il n'y a pas de transport à choisir.** Les SDK natifs (0.6.0+, actuellement 0.7.2) fonctionnent dans un seul mode
automatique : Bluetooth LE pour la découverte, le réveil, les messages et les petits fichiers, et un
basculement silencieux vers le Wi-Fi pair-à-pair pour les gros fichiers entre téléphones de la même
plateforme (iPhone : Network.framework / AWDL ; Android : Wi-Fi Direct, Wi-Fi Aware
en repli). iPhone ↔ Android utilise uniquement le Bluetooth.

**Le SDK impose ses exigences.** `build()` vérifie les éléments du §R ci-dessous ; s'il
en manque un, il ne démarre **pas** le moteur appareil-à-appareil et signale
chaque élément manquant ([`integrationError()`](api.fr.md),
ou une `HopcastIntegrationException` levée par `buildOrThrow()`). Aucun repli
silencieux.

---

## R. Exigences vérifiées par `build()` (résumé)

| Plateforme | Exigence | Signalée comme (`HopcastIntegrationRequirementKind`) |
|---|---|---|
| iOS | `NSBluetoothAlwaysUsageDescription` (non vide) | `infoPlistKey` |
| iOS | `UIBackgroundModes` contient `bluetooth-central` **et** `bluetooth-peripheral` | `backgroundMode` |
| iOS | `NSLocalNetworkUsageDescription` (non vide) | `infoPlistKey` |
| iOS | `NSBonjourServices` contient `_<serviceId>._tcp` | `bonjourService` |
| Android | appareil en API level 26+ | `minApiLevel` |
| Android | les permissions du manifeste fusionné du SDK (absentes uniquement si vous les avez retirées avec `tools:node="remove"`) | `manifestPermission` |
| Android | un `<service>` avec `android:foregroundServiceType="connectedDevice"` (p. ex. le `HopcastService` du SDK), vérifié en API 29+ | `foregroundService` |

```dart
try {
  await HopcastFlutter.instance.buildOrThrow(deviceId: name, serviceId: 'myapp');
} on HopcastIntegrationException catch (e) {
  // Un problème de build / de manifeste, jamais un choix de l'utilisateur : échouer bruyamment en développement.
  debugPrint('Hopcast integration incomplete: ${e.missing}');
}
// ou : await build(...); final e = await HopcastFlutter.instance.integrationError();
```

Tant que l'erreur est présente : `startSharing`, `enableOnlineMode` ne font rien,
`trySendFiles` renvoie `refused(notReady)`, `connectedPeers()` est vide.
Le provisioning continue de fonctionner. Corrigez `Info.plist` / `AndroidManifest.xml` et
relancez. Les permissions d'exécution Android que l'**utilisateur** n'a pas encore accordées ne sont pas
une erreur d'intégration : voir `missingPermissions()` (§2.4).

---

## 0. Ajouter la dépendance

```yaml
# app/pubspec.yaml
dependencies:
  hopcast_flutter:
    git:
      url: https://github.com/Hopcast/hopcast-sdk-flutter
      ref: 0.7.2   # tag de release
```

```bash
flutter pub get
```

Le plugin **s'enregistre automatiquement** sur les deux plateformes (chargeur de plugins Flutter) — aucun
câblage manuel dans `MainActivity` ou `AppDelegate`.

---

## 1. Choisir un `serviceId`

`serviceId` est l'espace de noms de découverte : **seuls les appareils construits avec le même
`serviceId` se voient**. Choisissez une valeur courte, propre à l'application, en minuscules, ASCII
(lettres/chiffres, sans espaces), p. ex. `"myapp"`.

```dart
await HopcastFlutter.instance.build(deviceId: 'My-Phone', serviceId: 'myapp');
```

Sur **iOS**, `_<serviceId>._tcp` doit figurer dans `NSBonjourServices` dans
`Info.plist` (voir §3) ; `build()` le vérifie (`bonjourService`). La valeur est
normalisée (lettres minuscules, chiffres et `-`, 15 caractères au plus) : utilisez une
valeur qui a déjà cette forme.

Si vous omettez `serviceId`, il vaut `'hopcast'` par défaut (Android se rabat en plus
sur le nom de package de l'hôte quand la valeur est vide). **Définissez-le toujours
explicitement** pour une application publiée.

---

## 2. Configuration Android

### 2.1 Min SDK

Le moteur appareil-à-appareil nécessite l'**API level 26** (Android 8.0) sur l'appareil ;
en dessous, `build()` signale `minApiLevel` et le moteur ne démarre pas. La
bibliothèque elle-même compile toujours avec `minSdk 21` ; fixez le `minSdk` de votre application à 26
pour tenir les appareils plus anciens à l'écart du store. Les gros fichiers via Wi-Fi Direct (sans
dialogue système) nécessitent l'API 29+ ; en API 26–28, `canUpgradeToWifi` vaut `false` et les fichiers
plus gros sont refusés avec `tooLargeForBluetooth`.

```kotlin
// build.gradle.kts
defaultConfig {
    minSdk = maxOf(flutter.minSdkVersion, 26)
}
```

### 2.2 Core library desugaring

Le SDK utilise les API `java.time` / `java.nio` et nécessite donc le **core library
desugaring** dans l'application hôte. Dans `android/app/build.gradle.kts` :

```kotlin
android {
    compileOptions {
        isCoreLibraryDesugaringEnabled = true
    }
}

dependencies {
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
}
```

<details>
<summary>Équivalent Groovy</summary>

```groovy
android {
    compileOptions {
        coreLibraryDesugaringEnabled true
    }
}
dependencies {
    coreLibraryDesugaring 'com.android.tools:desugar_jdk_libs:2.1.4'
}
```
</details>

Sans cela, le build échoue avec *"Dependency 'fr.hopcast:sdk-hopcast-android'
requires core library desugaring to be enabled"*.

### 2.3 Exclusions de packaging

Certains jars transitifs du SDK (Nearby / Netty) embarquent des entrées `META-INF`
en double qui entrent en collision au packaging. Ajoutez au bloc `android { }` de l'application :

```kotlin
// build.gradle.kts
packaging {
    resources {
        excludes += setOf(
            "META-INF/INDEX.LIST",
            "META-INF/io.netty.versions.properties",
            "META-INF/DEPENDENCIES",
            "META-INF/LICENSE", "META-INF/LICENSE.txt",
            "META-INF/NOTICE", "META-INF/NOTICE.txt",
        )
        pickFirsts += setOf("META-INF/native-image/**")
    }
}
```

<details>
<summary>Équivalent Groovy (<code>build.gradle</code>)</summary>

```groovy
android {
    packaging {
        resources {
            excludes += [
                'META-INF/INDEX.LIST', 'META-INF/io.netty.versions.properties',
                'META-INF/DEPENDENCIES', 'META-INF/LICENSE', 'META-INF/LICENSE.txt',
                'META-INF/NOTICE', 'META-INF/NOTICE.txt',
            ]
            pickFirsts += ['META-INF/native-image/**']
        }
    }
}
```
</details>

### 2.4 Permissions

Toutes les permissions Bluetooth / Wi-Fi / localisation / service de premier plan sont **déclarées
par l'AAR embarqué** et fusionnées automatiquement dans votre application — vous n'avez **pas**
besoin d'ajouter vous-même des entrées `<uses-permission>`. **Ne les retirez pas** avec
`tools:node="remove"` : `build()` signale une permission retirée comme `manifestPermission`.

Les permissions d'exécution doivent ensuite être **accordées par l'utilisateur** avant
`startSharing()`. Ce ne sont pas des erreurs d'intégration : le moteur est construit, mais
le Bluetooth et le Wi-Fi restent silencieux jusqu'à ce qu'elles soient accordées.

```dart
final missing = await HopcastFlutter.instance.missingPermissions(); // [] sur iOS
if (missing.isNotEmpty) {
  final granted = await HopcastFlutter.instance.requestPermissions();
  if (!granted) {
    // Le partage de proximité ne peut pas démarrer — informer l'utilisateur.
  }
}
```

`getRequiredPermissions()` renvoie la liste complète pour l'API level courant si
vous voulez piloter votre propre parcours de consentement :

| API level | Permissions d'exécution | Groupe affiché à l'utilisateur |
|---|---|---|
| 31+ (Android 12+) | `BLUETOOTH_SCAN`, `BLUETOOTH_CONNECT`, `BLUETOOTH_ADVERTISE` | « Appareils à proximité » |
| 33+ (Android 13+) | `NEARBY_WIFI_DEVICES` (Wi-Fi Direct / Aware), `POST_NOTIFICATIONS` | « Appareils à proximité », « Notifications » |
| 29–32 | `ACCESS_FINE_LOCATION` (+ `ACCESS_COARSE_LOCATION` en 31–32) | « Localisation » |
| 26–28 | `ACCESS_COARSE_LOCATION` | « Localisation » |

### 2.4b Service de premier plan `connectedDevice` (obligatoire)

Le SDK a besoin d'un processus vivant pour maintenir les liaisons Bluetooth, le scan et l'advertising en
arrière-plan et en Doze. **Déclarez un service de premier plan de type
`connectedDevice`** dans `android/app/src/main/AndroidManifest.xml` — le
`HopcastService` du SDK, ou donnez ce type à votre propre service de premier plan. Sans cela,
`build()` signale `foregroundService` et le moteur ne démarre pas :

```xml
<application …>
    <service
        android:name="fr.hopcast.sdk.service.HopcastService"
        android:exported="false"
        android:foregroundServiceType="connectedDevice" />
</application>
```

Le SDK fusionne `FOREGROUND_SERVICE` et `FOREGROUND_SERVICE_CONNECTED_DEVICE`.
Les applications qui ciblent l'API 34+ déclarent l'usage du service de premier plan `connectedDevice` dans
la Play Console.

**Arrière-plan.** Par défaut, le plugin arrête l'advertising et la découverte quand l'application
passe en arrière-plan. Pour des liaisons Bluetooth en arrière-plan, passez
`keepSharingInBackground: true` à `build()` **et** démarrez le service depuis une activité
**visible** après l'octroi des permissions Bluetooth (sinon Android 14+
refuse `startForeground(connectedDevice)`). Le plugin ne le démarre pas
à votre place : démarrez `HopcastService` (ou votre propre service) depuis votre code natif.

### 2.5 L'AAR natif (Maven)

Depuis la 0.6.0, le SDK (`fr.hopcast:sdk-hopcast-android:0.7.2`, binaire uniquement, durci
par R8) est résolu depuis le **dépôt Maven statique public**
`https://raw.githubusercontent.com/Hopcast/hopcast-sdk-android/main/maven`. Le
plugin injecte ce dépôt (restreint au groupe `fr.hopcast`) dans
chaque projet Gradle de votre build : rien à déclarer. Si votre
`settings.gradle(.kts)` utilise `RepositoriesMode.FAIL_ON_PROJECT_REPOS`, ajoutez vous-même le
dépôt à `dependencyResolutionManagement`.

Le POM récupère les dépendances transitives du SDK depuis vos `google()` /
`mavenCentral()` (Nearby, OkHttp, HiveMQ, `io.netty:netty-codec-http`…).

Pour tester un SDK natif construit localement uniquement : `HOPCAST_MAVEN_LOCAL=1 flutter build apk`
(ou la propriété Gradle `hopcastMavenLocal=true`) résout `fr.hopcast:*` depuis
`~/.m2` en priorité.

### 2.6 R8 / builds release minifiés

Aucune règle à écrire. L'AAR embarque des règles consommateur que R8 applique automatiquement à votre application
(mode full, par défaut avec AGP 8+) : l'API publique et les services du SDK,
la pile MQTT (HiveMQ / Netty / JCTools) et les entrées `-dontwarn` pour les
classes optionnelles que ces bibliothèques référencent. Depuis le SDK 0.5.2, le
protocole appareil-à-appareil n'utilise aucune réflexion : un build debug et un build release
de votre application échangent donc des fichiers normalement (les builds release 0.4.0 pouvaient planter
avec `ClassCastException … LinkedTreeMap` ou `Can't find '[toLeakAwareBuffer]'`).
N'appliquez pas `-keep` / `-dontshrink` à tout le SDK dans vos propres règles — inutile.

---

## 3. Configuration iOS

### 3.1 Cible de déploiement

Le plugin nécessite **iOS 15.0** (Xcode 27 ne compile plus pour des cibles
plus anciennes). Vérifiez que l'iOS Deployment Target de votre Runner est ≥ 15.0 (Xcode → cible
Runner → General), et dans `ios/Podfile` :

```ruby
platform :ios, '15.0'
```

### 3.2 Entrées Info.plist (obligatoires)

Ajoutez-les à `ios/Runner/Info.plist`. **Les cinq sont vérifiées par `build()`** ; s'il
en manque une, le moteur ne démarre pas (`integrationError()`) :

```xml
<key>NSBluetoothAlwaysUsageDescription</key>
<string>Utilisé pour échanger des messages et des fichiers avec les téléphones à proximité, sans réseau.</string>
<key>NSLocalNetworkUsageDescription</key>
<string>Utilisé pour envoyer de gros fichiers aux iPhone à proximité.</string>
<key>NSBonjourServices</key>
<array>
    <string>_myapp._tcp</string>   <!-- _<serviceId>._tcp -->
</array>
<key>UIBackgroundModes</key>
<array>
    <string>bluetooth-central</string>
    <string>bluetooth-peripheral</string>
</array>
```

| Entrée | Pourquoi | Absente → |
|---|---|---|
| `NSBluetoothAlwaysUsageDescription` | Bluetooth LE : découverte, réveil, messages, petits fichiers, iPhone ↔ Android | `infoPlistKey` |
| `UIBackgroundModes` `bluetooth-central` + `bluetooth-peripheral` | liaisons en arrière-plan et écran verrouillé, relance après que le système a terminé l'application (state restoration) | `backgroundMode` |
| `NSLocalNetworkUsageDescription` | Wi-Fi pair-à-pair (Network.framework / AWDL) pour les gros fichiers entre iPhone | `infoPlistKey` |
| `NSBonjourServices` `_<serviceId>._tcp` | idem | `bonjourService` |

Les modes d'arrière-plan sont des clés `Info.plist` : aucun entitlement n'est nécessaire, un profil
de provisioning wildcard suffit. `_<serviceId>._udp` n'est nécessaire qu'aux transports de
migration MultipeerConnectivity dépréciés (§7).

Il n'existe pas d'API explicite pour demander les permissions Bluetooth / « Réseau local »
sur iOS : le système affiche la demande à la première utilisation (le premier `startSharing()`). Un utilisateur qui
refuse le Bluetooth est un état d'exécution, pas une erreur d'intégration : le SDK continue de
tourner et ne trouve aucun voisin. `requestPermissions()` renvoie `true` au mieux et
`missingPermissions()` est toujours vide.

**Relance en arrière-plan.** iOS peut relancer en arrière-plan une application terminée pour
un événement Bluetooth ; le SDK doit alors être construit pendant le lancement. Le plugin le fait
de lui-même à partir de la configuration du dernier `build()` réussi (voir
[lifecycle.md](lifecycle.md#ios-early-build-on-launch)). Rien à ajouter à votre
`AppDelegate`.

### 3.3 Le XCFramework (HopcastKit)

Le SDK est le binaire public `HopcastKit.xcframework` 0.7.2 (slices appareil + simulateur,
library evolution, iOS 14+), embarqué par le podspec du plugin depuis
`ios/Frameworks/` — rien à déclarer. Dans le package publié, il est déjà
en place. (Le plugin ≤ 0.4.x embarquait un `HopcastSDKKit` construit en privé ; le
nom du module a changé, pas l'API Dart.)

> **Tester les transferts nécessite deux appareils réels.** Le simulateur compile et fait l'édition de liens
> sans problème, mais la découverte/le transfert entre voisins iOS ne fonctionne que sur du matériel.

---

## 4. Brancher le tout (Dart)

```dart
final hopcast = HopcastFlutter.instance;

// build (vérifie l'intégration) → permissions → provision (une fois, en ligne) → start.
try {
  await hopcast.buildOrThrow(deviceId: myUniqueName, serviceId: 'myapp');
} on HopcastIntegrationException catch (e) {
  debugPrint('$e'); // nomme chaque entrée Info.plist / manifeste manquante
  return;
}
if ((await hopcast.missingPermissions()).isNotEmpty) {
  await hopcast.requestPermissions();
}
if (!await hopcast.isProvisioned()) {
  await hopcast.provision(sdkKey: 'pk_live_…', userId: user.id);
}
await hopcast.startSharing();

// Voisins avec leurs capacités (instantané complet à chaque changement).
final sub = hopcast.peers.listen((peers) { /* mettre à jour l'UI avec peer.label */ });

// Événements de transfert (invitations, progression, fin).
final evs = hopcast.transferEvents.listen((e) async {
  switch (e.type) {
    case HopcastTransferType.invitation:
      await hopcast.acceptTransfer(e.transferId!); // votre politique décide
      break;
    case HopcastTransferType.fileCompleted:
      // e.localPath = chemin absolu du fichier reçu
      break;
    default:
      break;
  }
});

// …à la fermeture :
await sub.cancel();
await evs.cancel();
await hopcast.release();
```

Voir [snippets.md](snippets.md) pour des exemples ciblés de découverte / envoi / réception,
et l'application exécutable [`example/`](../example/) pour le parcours complet avec une UI.

---

## 5. Provisioning et remontée des échanges

Depuis la 0.3.0, le SDK exige une **identité d'appareil provisionnée** :

- `provision(sdkKey: 'pk_live_YOUR_KEY', userId: …)` effectue un enrôlement unique
  auprès du backend Hopcast. Appelez-le **après** `build()`, pendant que l'appareil est
  en ligne — typiquement juste après la première connexion dans votre application. Votre `sdkKey` est
  fournie par Hopcast ; `userId` est votre propre identifiant utilisateur.
- L'identité est persistée dans le stockage sécurisé de la plateforme, survit aux redémarrages
  et reste valide **hors ligne indéfiniment**. Protégez l'appel avec `isProvisioned()` pour
  l'éviter lors des lancements suivants.
- **Tant qu'il n'est pas provisionné, le SDK est inerte** : `startSharing`, `trySendFiles` (→ `notReady`),
  `acceptTransfer`… ne font rien, silencieusement. Le partage démarre automatiquement dès que
  `provision` réussit, s'il avait été demandé.
- La remontée des échanges est automatique : les transferts sont enregistrés sur l'appareil et
  envoyés quand la connectivité est disponible. Aucun travail d'intégration. Ces deux
  flux (enrôlement + rapports) sont les seuls points de contact réseau du SDK — le
  chemin de données D2D lui-même ne passe jamais par un serveur.

- `provision` est **idempotent** : tant qu'une identité existe, il réussit sans
  aucun appel réseau. Les échecs lèvent une `HopcastIdentityException`
  (`error == server` avec `statusCode`, `transport`, `invalidResponse`…).

---

## 6. Mode en ligne (optionnel)

Par défaut (`HopcastMode.offlineOnly`), rien ne change. Pour laisser le backend Hopcast
orchestrer les transferts D2D, construisez en `onlineOnly` ou `hybrid` :

```dart
await hopcast.buildOrThrow(
  deviceId: 'My-Phone',
  serviceId: 'myapp',
  mode: HopcastMode.hybrid,
  onlineConfig: const HopcastOnlineConfig(), // isSecondaryFcm: true par défaut
);
if (!await hopcast.isProvisioned()) {
  await hopcast.provision(sdkKey: 'pk_live_YOUR_KEY', userId: user.id);
}
hopcast.onlineEvents.listen(onOnlineEvent);
hopcast.transferHandoffs.listen(onHandoff);
await hopcast.enableOnlineMode();

// Après un téléchargement effectué par votre application :
await hopcast.reportDownloadedFile(
    infraType: HopcastInfraType.cellular, contentIds: ['content-42']);
// Demander au backend de livrer un contenu depuis un appareil à proximité :
final needId = await hopcast.declareNeed(contentId: 'content-43', ttlSeconds: 3600);
```

- La session cloud s'authentifie avec l'identité provisionnée — aucun identifiant
  supplémentaire. `deviceUuid()` renvoie le `device_id` du backend, qui est aussi le
  nom annoncé aux voisins en mode en ligne / hybride ; le `deviceId` passé à
  `build()` voyage à côté sous la forme `HopcastPeerInfo.alias`. Affichez `peer.label`
  (`alias ?? displayName`).
- `hybrid` : `startSharing`/`stopSharing` pilotent le sous-système hors ligne (à l'initiative de l'utilisateur),
  `enableOnlineMode`/`disableOnlineMode` le sous-système cloud ; les deux peuvent être
  actifs en même temps. `onlineOnly` : uniquement le flux cloud.
- N'appelez pas `declareNeed` pendant qu'un de vos propres envois est encore en cours
  (attendez son `bulkFinished`) : la livraison orchestrée lui ferait concurrence
  pour l'unique liaison D2D de l'appareil. Le SDK Android 0.5.2 sérialise ces
  cas nativement, mais le plugin n'expose pas son API d'état des transferts (non
  disponible sur iOS) : suivez donc vos envois via `transferEvents`.

### 6.1 Push (FCM)

Le backend réveille les appareils en veille avec un push FCM de données. En Flutter, l'application
possède normalement FCM via `firebase_messaging` : gardez donc
`isSecondaryFcm: true` (par défaut) et transmettez :

```dart
FirebaseMessaging.onMessage.listen((m) => hopcast.handleFcmMessage(m.data));
FirebaseMessaging.instance.onTokenRefresh.listen(hopcast.handleFcmToken);
final token = await FirebaseMessaging.instance.getToken();
if (token != null) await hopcast.handleFcmToken(token);
```

Transmettre tous les messages est sans risque — le SDK ignore ce qui ne le concerne pas.
Sans push, la session cloud fonctionne quand même tant que l'application est vivante.

**Android :** le SDK natif déclare `firebase-messaging` en `compileOnly` ;
les applications qui utilisent le push l'embarquent déjà via `firebase_messaging`. Sans lui, le SDK
se dégrade en « pas de push ».

---

## 7. Migration

### Depuis le plugin 0.4.x

1. Passez la dépendance à `ref: 0.7.2`. L'API Dart 0.4.x compile toujours.
2. **Ajoutez les exigences du §R** : les cinq entrées `Info.plist` iOS (la 0.4.x
   n'exigeait que celles du réseau local) et, sur Android, le service de premier plan
   `connectedDevice` (§2.4b) ; montez le `minSdk` de l'application à 26. Sans elles, le
   moteur ne démarre pas (`integrationError()`).
3. **Les téléphones 0.6.0 ne voient pas les téléphones 0.4.x** : la 0.4.x utilisait MultipeerConnectivity
   (iOS) et Nearby Connections (Android) ; la 0.6.0 utilise Bluetooth LE + Wi-Fi.
   Uniquement pendant un déploiement à versions mixtes, l'échappatoire dépréciée
   `build(offlineTransport: …)` continue de dialoguer avec les téléphones 0.4.x :
   - iOS : `HopcastOfflineTransport.iosNetworkAndMultipeer` (Network.framework
     d'abord, MultipeerConnectivity en repli) ou `iosMultipeer` ; ajoutez
     `_<serviceId>._udp` à `NSBonjourServices`.
   - Android : `HopcastOfflineTransport.androidNearby`.
   Ces valeurs renoncent au Bluetooth (pas d'arrière-plan, pas d'iPhone ↔ Android, pas de
   capacités dans `peers`). Les exigences d'intégration restent vérifiées.
   **Retirez l'option dès que tous les téléphones sont en 0.6.0.**
4. Préférez `trySendFiles` à `sendFiles` (refus typés) ; lisez
   `peerInfo()` / `peers` (`maxFileBytes`, `canUpgradeToWifi`) avant d'envoyer
   des médias.
5. Une invitation rejetée se termine désormais, pour ce destinataire, par `stateChanged(failed)`
   + `transferFailed(invitationRejected)` (0.4.x : cancelled) ; un destinataire
   qui part en cours d'envoi obtient toujours `failed` + `peerDisconnected`. Mettez à jour le code d'UI
   qui traitait « cancelled » comme « rejected » (`HopcastTransferEvent.wasRejected`
   couvre les deux).
6. Les instructions `switch` sur `HopcastTransferErrorReason` gagnent
   `tooLargeForBluetooth` (et `connectionTimeout`).
