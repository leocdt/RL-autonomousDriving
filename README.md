# autodrive : voiture autonome par apprentissage par renforcement dans un monde procédural

Projet de fin d'année (IA avancée, RL). Une voiture apprend à conduire par PPO dans des villes et
des campagnes générées procéduralement. Objectifs : respecter sa voie et les limitations, s'arrêter
aux feux rouges et pour les piétons, gérer le trafic. Bonus : se garer seule (créneau, épi, bataille).

![Cartes procédurales](docs/images/galerie_cartes.png)

## Principe

- **L'entraînement ne se fait pas dans la 3D.** Il tourne dans une simulation vue de dessus,
  vectorisée avec numpy (des centaines de voitures en parallèle, sans rendu), à environ 15 000 pas
  par seconde d'entraînement sur un portable 8 cœurs.
- L'agent reçoit des **mesures**, pas des images : lidar simulé (32 rayons), vitesse, écart à la
  voie, aperçu de l'itinéraire à venir, limitations de vitesse.
- La **3D** (Godot 4) affiche la même simulation, sans aucune logique de conduite.
- **L'itinéraire** est calculé par Dijkstra sur le graphe routier. Le RL s'occupe du volant, de
  l'accélérateur, du frein et du respect des règles.
- **Cartes d'entraînement et cartes de test séparées** (graines disjointes) : on mesure la
  généralisation sur des cartes jamais vues.

## Installation

```bash
python3 -m venv .venv
.venv/bin/pip install torch --index-url https://download.pytorch.org/whl/cpu
.venv/bin/pip install -e ".[dev]"

# Godot 4.8 (affichage 3D), Linux x86_64 ; autres systèmes : https://godotengine.org/download/archive/4.8-stable/
mkdir -p tools && cd tools
curl -LO https://github.com/godotengine/godot/releases/download/4.8-stable/Godot_v4.8-stable_linux.x86_64.zip
unzip Godot_v4.8-stable_linux.x86_64.zip && mv Godot_v4.8-stable_linux.x86_64 godot && rm Godot_v4.8-stable_linux.x86_64.zip
cd ..
./lancer.sh
```

Les quatre modèles du launcher sont dans le dépôt (`runs/`, environ 9 Mo) : rien à réentraîner pour l'essayer. Les autres
entraînements cités dans le rapport et le journal ne sont pas versionnés ;
leurs évaluations finales sont dans `runs/final_eval/`. `scripts/make_figs.py` a besoin de leurs journaux, donc du PC d'origine.

## Commandes

```bash
# --- conduite, RL pur (configuration finale) ---
.venv/bin/python -m autodrive.train --run-name rl_final --dist beta --total-steps 60000000 \
    --gamma 0.99 --ent-coef 0.005 --curriculum --curriculum-start 1 --no-norm-obs \
    --env action_mode=speed --env stop_zone=0.4 --env action_repeat=4 --env speed_gain=3.0 \
    --env zone_approach=true --env obs_fine_dist=true --env yellow_rule=true      # version finale v10

# --- stationnement (bataille, épi, créneau) ---
.venv/bin/python -m autodrive.train --env-name parking --run-name park --total-steps 40000000 --curriculum

# entraînement de nuit : arrêt propre au bout de 8 h, reprise possible
.venv/bin/python -m autodrive.train ... --max-hours 8
.venv/bin/python -m autodrive.train ... --resume runs/rl_final/latest.pt

# évaluer sur des cartes jamais vues (5 scénarios : routes vides, feux/stops, piétons, trafic, tout)
.venv/bin/python -m autodrive.evaluate runs/rl_v10_s1/final_40M.pt
.venv/bin/python -m autodrive.evaluate --baseline expert          # ou --baseline pursuit
.venv/bin/python -m autodrive.evaluate_parking runs/park_v2/latest.pt --episodes 1000

# courbes d'apprentissage, figures du rapport, tests
.venv/bin/python -m autodrive.plot runs/rl_v5_beta runs/rl_v5_beta_s2 -o comparaison.png
.venv/bin/python scripts/make_figs.py
.venv/bin/python -m pytest -q
```

Les paramètres de l'environnement se changent sans toucher au code : `--env w_lat=0.05 --env ped_prob=1.0`.
L'expérience de comparaison par imitation (hors cadre « RL pur ») reste disponible : `python -m autodrive.rl.bc`
puis `--init-from runs/bc/bc.pt`.

## Launcher 3D : regarder le modèle conduire

