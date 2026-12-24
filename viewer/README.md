# Launcher et visualiseur 3D (Godot 4)

Sans argument (`./lancer.sh` à la racine), un **menu** permet de choisir une épreuve : le modèle la joue
aussitôt (voir « Launcher » plus bas). Avec `--episode=...`, le visualiseur rejoue un fichier.

Rejoue en 3D les épisodes calculés par la simulation Python : conduite en ville ou à la campagne
(`export3d.py`) et stationnement en bataille, en épi ou en créneau (`export_parking3d.py`).
Le visualiseur ne contient **aucune logique de conduite** : il interpole les états enregistrés
(positions, caps, vitesses, feux, piétons). Tout est généré par code : routes, carrefours, trottoirs,
bâtiments, arbres, voitures, piétons, mobilier urbain, ciel. Aucun fichier 3D ni texture téléchargés.

![Ville](../docs/images/3d_rl_ville_jour.png)

## Lancer

Godot 4.8 est attendu dans `tools/godot` (voir « Installation » dans le [README](../README.md)). Depuis la racine du projet :

```bash
# conduite : exporter un épisode puis le rejouer
.venv/bin/python -m autodrive.export3d runs/rl_v14_s1/final_14M.pt --kind city --out viewer/data/episode.json
tools/godot --path viewer -- --episode=$PWD/viewer/data/episode.json
tools/godot --path viewer -- --episode=$PWD/viewer/data/rl_countryside.json --hour=19.5

# stationnement : la politique entraînée (runs/park_v5_s2/final_30M.pt) joue un épisode de chaque type
.venv/bin/python -m autodrive.export_parking3d --kind creneau     # -> viewer/data/parking_creneau.json
.venv/bin/python -m autodrive.export_parking3d --kind bataille
.venv/bin/python -m autodrive.export_parking3d --kind epi
tools/godot --path viewer -- --episode=$PWD/viewer/data/parking_creneau.json

tools/godot -e --path viewer        # ouvrir le projet dans l'éditeur Godot
```

Sans `--episode`, le menu du launcher s'ouvre.

## Launcher

`app.gd` lance `python -m autodrive.live` (dans `.venv`), lui envoie le scénario choisi par une connexion
locale et affiche les images au fur et à mesure. Le calcul ne garde qu'une seconde d'avance sur l'affichage :
c'est ce qui permet de provoquer un imprévu en pleine course. Le scénario est joué tel quel, sans tri. Un échec du modèle est donc montré comme les réussites.

| Argument (après `--`) | Rôle |
|---|---|
| `--lancer=mode,décor,circulation,foule,manœuvre,numéro` | course directe : `route`, `parking`, `enchaine` ou `taxi` ; `city`, `countryside` ou `highway` ; 0 à 2 ; 0 à 2 ; `creneau`, `bataille` ou `epi` ; numéro de scénario et imprévus de 0 à 2 (facultatifs) |
| `--weather=clear`, `rain` ou `fog` ; `--sound` | météo, son activé |
| `--model=new`, `prio`, `eyes` ou `old` | qui conduit : lidar, lidar et priorités négociées, caméra, ancien modèle lidar |
| `--perception=0` ou `1` | perception et décisions masquées ou affichées au départ |
| `--menu-screenshot=img.png` | image du menu, puis quitte |

`--time`, `--screenshot`, `--cam`, `--hour`, `--size`, `--bench` et `--write-movie` fonctionnent aussi avec
`--lancer`. Sans Godot : `python -m autodrive.live --out episode.json --mode enchaine --maneuver epi`.

## Galerie

| | |
|---|---|
| ![Piéton sur le passage](../docs/images/3d_rl_pieton.png) | ![Campagne, ferme et silo](../docs/images/3d_v2_campagne.png) |
| ![Ville la nuit](../docs/images/3d_rl_nuit.png) | ![Créneau : lidar et trace de la manœuvre](../docs/images/3d_v2_parking_creneau.png) |

![Stationnement en bataille, en épi, en créneau, et les 5 silhouettes de voitures](../docs/images/3d_v2_parkings.png)

## Touches

