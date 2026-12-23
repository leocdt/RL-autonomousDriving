# RL-autonomousDriving

**Une voiture apprend à conduire toute seule, par apprentissage par renforcement pur, dans des villes et des campagnes
générées par ordinateur.** Elle s'arrête aux feux rouges et aux stops, laisse passer les piétons, suit le trafic, pile quand
un enfant surgit, puis se gare en créneau, en bataille ou en épi. Aucune démonstration, aucune imitation : elle a tout appris
par essais et erreurs, sur le processeur d'un PC portable.

![Un enfant surgit sous la pluie : le modèle pile, puis repart](docs/images/anim_enfant_pluie.webp)

| S'arrêter au feu rouge | Un chevreuil traverse | Faire un créneau |
|---|---|---|
| ![Arrêt au feu rouge](docs/images/anim_feu_rouge.webp) | ![Un chevreuil traverse](docs/images/anim_chevreuil.webp) | ![Créneau](docs/images/anim_creneau.webp) |

**Sommaire** : [Résultats](#résultats) · [Essayer](#essayer) · [Comment ça marche](#comment-ça-marche) ·
[Étape par étape](#ce-quon-a-fait-étape-par-étape) · [Limites](#limites) · [Ce qu'on a appris](#ce-quon-a-appris) ·
[Reproduire](#reproduire-les-entraînements) · [Code](#organisation-du-code)

## Résultats

Tout est mesuré sur **24 cartes jamais vues à l'entraînement**, sans choisir le meilleur modèle sur ces cartes.

**Conduite** (3 entraînements indépendants, 500 trajets par scénario et par entraînement) :

| Scénario | Notre modèle (v14) | Conducteur programmé à la main | Contrôleur qui ignore les règles |
|---|---|---|---|
| Routes vides | 100 % | 100 % | 100 % |
| Feux et stops | **100 %** | 100 % | 21 % |
| Piétons | **99,9 %** | 100 % | 53 % |
| Trafic | **100 %** | 100 % | 62 % |
| **Tout à la fois** | **98,7 % ± 0,9** | 99,8 % | 9,8 % |

**Imprévus** (300 trajets par entraînement) : part des imprévus évités.

| Situation | Avant réentraînement (v10) | Après (v14) | Conducteur qui freine à fond |
|---|---|---|---|
| Enfant ou animal, freinage suffisant | 36 % | **98,7 % ± 1,8** | 100 % |
| Le même, surgi trop tard pour s'arrêter à coup sûr | 36 % | **70 % ± 2,4** | 73 % |
| Sur sol glissant | 36 % | **98,2 % ± 1,5** | 99,9 % |
| Voiture mal garée qui déborde sur la voie | 0 % | **99,0 % ± 0,6** | (freiner ne sert à rien) |

Les 36 % d'avant sont de la chance : un conducteur qui ne voit pas l'obstacle en évite déjà 34 %.

**Stationnement** (1 000 essais par ligne, deux entraînements) :

| Manœuvre | Places idéales | Parking réaliste (voisins de travers, places serrées) |
|---|---|---|
| Épi | 99,9 à 100 % | 98,5 à 98,8 % |
| Créneau | 85,8 à 86,3 % | 85,0 à 85,3 % |
| Bataille | 91,9 à 92,5 % | 82,6 à 84,1 % |

## Essayer

Il faut Python 3.11 ou plus, et Godot 4.8 pour l'affichage 3D. Les modèles entraînés sont dans le dépôt : rien à réentraîner.

```bash
git clone https://github.com/leocdt/RL-autonomousDriving.git
cd RL-autonomousDriving
python3 -m venv .venv
.venv/bin/pip install torch --index-url https://download.pytorch.org/whl/cpu
.venv/bin/pip install -e ".[dev]"

# Godot 4.8 pour Linux x86_64 (autres systèmes : https://godotengine.org/download/archive/4.8-stable/)
mkdir -p tools && cd tools
curl -LO https://github.com/godotengine/godot/releases/download/4.8-stable/Godot_v4.8-stable_linux.x86_64.zip
unzip Godot_v4.8-stable_linux.x86_64.zip && mv Godot_v4.8-stable_linux.x86_64 godot && rm Godot_v4.8-stable_linux.x86_64.zip
cd ..

./lancer.sh
```

![Menu du launcher](docs/images/launcher_menu.png)

On choisit l'épreuve (conduire, se garer, ou conduire **puis** se garer), le décor, la circulation, la foule, les imprévus,
l'heure et la météo. Le modèle conduit **en direct** ; la course est montrée telle quelle, réussie ou non.

| Touche | Effet |
|---|---|
| `E` `F` `V` `O` | **provoquer un imprévu** : enfant ou animal, voiture de devant qui pile, voiture mal garée, feu orange |
| `1` à `5` | caméras : poursuite, dessus, orbite, cinéma, conducteur |
| `L` | afficher ou masquer ce que le modèle perçoit et décide |
| `B` | **ouvrir le cerveau** : voir ses neurones, en éteindre d'un clic (`6` à `9`), puis `C` pour comparer avec le cerveau intact |
| `G` `S` | ralenti automatique sur les imprévus, son |
| `P` | garder la course pour la revoir depuis le menu |
| `N` `R` `Échap` | nouvelle course, revoir, menu |

Le panneau « décisions » montre l'effet réel de chaque cause : à chaque instant, on redemande au réseau ce qu'il ferait
**sans** le feu, **sans** les piétons ou **sans** les voitures, et on affiche la différence.

![Décisions du modèle en circulation très dense](docs/images/launcher_decisions.png)

## Comment ça marche

![Architecture](docs/images/fig_architecture.png)

**L'idée centrale : l'entraînement ne se fait pas dans la 3D.** La voiture apprend dans une simulation vue de dessus, écrite en
numpy, qui fait rouler 256 voitures en parallèle sans rien afficher. Une heure de calcul simule 1 700 à
2 000 heures de conduite. La 3D (Godot) ne fait que montrer le résultat : elle ne contient aucune logique de conduite.

### Le monde

![Cartes procédurales](docs/images/galerie_cartes.png)

Chaque carte vient d'un simple numéro : une ville (grille de rues déformée) ou une campagne (routes sinueuses), avec ses feux,
ses stops, ses passages piétons, ses limitations de vitesse et son décor. L'entraînement utilise 96 cartes, le test 24 autres.
Un calcul d'itinéraire classique (Dijkstra) joue le rôle du GPS : **le RL s'occupe du volant, de la vitesse et des règles**.
En 3D, tout est aussi généré par code : bâtiments, voitures, piétons, animaux, habitacle. Aucun modèle ni texture téléchargé.

### Ce que l'agent voit, et ce qu'il fait

- **Il voit** 112 nombres, pas une image : sa vitesse, sa position dans la voie, les 60 prochains mètres de l'itinéraire, un
  lidar de 32 rayons, le prochain feu ou stop, le prochain passage piéton, les trois piétons les plus proches, la voiture de
  devant, un éventuel obstacle surgi sur la route, l'adhérence.
- **Il décide** deux nombres toutes les 0,4 s : l'angle du volant et la vitesse visée. Une partie de la plage de vitesse
  veut dire « arrêt ».

### Ce qui le récompense

| Événement | Récompense |
|---|---|
| Avancer sur l'itinéraire, à une vitesse qui permet de s'arrêter à temps | + 0,1 par mètre |
| Respecter une règle qui imposait l'arrêt (feu rouge, stop, piéton) | + 2 |
| Arriver | + 5 |
| Trop vite, mal centré, à-coups | petites pénalités |
| Feu grillé, stop ignoré, priorité refusée, sortie de route, accrochage | − 3, fin du trajet |
| Rester bloqué sans raison | − 5, fin du trajet |
| Percuter un enfant ou un animal surgi | − 5, et plus si le choc est rapide, fin du trajet |
| Percuter un piéton sur un passage | − 10, fin du trajet |

### L'algorithme

PPO, un algorithme acteur-critique, écrit à la main en PyTorch ([`rl/ppo.py`](src/autodrive/rl/ppo.py), 500 lignes). Deux petits réseaux
(2 couches de 256 neurones) : l'un choisit l'action, l'autre estime la valeur de la situation. L'action est tirée d'une loi
Beta. L'apprentissage suit un **curriculum** : des situations courtes et faciles d'abord, puis de plus en plus complètes.

## Ce qu'on a fait, étape par étape

Le détail, avec toutes les impasses, est dans le [journal de bord](docs/journal.md).

### 1. Rouler

La première version a appris… à ne pas bouger. Un accident coûtait − 10, donc rester immobile était le plus sûr. Avec un accident
à − 3 et le blocage plus puni que l'accident, l'agent suit son itinéraire sur des cartes inconnues, **100 % d'arrivées après
15 minutes d'entraînement**.

### 2. Ajouter les règles : l'échec

Feux, stops, piétons et trafic ajoutés d'un coup : **10 % de réussite**, autant qu'un contrôleur qui ignore les règles. L'agent
avait appris à suivre une voiture, mais il ignorait totalement les feux.

### 3. Une douzaine de tentatives ratées

Horizon plus long, pénalité de vitesse, feux rouges raccourcis, départs juste devant un feu, bonus de freinage : jamais d'arrêt
fiable, et jusqu'à 64 % de feux grillés. Une pénalité mal bornée a même appris à l'agent à quitter la route exprès, pour en finir
plus vite.

Pour comprendre, on a fait conduire des **conducteurs scriptés** dans la même récompense : un qui s'arrête au rouge, un qui
ralentit, un qui fonce.

![Paysage de récompense](docs/images/fig_paysage_recompense.png)

S'arrêter rapporte bien deux fois plus. La récompense était donc correcte. Mais entre « foncer » et « ralentir », presque aucune
différence : **rien ne guidait l'agent vers l'arrêt complet**, qu'il ne découvrait jamais par hasard.

### 4. Le déblocage

Un test minimal (une situation très courte, apprise de zéro) a prouvé que PPO savait apprendre à s'arrêter. Quatre
ingrédients ensemble ont débloqué le vrai problème :

1. l'agent choisit une **vitesse visée** avec une zone « arrêt », et décide toutes les 0,4 s au lieu de 0,1 s ;
2. des **épisodes courts** qui démarrent devant un feu, puis de plus en plus loin ;
3. un **bonus immédiat** quand la règle est respectée ;
4. apprendre les feux **en même temps** que la conduite. Une politique qui sait déjà rouler vite ne découvre jamais l'arrêt.

![Taux de feux grillés selon les tentatives](docs/images/fig_feux_tentatives.png)

Les feux grillés tombent de 22-30 % à 2-4 % en un million de décisions.

### 5. Le scénario complet, et un agent qui triche

La même recette marche pour les stops, les piétons et le trafic. Trois découvertes en regardant les échecs un par un :

- **L'agent exploitait une faille.** Il s'arrêtait juste avant la zone où le stop est validé, là où attendre ne coûtait rien.
  Rendre la règle cohérente a suffi.
- **Il s'arrêtait à 17 m des feux.** Le taux de réussite ne le montrait pas, la vue 3D si. Corrigé : 2 à 3 m pour v10.
- **Il passait à l'orange.** Notre simulation l'autorisait toujours, le Code de la route non. Avec la vraie règle, plus stricte,
  les feux grillés ont disparu.

**Résultat : 98,5 % ± 0,1** dans le scénario complet (v10, 40 millions de décisions, 2 h 30 de calcul par entraînement).

### 6. Se garer

![Scènes de stationnement](docs/images/parking_scenes.png)

C'est un second réseau, avec marche arrière et un lidar de 48 rayons. En partant de loin, il ne découvrait jamais le créneau. On
l'a donc fait démarrer **au milieu de la manœuvre**, puis de plus en plus tôt : il a appris à reculer en biais, à se redresser et
à s'aligner.

### 7. La 3D et le launcher

Le monde du launcher est plus riche que celui de l'entraînement : voitures en face et aux carrefours, foule, places le long des
rues. Il a révélé deux défauts que les évaluations ne montraient pas :

- en circulation très dense, 10 % d'échecs, surtout des accrochages au pas dans les files d'attente ;
- le créneau, à 93 % dans la rue d'entraînement (6 m de large), tombait à **0 % dans une rue de 8 m**. Il avait appris par cœur
  la position du trottoir d'en face.

Pour « conduire, puis se garer », un petit superviseur programmé amène la voiture devant la place, puis passe la main du réseau
de conduite au réseau de stationnement.

### 8. Les imprévus

Un enfant ou un animal s'élance au dernier moment, sans que rien ne l'annonce. Une voiture mal garée déborde. Celle de devant
pile. La route glisse. **v10 ne faisait pas mieux que le hasard**, et c'est normal : il n'avait jamais vu ça.

Sur des trajets complets, il n'apprenait presque rien, car l'imprévu y est trop rare. Le remède a été le même que pour les feux :
90 % d'épisodes courts, lancés juste avant l'événement. Les règles déjà apprises sont restées intactes.

### 9. Des parkings réalistes

Voisins décalés, de travers ou qui débordent, voiture devant, derrière, les deux ou aucune, rue de 5,6 à 9 m de large. Après
réentraînement, le créneau réaliste passe de **31 à 85 %**.

### 10. Tout ensemble, en direct

Résultats dans le monde complet du launcher, sur des scénarios tirés à la suite, sans tri :

| Scénario | Réussite |
|---|---|
| Ville, circulation très dense, sans imprévu | 60 / 60 |
| Conduire puis créneau | 119 / 120 |
| Conduire puis épi | 59 / 60 |
| Conduire puis bataille | 56 / 60 |
| Ville, imprévus rares, pluie | 37 / 40 |
| Ville, imprévus rares, brouillard | 38 / 40 |
| Ville, imprévus fréquents | 64 / 80 (23 / 60 avec l'ancien modèle) |
| Campagne, imprévus fréquents | 63 / 80 |

![Vue conducteur : un chevreuil sur la route](docs/images/launcher_animal.png)

### 11. Ouvrir le cerveau

Le réseau de conduite a 512 neurones cachés. Que font-ils ? On a mesuré la part de chacun dans la décision quand un feu, un piéton
ou un virage apparaît. **Il s'est organisé tout seul en trois familles** : s'arrêter à une ligne (feux et stops), éviter ce qui est
devant (piétons, voitures, imprévus), tourner. Personne ne le lui a demandé, et on retrouve ces familles dans les trois
entraînements indépendants.

Pour vérifier que ces neurones sont bien la cause, on les éteint et on le laisse conduire, sur les cartes de test :

| 20 neurones éteints sur 512 | Routes vides | Feux et stops | Piétons | Imprévus |
|---|---|---|---|---|
| aucun | 99 % | 99 % | 99 % | 93 % |
| zone « feux et stops » | 99 % | **18 %** | 98 % | 39 % |
| zone « piétons, voitures, imprévus » | 99 % | 99 % | **71 %** | **5 %** |
| zone « volant » | 84 % | 81 % | 85 % | 79 % |
| 20 au hasard (témoin) | 99 % | 98 % | 98 % | 91 % |

![Zone des feux éteinte : il vise 17 km/h, intact il viserait l'arrêt](docs/images/anim_cerveau.webp)

Il n'existe pas de « neurone du feu rouge » : feux et stops partagent les mêmes. Et le volant est réparti dans tout le réseau, en
éteindre 20 neurones le gêne sans le paralyser. Dans le launcher, touche `B`, on peut éteindre une zone en pleine course.

## Limites

- **C'est une simulation simplifiée.** L'agent lit directement l'état du feu ou la position des piétons ; une vraie voiture devrait
  les percevoir. Ce modèle ne se transfère pas tel quel à un vrai véhicule.
- **Capteurs très bruités** : v10 tombe à 69 % de réussite avec des erreurs de 2 à 4 m.
- **Il freine mais n'esquive pas mieux.** Quand il est trop tard pour s'arrêter, il ne fait pas mieux qu'un freinage à fond.
- **Il reste parfois bloqué** devant un piéton immobile, quand une voiture mal garée se trouve juste derrière.
- **Bataille dans une place très étroite** : 6 % de réussite sous 2,8 m, 100 % au-delà de 3,6 m.
- **Créneau en arrivant avant la place** : 0 %. Il faut l'avoir dépassée ; le launcher le présente toujours du bon côté.
- **Arrêt au feu un peu tôt** : 5 m avant la ligne pour v14, contre 2 à 3 m pour v10.
- **La récompense contient des connaissances humaines** (zones d'arrêt, bonus de règle). Ce n'est pas de l'imitation, mais ce n'est
  pas non plus un apprentissage à partir de rien.

## Ce qu'on a appris

1. **La puissance de calcul n'était pas le problème.** Tout tient dans environ 53 heures de calcul sur un portable, échecs compris.
   Les difficultés sont venues de la formulation.
2. **Vérifier la récompense avant d'accuser l'algorithme**, en y faisant conduire des conducteurs scriptés.
3. **L'ordre d'apprentissage compte** autant que la récompense.
4. **L'agent exploite chaque incohérence des règles**, et ses erreurs révèlent les trous de la spécification.
5. **Le taux de réussite ne suffit pas** : c'est en regardant la voiture qu'on a vu les arrêts à 17 m.
6. **Un modèle ne sait gérer que ce qu'il a vu** : la largeur de rue, les files d'attente et les imprévus l'ont montré trois fois.
7. **Une seule graine ne prouve rien.** Un gain de « + 12 points » mesuré une fois n'était pas significatif avec trois entraînements.

## Reproduire les entraînements

```bash
# évaluer les modèles fournis
.venv/bin/python -m autodrive.evaluate runs/rl_v14_s1/final_14M.pt              # 5 scénarios, cartes de test
.venv/bin/python scripts/hazard_eval.py runs/rl_v14_s1/final_14M.pt             # imprévus
.venv/bin/python scripts/parking_realism_eval.py runs/park_v5_s2/final_30M.pt   # stationnement
.venv/bin/python scripts/eval_live.py route --traffic 2 --crowd 2               # monde du launcher
.venv/bin/python scripts/brain_map.py runs/rl_v14_s1/final_14M.pt               # quels neurones font quoi
.venv/bin/python scripts/brain_eval.py runs/rl_v14_s1/final_14M.pt              # conduire avec une zone éteinte
.venv/bin/python -m pytest -q                                                   # 67 tests
```

<details>
<summary><b>Commandes d'entraînement</b></summary>

```bash
# conduite v10 : 40 M de décisions, 2 h 30 sur 8 cœurs (mêmes options avec --seed 2 et 3)
.venv/bin/python -m autodrive.train --run-name rl_v10_s1 --seed 1 --dist beta --total-steps 40000000 \
    --gamma 0.99 --ent-coef 0.005 --curriculum --curriculum-start 1 --no-norm-obs \
    --env action_mode=speed --env stop_zone=0.4 --env action_repeat=4 --env speed_gain=3.0 \
    --env zone_approach=true --env obs_fine_dist=true --env yellow_rule=true

# conduite v14 : reprend un modèle déjà entraîné et ajoute les imprévus
# (le modèle publié est passé par une étape intermédiaire, v13, sans voiture mal garée ni sol glissant)
.venv/bin/python -m autodrive.train --run-name rl_v14 --init-from runs/rl_v10_s1/final_40M.pt --dist beta \
    --total-steps 25000000 --gamma 0.99 --ent-coef 0.005 --no-norm-obs --lr 0.0002 --critic-warmup 4 \
    --env action_mode=speed --env stop_zone=0.4 --env action_repeat=4 --env speed_gain=3.0 \
    --env zone_approach=true --env obs_fine_dist=true --env yellow_rule=true \
    --env obs_hazard=true --env obs_extra=true --env hazard_prob=0.8 --env hazard_start=0.9 \
    --env "hazard_gap=[40.0,180.0]" --env "hazard_brake=[3.0,8.0]" --env hazard_hard=0.2 --env hazard_parked=0.35 \
    --env lead_panic=0.015 --env oncoming=0.6 --env wet_prob=0.5 --env obs_noise=0.4 \
    --env traffic_max=5 --env ped_prob=0.6 --env traffic_prob=0.6

# stationnement : apprentissage initial, puis parkings réalistes
.venv/bin/python -m autodrive.train --env-name parking --run-name park_v2 --total-steps 40000000 --curriculum
.venv/bin/python -m autodrive.train --env-name parking --run-name park_v5 --init-from runs/park_v2/latest.pt \
    --total-steps 30000000 --lr 0.0002 --curriculum --curriculum-start 4 --env messy=0.8

# arrêt propre après 8 h, reprise possible avec --resume runs/<nom>/latest.pt
.venv/bin/python -m autodrive.train ... --max-hours 8
```
Les autres entraînements cités dans le journal ne sont pas dans le dépôt ; les évaluations finales sont dans `runs/final_eval/`.
</details>

## Organisation du code

| Dossier | Rôle |
|---|---|
| `src/autodrive/world/` | cartes procédurales : routes, voies, signalisation, décor |
| `src/autodrive/sim/` | simulation vectorisée : véhicule, lidar, piétons, trafic, imprévus, conduite, stationnement |
| `src/autodrive/rl/` | PPO, et le clonage de l'expert (simple comparaison, non utilisé par nos modèles) |
| `src/autodrive/live/` | moteur du launcher : trafic complet, foule, explication des décisions |
| `src/autodrive/` | entraînement, évaluation, conducteurs de référence, export vers la 3D |
| `viewer/` | launcher et visualiseur 3D (Godot 4), détails dans [`viewer/README.md`](viewer/README.md) |
| `scripts/`, `tests/` | mesures et figures, tests automatiques |
| `runs/` | les quatre modèles du launcher et leurs évaluations |

**Pour aller plus loin** : [journal de bord](docs/journal.md) · [recherche bibliographique](docs/recherche_rl.md) (83 références)

## Licence

[MIT](LICENSE). Projet de fin d'année, cours d'apprentissage par renforcement.
