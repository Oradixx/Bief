# Du téléchargement au premier quota

Revue de parcours à partir de l’interface et de son code. Ces observations restent à confronter à une personne qui découvre l’application.

| Situation sur le Mac | Friction observée | Ce que la personne doit pouvoir faire |
| --- | --- | --- |
| Découverte depuis GitHub | Un script de compilation suppose que les outils de développement sont déjà installés. | Identifier le téléchargement macOS et savoir où retrouver M5Bar après l’ouverture. |
| Aucun client installé | Un message d’attente sous Claude ne dit pas ce qui pourrait le débloquer. | Choisir le fournisseur utilisé et accéder à son installation officielle. |
| Un client est déjà connecté | Refaire sa connexion et ressaisir son forfait retarde le premier relevé. | Utiliser la session existante et voir le premier quota disponible. |
| Le client est installé, sa session a expiré | Une absence de données peut aussi venir du réseau ou d’une version incompatible. | Voir la cause quand le client la fournit, ouvrir sa connexion et réessayer. |
| Plusieurs abonnements | Une grille de services vides masque celui qui sert au quotidien. | Choisir le fournisseur de la barre et retrouver les autres à la demande. |
| Forfait et paiement | Le nom du forfait renvoyé par un client ne révèle ni le tarif négocié ni les remises. | Renseigner volontairement le prix réellement payé. |
| Usage quotidien | Un relevé indisponible peut donner l’impression d’un quota à zéro. | Distinguer une valeur effective, un ancien relevé daté et l’absence de données. |

## Résultat dans l’application

Voici la fenêtre réelle rendue avec deux clients fictifs détectés. La détection précède toute lecture de compte. Quand une limite est disponible, un clic sur « Suivre le quota » suffit pour obtenir la jauge. L’utilisateur peut revenir à cet écran depuis le menu « Fournisseurs… ».

![Premier lancement de M5Bar avec Claude et Codex détectés](premier-lancement.png)

Pour une première séance d’observation, donner à quelqu’un le seul lien du dépôt. Lui demander d’installer M5Bar, d’afficher son quota puis de changer de fournisseur. Relever où il hésite, ce qu’il croit avoir autorisé et s’il retrouve l’application après avoir fermé sa fenêtre.