| Touche | Action |
|---|---|
| `Espace` | pause / lecture (relance depuis le début si l'épisode est fini) |
| `←` `→` | reculer / avancer de 5 s |
| `+` `−` | vitesse de lecture ×2 / ÷2 (1/8 à ×16) |
| `1` | caméra de poursuite (en stationnement, elle passe devant la voiture en marche arrière) |
| `2` | vue de dessus |
| `3`, ou glisser à la souris | orbite (molette : zoom) ; en stationnement, centrée sur la place |
| `4` | caméra cinéma : plans fixes au bord de la route, choisis là où la voiture va passer, qui changent toutes les 5 à 7 s (zoom ajusté à la distance) |
| `5` | assis à la place du conducteur, dans l'habitacle : volant relié au braquage, compteur, plan ou vue de dessus sur l'écran central, reflet dans le rétroviseur. Glisser la souris pour regarder autour, relâcher pour revenir |
| `M` | mini-carte ; en taxi : toute la région en plein écran |
| `I` | itinéraire (trait bleu) |
| `L` | perception et décisions de l'agent : lidar, éléments pris en compte, trajectoire commandée, panneau « ce qui le fait ralentir » (épisodes du launcher ; lidar seul pour les anciens épisodes de stationnement) |
| `N` | launcher : nouvelle course avec les mêmes réglages |
| `E` `F` `V` `O` | launcher : provoquer un enfant ou un animal, l'arrêt brusque de la voiture de devant, une voiture mal garée, un feu orange |
| `B` | ouvre le réseau de conduite : ses 512 neurones en direct, l'effet de chaque zone ; un clic sur une zone (ou `6` à `9`) l'éteint ou la rallume |
| `Y` | modèle caméra : affiche ou masque les deux images qu'il reçoit |
| `C` | rejoue la même course, cerveau intact |
| `G` `S` | ralenti automatique quand un imprévu surgit ; son |
| `P` | launcher : garder la course (dans `viewer/data/courses/`, à revoir depuis le menu) |
| `U` | masquer toute l'interface |
| `R` | recommencer |
| `H` | aide |
| `F2` | capture d'écran (dans le dossier utilisateur Godot, chemin affiché dans la console) |
| `Échap` | launcher : retour au menu ; sinon quitter |

## Arguments (après `--`)

| Argument | Rôle |
|---|---|
| `--episode=/chemin.json` | épisode à rejouer (chemin absolu ou `res://…`) |
| `--hour=16.5` | heure de la journée, de 0 à 24 : position du soleil, couleurs du ciel, ombres. La nuit (environ 21 h à 5 h 30) : fenêtres et vitrines allumées, lampadaires, phares, étoiles |
| `--cam=0..4` | caméra au départ : 0 poursuite, 1 dessus, 2 orbite, 3 cinéma, 4 conducteur |
| `--look=lacet,tangage` | direction du regard en vue conducteur (radians, gauche et haut positifs) |
| `--orbit=lacet,tangage,distance` | réglage de la caméra orbite (radians, radians, mètres) |
| `--target=x,y[,h]` | centre de la caméra orbite fixé en un point de la carte (coordonnées de la simulation) |
| `--speed=1` | vitesse de lecture initiale |
| `--time=12.5` | instant de départ (en s) ; la lecture est alors en pause |
| `--screenshot=img.png` | enregistre une image à l'instant `--time` puis quitte (avec `--cam`, `--size`…) |
| `--size=1600x900` | taille de la fenêtre |
| `--quit-at-end`, `--start=12`, `--end=60` | vidéo : démarrer à un instant, quitter à la fin (ou à `--end`) |

Vidéo de démonstration (Movie Maker de Godot, fichier AVI MJPEG lisible par VLC) :
`tools/godot --path viewer --write-movie docs/videos/demo.avi --fixed-fps 30 -- --episode=$PWD/viewer/data/rl_demo_city.json --quit-at-end --size=1280x720`
| `--hud=0`, `--minimap=0` | masquer l'interface ou la mini-carte |
| `--loop=1` / `--loop=0` | rejouer l'épisode en boucle, 3 s après la fin (activé par défaut en stationnement) |
| `--quality=low` | GPU modeste : ombres sur 2 cascades sans pénombre, sans SSAO ni MSAA (FXAA) |
| `--novsync`, `--bench=10` | mesure : affiche les images par seconde moyennes sur 10 s puis quitte |

Exemple de capture : `tools/godot --path viewer -- --episode=$PWD/viewer/data/rl_demo_city.json --time=22 --cam=3 --hour=18 --screenshot=/tmp/ville.png`

## Interface

- **En haut à gauche** : politique, scénario, temps, vitesse de lecture, récompense cumulée.
- **En bas à gauche** : vitesse (en rouge si elle dépasse la limite de plus de 3 km/h), panneau de
  limitation, prochain événement sur l'itinéraire avec pastille de couleur (feu vert, orange ou rouge,
  stop, passage piéton) et sa distance, puis l'événement suivant.