```bash
./lancer.sh
```
![Menu du launcher](docs/images/launcher_menu.png)

On choisit l'épreuve (conduire, se garer, ou conduire **puis** se garer), le décor, la circulation, la foule, les
imprévus, la manœuvre, le moment, la météo, le modèle (nouveau ou d'avant le réentraînement) et l'affichage des
décisions. Le modèle conduit **en direct**, sur une carte de test ; la course est montrée telle quelle, réussie ou
non. « Démonstration » enchaîne des scénarios variés tout seul.

| Pendant la course | |
|---|---|
| `E` `F` `V` `O` | **provoquer** : un enfant ou un animal surgit, la voiture de devant pile, une voiture mal garée, feu orange |
| `1` à `5` | caméras (5 : dans l'habitacle) |
| `L` `S` `G` | décisions du modèle, son, ralenti automatique sur les imprévus |
| `P` | garder la course pour la revoir depuis le menu |
| `N` `R` `Échap` | nouvelle course, revoir, menu |

- **Imprévus** (`sim/hazards.py`) : un enfant (ville) ou un animal (campagne) surgit au dernier moment, sans rien
  qui l'annonce ; la voiture de devant pile ; une voiture mal garée déborde sur la voie. Les modèles ont été
  réentraînés pour y réagir.
- **Parkings réalistes** (`messy`) : voisins décalés ou de travers, places serrées, voiture devant, derrière, les deux
  ou aucune, largeur de rue variable.
- **Météo** : sous la pluie, 30 % d'adhérence en moins et capteurs brouillés ; dans le brouillard, capteurs imprécis.
- **Deux réseaux distincts.** La conduite et le stationnement sont entraînés séparément. « Conduire, puis se garer » les enchaîne : le premier reçoit l'arrêt devant les places
  comme un stop, puis un superviseur scripté passe la main au second.
- **Trafic complet et foule** (`src/autodrive/live/`) : voitures en face et aux carrefours, piétons nombreux.
  À l'entraînement, l'agent n'a vu que des voitures devant lui et en face ; aux carrefours, les autres voitures lui laissent la priorité
  quand son feu n'est pas rouge.
- **Décisions affichées** : rayons du lidar, éléments perçus, vitesse visée, volant, et l'effet réel de chaque
  cause (on redemande sa décision au réseau sans le feu, sans les piétons ou sans les voitures).

![Décisions du modèle en circulation très dense](docs/images/launcher_decisions.png)

![Un chevreuil traverse : la voiture s'est arrêtée à temps](docs/images/launcher_animal.png)

![Un enfant surgit sous la pluie](docs/images/launcher_pluie_enfant.png)

```bash
./lancer.sh --lancer=enchaine,city,1,1,creneau,12,2 --weather=rain      # course directe, scénario n° 12
.venv/bin/python scripts/hazard_eval.py runs/rl_v14_s1/final_14M.pt     # réaction aux imprévus
.venv/bin/python scripts/parking_realism_eval.py runs/park_v5_s2/final_30M.pt
.venv/bin/python scripts/eval_live.py route --traffic 2 --crowd 2       # taux de réussite de ces scénarios
tools/godot --disable-vsync --path viewer res://tests/launcher_test.tscn                # test de bout en bout du launcher
```

## Visualiseur 3D : rejouer un épisode enregistré

Tout est généré par code : 5 modèles de voitures, piétons animés, feux sur potence, immeubles variés,
végétation, cycle jour/nuit. Détails, touches et options : [`viewer/README.md`](viewer/README.md).

```bash
# exporter un épisode de conduite (carte + trajectoires) ou de stationnement
.venv/bin/python -m autodrive.export3d runs/rl_v10_s1/final_40M.pt --kind city --require-goal --out viewer/data/rl_city.json
.venv/bin/python -m autodrive.export_parking3d --kind creneau        # bataille | epi | creneau
# le rejouer
tools/godot --path viewer -- --episode=$PWD/viewer/data/rl_demo_city.json
tools/godot --path viewer -- --episode=$PWD/viewer/data/rl_demo_city.json --hour=22     # de nuit
tools/godot --path viewer -- --episode=$PWD/viewer/data/parking_creneau.json
```
Touches : `Espace` pause, `←` `→` ±5 s, `+` `−` vitesse, `1` poursuite, `2` vue de dessus, `3` orbite,
`4` cinéma, `5` conducteur, `M` mini-carte, `L` lidar, `F2` capture.

![Agent RL pur arrêté au feu rouge](docs/images/3d_rl_feu_rouge.png)

## Organisation du code

| Module | Rôle |
|---|---|
| `world/roadnet.py` | Génération du réseau routier : ville (grille déformée) ou campagne (routes sinueuses) |
| `world/routes.py` | Voies, raccords de carrefour (Bézier), itinéraires denses avec vitesses limite et conseillée |
| `world/raster.py` | Chaussée rasterisée et champ de distance signé (SDF) |
| `world/pool.py` | Banque de cartes pré-générées, stockées à plat pour l'accès vectorisé, avec cache disque |
| `sim/vehicle.py` | Modèle bicyclette cinématique, limites de braquage et d'adhérence |
| `sim/lidar.py` | Lidar par sphere tracing sur la SDF, et contre des obstacles mobiles |
| `sim/drive_env.py` | Environnement RL vectorisé : observation, récompense, fins d'épisode |
| `rl/ppo.py` | PPO avec GAE, normalisations, bootstrap des épisodes tronqués et checkpoints |
| `world/rules.py` | Feux (phases, orange, rouge intégral), stops, passages piétons |
| `world/decor.py` | Décor procédural (immeubles, arbres, lampadaires), purement visuel |
| `sim/pedestrians.py` | Piétons scriptés (attente, intention, traversée), règle d'équité des 3 s |
| `sim/hazards.py` | Imprévus : enfant ou animal qui surgit, voiture mal garée (règles d'équité) |
| `sim/traffic.py` | Trafic IDM qui respecte feux, stops et piétons |
| `sim/parking_env.py` | Stationnement bataille, épi, créneau (géométrie exacte, marche arrière) |
| `rl/bc.py` | Clonage comportemental de l'expert (expérience de comparaison, hors RL pur) |
| `evaluate_parking.py`, `export_parking3d.py` | Évaluation et export 3D du stationnement |
| `baselines.py` | Pure pursuit et expert à règles (pure pursuit + IDM) |
| `viz/topdown.py`, `viz/parking_view.py` | Galerie de cartes, GIF d'épisodes vus de dessus |
| `export3d.py` + `viewer/` | Export JSON et visualiseur 3D Godot |
| `live/` | Launcher : trafic complet, foule, places le long des rues, enchaînement des deux politiques |

## Formulation RL (conduite)

- **Observation** (102 valeurs, 112 depuis v14 avec les imprévus et l'adhérence) : vitesse, braquage, actions précédentes ; limite et vitesse conseillée ;
  écart à la voie ; aperçu de l'itinéraire (9 points) ; lidar 32 rayons (bords, piétons, véhicules) ;
  prochaine ligne d'arrêt (distance, feu vert/orange/rouge, stop marqué ou non) ; prochain passage
  piéton (distance, occupé) ; 3 piétons les plus proches ; véhicule devant (écart, vitesses).
- **Action** : [volant, vitesse visée] dans [−1, 1], suivie par un régulateur. Toute action ≤ −0,6
  signifie « arrêt ». Décision toutes les 0,4 s.
- **Récompense** : progression (plafonnée à une vitesse sûre, nulle dans les zones d'arrêt), bonus de
  décélération dans ces zones, +2 par règle respectée (feu rouge, stop, piéton), +5 à l'arrivée,
  −3 pour une infraction ou un accident, −10 pour un piéton percuté, −5 en cas de blocage, petites
  pénalités de vitesse, d'écart et d'à-coups.
- **Curriculum** : épisodes courts devant un feu (souvent rouge), puis itinéraires complets ; même
  schéma pour les stops et les piétons ; puis le trafic ; enfin tout combiné.

L'histoire complète, y compris les nombreuses impasses, est dans `docs/journal.md`. Le rapport est
dans `docs/rapport.md`, la recherche bibliographique dans `docs/recherche_rl.md`.

## Feuille de route

- [x] **Phase 1** : simulation, génération procédurale, PPO, suivi d'itinéraire
- [x] **Phase 2** : feux, stops, passages piétons et piétons, trafic IDM, expert à règles
- [x] **Phase 3** : règles apprises en RL pur : 98,5 % ± 0,1 dans le scénario complet (3 graines), 100 % aux feux et stops
- [x] **Phase 4** : visualiseur 3D (Godot 4, tout généré par code)
- [x] **Phase 5 (bonus)** : stationnement bataille 90 %, épi 99,7 %, créneau 93 % (PPO + curriculum inversé)
- [x] **Phase 6** : launcher en direct, imprévus (98,7 % évités quand un freinage suffit), parkings réalistes, météo
