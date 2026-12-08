# Bief

**Vos quotas IA en un coup d’œil.**

Retrouve les quotas de tes assistants IA dans la barre des menus de macOS. Choisis un fournisseur principal : l’icône affiche sa limite la plus consommée. Sept segments indiquent un quota hebdomadaire. Les autres périodes, dont la fenêtre de cinq heures, utilisent un arc continu. Un clic affiche la période exacte, le pourcentage et le prochain renouvellement quand le fournisseur le communique.

## Installer Bief

Cette édition se compile sur ton Mac avec les outils de développement d’Apple (Swift 5.9 ou ultérieur). Le binaire cible macOS 13 ou ultérieur sur un Mac Apple Silicon ou Intel. Bief s’installe dans ton dossier Applications personnel. Si les outils de développement manquent, leur installeur Apple peut demander un compte administrateur.

1. [Télécharge les sources](https://github.com/Oradixx/Bief/releases/latest) et décompresse l’archive.
2. Ouvre **Install.command** depuis le dossier décompressé. Si les outils Apple manquent, le script propose leur installation. Relance-le quand elle est terminée.
3. À l’ouverture de Bief, choisis **Suivre le quota** à côté d’un client détecté. Tu retrouveras ensuite Bief dans la barre des menus, en haut de ton écran.

Si tu utilises déjà Git et préfères le Terminal :

~~~sh
git clone https://github.com/Oradixx/Bief.git
cd Bief
bash Install.command
~~~

Si Finder refuse d’ouvrir le script téléchargé, ouvre Terminal dans le dossier décompressé, consulte le script puis lance `bash Install.command`. Pour mettre l’app à jour, quitte Bief et relance l’installeur de la nouvelle version. Pour la désinstaller, quitte-la puis supprime l’application installée.

## Connecter un fournisseur

| Fournisseur | Client utilisé |
| --- | --- |
| Claude | Claude Code |
| Codex | Codex CLI |
| GitHub Copilot | GitHub CLI |
| Kiro | Kiro CLI 3.4 ou ultérieur |
| Antigravity | Antigravity CLI 1.5.22 ou ultérieur |
| Mistral Vibe | Vibe et son app-server |

La recherche initiale vérifie la présence des clients. **Suivre le quota** autorise ensuite Bief à interroger le client choisi. Si la session doit être ouverte, **Se connecter…** lance le parcours officiel dans Terminal. La connexion existante sert quand elle est déjà valide. Pour un client installé à un emplacement inhabituel, choisis **Choisir l’exécutable…** dans son menu.

Chaque compte doit avoir accès au service concerné. Le type de forfait et les quotas dépendent des données que le client sait fournir. Certains formats de quota, en particulier Claude et Copilot, peuvent changer lors d’une mise à jour. Un échec de lecture est signalé dans le panneau.

## Budget et confidentialité

Déplie le suivi sous un fournisseur pour retrouver son historique et renseigner le montant que tu paies. Les relevés numériques et les montants saisis restent sur le Mac. La recherche et les relevés n’analysent ni les conversations ni les cookies du navigateur. Les clients activés communiquent avec leurs propres services. Bief n’a ni compte à créer ni service de télémétrie.

[Revue du parcours de première utilisation](docs/premier-lancement.md) · [Crédits des pictogrammes](Notices/README.md)

Si tu utilisais **M5Bar Public**, quitte-la avant de lancer l’installeur. Bief reprend les réglages, le budget et l’historique de cette édition. Les fichiers locaux de cette édition se trouvent dans `~/Library/Application Support/io.github.oradixx.M5Bar/`. Les choix de fournisseurs sont enregistrés dans les préférences macOS de l’application.

## Construire et vérifier

Pour compiler uniquement l’application dans un dossier de travail :

~~~sh
bash scripts/build.sh "$PWD/dist/Bief.app"
~~~

Un DMG d’essai local se construit avec `bash scripts/package.sh dist`. La commande de distribution `bash scripts/package.sh --release dist` attend une identité **Developer ID Application** dans `BIEF_SIGN_IDENTITY` et le nom du profil notarytool dans `BIEF_NOTARY_PROFILE`. Elle signe puis soumet le paquet au service de notarisation d’Apple. [Distribution d’apps macOS](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution).

Les vérifications des fournisseurs, du budget et du premier lancement utilisent des données fictives :

~~~sh
bash Tests/check.sh
~~~