- **En bas à droite** : mini-carte orientée dans le sens de la marche (routes, itinéraire restant, feux
  colorés, voitures, piétons, flèche rouge de l'agent).
- **En haut au centre**, à la fin : raison de fin (arrivée, sortie de route, feu grillé, piéton percuté…).
- **Frise bleue** en bas de l'écran : avancement dans l'épisode. Dans le launcher, elle porte un repère par
  événement (feu, stop, imprévu, stationnement) : survoler pour lire, cliquer pour y aller.
- **Bilan** en fin de course (launcher) : distance, moyenne, arrêts, freinage le plus fort, imprévus évités, courbe.
- **Stationnement** : rapport (D, R ou N), distance et écart d'angle à la place visée. La place est
  encadrée en jaune pulsé, puis en vert une fois la voiture garée. La trace de la manœuvre est bleue en
  marche avant et orange en marche arrière, vive pour la partie déjà parcourue. Les feux de recul de la
  voiture s'allument en marche arrière, et les feux stop au freinage.

## Ce qui est généré

| Fichier | Contenu |
|---|---|
| `scripts/app.gd`, `launcher.gd`, `sim_link.gd` | point d'entrée, menu, lien avec la simulation Python |
| `scripts/cockpit.gd`, `cluster_panel.gd`, `parking_screen.gd` | habitacle de la vue conducteur : planche de bord, volant, sièges, combiné d'instruments, écran central, rétroviseur |
| `scripts/animal_factory.gd` | chevreuil, sanglier et renard, avec galop |
| `scripts/rain.gd`, `shaders/windshield.gdshader` | pluie ; gouttes du pare-brise effacées par les essuie-glaces |
| `scripts/car_audio.gd` | sons générés par code : moteur, roulement, pneus, pluie, clignotant |
| `scripts/report.gd` | bilan de fin de course |
| `scripts/highway_builder.gd`, `truck_factory.gd` | autoroute : chaussées, voies auxiliaires, marquage, glissières, panneaux, ponts, circulation d'en face ; semi-remorques |
| `scripts/region_builder.gd` | grande région : deux villes et une campagne (chacune par `world_builder.gd`), bretelles, ponts en relief |
| `scripts/ride_map.gd` | carte où l'on clique le passager et la destination du taxi |
| `scripts/eyes_panel.gd` | les deux images du modèle caméra, telles qu'il les reçoit |
| `scripts/perception.gd`, `decision_panel.gd` | ce que l'agent perçoit et décide (clés `lid`, `see`, `a`, `fx`) |
| `scripts/main.gd` | chargement, rejeu interpolé, caméras (poursuite, dessus, orbite, cinéma), arguments |
| `scripts/world_builder.gd` | sol, chaussée (asphalte procédural, traces d'usure), carrefours aux bordures arrondies, trottoirs dallés et bordures (ville), accotements et balises (campagne), marquages, passages piétons, lignes d'arrêt, « STOP » peint, feux, panneaux, lampadaires |
| `scripts/buildings.gd` + `shaders/building*.gdshader(inc)` | ville : immeubles haussmanniens (balcons filants, corniche, toit mansardé et lucarnes), modernes (attique en retrait), en brique, maisons de ville, tours de bureaux (mur-rideau), toits-terrasses (acrotère, édicules, clims) ; rez-de-chaussée commerçants (vitrines, enseignes, stores rayés, portes cochères), commerces sur les deux façades des immeubles d'angle. Campagne : maisons à toit à deux pans ou à croupes (volets, jardinières, cheminée, garage), granges en bardage (toit en tôle, grande porte), silos, bottes de foin, clôtures et abris de jardin. Géométrie fusionnée par tuiles de 128 m, un seul shader à 26 styles de surface (fenêtres, tuiles, zinc, tôle…), fenêtres allumées la nuit |
| `scripts/vegetation.gd` + `shaders/tree.gdshader` | 7 essences low-poly (épicéa, cyprès, pin, feuillus rond et ovale, bouleau, buisson), teinte par arbre, balancement au vent ; MultiMesh par tuile avec un niveau de détail lointain. `Buildings.build` doit être appelé avant (les arbres évitent silos et bottes de foin) |
| `scripts/car_factory.gd`, `car_body.gd` | voitures : carrosserie lissée par sections successives (capot, pare-brise incliné, coffre, passages de roue découpés), vitrages et montants, optiques, calandre, plaques, rétroviseurs, poignées, jantes à branches ; 5 silhouettes (berline, citadine, break, SUV, utilitaire) ; roues qui tournent et braquent, feux stop et de recul |
| `scripts/ped_factory.gd` | piétons articulés et variés (adultes, enfants, seniors ; coiffures, tenues, chaussures, sacs, téléphone). Marche à jambes en cinématique inverse : pied d'appui posé au sol, déroulé du talon aux orteils, foulée réglée sur la vitesse pour que les pieds ne glissent pas. À l'arrêt : transfert du poids, respiration, regards à gauche et à droite |
| `scripts/props.gd` | feux tricolores à potence avec visières et répétiteur, panneaux stop, lampadaires à crosse |
| `scripts/parking_builder.gd` | scène de stationnement : asphalte, marquage des places, terre-pleins plantés de haies ou trottoirs, voitures garées, place visée, trace, décor |
| `scripts/sky_rig.gd` + `shaders/sky.gdshader` | ciel procédural (dégradé, halo solaire, nuages, étoiles), soleil selon l'heure, brouillard, tonemapping AgX, SSAO, bloom |
| `scripts/hud.gd`, `scripts/minimap.gd` | interface et mini-carte |
| `tests/launcher_test.tscn` | test de bout en bout du launcher (code de sortie 0 si tout passe) |
| `tests/*.tscn` | scènes de test (voitures, piétons, bâtiments) : `tools/godot --path viewer res://tests/car_test.tscn` |

Performances mesurées (Radeon 680M intégrée, 1280×720, `--novsync --bench=5`, entraînements en cours
sur le CPU) : environ 100 images/s en ville, 160 à la campagne (3 400 arbres), 105 la nuit, 108 sur un
parking. La construction de la scène prend moins de 0,3 s. Launcher en ville, 1600×900, décisions affichées :
environ 85 images/s en circulation légère, 70 en dense, 55 en très dense (55 voitures, 80 piétons), et 47 en
très dense en vue conducteur (le rétroviseur redessine la scène). Sous la pluie, en dense : 57, et 51 en vue conducteur.

## Formats JSON

Coordonnées de la simulation `(x, y)` en mètres, caps en radians (sens trigonométrique). Dans Godot :
`(x, hauteur, -y)`, et `rotation.y = cap` (l'avant des objets est l'axe +X local).

### Conduite (`export3d.py`, `"version": 1`)

```text
dt, policy, scenario, reason, return, route [[x, y], ...]
frames[ {e: [x, y, cap, braquage, v, v_limite],
         c: [[id, x, y, cap, v], ...]                 autres voitures
         p: [[id, x, y, cap, marche 0/1, occupé], ...] piétons
         l: [état par approche : -1 sans feu, 0 vert, 1 orange, 2 rouge]
         r: récompense cumulée} ]
map{ kind "city" | "countryside", bounds [xmin, ymin, xmax, ymax], road_half_width, lane_width,
     roads[{pts, a, b, ra, rb, limit}], nodes[{x, y, r, kind, connectors}],
     signals[{id, kind 1 feu | 2 stop, x, y, h, px, py}], crosswalks[[x, y, h, demi_longueur]],
     decor{buildings[[x, y, w, d, h, rot, couleur]], trees[[x, y, échelle, type]], lamps[[x, y, h]]} }
```

### Stationnement (`export_parking3d.py`, `"version": 1`, `"scene": "parking"`)

```text
dt (0,1 s), policy, scenario (bataille | epi | creneau), reason (parked | collision | out_of_lot | timeout),
return, route (trajectoire [x, y] sous-échantillonnée)
frames[ {e: [x, y, cap, braquage, v, v_max], r: récompense cumulée, g: changements de sens,
          lid: [distances des 48 rayons du lidar, m]} ]
parking{ kind (0 bataille, 1 épi, 2 créneau), kind_name, bounds, goal [x, y, cap], spot (4 coins),
         cars [[cx, cy, cap, L, W]]        voitures garées = obstacles exacts de la simulation (4,6 × 1,85 m)
         walls [[cx, cy, cap, L, W]]       trottoirs / terre-pleins (obstacles de la simulation)
         deco_cars [[cx, cy, cap, L, W]]   voitures de décor hors zone simulée, jamais sur la trajectoire
         lines [[x1, y1, x2, y2]]          marquage au sol, spots (places dessinées), tol (tolérances),
         lidar {angles (rad, relatifs au cap, depuis le centre de la voiture), range (m)} }
```

### Course du launcher (`autodrive.live`, `"version": 2`)

Format « conduite », avec en plus `options` (réglages, numéro de scénario), `sense` (angles et portée du lidar,
points de l'itinéraire regardés) et, pour chaque image :

```text
w: passants des trottoirs (même format que p ; décor, non perçus par l'agent)
lid: distances du lidar ;  see: {stop [distance, type, feu], cw [distance, occupé], lead [id, écart], peds [ids]}
a: [volant, vitesse visée, vitesse conseillée] (km/h) ;  fx: km/h perdus à cause du feu ou stop, des piétons, des voitures, de l'imprévu
hz: imprévu [0 enfant, 1 animal ou 2 voiture mal garée, x, y, cap, vitesse, n°] ;  av: [évités, rencontrés]
ph: absent en conduite, 1 attente devant les places, 2 manœuvre (alors a = [volant, accélérateur], g, lid du stationnement)
```
Une course « conduire puis se garer » contient aussi `parking` (scène en repère local) avec `origin [x, y, cap]`,
`strip [x0, x1, profondeur, écart à la chaussée]` et `goal_world`.

Autoroute : `map.highway` (axe de la route, voies, entrée, sortie), `c` : [id, x, y, cap, vitesse, gabarit, clignotant, accélération] et, par image,
`hw` : {lane, n, exit, entry, passed, near [6 voisins], front, left et right : [place devant, place derrière, temps avant l'arrivée, fenêtre bonne 0/1]}.
Taxi : `map.kind` = "region" (zones, deux sens d'autoroute, ponts), `ride` (lieux, longueur), `events` [[abscisse, genre, n°]] et, par image, `go` : [étape, mètres
restants], `pax` : [x, y, cap, état du passager].

Sans clé `"scene"`, le fichier est lu comme un épisode de conduite : les anciens exports restent lisibles.

## Limites connues

- Les piétons et voitures sont interpolés entre deux images de 0,1 s. Un saut de plus de 5 m (voiture)
  ou de 3 m (piéton) n'est pas interpolé, pour éviter de traverser la carte lors d'une réapparition.
- Les voitures de la simulation sont des rectangles de 4,6 × 1,85 m. La citadine (3,95 m) paraît donc un
  peu plus courte que son emprise réelle, et le break (4,7 m) un peu plus long. Pour cette raison, ni
  l'une ni l'autre ne sert d'obstacle dans les scènes de stationnement.
- Le décor (bâtiments, arbres) vient du JSON et n'a aucune collision. La caméra orbite peut traverser
  un bâtiment. La caméra cinéma évite l'intérieur des bâtiments, mais pas les arbres.
- La nuit, chaque lampadaire porte une lumière (sans ombre, coupée au-delà de 180 m). Sur une très
  grande carte, `--quality=low` est conseillé.
