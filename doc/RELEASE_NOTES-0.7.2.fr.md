# hopcast_flutter 0.7.2 — notes de version

*2026-12-03 · version précédente : 0.6.0. English version:
[`RELEASE_NOTES-0.7.2.md`](RELEASE_NOTES-0.7.2.md).*

Cœurs natifs : iOS **HopcastKit 0.7.2** (au lieu de 0.6.0), Android
**`fr.hopcast:sdk-hopcast-android:0.7.2`** (au lieu de 0.6.0).

## Points forts

- **L'envoi à un appareil proche pas encore connecté fonctionne désormais, sur
  les deux plateformes.** Les apps prennent leurs destinataires dans la liste de
  découverte (`peers` / `neighbors`). Le SDK natif connecte maintenant lui-même
  un destinataire découvert mais pas encore relié : `trySendFiles` renvoie
  `started` et le transfert démarre dès que la liaison est établie.
- **Attente bornée, issue typée.** Le SDK attend au plus **25 s** les liaisons
  qu'il ouvre. Un destinataire toujours pas relié échoue alors seul, par les
  événements de transfert habituels : `transferFailed` avec
  `HopcastTransferErrorReason.connectionTimeout`, puis `stateChanged(failed)`.
  Les autres destinataires sont servis normalement.
- **Plus besoin d'inviter avant d'envoyer.** `inviteNeighbors` reste disponible
  (pour préparer une liaison afin que l'envoi démarre aussitôt, ou avant
  `sendBytes`, qui n'atteint que les voisins connectés) mais n'est plus
  nécessaire pour les fichiers.
- **Kill switch sur révocation de la clé SDK.** Quand le client révoque sa clé
  SDK dans la console Hopcast, le SDK natif s'éteint durablement. Nouveau en
  Dart : `sdkDisabled` (flux, émis une fois), `isDisabled()`,
  `HopcastIdentityError.sdkDisabled`. Voir plus bas.

## Le changement de comportement en détail

| Destinataire au moment de l'appel | 0.6.0 | 0.7.2 |
|---|---|---|
| Connecté | envoyé | envoyé (inchangé) |
| Découvert, non connecté | iOS : le pont l'invitait et attendait jusqu'à ~25 s avant d'appeler le SDK ; Android : `refused(noConnectedRecipient)` si aucun destinataire n'était connecté, ignoré silencieusement sinon | le SDK le connecte ; `started` ; envoyé une fois relié (≤ 25 s), sinon `transferFailed(connectionTimeout)` + `failed` pour ce destinataire |
| Id inconnu (jamais découvert, ou perdu) | ignoré ; `refused(noConnectedRecipient)` s'il n'y a rien d'autre | inchangé |

- Avec plusieurs destinataires, l'invitation part **une seule fois, pour tous**,
  quand chaque destinataire non relié l'est (ou au bout des 25 s) : les fichiers
  sont envoyés à tous en parallèle.
- Les refus immédiats sont inchangés : `notReady`, `sourceUnreadable`, et
  `tooLargeForBluetooth` pour les destinataires **déjà connectés**. Un
  destinataire pas encore relié est vérifié une fois relié : s'il n'est
  joignable qu'en Bluetooth et que les fichiers dépassent son plafond, il échoue
  seul avec `transferFailed(tooLargeForBluetooth)`.
- `cancelTransfer` pendant l'attente ne signale que `stateChanged(cancelled)`.
  Un fichier source supprimé pendant l'attente termine le transfert avec
  `transferFailed(sourceUnreadable)`.
- Pont iOS : `trySendFiles` appelle désormais directement le SDK natif ; le
  contournement 0.6.0 (inviter puis sonder) est supprimé (il aurait doublé
  l'attente). L'appel rend la main aussitôt sur les deux plateformes.
- Le `sendFiles` déprécié garde son comportement et son encadrement
  `bulkStarted … bulkFinished`.

## Révocation de la clé SDK (kill switch)

Quand le client révoque sa clé SDK, le refresh du jeton répond
`403 {"error":"sdk key revoked"}` et le SDK natif s'éteint durablement : ni
session cloud, ni appareil à appareil, ni reporting ; tout appel devient un
no-op silencieux, les credentials sont purgés, la file locale de reporting est
conservée.

```dart
hopcast.sdkDisabled.listen((raison) {
  // Émis une fois (HopcastSdkDisabledReason.sdkKeyRevoked). Journaliser ou
  // masquer les fonctions de partage ; rien d'autre à faire.
});
if (await hopcast.isDisabled()) { /* déjà désactivé à ce lancement */ }

// À chaque lancement tant que non provisionné. Aucun appel réseau si désactivé
// pour la même clé ; la nouvelle clé d'un nouveau build réactive le SDK.
if (!await hopcast.isProvisioned()) {
  await hopcast.provision(sdkKey: kHopcastSdkKey, userId: user.id);
  // lève HopcastIdentityException(error: HopcastIdentityError.sdkDisabled)
  // avec la clé révoquée
}
```

- Une notification émise avant l'écoute Dart est conservée côté natif et
  rejouée au premier abonné. Aux lancements suivants, le SDK démarre déjà
  désactivé et rien n'est émis : lire `isDisabled()` (Android : après `build`).
- **Latence de détection.** Le SDK ne sonde pas la clé. Il découvre la
  révocation au refresh du jeton : sur un `401` (envoi du reporting, session
  cloud) et **au démarrage du SDK et à chaque retour du réseau, si le JWT stocké
  est déjà expiré** (une tentative, silencieuse en cas d'échec réseau). Avec des
  JWT de 24 h, un téléphone révoqué qui touche le réseau au moins une fois est
  éteint **en 24 h environ, appareil à appareil hors-ligne compris**. Un
  téléphone qui ne retrouve jamais le réseau garde son moteur hors-ligne.

## Que faire en passant de 0.6.0 à 0.7.2

1. Passer la dépendance à `ref: 0.7.2`. L'API Dart 0.6.0 est inchangée ; aucune
   nouvelle clé `Info.plist`, entrée de manifeste ou permission.
2. Si votre app invitait les voisins et attendait avant d'appeler
   `trySendFiles`, ce code peut être retiré (il continue de fonctionner).
3. `noConnectedRecipient` ne se produit plus pour les pairs découverts :
   continuez à le gérer pour les ids inconnus / perdus, retirez tout chemin
   « inviter puis réessayer » construit dessus.
4. **Gérez `transferFailed(connectionTimeout)` par destinataire** (pas de
   liaison en 25 s) : affichez l'échec et proposez de réessayer. Ne lisez pas
   `isStarted` comme « le pair est connecté » : le transfert peut encore
   attendre la liaison.
5. Un envoi mixte (destinataires connectés + pas encore reliés) peut retarder
   les connectés jusqu'à 25 s. Si cela compte, envoyez en appels séparés.
6. Optionnel : écouter `sdkDisabled` / vérifier `isDisabled()` (kill switch).

## Compatibilité

- Protocole inchangé : les téléphones 0.7.2 échangent fichiers et messages avec
  les téléphones 0.6.0. Le correctif d'envoi est côté émetteur : un émetteur
  0.6.0 garde l'ancien comportement.
- Mêmes exigences d'intégration qu'en 0.6.0 (iOS 15+, Android API 26+, les
  entrées `Info.plist` et le service de premier plan `connectedDevice`).
- **Watch Together** (SDK natifs 0.7.x) n'est **pas exposé** par le plugin
  Flutter : il reste désactivé.

## Limites connues

- Pendant que le SDK attend la liaison d'un destinataire, les autres
  destinataires du même envoi attendent aussi (25 s au plus).
- Une tentative de connexion qui échoue tôt n'est pas relancée pendant les
  25 s ; le destinataire échoue à la fin de l'attente.
- Les limites de la 0.6.0 s'appliquent toujours
  ([RELEASE_NOTES-0.6.0.fr.md](RELEASE_NOTES-0.6.0.fr.md#limites)).
