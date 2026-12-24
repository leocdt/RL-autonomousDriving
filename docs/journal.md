# Journal de bord

Notes au fil du projet : choix, problèmes rencontrés, résultats.

## 2026-12-21 : faisabilité et phase 1

### Budget de calcul
- Benchmark d'une simu de test avec le coût d'une vraie simu (lidar 32 rayons, 12 voitures IDM,
  8 piétons) et une boucle PPO complète : **~18 000 pas/s** sur le Ryzen 7 7735HS (8 cœurs).
- Références : PGDrive entraîne PPO avec au plus 10 M de pas sur des cartes procédurales.
  CaRL (CoRL 2025) atteint l'état de l'art sur CARLA avec 300 M de pas.
- Conclusion : avec des observations vectorielles, le calcul n'est pas le facteur limitant. Il le
  deviendrait si l'agent apprenait à partir des images de la caméra 3D.
- Points de contrôle fixés : simu réelle ≥ 3 000 pas/s en entraînement, suivi de voie appris en
  moins de 30 min.

### Problèmes rencontrés
1. **Trous dans la chaussée rasterisée.** Le tracé de lignes épaisses de PIL laisse des trous sur
   les polylignes denses : des points d'itinéraire se retrouvaient « hors route ». Correction :
   chaussée = cellules à moins d'une demi-largeur de l'axe (tracé fin + transformée de distance).
   Un test vérifie maintenant que tout l'itinéraire est à plus de 1,2 m du bord.
2. **L'agent apprend à ne pas bouger.** Avec une pénalité d'accident de −10 et une récompense de
   0,1 par mètre, l'agent comprend en 4 itérations que rester (presque) immobile est le plus sûr.
   Il rampait à 1 km/h pour ne pas déclencher la détection de blocage. Corrections :
   pénalité d'accident ramenée à −3 ; blocage = moins de 5 m en 20 s ; blocage (−5) plus pénalisé
   que l'accident. Résultat : 0 % → 100 % d'arrivées en 2,2 M de pas (~2,5 min) sur 16 cartes.

### Mesures
- Simu seule : ~78 000 pas/s (256 envs, 1 cœur). Entraînement PPO complet : 15 000 à 19 000 pas/s.
- Contrôleur classique (pure pursuit) : 100 % d'arrivées, 43 km/h de moyenne. L'environnement est
  donc solvable.

### Résultats phase 1 : `lane_v1` (15 M de pas, 96 cartes, ~15 min sur le portable)
Évaluation déterministe sur 24 cartes de test jamais vues, 300 épisodes (un par environnement) :

| | Pure pursuit | PPO `lane_v1` |
|---|---|---|
| Arrivées à destination | 100 % | 100 % |
| Vitesse moyenne | 42,2 km/h | 46,4 km/h |
| Temps au-dessus de la limite | 0,1 % | 7,1 % (3,0 % à plus de +10 %) |
| Écart moyen au centre de la voie | 0,09 m (p99 0,78) | 0,41 m (p99 1,52) |
| Variation moyenne du volant par pas | 0,009 | 0,079 |

L'agent généralise (100 % sur des cartes inconnues), mais il conduit moins proprement que le
contrôleur classique : il roule plus vite, dépasse parfois la limite, est moins centré et plus
saccadé. Les pénalités sont trop faibles par rapport à la progression. → essai `lane_v2`.

### `lane_v2` : pénalités renforcées (6 M de pas, ~6 min)
`--env w_overspeed=0.2 --env w_lat=0.1 --env w_comfort=0.05` (au lieu de 0,05 / 0,02 / 0,005).

| | Pure pursuit | PPO `lane_v1` | PPO `lane_v2` |
|---|---|---|---|
| Arrivées à destination | 100 % | 100 % | 99,3 % (0,7 % bloqué) |
| Vitesse moyenne | 42,2 km/h | 46,4 km/h | 43,8 km/h |
| Temps au-dessus de la limite | 0,1 % | 7,1 % | 1,3 % |
| Écart moyen au centre de la voie | 0,09 m | 0,41 m | 0,18 m |
| Variation moyenne du volant par pas | 0,009 | 0,079 | 0,046 |

Conduite nettement plus propre, au prix de 2 épisodes bloqués sur 300 (à analyser). L'entraînement
n'était pas terminé (l'écart-type de la politique baissait encore) : à relancer plus longtemps.

## 2026-12-21 (suite) : phase 2, feux, stops, piétons, trafic

### Conception
- **Signalisation** (`world/rules.py`) : feux aux carrefours de 3 branches ou plus (70 % en ville,
  35 % à la campagne). Les branches opposées sont au vert ensemble, puis 3 s d'orange et 2 s de
  rouge intégral. L'état d'un feu est une fonction analytique du temps. Les autres carrefours ont
  un stop dans la moitié des cas. Les passages piétons sont à l'entrée des carrefours, avec la
  ligne d'arrêt reculée avant le passage, ou en milieu de rue.
- **Événements le long de l'itinéraire** : chaque itinéraire porte la liste triée de ses lignes
  d'arrêt et de ses passages piétons. La simu suit un pointeur vers le prochain événement, ce qui
  garde tout vectorisé.
- **Piétons** (`sim/pedestrians.py`) : générés seulement sur les passages de l'itinéraire. Ils
  attendent, puis manifestent l'intention de traverser, puis traversent. Certains « flâneurs » ne
  traversent jamais. **Règle d'équité** : un piéton ne s'engage que si tous les véhicules qui
  arrivent sont à plus de 3 s.
- **Trafic** (`sim/traffic.py`) : véhicules IDM devant l'agent, sur son itinéraire. Ils respectent
  feux, stops et piétons, puis quittent l'itinéraire à un carrefour.
- **Nouvelles fins d'épisode** : feu rouge grillé, stop non marqué, refus de priorité à un piéton
  (−3), piéton percuté (−10), accrochage (−3). Attendre à un feu, à un stop, derrière un piéton ou
  derrière un véhicule ne compte pas comme un blocage.
- **Observation** : 99 valeurs (+ prochaine ligne d'arrêt et état du feu, passage piéton et
  occupation, 3 piétons les plus proches, véhicule devant). Le lidar voit aussi piétons et voitures.

### Garde-fou : un expert à règles
`RuleBasedDriver` = pure pursuit + IDM vers l'obstacle le plus contraignant, avec la même
observation que l'agent. S'il échoue, une règle est injouable. Il a révélé un vrai cas limite,
la **zone de dilemme** à l'orange : à 90 km/h, avec un seuil de freinage de 3 m/s², il continuait
puis franchissait la ligne au rouge. Une option légale existe toujours (freiner à 7 m/s² au-delà de
45 m, ou passer en moins de 1,8 s en deçà). C'est donc le seuil de l'expert qui a été corrigé (5 m/s²).

Évaluation sur 24 cartes de test, 200 épisodes par scénario :

| Scénario | Expert à règles | Pure pursuit (ignore les règles) |
|---|---|---|
| Routes vides | 100 % | 100 % |
| Feux et stops | 100 % | 22 % (47 % feux grillés, 31 % stops) |
| Piétons | 100 % | 50 % (48,5 % refus de priorité) |
| Trafic | 100 % | 63,5 % (36,5 % accrochages) |
| Tout | 100 % (25,6 km/h) | 9,5 % |

Débit : simu seule ~32 000 pas/s, entraînement ~13 500 pas/s.

### `urban_v1` (γ = 0,99) : plateau
L'agent apprend à conduire (sorties de route 58 % → 0,5 % en 9 M de pas), mais plafonne autour
de 15 % d'arrivées. Il roule à 40 km/h sans freiner pour les obstacles (40 % d'accrochages, 22 % de
feux grillés). Hypothèse : avec γ = 0,99 à 10 Hz, l'horizon est d'environ 10 s. Attendre 20 s à un
feu rouge rend la suite de l'itinéraire quasi invisible (0,99²⁰⁰ ≈ 0,13), alors que griller le feu
ne coûte que −3. → `urban_v2_g995` (γ = 0,995, horizon ~20 s) lancé en parallèle.

### Diagnostic par scénario de `urban_v1` (11,9 M de pas)
| Scénario | urban_v1 | Pure pursuit (ignore les règles) |
|---|---|---|
| Routes vides | 100 % | 100 % |
| Feux et stops | 21 % | 22 % |
| Piétons | 61 % | 50 % |
| Trafic seul | **94 %** | 63,5 % |
| Tout | 10 % (70 % d'accrochages) | 9,5 % |

→ L'agent a appris à **suivre un véhicule** mais **ignore totalement les feux et les stops**. Dans le
scénario complet, il percute les véhicules arrêtés aux feux rouges. Ce n'est pas un bug, puisque
l'expert lit la même observation et réussit à 100 %. C'est un problème d'exploration et
d'attribution du mérite : s'arrêter au feu demande un freinage fort et bien placé, suivi d'une
longue attente sans récompense.

### `urban_v2_g995` (γ = 0,995) : aucun effet
Même plateau que v1 à 8 M de pas (14 % d'arrivées, 21 % de feux grillés, 40 % d'accrochages).
L'horizon n'était pas le facteur limitant.

### `urban_v3_safe` : pénalité de « vitesse sûre » non bornée → effet « suicide »
Idée : récompenser la vitesse seulement jusqu'à une vitesse sûre dynamique, c'est-à-dire la limite
abaissée pour pouvoir s'arrêter à 3 m/s² avant un feu rouge, un stop, un passage occupé ou le
véhicule de devant. Tout dépassement est pénalisé à chaque pas : un signal dense au lieu d'une
sanction terminale.
Résultat : 90 à 97 % de **sorties de route**, l'agent n'apprend même plus à conduire. La pénalité
pouvait atteindre 2,8 par pas, donc percuter le trottoir tout de suite (−3, fin de l'épisode)
rapportait plus que de continuer.
**Leçon : une pénalité par pas doit rester bornée, sous la récompense que l'agent peut obtenir en
continuant.** Sinon, terminer l'épisode devient la stratégie optimale.

### `urban_v4` : vitesse sûre bornée
Pénalité = 0,03 × min(dépassement de la vitesse sûre, 4 m/s), soit au plus 0,12 par pas (la
progression rapporte ~0,14 par pas à 50 km/h). La progression n'est comptée que jusqu'à la vitesse
sûre. γ = 0,995.

### `urban_v4` : même pathologie, cause non élucidée
88 à 90 % de sorties de route à 3 M de pas. Les mesures **contredisent** l'hypothèse du « suicide »
pour v4 : le dépassement moyen de la vitesse sûre n'est que de 0,16 m/s (pénalité négligeable), et
les distributions de récompense par pas sont équivalentes avec ou sans vitesse sûre. Les sorties
ont lieu **en ligne droite**, ~10 s après le départ, par une lente dérive à droite : l'agent n'a pas
appris à garder sa voie, alors que v1 et v2 y arrivaient au même stade. La perte du critique fait un
pic (3,1) vers 0,7 M de pas puis reste dix fois plus basse que pour v2.
Hypothèse ouverte : la variance entre essais (v1 et v2 partaient de la même graine, donc corrélés).
À vérifier avec d'autres graines.

### Clonage comportemental de l'expert (`rl/bc.py`)
3 M d'exemples collectés façon DART (action de l'expert bruitée à σ = 0,2, étiquette propre),
MSE finale 0,0008. Évaluation sur cartes de test :

| Scénario | RL pur (urban_v1) | Clonage seul | Expert |
|---|---|---|---|
| Routes vides | 100 % | 100 % | 100 % |
| Feux et stops | 21 % | **96 %** | 100 % |
| Piétons | 61 % | 79 % (20 % refus de priorité) | 100 % |
| Trafic | 94 % | **100 %** | 100 % |
| Tout | 10 % | **60 %** | 100 % |

Le clonage apprend d'emblée ce que le RL pur ne trouve pas (s'arrêter aux feux). Il reste imparfait
dans le scénario complet : les erreurs s'accumulent dans des situations rares chez l'expert.

### Pistes lancées en parallèle
- `bc_ppo_v1` : PPO initialisé par le clonage (critique seul pendant 15 itérations, lr 1e-4,
  écart-type initial 0,3). Le RL doit corriger les erreurs résiduelles du clonage.
- `urban_curr_s2` : RL pur avec curriculum automatique (routes vides → feux/stops → piétons →
  trafic, passage au palier suivant selon le taux de réussite), graine 2.

### Premiers résultats de `bc_ppo_v1` (6,7 M de pas), cartes de test
| Scénario | RL pur (v1) | Clonage seul | Clonage + PPO | Expert |
|---|---|---|---|---|
| Routes vides | 100 % | 100 % | 100 % | 100 % |
| Feux et stops | 21 % | 96 % | **97 %** | 100 % |
| Piétons | 61 % | 79 % | 81 % (18 % refus de priorité) | 100 % |
| Trafic | 94 % | 100 % | **100 %** | 100 % |
| Tout | 10 % | 60 % | **86 %** | 100 % |
Le RL corrige une bonne partie des erreurs du clonage. Point faible restant : les piétons.

## Phase 5 : stationnement (`sim/parking_env.py`)
- Trois types tirés au hasard à chaque épisode : **bataille** (places de 2,6 × 5 m, entrée en marche
  avant ou arrière), **épi** (60°, marche avant), **créneau** (de 7,5 m de libre au niveau 0 à 5,6 m au
  niveau 1, voitures devant et derrière, trottoir).
- Obstacles exacts (rectangles orientés) : collisions par axes séparateurs, lidar 48 rayons par
  intersection rayon/segment. Marche arrière autorisée (±2,5 m/s).
- Réussite : immobile, à moins de 0,5 m (longitudinal) et 0,25 m (latéral) du centre de la place,
  cap à moins de 6°.
- Récompense : mise en forme par potentiel −(distance + 2 × écart de cap), +10 si garé, −5 en cas de
  collision, petite pénalité de temps et de changement de sens de marche.
- Vérifications : la pose cible n'est jamais en collision et elle est bien comptée « garée » ; le
  départ n'est jamais en collision ; ~15 000 pas/s.
- Essai court (3 M de pas, difficulté 0) : 0 % → ~70 % de places réussies. `park_v1` (40 M de pas,
  curriculum de difficulté) est lancé.

## 2026-12-21 (soir) : contrainte « RL pur »
Les TP du cours (TP6 : acteur-critique convolutif sur Atari ; TP7 : acteur-critique TurtleBot3 sous
Gazebo) sont en RL pur, avec une récompense mise en forme (progression + succès − collision). Le
clonage de l'expert n'est donc pas admis. `bc_ppo_v1` est arrêté à 14,4 M de pas (87 % d'arrivées à
l'entraînement) et gardé comme point de comparaison. Façonner la récompense reste permis : c'est même
un critère de notation du TP7.

### Espace d'actions : vitesse visée au lieu de l'accélérateur
`action_mode=speed` : l'action longitudinale fixe une vitesse visée (0 à 1,2 × la vitesse
conseillée), suivie par un régulateur proportionnel. Le volant reste entièrement appris.
- Effet immédiat sur la conduite : routes vides maîtrisées en **1,9 M de pas** (65 % d'arrivées puis
  passage au palier suivant), contre 57 % après 10,9 M avec l'accélérateur direct (`urban_curr_s2`).
- Mais au palier « feux et stops », il reste après 3 M de pas 45 % de feux grillés et 35 % de stops,
  **avec ou sans** vitesse sûre (`rl_speed_safe` et `rl_speed_plain` identiques).

### Diagnostic : l'attente au rouge est indécouvrable par exploration aléatoire
Un rouge dure ~12 s (médiane vue par l'agent), parfois 30 s. Pour découvrir que s'arrêter rapporte,
il faut viser 0 et le maintenir ~120-300 pas de suite. Le bruit gaussien de la politique ne produit
jamais ça par hasard. Et ralentir un peu ne change rien : on arrive quand même au rouge, donc aucun
gradient.

### Curriculum sur la durée du rouge (`red_scale`)
Chaque env a sa propre horloge de feux, qui avance plus vite (× 1/red_scale) quand le feu de l'agent
est rouge. Rouge médian vu par l'agent : 12,1 s à red_scale = 1, **2,9 s à 0,15**. Avec des rouges
courts, ralentir un peu suffit souvent à arriver au vert : « rouge = ralentir » devient découvrable.
Le rouge s'allonge ensuite par paliers.
Paliers : routes vides → feux (rouge × 0,15) → feux (× 0,4) → feux (durée réelle) → + stops →
+ piétons → + trafic. On passe au palier suivant quand le taux de réussite dépasse un seuil
(0,85 / 0,8 / 0,8 / 0,8 / 0,75 / 0,7).
Runs : `rl_curr_red` (λ = 0,95) et `rl_curr_red_l98` (λ = 0,98).

### Comportement réel au feu rouge (`rl_curr_red_l98`, palier 2)
Mesure sur 1 163 approches d'un feu rouge (durées réelles) : **l'agent ne s'arrête jamais
complètement** (1 % d'arrêts sous 2 km/h). Il ralentit de 27-38 km/h à ~22 km/h puis compte sur le
passage au vert : 27 % de réussite, 73 % de feux grillés. Il a appris « rouge = ralentir », pas
« rouge = s'arrêter ».
Cause : une **falaise** dans la récompense. Franchir la ligne au rouge à 20 km/h ou à 3 km/h coûte
pareil (fin d'épisode, −3). Ralentir davantage n'apporte rien tant qu'on ne s'arrête pas vraiment,
et l'arrêt complet demande de viser −1 (limite de l'intervalle) pendant plusieurs secondes.

Second problème, de mise en œuvre : la normalisation automatique des observations. Pendant un palier
où les stops sont absents, leurs entrées restent constantes et leur écart-type estimé tombe à 1e-4.
Quand les stops apparaissent, ces entrées sortent saturées à ±10. Les observations étant déjà mises
à l'échelle à la main, la normalisation est désactivée (`--no-norm-obs`).

### Zone d'arrêt dans l'espace d'actions (`stop_zone=0,4`)
Toute action longitudinale ≤ −0,6 signifie « vitesse visée = 0 » (20 % de l'intervalle). L'arrêt
complet devient atteignable par le bruit d'exploration ordinaire.
Runs : `rl_stopzone` (vitesse sûre normale) et `rl_stopzone_strong` (w_safe = 0,08, plafond 3 m/s,
soit 0,24 par pas au plus).

## Parking : diagnostic par type (`park_v1`, 16,8 M de pas, bloqué au niveau 0)
| Type | Difficulté 0 | 0,5 | 1 |
|---|---|---|---|
| Épi | 100 % | 97 % | 95 % |
| Créneau | 100 % | 47 % | 0 % (100 % de collisions) |
| Bataille | 33 % | 36 % | 41 % (55 % de temps écoulé, ~22 changements de sens) |
- **Créneau** : au niveau facile (7,5 m de place), l'agent entre **en marche avant** (0 manœuvre).
  Cette stratégie ne se transfère pas aux places plus courtes, et la marche arrière n'est jamais
  apprise.
- **Bataille** : la moitié des cibles imposaient d'entrer en marche arrière, et l'agent oscillait sans
  y parvenir.
Corrections (`park_v2`) : bataille acceptée dans les deux sens, comme dans la réalité ; **curriculum
« inversé »** (Florensa et al., 2017) : avec une probabilité 0,6 × (1 − difficulté), la voiture
démarre déjà engagée dans la manœuvre (pose tirée entre la cible et le départ, sans collision). On
apprend la fin de la manœuvre d'abord. Créneau : de 7,0 m à 5,6 m de place.

### La zone d'arrêt ne suffit pas non plus
`rl_stopzone_strong`, au palier 2 : toujours 0 à 1 % d'arrêts complets, et 61 % de feux grillés en
conduite déterministe (la politique moyenne ne réagit presque pas au rouge).
Explication retenue : **l'agent n'a jamais vécu la situation « arrêté devant un feu rouge »**. Son
critique ignore donc qu'elle vaut cher : on attend, puis on termine l'itinéraire. Le ralentissement
partiel est le seul optimum local accessible par petites modifications de la politique.

### Curriculum inversé aux feux (`event_start`)
Une partie des épisodes démarre juste avant une ligne d'arrêt de l'itinéraire. Au palier 1 : 70 %
des épisodes, de 2 à 25 m de la ligne, à moins de 0,3 × la vitesse conseillée, feu rouge dans 80 %
des cas. Mesuré : départ devant un feu dans 78 % des cas (les autres itinéraires n'en ont pas),
rouge dans 92 % d'entre eux, 13 m et 6 km/h médians. L'expert y réussit 99,8 %, donc ces départs
sont équitables. L'agent apprend d'abord qu'attendre le vert rapporte. Les départs s'éloignent
ensuite (25 → 60 → 80 m, à pleine vitesse) et deviennent minoritaires, puis les stops (aussi avec
départs proches), les piétons et le trafic arrivent.
Run : `rl_evstart`.

### Le curriculum inversé seul échoue aussi, et révèle la vraie cause
`rl_evstart`, palier 1 (70 % des départs devant un feu, rouge à 92 %) : 63 % de feux grillés, stable
pendant 3 M de pas. 88 % de ces infractions ont lieu **au feu de départ**, 3,3 s médianes après le
départ. Au rouge, à moins de 15 m, l'action longitudinale moyenne vaut **+0,37** (accélérer), et
jamais la zone d'arrêt.
**Cause : la récompense de progression.** Chaque mètre vers un feu rouge rapporte immédiatement,
attendre rapporte 0, et la sanction n'arrive qu'au franchissement. Avec le bruit des estimations
d'avantage, le gain immédiat et certain l'emporte sur la sanction différée. Le plafond de vitesse
sûre ne suffit pas : à 13 m, avec une décélération de 3 m/s², elle autorise encore 31 km/h.

### Correction de la récompense : zone d'arrêt (`stop_zone_rule`)
À moins de 40 m d'un feu rouge (ou orange franchissable), d'un stop non marqué ou d'un passage
occupé : progression comptée **0**, et pénalité de 0,02 par m/s (plafonnée à 0,15 par pas). Attendre
devient strictement préférable à avancer, et le coût de l'attente ne passe plus que par
l'actualisation des récompenses futures.
Runs : `rl_zone_ev` (avec départs devant les feux) et `rl_zone` (sans), pour isoler l'effet du
curriculum inversé.

## Parking : résolu en RL pur (`park_v2`)
Le curriculum a franchi les 10 niveaux de difficulté en ~7 M de pas. Évaluation déterministe à la
difficulté maximale, départs normaux (sans départ proche), 600 épisodes :
| Type | Réussite | Collisions | Changements de sens | Durée médiane |
|---|---|---|---|---|
| Bataille | 91 % | 7 % | 1,6 | 7 s |
| Créneau (5,6 m de place) | 87 % | 12 % | 5,1 | 10 s |
| Épi | 99 % | 1 % | 0,1 | 6 s |
Le créneau se fait avec ~5 changements de sens : une vraie manœuvre en marche arrière, apprise grâce
aux départs proches de la cible.

### La zone d'arrêt seule ne suffit pas : c'est l'optimisation qui bloque
`rl_zone_ev` et `rl_zone`, après 1,5 M de pas au palier 1 : toujours ~55-64 % de feux grillés, et
au rouge l'action moyenne vaut +0,83 (accélérer).
**Vérification de la récompense** avec deux conducteurs scriptés (même volant, même vitesse) :
| | Retour moyen | Retour actualisé (γ = 0,995) | Issues |
|---|---|---|---|
| Attend au rouge | 37,8 | **10,8** | 99 % d'arrivées |
| Ignore le rouge | 13,7 | 3,9 | 67 % de feux grillés |
La récompense favorise nettement l'attente, et l'agent se comporte comme « ignore le rouge ».
Environnement et récompense sont donc corrects : le blocage vient de l'optimisation.

Diagnostic dans les statistiques de PPO :
1. **L'écart-type d'exploration fond** de 0,6 à 0,24 (bonus d'entropie nul, écart-type commun à tous
   les états). Viser la zone d'arrêt depuis une moyenne de +0,8 devient impossible.
2. **Attribution du mérite** : à 10 Hz, une action ne change la vitesse que de quelques dixièmes de
   m/s. S'arrêter ou non au feu dépend de dizaines d'actions consécutives, donc l'avantage propre à
   une action est noyé dans le bruit.

### Répétition d'action et bonus d'entropie
- `action_repeat=4` : l'agent décide toutes les 0,4 s (le « frame skip » d'Atari, comme dans le
  TP6). Une décision change maintenant la vitesse de façon visible.
- `ent_coef=0,005` (le TP7 utilise 0,01·H), régulateur de vitesse plus réactif (`speed_gain=3`),
  γ = 0,99 par décision (horizon ~40 s).
Runs : `rl_rep4_ev` (avec départs devant les feux) et `rl_rep4` (sans).

### Répétition ×4 + entropie : toujours pas d'arrêt (54-61 % de feux grillés après ~1 M de décisions)

### Paysage de récompense mesuré avec des conducteurs scriptés (palier feux, répétition ×4)
| Conducteur au rouge (< 30 m) | Ancienne zone (pénalité 0,02/m/s) | Nouvelle zone (bonus de décélération) |
|---|---|---|
| S'arrête | 20,3 (99 % d'arrivées) | **21,5** |
| Ralentit (vitesse visée 30 %) | 9,7 (61 % de feux grillés) | 12,0 |
| Ignore le rouge | 8,2 (66 % de feux grillés) | 10,1 |
J'avais soupçonné un piège : avec la pénalité de vitesse dans la zone, ralentir sans s'arrêter aurait
coûté plus cher que foncer. **La mesure ne le confirme pas en moyenne.** Le vrai problème est que le
paysage est presque **plat entre « foncer » et « ralentir »** (+1,5), avec une falaise à l'arrêt
complet (+12) : PPO n'a pas de pente à suivre.

### Bonus de décélération dans la zone (`w_zone_decel = 0,1`)
Dans la zone d'arrêt : +0,1 par m/s perdu, −0,1 par m/s gagné, et plus de pénalité de vitesse. La
somme sur un passage dans la zone ne dépend que des vitesses d'entrée et de sortie (pas
d'exploitation possible en oscillant). Chaque décision qui ralentit est récompensée immédiatement :
le signal est attribuable à l'action, quelle que soit l'issue finale.
Runs : `rl_decel` (gaussienne) et `rl_decel_beta` (loi Beta, bornée, comme CaRL).

### Bonus de décélération seul : pas d'effet (62-63 % de feux grillés, gaussienne comme Beta)

### Test minimal décisif : PPO **sait** apprendre à s'arrêter
Tâche minimale : chaque épisode démarre devant un feu (rouge à 80 %) et se termine dès la première
ligne franchie légalement (+5) ou en infraction (`end_after_event`). Résultat : feux grillés
**21 % → 5 % → 0 %** en 0,8 M de décisions, 91 % de réussite. L'écart-type d'exploration monte même
(0,6 → 1,1) grâce au bonus d'entropie.
→ Environnement, observation et PPO fonctionnent. Ce qui manque dans la tâche complète, c'est une
**récompense immédiate pour le franchissement légal**. Dans un itinéraire entier, le bénéfice de
l'attente n'arrive que sous forme de progression future, actualisée et bruitée.

### Bonus « règle respectée » (`r_rule_ok = +2`) et curriculum par épisodes courts
- +2 quand une ligne est franchie légalement alors qu'un arrêt était exigé (feu rouge, orange
  franchissable, stop), ou quand un passage piéton occupé a été laissé libre. Attendre exprès le rouge
  pour toucher le bonus ne paie pas : un cycle d'attente coûte bien plus que 2 en progression
  actualisée.
- Curriculum : routes vides → feux en épisodes courts (départ proche et lent, puis lointain et lancé)
  → feux sur itinéraires complets → stops en épisodes courts → stops sur itinéraires complets →
  piétons → trafic.
- Retours scriptés au palier « feux, épisodes courts » : s'arrête 12,4 / ralentit 6,7 / ignore 5,5.
Runs : `rl_rule` (gaussienne) et `rl_rule_beta` (Beta).

### Recherche bibliographique (`docs/recherche_rl.md`)
Roach (ICCV 2021) a rencontré le même optimum local avec PPO + gaussienne + entropie. Il s'en sort
avec une loi Beta, une vitesse désirée qui tombe linéairement à 0 devant un feu rouge, une pénalité
d'infraction proportionnelle à la vitesse, et une perte d'exploration avant les infractions. CaRL
(CoRL 2025) s'en passe, grâce à une loi Beta, 300 M d'échantillons et de gros lots. Pistes non encore
testées : curriculum sur le temps restant avant le vert avec un critique asymétrique, pénalité
d'infraction −3 − 0,3·v.

### La politique pré-entraînée à rouler vite est un mauvais point de départ
`rl_rule` (routes vides puis feux en épisodes courts) : 62 % de feux grillés au palier 1, alors que la
même tâche apprise **de zéro** (test minimal) atteignait 0 %. La politique issue des routes vides
roule vite, et comme le paysage est plat entre « foncer » et « ralentir », elle n'en sort pas. Partie
de zéro, la politique explore naturellement les basses vitesses et découvre l'arrêt.
**→ Il faut apprendre les feux en même temps que la conduite, pas après** (`--curriculum-start 1`).

### Feux appris en RL pur (`rl_l1_*`, curriculum démarrant au palier « feux, épisodes courts »)
| Run | Feux grillés au début → après 1,1 M de décisions | Réussite |
|---|---|---|
| Gaussienne, graine 1 | 22 % → 2 % | 86 % |
| Gaussienne, graine 2 | 26 % → 2 % | 85 % |
| Beta | 30 % → 4 % (palier suivant atteint) | 93 % |
Reproductible sur deux graines.

### Équité des départs devant un événement
Certains départs plaçaient la voiture à 2 m d'un feu rouge ou d'un passage occupé, en roulant vite :
c'est injouable (l'expert faisait 2 % de refus de priorité). La vitesse de départ est maintenant
plafonnée à √(2 × 3 m/s² × distance). L'expert fait 100 % aux paliers 2 et 4, et 99,3 % au palier 6.

### Piétons : même méthode
Départs devant un passage piéton occupé (`event_cw`) : un piéton déjà engagé (60 %) ou sur le point
de l'être. Épisodes courts, puis itinéraires complets. Expert : 96 % → 99 % après correction de
l'équité ; un conducteur qui ignore les piétons : 26 % de réussite.

### Configuration finale de la conduite (runs `rl_v5_s1`, `rl_v5_s2`, `rl_v5_beta`)
- Action : [volant, vitesse visée], zone d'arrêt (action ≤ −0,6 → 0), répétition ×4 (décision toutes
  les 0,4 s), régulateur de vitesse de gain 3/s.
- PPO : γ = 0,99 par décision, λ = 0,95, entropie 0,005, observations non normalisées (déjà mises à
  l'échelle), lr 3e-4.
- Récompense : progression (plafonnée à la vitesse sûre, nulle dans les zones d'arrêt), pénalités de
  vitesse, d'écart et d'à-coups, bonus de décélération dans les zones d'arrêt, +2 par règle
  respectée, +5 arrivée, −3 infraction ou accident, −10 piéton percuté, −5 blocage.
- Curriculum : feux en épisodes courts (proche/lent puis loin/lancé) → feux sur itinéraires complets →
  stops en épisodes courts → itinéraires complets → piétons en épisodes courts → itinéraires complets
  → trafic → tout, sans départ particulier.

## Parking : évaluation finale (`park_v2`, 40 M de pas, 1 000 épisodes par type, déterministe)
| Type | Difficulté 0,5 | Difficulté 1 (créneau de 5,6 m) | Changements de sens | Durée |
|---|---|---|---|---|
| Bataille | 89,1 % | **90,4 %** (7,7 % de collisions) | 0,3 | 6 s |
| Épi | 100 % | **99,7 %** | 0 | 6 s |
| Créneau | 99,9 % | **93,1 %** (6,8 % de collisions) | 4,0 | 8 s |
GIF : `docs/images/parking_{bataille,epi,creneau}.gif`. Le créneau est une vraie manœuvre :
marche arrière en biais, marche avant pour se redresser, marche arrière pour s'aligner.
Comparaison avec la littérature (`recherche_rl.md`) : les bases PPO publiées par HOPE font 93 % en
bataille et 74 % en créneau. Nous sommes dans cet ordre de grandeur, sous les méthodes hybrides avec
planificateur (97-100 %), qui ne sont pas du RL pur.

### Évaluation intermédiaire de `rl_v5_beta` (2,6 M de décisions, palier 6 = piétons), cartes de test
| Scénario | Réussite | Échecs principaux |
|---|---|---|
| Routes vides | 100 % | |
| Feux et stops | 56 % | 28 % de temps écoulé, 12 % de blocages, 3 % de feux grillés, 1 % de stops |
| Piétons | 61 % | 39 % de refus de priorité (palier en cours) |
| Trafic | 84 % | 16 % d'accrochages (jamais entraîné) |
| Tout | 33 % | |
**Les règles des feux et des stops sont respectées, mais l'agent reste bloqué aux stops.** 86 % du temps
passé à l'arrêt l'est devant un stop « non marqué ». L'agent s'arrête à 5,2 m de la ligne en médiane
(quantiles 10-90 % : 4,3-6,9 m), juste hors de la fenêtre de 4 m exigée par la règle. Il attend alors
indéfiniment. C'était une règle trop stricte pour notre simulation simplifiée (l'agent apprend
« s'arrêter », comme au feu rouge, où l'endroit exact importe peu). Fenêtre élargie à 8 m
(`stop_window`). Les trois runs reprennent depuis leur dernier checkpoint (`--resume`).

## 2026-12-21 ~20h : **le RL pur réussit le scénario complet**
`rl_v5_beta` (loi Beta) a franchi tous les paliers et atteint le dernier (tout combiné, sans départ
particulier) en ~4,4 M de décisions. Évaluation déterministe à 6,5 M de décisions, 24 cartes de test
jamais vues, 200 épisodes par scénario, conditions normales (`EVAL_OVERRIDES`) :
| Scénario | RL pur v1 | **RL pur final** | Clonage + PPO | Expert |
|---|---|---|---|---|
| Routes vides | 100 % | **100 %** (40,9 km/h) | 100 % | 100 % |
| Feux et stops | 21 % | **91,5 %** (5,5 % de temps écoulé, 1,5 % de stops, 1,5 % de feux) | 97 % | 100 % |
| Piétons | 61 % | **91,5 %** (8,5 % de refus de priorité) | 81 % | 100 % |
| Trafic | 94 % | **99,5 %** | 100 % | 100 % |
| Tout | 10 % | **82 %** (9,5 % d'accrochages, 2 % chacun pour les feux, les stops et les piétons) | 86 % | 100 % |
Les gaussiennes (`rl_v5_s1`, `rl_v5_s2`) plafonnent au palier « piétons, épisodes courts » (~20 %
de refus de priorité après 2,5 M de décisions). La Beta le passe en ~1 M. `rl_v5_s2` est remplacé par
une seconde graine Beta (`rl_v5_beta_s2`) pour vérifier la reproductibilité.

### Analyse des accrochages du scénario complet (`rl_v5_beta`, 101 cas)
| Instant | Vitesse de l'agent | Vitesse du véhicule devant | Écart |
|---|---|---|---|
| 3,2 s avant le choc | 15 km/h | 1 km/h (presque arrêté) | 17,2 m |
| Juste avant le choc | 26 km/h | 7 km/h | 1,7 m |
Dans 87 % des cas, il n'y a aucun événement devant l'agent : c'est **une file qui redémarre** (le
véhicule de devant s'était arrêté à un feu, un stop ou pour un piéton). L'agent accélère franchement
derrière une voiture qui repart lentement (IDM, ≤ 1,5 m/s²). Le véhicule était bien visible dans
l'observation (100 % des cas). Dans le scénario « trafic » seul, les arrêts du trafic sont rares, d'où
seulement 0,5 % d'accrochages.
→ `rl_v6_beta` : un véhicule arrêté ou lent (< 2 m/s) à moins de 25 m devant est traité comme une
zone d'arrêt (progression nulle, bonus de décélération), de façon cohérente avec les feux
(`lead_zone`). `rl_v5_s1` (gaussienne, bloquée au palier piétons) est arrêté pour libérer le
processeur.

### Évaluation de `rl_v5_beta` à 10 M de décisions (cartes de test, 200 épisodes par scénario)
| Scénario | Réussite | Échecs principaux |
|---|---|---|
| Routes vides | 100 % | |
| Feux et stops | 83,5 % | 11 % de temps écoulé, 3,5 % de feux grillés, 2 % de blocages |
| Piétons | **99,5 %** | 0,5 % de refus de priorité |
| Trafic | **100 %** | |
| Tout | 84 % | 6,5 % de blocages, 5,5 % de temps écoulé, 2,5 % de feux, **0 % d'accrochage** |
Les accrochages (9,5 % à 6,5 M) ont disparu avec le seul entraînement supplémentaire.

### L'agent exploite l'incohérence de la règle du stop (deuxième fois)
Après l'élargissement de la fenêtre de validation du stop à 8 m, l'agent s'arrête maintenant à
**8,5 m** de la ligne (quantiles 10-90 % : 8,0-9,2 m), à nouveau juste hors de la fenêtre. La cause
est une incohérence de ma règle : l'attente était tolérée (pas de pénalité de blocage) jusqu'à
fenêtre + 2 m, alors que l'arrêt n'était validé qu'en deçà de la fenêtre. Dans cette bande de 2 m,
l'agent peut attendre indéfiniment sans être pénalisé, jusqu'au temps limite.
**Correction de fond : la zone d'attente tolérée est exactement la zone de validation** (12 m).
Au-delà, la pénalité de blocage s'applique. C'est un bel exemple de « reward hacking » : l'agent
trouve et exploite les interstices de la spécification. Les trois runs reprennent depuis leur
dernier checkpoint. Le checkpoint évalué ci-dessus est conservé dans `best_10M_window8.pt`.

## 2026-12-21 ~21h15 : **97,5 % en RL pur dans le scénario complet**
Après l'alignement de la règle du stop (attente tolérée = fenêtre de validation = 12 m) :
évaluation déterministe, 24 cartes de test jamais vues, 200 épisodes par scénario.
| Scénario | `rl_v5_beta` graine 1 (15,9 M décisions) | `rl_v5_beta_s2` graine 2 (9 M) | `rl_v6_beta` (+ file, 8,6 M) | Expert |
|---|---|---|---|---|
| Routes vides | 100 % (41 km/h) | 100 % | 100 % | 100 % |
| Feux et stops | **97,5 %** (2,5 % de feux) | 99 % | 97 % | 100 % |
| Piétons | **98 %** (2 % de refus de priorité) | 95 % | 91,5 % | 100 % |
| Trafic | **100 %** | 100 % | 100 % | 100 % |
| Tout | **97,5 %** (1 % piétons, 1 % accrochages, 0,5 % feux ; 26 km/h) | 93 % (6 % de blocages) | 94 % | 100 % (25,6 km/h) |
Pour mémoire : RL pur v1 10 %, clonage + PPO 86 %. La vitesse moyenne du RL dans le scénario
complet (26,4 km/h) est comparable à celle de l'expert (25,6 km/h). La seconde graine confirme la
reproductibilité (93 % avec moins d'entraînement). La zone « file » de v6 n'apporte pas de gain net
à ce stade.

### Qualité de comportement : l'agent s'arrête trop loin des feux
Les captures 3D de l'épisode de démonstration (`scripts/pick_demo_episode.py` : épisode réussi avec
arrêt au rouge, piétons engagés et trafic) montrent l'agent arrêté à 28 m d'un feu rouge. Mesure
(`scripts/stop_distance.py`, `final_16M.pt`) : arrêt au rouge à **17 m médians** de la ligne
(quantiles 10-90 % : 9,9-21,4 m). C'est légal mais peu naturel. Cause : dans la zone d'arrêt, la
progression ne rapporte rien, donc rien n'incite à s'approcher.
Correction (`zone_approach`) : dans la zone, la progression rapporte à nouveau, mais seulement
jusqu'à la vitesse qui permet de s'arrêter à 2 m de la ligne avec 1,5 m/s². S'approcher lentement
jusqu'à la ligne devient payant. Appliqué par **affinage** de `final_16M.pt` (palier final, lr 1e-4,
critique seul pendant 5 itérations) : `rl_v7_approach`. `rl_v6_beta` est arrêté (pas de gain net).

### Nature des feux grillés restants (`final_16M.pt`, scénario « feux et stops », 76 cas)
Au moment du franchissement, le feu était rouge depuis **0,7 s en médiane**. 64 % des cas ont lieu
moins de 1 s après le passage au rouge, **99 % moins de 2 s après**. Vitesse médiane : 24 km/h.
→ Ce ne sont pas des refus du rouge mais des **erreurs de dilemme à l'orange** : l'agent s'engage à
l'orange alors qu'il aurait pu s'arrêter (à 24 km/h, il faut 4,4 m à 5 m/s²) et franchit la ligne
juste après le rouge. Erreur de jugement fine, pas d'ignorance de la règle.

### Affinage `zone_approach` (`rl_v7_approach`) : premiers effets
Après 2,6 M de décisions, distance d'arrêt au rouge **17,0 → 11,7 m médians** (10 % : 9,9 → 5,6 m),
sans baisse du taux de réussite à l'entraînement (93 %).

## Évaluation finale v5 (500 épisodes par scénario, 24 cartes de test, déterministe)
`rl_v5_beta/final.pt` (graine 1, ~22 M de décisions) et `rl_v5_beta_s2/final.pt` (graine 2, ~15 M).
| Scénario | v5 graine 1 | v5 graine 2 | Expert à règles | Pure pursuit |
|---|---|---|---|---|
| Routes vides | 100 % | 100 % | 100 % | 100 % |
| Feux et stops | 96,6 % | 95,8 % | 100 % | 22,8 % |
| Piétons | 99,6 % | 98,4 % | 100 % | 52,6 % |
| Trafic | 100 % | 100 % | 100 % | 61,6 % |
| **Tout** | **95,4 %** | **93,0 %** | 99,8 % | 9,0 % |
Échecs restants (tout, graine 1) : 2 % de refus de priorité, 1,8 % de feux (dilemme orange), 0,8 % de blocages.

Qualité de conduite (scénario « tout », `scripts/eval_quality.py`) :
| | v5 graine 1 | v5 graine 2 | Expert | Pure pursuit |
|---|---|---|---|---|
| Temps au-dessus de la limite | 0 % | 0 % | 0,6 % | 0 % |
| Écart moyen à la voie (p99) | 0,13 m (0,51) | 0,11 m (0,48) | 0,06 m (0,75) | 0,07 m (0,67) |
| Vitesse de volant moyenne | 0,040 rad/s | 0,037 rad/s | 0,018 rad/s | 0,023 rad/s |
| À-coups moyens | 2,1 m/s³ | 2,0 m/s³ | 1,2 m/s³ | 4,6 m/s³ |
| Vitesse en mouvement | 30,0 km/h | 29,3 km/h | 28,8 km/h | 42,8 km/h |
(Les distances d'arrêt au rouge mesurées dans « tout » incluent les attentes dans une file ; la
mesure propre est faite dans « feux et stops » avec `scripts/stop_distance.py`.)

### Version définitive v8 (en cours)
Entraînée de zéro avec `zone_approach` (s'approcher de la ligne) et `obs_fine_dist` (3 entrées
exp(−d/10) pour la ligne d'arrêt, le passage piéton et le véhicule devant), deux graines
(`rl_v8_s1`, `rl_v8_s2`).

### v8 à ~9 M de décisions (cartes de test, 200 épisodes par scénario)
| Scénario | `rl_v8_s1` | `rl_v8_s2` |
|---|---|---|
| Routes vides | 100 % | 100 % |
| Feux et stops | 96,5 % | 95,5 % |
| Piétons | 96,5 % | 98 % |
| Trafic | 100 % | 100 % |
| **Tout** | **98,0 %** | **96,5 %** |
Distance d'arrêt au rouge (feux et stops) : 7,8 m (graine 1) et 8,6 m (graine 2) en médiane, contre
17 m pour v5. Dernier palier atteint en ~5,7 M de décisions (plus vite que v5). Les deux graines
dépassent 96 % dans le scénario complet : **v8 est la version définitive**. Elle continue de
s'entraîner (objectif : 60 M de décisions).
`rl_v7_approach` (affinage de v5 avec `zone_approach`) : 96 % dans le scénario complet, distance
d'arrêt 9,2 m. Branche de comparaison, supplantée par v8.

### Parking : affinage centré sur la bataille (`park_v3_bataille`, 15 M de pas)
Bataille présente dans 50 % des épisodes, difficulté 1, lr 1e-4, depuis `park_v2`. Sur 1 000 épisodes
par type : bataille 89,8 % (v2 : 90,4 %), épi 99,8 % (99,7 %), créneau 94,9 % (93,1 %). **Pas de gain
sur la bataille** (écart dans la marge statistique d'environ ±1 point). Le facteur limitant semble
géométrique : l'agent entre toujours en marche avant (0,3 changement de sens) dans une place de
2,6 m depuis une allée de 7 m, et accroche parfois la voiture voisine (8,5 % de collisions). Piste
non testée : pousser l'entrée en marche arrière, plus facile géométriquement. `park_v2` reste la
référence.

## Évaluation finale de la version définitive v8 (`final_24M.pt`, ~24 M de décisions)
`scripts/final_eval.py` : 500 épisodes par scénario sur 24 cartes de test, 200 sur 24 cartes
d'entraînement, scénario complet par type de carte, qualité de conduite. Détails dans
`runs/final_eval/v8_s{1,2}.md`.
| Scénario | v8 graine 1 | v8 graine 2 | Expert |
|---|---|---|---|
| Routes vides | 100 % | 100 % | 100 % |
| Feux et stops | 96,6 % (6,4 infr./100 km) | 97,6 % (4,5) | 100 % |
| Piétons | 99,8 % | 99,2 % | 100 % |
| Trafic | 100 % | 100 % | 100 % |
| **Tout** | **96,0 %** (7,6 infr./100 km) | **97,2 %** (5,3) | 99,8 % |
| Tout, cartes d'entraînement | 97,5 % | 96,5 % | — |
| Tout, ville / campagne | 93,7 % / 97,7 % | 94,3 % / 98,0 % | — |
- **Pas d'écart de généralisation** : les cartes jamais vues donnent les mêmes résultats que les
  cartes d'entraînement. C'est l'effet de la génération procédurale (96 cartes d'entraînement).
- La ville est plus difficile (plus de feux, piétons et trafic). Échecs restants : feux grillés
  (dilemme orange) et refus de priorité, autour de 1-3 %.
- Qualité (tout) : jamais au-dessus de la limite, écart moyen à la voie 0,09-0,11 m, à-coups
  ~2,1 m/s³ (expert 1,2), 30 km/h en mouvement. Distance d'arrêt au rouge : 6,6 m (graine 1) et
  8,2 m (graine 2) en médiane (v5 : 17 m).
- Troisième graine (`rl_v8_s3`) : dernier palier atteint vers 5,7 M de décisions, 94 % de réussite à
  l'entraînement. La reproductibilité tient sur trois graines.
Démonstrations : `viewer/data/rl_demo_city.json` (arrêt au rouge, piéton, trafic) et
`rl_countryside.json`, captures `docs/images/3d_rl_*.png`, GIF `docs/images/rl_final_vue_dessus.gif`.

## Erratum (vérification croisée avec les `log.csv` et les checkpoints)
Certains chiffres notés à la volée ci-dessus étaient approximatifs. Valeurs vérifiées :
- `rl_v8_s3` atteint le dernier palier à **4,9 M** de décisions (et non 5,7 M). Réussite à
  l'entraînement : ~83 % vers 5,7 M, 92-93 % entre 7 et 10 M, ~95 % à 12,6 M.
- v8 atteint le dernier palier en 4,6 M (graine 1) et 4,4 M (graine 2) de décisions, contre 4,7 M pour
  v5 : **même vitesse**, et non « plus vite que v5 ».
- Les checkpoints `rl_v5_beta/final.pt` et `rl_v5_beta_s2/final.pt` contiennent **25,0 M** et
  **18,0 M** de décisions (et non ~22 M et ~15 M). `final_16M.pt` contient 17,1 M de décisions.
- La Beta v5 franchit le palier « piétons, épisodes courts » en ~1,5 M de décisions (et non ~1 M).

### Troisième graine v8, évaluation complète (`rl_v8_s3/final_24M.pt`, 23,8 M de décisions)
Tout : **96,4 %** (entraînement 96,5 %), feux et stops 97,8 %, piétons 99,0 %, trafic et routes vides
100 % ; ville 94,7 %, campagne 97,7 % ; 6,9 infractions pour 100 km ; arrêt au rouge à **4,5 m**
médians (quantiles 10-90 % : 3,2-5,6 m).
**Sur trois graines indépendantes : 96,5 % ± 0,6 dans le scénario complet.**

### v9 (`obs_light_timer` : temps écoulé depuis le changement d'état du feu), en cours
À 16 M de décisions : 94-96 % de réussite à l'entraînement, 3-4 % de feux grillés. Pas de gain
visible par rapport à v8 à ce stade (évaluation déterministe à venir).

### Parking `park_v4_reverse` (bataille en marche arrière uniquement), en cours
Bloqué au niveau 0 (~71 %) après 5 M de pas : l'entrée en marche arrière reste plus difficile à
découvrir, même avec les départs proches.

### v9 (temps écoulé depuis le changement du feu) : **pas de gain**
Évaluation complète à 23,8 M de décisions : tout 97,0 % / 96,0 % (moyenne 96,5 %, comme v8),
feux et stops 97,2 % / 97,6 % (2,2-2,8 % de feux grillés, comme v8), arrêt au rouge à 5,6-5,8 m.
Donner l'âge de la phase du feu ne règle pas le dilemme à l'orange. v8 reste la version de
référence, plus simple.

### Le vrai problème : ma règle de l'orange était trop permissive
Dans la simulation, franchir à l'orange était toujours gratuit : l'agent « tente sa chance » et
finit parfois au rouge. Or le Code de la route (art. R412-31) impose l'arrêt à l'orange, sauf si l'on
ne peut plus s'arrêter en sécurité. **Règle ajoutée (`yellow_rule`)** : si, au passage à l'orange,
l'arrêt était possible (freinage ≤ 5 m/s², marge 0,5 m), franchir la ligne à l'orange ou au rouge
est une infraction (`yellow_light`, −3, fin d'épisode). C'est le critère qu'applique déjà l'expert :
99,9 % de réussite avec la règle, qui est donc équitable.
**Référence** : v8 jugée avec cette règle (qu'elle n'a jamais apprise), 500 épisodes par scénario :
| | v8 graine 1 | v8 graine 2 |
|---|---|---|
| Feux et stops | 93,0 % (3,8 % d'orange, 3,2 % de rouge) | 94,2 % (3,4 % d'orange, 2,4 % de rouge) |
| Tout | 91,2 % (5,2 % d'orange) | 92,0 % (5,8 % d'orange) |
→ `rl_v10_s1` et `rl_v10_s2` : v8 + `yellow_rule`, entraînées de zéro.

### Parking `park_v4_reverse` (bataille en marche arrière uniquement) : échec
Après 28 M de pas, le curriculum reste bloqué au niveau 3 (77 %). Par type : épi 100 %, créneau 99 %
à la difficulté 0,3, mais **bataille en marche arrière 24 %**, avec 76 % de temps écoulé et ~25
changements de sens par épisode. L'agent oscille d'avant en arrière, comme `park_v1`, malgré les
départs proches. Hypothèse : la mise en forme par potentiel −(distance + 2 × écart de cap) crée un
optimum local pour cette manœuvre, qui demande de dépasser la place puis de reculer en braquant.
Piste : un potentiel fondé sur la longueur d'un chemin de Reeds-Shepp, la distance naturelle pour
un véhicule non holonome. Arrêté ; `park_v2` reste la référence.

## 2026-12-22 ~00h45 : **v10, la règle de l'orange supprime le dilemme**
Évaluation rapide à ~11 M de décisions (200 épisodes par scénario, cartes de test, AVEC la règle de
l'orange, plus stricte que celle de v8) :
| Scénario | v10 graine 1 | v10 graine 2 |
|---|---|---|
| Routes vides | 100 % | 100 % |
| Feux et stops | **100 %** (0 infr./100 km) | **100 %** |
| Piétons | 99,0 % | 99,5 % |
| Trafic | 100 % | 100 % |
| **Tout** | **99,0 %** (1,8 infr./100 km) | **98,5 %** (2,7) |
Les feux grillés par dilemme à l'orange ont disparu. Ils venaient d'une **spécification trop
permissive** (franchir à l'orange était gratuit), pas d'une limite de l'apprentissage : il suffisait
d'écrire la vraie règle. Les échecs restants sont des refus de priorité aux piétons (≤ 1,5 %).
C'est la leçon la plus importante du projet côté conception de récompense : l'agent optimise
exactement la règle qu'on lui donne, et les « erreurs » restantes révèlent souvent un trou dans la
spécification (comme pour le stop, plus haut).

## Évaluation finale v10 (`final_24M.pt`, 23,8 M de décisions, règle de l'orange appliquée)
500 épisodes par scénario sur 24 cartes de test, 200 sur 24 cartes d'entraînement.
| Scénario | v10 graine 1 | v10 graine 2 | Expert (avec la règle) | Pure pursuit (avec la règle) |
|---|---|---|---|---|
| Routes vides | 100 % | 100 % | 100 % | 100 % |
| Feux et stops | **100 %** (0 infr./100 km) | **100 %** | 100 % | 21,4 % |
| Piétons | 99,8 % | 96,8 % | 100 % | 52,6 % |
| Trafic | 100 % | 100 % | 100 % | 61,6 % |
| **Tout** | **98,6 %** (2,6 infr./100 km) | **98,0 %** (3,8) | 99,8 % (0,4) | 9,8 % |
| Tout, entraînement | 98,5 % | 97,5 % | — | — |
| Tout, ville / campagne | 98,3 % / 100 % | 98,7 % / 99,0 % | — | — |
| Arrêt au rouge (médiane, 10-90 %) | **3,0 m** (2,2-4,6) | 4,4 m (3,2-5,5) | ~1 m | — |
**Plus aucune infraction aux feux ni aux stops.** Échecs restants : refus de priorité aux piétons
uniquement (1,4 % et 2,0 % dans le scénario complet).

### Nature des refus de priorité restants (v10 graine 2, scénario « piétons », 56 cas)
Au début de l'occupation du passage, la voiture est à 26 m médians (10-90 % : 16-40 m), à 27 km/h.
La décélération nécessaire est de 1,0 m/s² en médiane ; aucun cas n'exige plus de 7 m/s². Ce sont
donc de **vraies erreurs de l'agent**, pas un défaut de la règle. L'écart entre graines (0,2 % contre
3,2 % dans le scénario « piétons ») indique que c'est le point le plus fragile de l'apprentissage.

### v10, troisième graine (`rl_v10_s3/final_24M.pt`, 25,4 M de décisions)
Feux et stops 100 %, piétons 98,0 %, trafic et routes vides 100 %, **tout 96,6 %** (3,2 % de refus de
priorité, 0,2 % de feu), ville 95,3 % / campagne 100 %, arrêt au rouge à 2,6 m médians.
**Sur trois graines : tout 97,7 % ± 1,0 ; feux et stops 100 % pour les trois.**

### Variance d'un checkpoint à l'autre
Checkpoints plus tardifs (500 épisodes) : graine 2 à 30,2 M → piétons 99,4 % (contre 96,8 % à 24 M),
tout 97,8 % ; graine 3 à 27,2 M → piétons 100 %, tout 98,8 % (contre 96,6 %). Les performances
fluctuent de ±1-2 points d'un checkpoint à l'autre, ce qui est normal avec PPO. **Choisir le
meilleur checkpoint en regardant les cartes de test serait une sélection sur le jeu de test** (biais
optimiste). Le protocole reste donc à budget fixe (~24 M de décisions), sans biais. Pour aller plus
loin : un jeu de cartes de validation distinct pour sélectionner le checkpoint, puis le test.

*Précision* : les 56 refus de priorité analysés plus haut (v10 graine 2) viennent d'un diagnostic
séparé (`scenario « piétons »`, 256 environnements pendant 1 200 décisions, tous les épisodes comptés,
graine 9), pas de l'évaluation à 500 épisodes (qui en compte 16, soit 3,2 %). Dans l'évaluation par
type de carte, un orange franchi apparaît sur 300 épisodes urbains pour les graines 1 et 3 : « plus
aucune infraction aux feux » vaut pour le scénario « feux et stops » (0 %), pas strictement partout.

## v10 en fin d'entraînement (40 M de décisions, budget fixé au lancement)
`scripts/final_eval.py` sur `final_40M.pt` (dernier checkpoint de chaque run, sans sélection) :
| Scénario | v10 graine 1 | v10 graine 2 | v10 graine 3 |
|---|---|---|---|
| Feux et stops | 100 % | 100 % | 100 % |
| Piétons | 99,8 % | **100 %** | 99,8 % |
| **Tout** | **98,6 %** (2,6 infr./100 km) | **98,6 %** (2,6) | **98,4 %** (3,0) |
| Tout, entraînement | 99,0 % | 99,0 % | 98,0 % |
| Ville / campagne | 98,3 / 99,7 % | 99,0 / 99,3 % | 98,0 / 100 % |
| Arrêt au rouge (médiane, 10-90 %) | 2,6 m (2,2-3,2) | 3,3 m (2,6-4,4) | 2,3 m (1,9-3,1) |
**Sur trois graines : tout 98,5 % ± 0,1** (contre 97,7 % ± 1,0 à 24 M). L'entraînement plus long a
surtout supprimé la variance entre graines. Échecs restants : refus de priorité aux piétons
(1,4-1,6 % dans « tout »). C'est le **modèle final** : dernier checkpoint d'un budget fixé à
l'avance, donc sans biais de sélection.

### v11 : révision des situations rares (en cours)
Au dernier palier, 15 % des épisodes démarrent devant un événement (60 % devant un passage piéton
occupé, sinon devant une ligne d'arrêt), pour limiter l'oubli des situations rares
(`--final-rehearsal 0.15`). 3 graines, même budget (40 M).

## Robustesse hors distribution du modèle final (`scripts/stress_eval.py`, scénario « tout », 300 épisodes)
| Condition | v10 graine 1 (40 M) | v10 graine 2 (40 M) |
|---|---|---|
| Nominal (graine d'évaluation 321) | 97,3 % (5,0 infr./100 km) | 98,0 % (3,8) |
| Trafic plus dense (jusqu'à 5 véhicules devant, 3 à l'entraînement) | **98,7 %** (2,5) | **99,7 %** (0,6) |
| Perception bruitée ×1 (lidar ±0,5 m, distances ±1 m, piétons ±0,5 m) | **97,3 %** (5,0) | — |
| Perception bruitée ×4 (lidar ±2 m, distances ±4 m, piétons ±2 m) | **69,0 %** (69 infr./100 km : 20 % de feux grillés, 7 % d'accrochages) | — |
- Robuste à un trafic plus dense que celui de l'entraînement, et même plus prudent.
- Robuste à un bruit de perception modéré, mais **fragile face à un bruit fort sur les distances** :
  avec ±4 m d'erreur sur la position de la ligne, il s'arrête trop tard. C'est une limite nette des
  observations « privilégiées » (exactes) de l'entraînement. Piste : entraîner avec du bruit
  (randomisation de domaine).
- Note de méthode : un premier test bruitait les distances brutes mais pas les entrées exp(−d/10)
  (bloc `near`). L'agent s'y appuyait, et le test était donc trompeusement facile (97,3 % même à ×4).
  Les deux sont maintenant bruités de façon cohérente.

## v11 (révision des situations rares) : pas de gain significatif
3 graines, 40 M de décisions, `final_40M.pt` : tout 98,8 / 99,4 / 97,8 % (**98,7 % ± 0,8**), piétons
100 / 99,8 / 99,8 %, feux et stops 100 %, arrêt au rouge à 2,6-3,2 m. Comparable à v10 (98,5 % ± 0,1) :
la différence n'est pas significative. **v10 reste la référence**, plus simple.

## v12 (randomisation de domaine : bruit de perception ×1 à l'entraînement), une graine
Évaluation complète à 23,8 M de décisions : feux et stops 100 %, piétons 99,0 %, **tout 98,4 %**
(3,0 infr./100 km), ville 98,0 % / campagne 99,0 %, arrêt à 3,5 m. Robustesse (scénario « tout »,
300 épisodes, graine d'évaluation 321), comparée à v10 graine 1 au même budget (24 M) :
| Condition | v10 g1 (24 M) | v12 (24 M) |
|---|---|---|
| Nominal | 96,3 % | 97,3 % |
| Trafic plus dense | 98,3 % | 96,0 % |
| Bruit ×1 | — | 97,0 % |
| Bruit ×4 | 71,0 % | **83,3 %** |
→ **+12 points sous bruit fort, sans coût en conditions nominales.** La randomisation de domaine est
la bonne réponse à la fragilité constatée. Une seule graine : à confirmer.

### Correction : la variance entre graines sous bruit fort est énorme
v10 à 24 M sous bruit ×4 (300 épisodes, graine d'évaluation 321) : graine 1 **71,0 %**, graine 2
**91,0 %**, graine 3 **70,7 %** (moyenne 77,6 %). Le 83,3 % de v12 (une seule graine) est donc dans
la fourchette de v10. **L'affirmation « +12 points » ne reposait que sur la comparaison avec la
graine 1 de v10 et n'est pas établie.** Les graines 2 et 3 de v12 (budget 24 M) sont en cours pour
trancher. Leçon de méthode : ne jamais conclure à partir d'une seule graine quand l'effet mesuré
n'est pas largement plus grand que la variance entre graines.

## v12, trois graines : conclusion sur la randomisation de domaine
Bruit ×4 (lidar ±2 m, distances ±4 m, piétons ±2 m), scénario « tout », 300 épisodes, graine
d'évaluation 321 :
| | Graine 1 | Graine 2 | Graine 3 | Moyenne ± écart-type |
|---|---|---|---|---|
| v10, 24 M | 71,0 % | 91,0 % | 70,7 % | 77,6 % ± 11,6 |
| v12, 24 M | 83,3 % | 87,3 % | 83,0 % | **84,5 % ± 2,4** |
| v10, 40 M | 69,0 % | 79,0 % | 72,0 % | 73,3 % ± 5,1 |
| v12, 40 M | 87,3 % | — | — | — |
Nominal (même protocole) : v12 97,3 / 96,7 / 97,3 % (moyenne 97,1 %), v10 à 24 M 96,3 / 96,7 / 95,7 %
(96,2 %). Note : les graines 2 et 3 de v12 ont été entraînées avec un budget de 24 M (taux
d'apprentissage annulé à 24 M), alors que les autres points à 24 M sont des étapes de runs de 40 M.
**Conclusion honnête** : la randomisation de domaine améliore en moyenne la robustesse au bruit
fort (+7 points à 24 M ; la graine 1 de v12 à 40 M dépasse les trois graines de v10 à 40 M) et
réduit fortement la variance entre graines, sans coût nominal. Mais avec 3 graines et la grande
variance de v10, l'écart à 24 M **n'est pas statistiquement significatif** (une graine de v10 fait
91 %). C'est une tendance favorable, à confirmer avec plus de graines.

## Erratum : le test « trafic plus dense » de la nuit était faux
`LeadTraffic` réservait toujours 3 emplacements par environnement. Avec `traffic_max=5`, il n'y a donc
jamais eu plus de 3 véhicules à la fois (2,08 en moyenne au lieu de 1,75) : les 98,7 / 99,7 % ci-dessus ne
mesuraient pas un trafic dense. Corrigé (un emplacement par véhicule, test automatique ajouté) et refait,
300 épisodes, graine d'évaluation 321 :
| Véhicules simultanés au plus | v10 g1 (40 M) | v10 g2 (40 M) | v10 g3 (40 M) | v10 g1 (24 M) | v12 g1 (24 M) |
|---|---|---|---|---|---|
| 5 | 99,0 % | 99,3 % | 98,7 % | 99,0 % | 97,7 % |
| 8 | 99,0 % | 99,0 % | 98,7 % | 98,3 % | 98,7 % |
La conclusion (robuste à un trafic plus dense) tient, avec cette fois une vraie mesure.

## Launcher : trafic complet, foule, conduite puis stationnement
Objectif : un menu pour choisir décor, circulation, foule, route ou parking, décisions affichées ou non.
`./lancer.sh` ouvre un menu Godot qui pilote `python -m autodrive.live` (connexion locale, images envoyées
au fil du calcul). Nouveau dans la simulation : trafic complet (`live/ambient.py`), foule (`live/crowd.py`),
places le long des rues (`live/site.py`), explication des décisions par contrefactuels (`live/engine.py`).

100 scénarios par ligne, numéros 200-299, sans tri :
| Scénario | Réussite | Échecs |
|---|---|---|
| Ville, circulation et foule légères | **100/100** | aucun |
| Ville, denses | **97/100** | 3 accrochages |
| Ville, très denses | **90/100** | 7 accrochages, 2 oranges grillés, 1 refus de priorité à un piéton |
| Campagne, très denses | **100/100** | aucun |
| Ville, denses, puis stationnement en épi | **98/100** | 1 collision en se garant, 1 refus de priorité à un piéton |
| … en bataille | **99/100** | 1 refus de priorité à un piéton |
| … en créneau | **85/100** | 14 collisions en se garant, 1 refus de priorité à un piéton |

Ce que la mise au point a révélé :
- **Créneau à 0 % dans une rue de 8 m** : surapprentissage du bord opposé, toujours à 6 m à l'entraînement
  (17 / 92 / 92 / 63 / 4 / 0 % à 5,5 / 6 / 6,5 / 7 / 7,5 / 8 m). Contourné par une limite de manœuvre à 6 m.
- **Bataille** : 63 % à 2,5 m des places au départ, 97 % à 3,5 m. Places reculées dans le launcher.
- **Files d'attente** : en très dense, l'agent avance au pas et touche la voiture arrêtée devant lui (7 cas
  sur 100), alors que le feu suivant est vert. Vraie erreur de l'agent, jamais vue à l'entraînement.
- **Interblocages du trafic scripté** (corrigés) : tourne-à-gauche affamé par le flux d'en face ; agent
  prioritaire au carrefour alors qu'il était derrière une autre voiture.
- Un piéton scripté frôlait une voiture correctement arrêtée au ras du passage (corrigé).

## 22/12, après-midi : imprévus, parkings réalistes, direct, météo
Objectif : des événements rares (enfant, animal qui surgit au dernier moment) auxquels le modèle doit vraiment réagir, et
des voitures garées comme dans la vraie vie.

**Constat de départ.** v10 évite 32 à 40 % des imprévus, un conducteur qui ne les voit pas 34 % : il ne réagit pas.
`park_v2` tombe de 93 à 31 % en créneau réaliste, et à 0 % sans voiture autour.

**Ce qui a échoué ou piégé**
- Entraîner sur des trajets complets : l'imprévu occupe moins de 5 % des décisions, presque aucun progrès en 1,2 M de
  décisions. Remède : 90 % d'épisodes courts qui démarrent lancés juste avant l'événement (comme pour les feux).
- L'enfant courait dans la portière d'une voiture déjà arrêtée, et c'était compté comme une faute. Il s'arrête désormais.
- Autoriser le déport sans jamais mettre de voiture en face aurait appris à se jeter sur la voie opposée : voitures en
  face ajoutées avant l'entraînement long.
- Premiers cas « durs » pas durs du tout (100 % en pilant) : recalés sur un conducteur à la même cadence de décision.
- Graine 3 de v14 : 51 % de blocages derrière la voiture mal garée au début (elle attendait), débloquée vers 2 M.
- Lidar recalculé à chaque pas alors que l'agent décide tous les 4 pas : corrigé, simulation 2,6 fois plus rapide,
  résultats identiques au bit près.

**Choix à signaler.** `rl_v13` devait durer 20 M de décisions ; je l'ai arrêté à 11 M, quand il plafonnait vers 85 % à
l'entraînement, pour enchaîner sur `rl_v14` (14 M), par manque de temps. Décision prise sans regarder les cartes de test. Le launcher
utilise la graine 1 de v14 et la graine 2 de `park_v5` (la première terminée), choisies avant l'évaluation.

### Résultats de `rl_v14` et `park_v5`
*Imprévus évités (300 trajets du scénario complet par graine, trois graines, cartes de test ;
`scripts/hazard_eval.py`). « Sans réaction » est un conducteur à règles qui ne voit pas l'imprévu : c'est la part de
chance. « Pile » est le même qui freine à fond, avec la cadence de décision de l'agent (0,4 s).*

| Situation | Sans réaction | v10 (avant) | v14 (après) | Conducteur qui pile |
|---|---|---|---|---|
| Enfant ou animal, freinage suffisant | 34,0 % | 36,4 % ± 4,3 | **98,7 % ± 1,8** | 100,0 % |
| … surgi trop tard pour freiner à coup sûr | 39,5 % | 35,7 % ± 5,7 | **70,2 % ± 2,4** | 73,2 % |
| … sur sol glissant | — | 36,1 % ± 8,0 | **98,2 % ± 1,5** | 99,9 % |
| Voiture mal garée qui déborde | — | 0,0 % ± 0,0 | **99,0 % ± 0,6** | — |
| Voiture de devant qui pile : trajets réussis | 99,7 % | 95,2 % ± 0,7 | **98,4 % ± 0,8** | 99,7 % |

v10 ne faisait pas mieux que le hasard. v14 évite presque tout quand le freinage suffit, et contourne la voiture mal garée que v10 percutait à chaque fois. Sur
les cas tardifs, il fait jeu égal avec le conducteur qui pile, sans le dépasser : il a appris le freinage d'urgence, pas
l'évitement acrobatique. La graine 2 est un peu en retrait (96,6 % contre 99,8 et 99,6 %).

*Scénarios habituels, sans imprévu : ce que le réentraînement a coûté (500 épisodes par graine).*

| Scénario | v10 (40 M) | v14 |
|---|---|---|
| Routes vides | 100,0 % ± 0,0 | 100,0 % ± 0,0 |
| Feux et stops | 100,0 % ± 0,0 | 100,0 % ± 0,0 |
| Piétons | 99,9 % ± 0,1 | 99,9 % ± 0,2 |
| Trafic | 100,0 % ± 0,0 | 100,0 % ± 0,0 |
| **Tout** | 98,5 % ± 0,1 | 98,7 % ± 0,9 |

Les règles apprises sont intactes. Le réentraînement a tout de même un coût : l'arrêt au feu rouge se fait à 4,7 à 5,0 m de
la ligne en médiane (2,3 à 3,3 m pour v10), et l'écart moyen au centre de la voie passe de 0,10 à 0,15-0,18 m.

**Parkings réalistes** (`messy`). Voisins décalés, de travers ou qui débordent, places de 5,4 à 7,6 m en créneau, avec
une voiture devant, derrière, les deux ou aucune, rue de 5,6 à 9 m de large. `park_v5` reprend `park_v2` pour 30 M de pas.

*Stationnement, difficulté 1, 1 000 épisodes par ligne (`scripts/parking_realism_eval.py`).*

| | `park_v2` | `park_v5` (graines 1 / 2) |
|---|---|---|
| Bataille, places idéales | 91,0 % | **91,9 / 92,5 %** |
| Bataille, parking réaliste | 81,8 % | **82,6 / 84,1 %** |
| Épi, places idéales | 99,7 % | **100,0 / 99,9 %** |
| Épi, parking réaliste | 91,5 % | **98,5 / 98,8 %** |
| Créneau, places idéales | 92,6 % | **86,3 / 85,8 %** |
| Créneau, parking réaliste | 30,8 % | **85,0 / 85,3 %** |

Le surapprentissage de `park_v2` a disparu : la réussite en créneau ne dépend plus de la largeur de la rue. Mais
elle dépend du départ : 98,4 % quand la voiture arrive à hauteur de la voiture de devant (36,3 % pour `park_v2`), et
**0 %** quand elle arrive avant la place (15 % des épisodes) : l'agent n'a pas découvert qu'il faut d'abord la dépasser.
En bataille, les échecs se concentrent sur les places étroites : 6 % de réussite s'il reste moins de 2,8 m entre les
voisines, 100 % au-delà de 3,6 m.

**Dans le monde complet du launcher.** Trafic en face et aux carrefours, foule, parkings réalistes le long des rues.

*Launcher, v14 graine 1 et `park_v5` graine 2, numéros de scénario à partir de 300 (`scripts/eval_live.py`).*

| Scénario | Réussite | Imprévus évités | Échecs |
|---|---|---|---|
| Ville, dense, imprévus fréquents — **avant** (v10) | **23/60** (38 %) | 49 sur 85 | 34 imprévus percutés, 3 accrochages |
| Ville, dense, imprévus fréquents | **64/80** (80 %) | 166 sur 181 | 9 imprévus percutés, 3 blocages, 2 temps écoulé, 1 orange grillé, 1 accrochage |
| Campagne, dense, imprévus fréquents | **63/80** (79 %) | 431 sur 447 | 16 imprévus percutés, 1 accrochage |
| Ville, très dense, sans imprévu | **60/60** (100 %) | — | aucun |
| Ville, dense, imprévus rares, pluie | **37/40** (92 %) | 17 sur 20 | 2 temps écoulé, 1 imprévu percuté |
| Ville, dense, imprévus rares, brouillard | **38/40** (95 %) | 19 sur 21 | 1 imprévu percuté, 1 accrochage |
| Conduire puis créneau (numéros neufs, ville et campagne) | **119/120** (99 %) | — | 1 refus de priorité |
| Conduire puis bataille | **56/60** (93 %) | — | 4 collisions en se garant |
| Conduire puis épi | **59/60** (98 %) | — | 1 accrochage |
| Se garer seul : créneau | **100/100** (100 %) | — | aucun |
| Se garer seul : bataille | **78/100** (78 %) | — | 21 collisions en se garant, 1 temps écoulé |
| Se garer seul : épi | **98/100** (98 %) | — | 1 temps écoulé, 1 collision en se garant |

Le défaut des files d'attente (90 % en très dense avec v10) a disparu : l'entraînement avec des voitures qui
pilent et restent arrêtées l'a corrigé. En ville avec des imprévus fréquents, 80 % des courses aboutissent, contre 38 % avant.
Reste une hésitation : quelques courses s'arrêtent pour de bon quand un piéton immobile attend près d'un passage et qu'une
voiture mal garée se trouve juste derrière. Un utilisateur simulé qui provoque un imprévu toutes les 6 s
(`scripts/eval_provoke.py`, 42 courses) voit le modèle en éviter 195 sur 198, et 39 courses aboutir.
La pluie (adhérence réduite de 30 %) et le brouillard (capteurs imprécis) coûtent quelques points ; les effectifs (40 courses)
ne permettent pas de les distinguer finement.

Un défaut du relais a été trouvé et corrigé pendant ces mesures : v14 marque ses arrêts plus tôt que v10, donc trop court pour
un créneau (80 % de réussite, tous les échecs à cette cause). Le superviseur fait maintenant avancer la voiture jusqu'à la bonne
hauteur ; la ligne du tableau vient de numéros qui n'ont pas servi à la mise au point.

**Launcher** : calcul en direct (une seconde d'avance), imprévus provoqués au clavier, météo (pluie : adhérence 0,7),
mode démonstration, courses gardées, bilan de fin de course, frise avec repères, ralenti automatique, son généré par code
(non écouté : seul le signal a été vérifié), choix du modèle avant ou après réentraînement.

## 2026-12-23 : ouvrir le réseau de conduite (`src/autodrive/brain.py`, touche `B`)
**Question.** Les 512 neurones cachés (2 couches de 256) ont-ils des rôles, et peut-on le prouver ?

**Méthode** (`scripts/brain_map.py`, cartes d'entraînement). Pour chaque instant où une situation change la décision, on
reconstruit l'observation sans elle : feu passé au vert, stop, piétons, voitures ou imprévu retirés (lidar recalculé), route
redressée. La part de chaque neurone dans l'écart vient de gradients intégrés entre les deux. Une zone = les 20 neurones de la
2e couche les plus forts sur ses situations et les plus faibles sur les autres. Éteindre = figer à la moyenne sur route libre.

**Résultat 1 : trois familles, sans qu'on les ait demandées.** Corrélation des parts (couche 2, `rl_v14_s1`) : feu et stop 0,92 ;
piétons, voiture et imprévu 0,79 à 0,93 ; virage et voiture mal garée 0,77 ; entre familles, −0,26 à 0,17. Même structure pour
les graines 2 et 3 (au sein des familles 0,61 à 0,92, entre elles 0,38 au plus) et pour v10. Entre v10 et v14 (graine 1, réentraînée
sur les imprévus), 16 des 20 neurones de la zone des règles sont restés les mêmes (1,6 attendu au hasard).

**Résultat 2 : ils sont bien la cause** (`scripts/brain_eval.py`, 24 cartes de test, moyenne des trois graines v14, 200 trajets
par case et par graine ; témoin : cinq tirages de 20 neurones actifs hors des zones) :
| Zone éteinte | Routes vides | Feux et stops | Piétons | Trafic | Imprévus | Mal garée |
|---|---|---|---|---|---|---|
| aucune | 99,3 % | 99,3 % | 99,3 % | 99,0 % | 92,8 % | 97,0 % |
| feux et stops | 99,3 % | **17,8 %** | 98,3 % | 99,3 % | 39,2 % | 45,3 % |
| piétons, voitures, imprévus | 99,3 % | 99,3 % | **71,0 %** | 99,2 % | **5,0 %** | **18,5 %** |
| volant | 83,5 % | 81,3 % | 85,0 % | 88,8 % | 78,5 % | 81,2 % |
| 20 au hasard | 99,5 % | 97,7 % | 98,2 % | 99,3 % | 91,3 % | 93,5 % |

Les scénarios « imprévus » et « mal garée » contiennent aussi des feux et des stops : la première zone y fait donc chuter la
réussite, mais pas la part d'imprévus évités (97 %, contre 53 % sans la deuxième zone).

Dans le monde du launcher (ville, circulation dense, sans imprévu, mêmes 40 numéros, `scripts/eval_live.py --silence`) :
intact 40/40, sans les règles 19/40, sans les obstacles 0/40, sans le volant 34/40, 20 au hasard 39/40.

**Ce qui n'a pas marché.** Séparer plus finement (feu sans stop, piéton sans voiture) : un masque appris par gradient demande
40 à 100 neurones, surtout dans la 1re couche, et déborde (feu effacé à 80 %, mais stop aussi à 58 %). Il n'y a pas de « neurone du
feu rouge ». Le volant est réparti : 20 neurones n'en portent que 30 à 50 %.

**Limites.** Les zones expliquent ce modèle, pas l'apprentissage en général. Sans la zone des obstacles, le scénario « trafic »
seul reste à 99 % : la 1re couche et les neurones restants suffisent tant que personne ne s'arrête devant.

## 2026-12-23, nuit : routes prioritaires, stop et cédez-le-passage (v15 abandonné, v16)
**But.** Au stop : s'arrêter, regarder, décider. Au cédez-le-passage : ralentir, regarder, passer ou attendre. Jusqu'à v14,
aucune voiture ne venait des côtés à l'entraînement, et dans le launcher c'étaient les autres qui nous laissaient passer.

**Monde** (`world/rules.py`, `sim/cross.py`). Mêmes cartes, mêmes itinéraires ; à chaque carrefour sans feux, la paire de branches
la plus droite devient prioritaire, les autres ont un stop ou un cédez-le-passage. Des voitures arrivent des deux côtés à des
intervalles aléatoires et ne s'arrêtent pas pour nous. **Refus de priorité** = une voiture prioritaire a dû freiner à plus de
3 m/s² à cause de nous. Les bâtiments cachent les voitures : il faut parfois s'avancer pour voir. L'agent reçoit les trois
prochaines voitures *visibles* (position, vitesse, temps avant le croisement) ; rien ne lui dit s'il peut passer.

**Références** (`scripts/cross_eval.py`, cartes de test) : conducteur scripté qui attend un intervalle suffisant 97,9 % ; le même
qui ne regarde pas 76,7 % ; v14 76,2 %.

**Échec 1 : affiner v14 (v15).** Après 2,1 M de décisions, 75,8 % : exactement comme s'il ignorait les autres. Même en ajoutant des
départs devant la ligne et une zone d'attente (comme au feu rouge), rien (74 % après 2,6 M). Près du croisement, ses décisions
sont figées : dispersion 0,14, contre 0,27 pour un réseau neuf. Une politique qui sait déjà rouler n'essaie jamais d'attendre
assez longtemps pour découvrir que ça paie. C'est la troisième fois que ce projet le montre (feux, puis imprévus).

**Échec 2 : apprendre de zéro avec la sanction physique.** Ça progresse, mais lentement (74 à 78 % en 2,2 M). Mesure du signal :
s'engager au mauvais moment n'est puni que **54 %** du temps (la voiture arrive souvent à freiner doucement), et 2 à 4 s plus tard.

**Déblocage : une règle stricte à l'entraînement** (`cross_strict`). S'engager alors qu'une voiture arrivera avant qu'on ait dégagé
est une faute immédiate et certaine, comme griller un feu. Même leçon que pour l'orange. En 2 M de décisions, la part d'arrêts
quand il faut attendre passe de 15 à 67 % (13 % quand la voie est libre). L'évaluation garde le critère physique.

**v16** : appris de zéro, avec un parcours où les priorités viennent juste après les feux (`CURRICULUM_PRIORITY`, 11 paliers).

**Défauts trouvés en route.** (1) Une voiture qui prend la mauvaise rue à un carrefour s'éloignait sans fin de son itinéraire, avec une
pénalité non bornée (jusqu'à −40 par décision) qui déréglait la normalisation ; corrigé en option (`max_off_route`) pour ne pas
changer les conditions de mesure de v14. (2) Launcher : deux voitures pouvaient s'engager ensemble à un carrefour à priorité.

**v17, v18 : ajouter les imprévus, et une triche.** v16 affiné 16 puis 24 M de décisions sur les imprévus : règles classiques à 100 %, mais
95 % des imprévus évités, contre 99,8 % pour v14, et plus aucun progrès. Le taux ne disait pas pourquoi ; regarder ses gestes, si. Quand un
enfant surgit, v14 freine tout de suite 95 fois sur 100. **v18 accélérait pour passer avant lui** : dans 99 % de ses chocs, et dans 37 % des cas
« évités ». Passer devant rapporte autant que freiner, et réussit assez souvent. Règle stricte, à l'entraînement seulement (`hazard_strict`) :
passer devant un enfant ou un animal sans avoir nettement ralenti compte comme un choc. Avec cette règle, la note de v14 ne bouge pas
(99,6 %), celle de v18 tombe de 93 à 64 %. D'où **v19**, qui reprend v18 avec la règle.

**v19 : la règle suffit.** Imprévus évités 99,8 % sur 616 (v14 : 99,8), scénarios classiques 100 % partout (200 trajets chacun), carrefours 94,0 %,
launcher 58/60. Il freine : 5 chocs sur 2 217 imprévus.

**v20 : le stop effleuré.** Mesure du geste, pas du taux : au stop, voie libre, v14 et v19 descendaient à 1,4-1,6 km/h pendant 0,3 s. La simulation
valide un stop sous 1,8 km/h ; ils avaient trouvé le minimum syndical. Nouvelle règle (`stop_still`) : immobile (< 0,5 km/h) 0,8 s à moins de 6 m de la
ligne. v19 la respecte sans réentraînement, car il lit « stop marqué », mais attend parfois pour rien aux carrefours (6,7 % de temps dépassé). 8 M de
décisions de plus : **carrefours 96,3 %**, denses 91,7 % (conducteur scripté : 97,9 et 86,3), arrêt médian 0,0 km/h pendant 1,6 s à 3,1 m, classiques
99,5 à 100 %, imprévus 99,2 %. Launcher : 57/60 en dense, 16/16 en très dense, 24/24 « conduire puis se garer », 29/30 sous la pluie avec
imprévus (26 évités sur 26). C'est le modèle publié (`runs/priorites/final.pt`).

**Launcher.** Deux voitures à des stops face à face pouvaient démarrer dans la même demi-seconde : celle du décor, qui tourne à gauche, laisse
maintenant passer l'agent (`_ego_claim`). Sur les mêmes 60 trajets de v17 : 85 puis 90 % de réussite.

## 2026-12-23, nuit : conduire avec les yeux
**But.** Lever la première limite du projet : l'agent *lisait* « feu rouge ». Ici il ne reçoit que deux petites images, sa vitesse,
son volant, l'itinéraire GPS et la mémoire de son dernier arrêt. Ni lidar, ni état du feu, ni position des piétons, des voitures
ou de lui-même dans la voie.

**Rendu** (`sim/camera.py`). Godot est trop lent pour l'entraînement. Un rendu maison, compilé par numba, dessine le même monde
(chaussée et marquages, façades, arbres, voitures, piétons, mâts de feux, panneaux) : environ 10 000 vues doubles par seconde et
par cœur. La nuit et le brouillard du menu changent aussi ces images.

**Apprentissage** (`rl/vision.py`). PPO, critique asymétrique (Pinto et al., 2018) : seul le réseau qui note, inutile ensuite, lit l'état
exact. Aucune démonstration, aucune copie de v14. Vitesse : 800 décisions/s estimées, 1 450 avec un seul gros apprentissage, 2 700 avec
huit petits synchronisés (chaque processus calcule sa part de gradient).

**Ce qui a marché tout de suite.** S'arrêter à un feu *vu* : feux grillés de 46 à 4 % en 1,15 M de décisions, le rythme de v10 qui recevait
l'état du feu. À 25 M (première version), cartes de test : feux et stops 99,2 %, trafic 99,2 %, routes vides 98,3 %.

**Ce qui a bloqué : les piétons** (56,7 % à 25 M). Trois diagnostics, dans l'ordre :
1. L'acteur doit aussi prédire la situation, pour que ses yeux apprennent ; lui faire viser les retours bruts était trop bruité. Viser la
   *note du critique* a fait passer le palier des piétons de 70 à 85 %, mais pas l'évaluation complète.
2. Ajouter la prédiction de ses prochaines récompenses (UNREAL, Jaderberg et al., 2016) : aucun gain visible en 6 M de décisions.
3. **Sonde** : on donne au même réseau d'images 27 000 vues *étiquetées* « quelqu'un traverse » ou non. Il n'atteint que 0,80 (aire sous la
   courbe). Même avec les réponses, il ne voyait pas les piétons. À 6-15 m, là où il faut décider, un piéton fait 2 pixels au grand-angle
   de 110°, et le réseau réduisait l'image à chaque étage.

Comparaison à données égales : objectifs 110°/36° en 32 x 64 avec l'ancien réseau 0,79 ; avec un réseau qui garde la mi-résolution 0,83 ;
**90°/32° en 40 x 80 avec ce réseau 0,86**. Le modèle final repart de zéro avec ces yeux (`yeux_v3`).
**Leçon : avant d'accuser le RL, vérifier que le réseau *peut* voir ce qu'on lui demande de voir.**

**La suite de la nuit : trois diagnostics, trois corrections.** Chaque fois, le taux de réussite plafonnait et la cause était ailleurs que
dans l'algorithme.
1. *Trop peu de rencontres.* Sur un trajet complet, l'agent ne croise que quelques piétons. 45 % des voitures ne font plus que des
   situations courtes (`drill_share`) : 600 épisodes par tour au lieu de 190. Piétons : 62 à 81 % en une heure (`yeux_v3b`).
2. *Il attendait pour toujours.* Dans le launcher, 7 échecs sur 40 étaient des blocages, tous devant un **flâneur** : quelqu'un debout au bord
   du passage, qui ne traversera jamais. Les exercices ne montraient que des gens qui traversent. On ajoute des piétons immobiles, dont un tiers
   hésite puis traverse (`drill_idle`), et on punit l'immobilité inutile après 10 s au lieu de 20. Blocages : 8,3 à 2,5 % (`yeux_v4`).
3. *Le piéton sortait de l'image.* Arrêtée à 2 m du passage, la voiture ne voyait plus ses deux bouts : au moment de la décision fautive, 30 %
   des piétons étaient hors du champ de 90°. Projection **cylindrique** (une colonne = un angle) : 115° avec les mêmes 80 colonnes et la même
   netteté au centre. Le réseau s'y est fait sans rien perdre (`yeux_v5`).
4. *Les accrochages au pas.* À 33 M de décisions, 99 à 100 % sur le trafic des cartes de test, mais 30/40 seulement dans le launcher : 6 accrochages et
   2 stops grillés, tous dans une **file à un stop**. Première idée, « il n'a jamais vu de file » : fausse, il en réussit 98,9 % quand les voitures
   repartent aussitôt. Quand chacune attend jusqu'à 8 s à la ligne, comme dans le launcher, 4 à 6 % d'accrochages. Les images étaient justes, mais il
   leur manquait un indice que tout conducteur utilise : les **feux stop**. Le rendu les prévoyait, rien ne les allumait. Une fois branchés, et **sans
   aucun réentraînement**, 0,5 % d'accrochages, et 37/40 sur les mêmes trajets du launcher : le réseau savait déjà que rouge vif veut dire « arrêt ».
   (`scripts/queue_eval.py` ; v14 et les modèles à priorités, au lidar, font 99,8 à 100 %.)
5. *Encore des flâneurs.* 2 blocages sur 40, devant des groupes de 2 ou 3 personnes. Les exercices n'en montraient qu'une. Corrigé dans `yeux_v7`, qui
   s'entraîne aussi derrière des files et avec un GPS à 0,3 m près.
6. *L'arrêt au stop.* Comme les modèles au lidar, la caméra effleurait le stop (0,8 km/h, 0,2 s, une fois sur trois entre 6 et 12 m de la ligne). Mais elle ne lit pas
   « stop marqué ». Avec la règle stricte, 22 % de fautes, et **aucun progrès en 0,9 M de décisions** : s'arrêter un dixième de seconde de plus ne
   rapportait rien. Première version progressive (durée exigée au hasard) : toujours rien, la distance restait en tout ou rien. Deuxième (durée **et**
   distance au hasard, inconnues de l'agent ; `stop_vague`) : 17 à 3 % de fautes en 4 M, et 99 % de vrais arrêts à moins de 6 m. Une falaise se
   descend si on la transforme en pente. Contrepartie : l'arrêt dure 3 s en médiane, et la voiture oublie parfois de repartir (3 % des trajets) ;
   `yeux_v11` (règle fixe de 0,8 s, 3,3 M de plus) est meilleur au banc d'essai (97,0 %), mais reste bloqué 19 fois sur 120 dans le launcher : toujours arrêté
   à 4 m d'un stop, voie libre. Arrêté, il revoit la même image et reprend la même décision.
7. *Tirer la vitesse au hasard.* PPO optimise une loi ; l'évaluation n'en prenait que la moyenne. En tirant la vitesse visée dans la loi, comme à
   l'entraînement (`draws`, enregistré dans le modèle), les blocages disparaissent. Launcher, mêmes 60 trajets (n° 100 à 159) : v7 91,7 %, v10 81,7 puis
   **93,3 %**, v11 76,7 puis 88,3 %. Choix fait sur ces trajets, puis vérifié avec
   le code définitif, donc d'autres tirages : 55/60 (n° 0 à 59) et 53/60 (n° 100 à 159). Au total **108/120**, contre 109/120 pour v7, qui ne marque pas ses stops :
   le vrai arrêt n'a rien coûté.

**Modèle caméra publié** : `yeux_v10`, 44,1 M de décisions, une graine (`runs/yeux/final.pt`). Cartes de test, 200 trajets, GPS à 0,3 m : routes vides 100,
feux et stops 99,5, piétons 94,0, trafic 100, **tout 96,0**. Imprévus évités 96 %, sol glissant 94 %, trop tard pour s'arrêter 69 %. De nuit 82,5 %
(piétons mal vus), brouillard 95,0 %, GPS à 1 m 88,3 %. Au stop : arrêt réel dans 100 % des cas, 1,6 s en médiane, à moins de 6 m. Launcher : 108/120 sans
imprévu, 35/40 avec imprévus rares (19 évités sur 21).

## 2026-12-24, matin : le stop invisible (signalé en essayant le launcher)
« Conduire, puis se garer » avec la caméra : « stop non marqué » en pleine rue. **7/24 seulement**, et ce mode n'avait jamais été mesuré avec ce modèle.
Trois défauts, tous dans le launcher, aucun dans le modèle :
1. Pour arrêter la voiture devant les places, le superviseur simule un stop. Les modèles au lidar en reçoivent la distance ; la caméra ne peut pas le voir,
   puisqu'il n'existe pas. Le superviseur plafonne maintenant sa vitesse à l'approche (`slow_for_spot`) ; elle reste libre d'aller moins vite.
2. Cette ligne est décalée de la distance à laquelle le modèle s'arrête d'habitude (5,9 m pour v14). Le modèle à priorités s'arrête à 3,1 m depuis la règle
   d'arrêt complet : bataille tombée à 8/16 sans qu'on le voie, seul le créneau avait été remesuré. Distance propre à chaque modèle : 13/16, comme v14.
3. Affichage : les lignes situées après les places étaient dessinées au bout du trait bleu, donc en pleine rue ou près d'un feu.

Après correction, caméra : créneau 23/24, épi 23/24, bataille 17/24. Priorités : créneau 24/24, épi 12/12, bataille 13/16. Lidar en bataille : 54/60.
Les vrais stops ont été vérifiés sur les 24 cartes : tous à un carrefour, jamais avec un feu, et deux lignes jamais à moins de 58 m.
**Leçon : un modèle qui change de capteurs ou de gestes doit être remesuré dans tous les modes, pas seulement celui qu'on a travaillé.**

## 2026-12-24 : l'autoroute
**But.** Des voitures et des camions plus ou moins rapides ; doubler ou non, et regarder si la fenêtre est bonne.

**Monde** (`sim/highway.py`). Deux ou trois voies, bande d'arrêt d'urgence, voie d'accélération et voie de décélération. Camions à 80-90 km/h, voitures
lentes, normales et rapides (jusqu'à 160) : elles suivent (IDM), doublent et se rabattent (MOBIL), et réagissent à nous. Repère de la route (abscisse, écart
latéral) : pas de carte, donc 10 000 décisions par seconde. L'agent reçoit comme un radar le véhicule le plus proche devant et derrière, dans sa voie et les
deux voisines. Fautes : accrochage, sortie de route, queue de poisson (l'autre doit freiner à plus de 3,5 m/s²), dépassement par la droite, sortie manquée.

**Vérifier le monde avant d'apprendre.** Un conducteur programmé qui ne double jamais devait finir ses trajets : 45 % seulement. Trois défauts à moi (sortie réussie
comptée comme une sortie de route, véhicules qui apparaissent sur nous, IDM qui pile dès qu'on se rabat devant lui). Une fois corrigés : 99,5 % à 93 km/h. Celui qui
double prudemment roule à 103 km/h avec 5 % de fautes ; celui qui ne regarde pas en fait 29 %.

**route_v1 : 100 % de réussite... et aucun dépassement.** 6 courses réussies sur 6, voie de gauche libre, il double **0 %** du temps : il reste derrière les
camions. Même piège que les feux : changer de voie demande 3 s de gestes cohérents avant la moindre récompense.

**route_v2 : il double, puis sort de la route.** Départs en plein dépassement (`drill`) et potentiel vers la voie rapide (`w_lane`, façonnage de Ng et al., 1999). Il
double en 1,4 s, mais aussi par la gauche de la voie de gauche. Erreur de ma part : le potentiel n'était pas repris en cas de faute, donc foncer à gauche restait payé.

**route_v3 : la fenêtre.** Corrigé, plus un potentiel vers la sortie. Derrière un camion, une voiture arrive à gauche 36 km/h plus vite que nous : à 1 et 2 s il
**attend, puis double** ; à 3,5 s et plus il passe devant, et ne l'a fait freiner fort que 1 fois sur 100. Circulation dense : 96,9 % à 116 km/h et 7,5 dépassements
par trajet (conducteur prudent : 92,2 %, 97 km/h, 2,5). Point faible : la sortie (77 %), il se rabat trop tard.

## 2026-12-24 : de grandes régions, et un taxi
**Région** (`world/region.py`). Deux villes, une campagne, des routes de liaison et une autoroute à trois échangeurs, avec bretelles et ponts : 5 km de long, 25 km de
routes. Tout le réseau de surface est un seul graphe, où les modèles existants roulent sans réentraînement. `plan` trouve le trajet le plus rapide d'un point à un
autre, par la route ou par l'autoroute.

**Deux modèles se relaient en roulant** (`live/ride.py`). « Priorités » conduit sur les routes. Sa route se termine exactement là où commence la voie d'accélération : le modèle
d'autoroute reprend même position, même cap, même vitesse. L'inverse à la sortie. Aucun saut de position.

**Taxi.** On clique sur la carte où attend le passager et où il va. Première mesure (circulation dense, 24 puis 28 courses au hasard d'environ 4,5 km et 10 minutes) :
19/24, puis 21/28. Causes trouvées en regardant les échecs un par un : un virage en épingle de 2 m de rayon imposé par mon calcul d'itinéraire ; un camion à notre
hauteur au début de l'insertion, jamais vu à l'entraînement (`route_v5`) ; et les fautes habituelles des modèles, plus visibles sur un trajet dix fois plus long.

## 2026-12-24, midi : les à-coups du volant, et une mesure injuste
**Le volant.** Idée venue de la description d'un autre projet : compter les corrections gauche-droite. Nous ne l'avions jamais regardé. À-coups par km (les roues changent de côté et
l'accélération latérale varie de plus de 1 m/s² en 0,2 s ; `scripts/steer_eval.py`), lignes droites puis circulation complète : v14 1,7 et 4,5 ; v20 2,6 et 3,1 ; **caméra 42,7 et
40,6** ; autoroute 0 et 0,4. Cause : un petit coup de volant inutile coûte 0,002 point, avancer en rapporte 0,4. Réentraînement court avec un vrai coût (`w_steer`).

**Une règle d'entraînement restée active.** En cherchant pourquoi le taxi échoue aux carrefours (3,5 % de fautes par carrefour, 8 carrefours par course : 75 % de réussite, exactement ce qu'on
mesure), 44 « refus de priorité » sur 70 se sont révélés faux : la voiture prioritaire était à 31 m en médiane et n'avait pas freiné. `cross_strict`, réservée à l'entraînement, s'appliquait aussi
au launcher, au taxi et à l'évaluation des carrefours, alors que le README affirmait le contraire. Le modèle était donc jugé plus durement que les conducteurs de comparaison. Corrigé dans
`EVAL_OVERRIDES`, avec un test qui interdit toute règle stricte en mesure. Cartes à priorités : 97,7 à 99,3 % ; carrefours isolés inchangés (96,3 %).

## 2026-12-24, début d'après-midi : volant doux partout, et un piège que j'avais posé
**Volant.** Même recette pour les trois modèles : `w_steer` (coût du changement de braquage) et un réentraînement court depuis le modèle existant. À-coups par km, lignes droites | circulation :
priorités 2,6 | 3,1 → 1,4 | 0,85 ; caméra 42,7 | 40,6 → **1,75 | 2,65**, sans perte nette de conduite (piétons 94 → 97 %, imprévus 84,5 → 88 %, « tout » 96 → 93,5 % sur 200 trajets, dans le bruit).

**Priorités, pluie et imprévus : fausse alerte.** 26/30 contre 29/30 avant. Sur les 90 mêmes trajets : 84 contre 88, six perdus et deux gagnés (test des signes : 29 % de chances par hasard). Les trois
accidents : freinage à fond à la première décision, choc à 8, 6 et 0,9 km/h. Le geste est bon, le banc (597 imprévus) donne 99,5 %. Leçon : 30 trajets ne prouvent rien, comparer sur les mêmes graines.

**Le modèle lidar se figeait au stop (2 % des trajets).** Il s'arrêtait à 6,1 m alors que l'arrêt ne compte qu'à moins de 6 m. Et le code tolérait l'attente jusqu'à 12 m : entre les deux il pouvait
attendre toujours, sans être puni. Le commentaire du code décrivait déjà ce piège, « constaté deux fois » ; je l'ai rouvert cette nuit en resserrant la distance sans toucher à la tolérance.
Corrigé (`still_win` partout), plus une marge à l'entraînement (`stop_near=4.5`, la mesure garde 6 m), plus un test.

**Autoroute v5** (20 M de décisions) : fluide 99,5 %, dense 98,4 %, insertion 91,1 %, sortie 90,1 % (77,1 % avec la v3). Il rate surtout la sortie quand quelqu'un roule à sa hauteur à droite : la v6
s'entraîne avec des départs dans cette situation (`squeeze`).

**Taxi** : 25/28 deux fois de suite, avec des échecs différents. Deux des trois derniers : sortie ratée. Un GPS recalculerait l'itinéraire ; à faire.

**Autoroute v6** (16 M de décisions de plus, un quart des départs avec une voiture à notre hauteur près de la sortie) : sortie 90,1 → 95,3 %, insertion 91,7 %, dense 96,4 % (98,4 % avec la v5, dans le
bruit), fluide 99,0 %, freinages 99,0 %. Toujours 0 % de voitures obligées de piler. Cas serré (sortie à moins de 400 m) : 70 → 79 % ; conducteur programmé 12 %.

**Lidar v24, nouveau modèle du launcher** (`runs/lidar/final.pt`, issu de v14 par v21, v23, v24 : 19 M de décisions) : à-coups par km 1,7 | 4,5 → 0,45 | 0,56 ; 100 % sur les quatre premiers scénarios,
99,0 % sur « tout », 99,3 % des imprévus évités ; vrais arrêts à 4,1 m de la ligne, plus aucun blocage. Une seule graine. v14 reste dans le dépôt : c'est lui que décrivent les tableaux à trois graines.
Ses neurones se sont réorganisés dans les trois mêmes familles (lignes, obstacles, volant).

**Modèles installés à 14h.** Lidar v24 : launcher 60/60 en ville dense, créneau 60/60, épi 60/60, bataille 54/60, pluie avec imprévus 59/60, campagne avec imprévus 54/60. Caméra v12 : nuit 82,5 → 90,5 %, brouillard 95 → 96,5 %,
GPS à 1 m 88 → 90,5 %, mais « tout » 96 → 93,5 % et launcher 53/60 (55/60 avec l'ancienne sur les mêmes trajets), 20/24 relais contre 23/24 : légère baisse possible en plein jour, non significative.
Taxi avec tous les nouveaux modèles : **49/56** (87,5 %), 269 km, autoroute 13/17. Les 25/28 d'avant étaient en partie de la chance. Cinq échecs sur sept : une autre voiture touchée.
**Modèle fusionné** (caméras + lidar de toit + radar + priorités) : entraînement lancé, `runs/fusion_v1`.

## 2026-12-24, après-midi : premier essai de l'utilisateur, et ce qu'il a révélé
**Il se rabat sur un camion en s'insérant.** Vrai, et pas isolé : 6 % des 1 152 insertions échouent, deux fois sur trois avec un camion à côté. Il lève le pied une demi-seconde puis se rabat, camion encore à sa
hauteur. Cause : la distance est donnée sur 180 m (3 m de chevauchement = -0,03, 3 m d'écart = +0,03). Ajout de six distances précises (`obs_near`) et de départs à côté d'un camion (`abreast`) : route_v7.

**Tourner à gauche.** (chiffre corrigé plus bas : 97,4 %) Trois accrochages du taxi sur quatre : il quitte la route prioritaire à gauche et coupe la route à une voiture d'en face. Aucun panneau à cet endroit, donc aucun événement : il ne pouvait pas
le savoir. Nouvel événement `TURN` : 98,8 % de réussite sur 338 cas, sans réentraînement. Le savoir-faire était là, l'information manquait.

**Mes corrections ont créé un blocage** : une voiture qui tourne à gauche au feu cédait à toute notre file, et la file lui cédait. Trois courses sur 56 figées. Même chose entre deux voitures programmées face à face.
Et un affichage cassé commité sans relancer la 3D. Leçon : après chaque correction de la circulation, rejouer les 56 courses ; après chaque retouche du visualiseur, relancer le test du launcher.

**Mémoire.** 9 à 10 courses en parallèle à 1,5 Go : le système a tué l'application de l'utilisateur deux fois. `autodrive.memory.workers` limite maintenant les processus.

**Il ne voyait pas toutes les voitures.** Deux bugs dans la description des carrefours : une voiture venant tout droit d'une route courbe était prise pour une voiture qui tourne à gauche, donc oubliée ; et la
liste s'arrêtait à 4 trajectoires alors qu'il peut y en avoir 5. En plus, ces tables sont en cache sur le disque : changer le calcul sans changer `TABLE_VERSION` ne corrige rien. Un test vérifie maintenant que
toute trajectoire qui nous croise est décrite. Virages à gauche remesurés avec tout le monde : 97,4 % sur 385 (208 avec une voiture en face), et non 98,8 %.

**Autoroute v7** (18 M de décisions, distances fines, insertions à côté d'un camion) : insertion 91,7 → **97,9 %**, accrochages en s'insérant 32 → **0** sur 1 152 ; fluide 99,5, dense 99,0, sortie 94,8, pluie 99,5,
brouillard 97,4, freinages 96,9 %. Il laisse maintenant passer une voiture qui arrive dans 3,5 s ; toujours 0 % de voitures obligées de piler.
**Carrefours, même base pour tous** (virages à gauche compris, toutes les voitures décrites) : modèle 97,7 | 94,0 % en dense ; conducteur scripté 94,3 | 89,3 ; sans regarder 75,3 | 53,7 ; v14 73,7 | 48,3.
**Taxi, 56 courses jamais vues** (graines 100 à 155) : **50/56**. Les 56 premières ont servi à trouver les défauts, elles ne comptent plus : 49 au départ, puis 48, 47 et 48 au fil des corrections. Échecs restants :
2 priorités, 2 sorties ratées, 1 stop, 1 accrochage. Aucun accident sur l'autoroute.

## 2026-12-24, 15h40 : deuxième essai de l'utilisateur, deuxième accident d'autoroute
**Mon « 0 accrochage » ne valait que sur mon banc d'essai.** Dans les vraies bretelles des régions, avec les imprévus du launcher, v7 fait 93,0 % sans faute sur 600 insertions (22 accrochages ou queues de poisson).
Scène typique : il s'insère bien, puis file en diagonale dans la voiture qui roule à sa hauteur sur la **deuxième** voie. Depuis la bretelle, il ne perçoit que la voie voisine : la deuxième n'existe pour lui qu'une fois
entré sur la première, déjà lancé en travers. Ajouts : `obs_far` (deuxième voie à gauche), départs avec un véhicule à hauteur sur la deuxième voie ou à côté sans raison (`flank`), arrivées plus lentes, comme les vraies
bretelles. Nouvelle mesure officielle : `scripts/merge_eval.py`. **Leçon : mesurer là où l'utilisateur joue, pas là où c'est pratique.**

**Courses rejouables** : chaque course du launcher laisse ses réglages dans `cache/courses.jsonl` ; `python -m autodrive.live --replay 1 --out x.json` rejoue la dernière.

**Voitures redessinées** : optiques projetées sur le vrai maillage (elles le traversaient), feux arrière visibles sur une voiture rouge, clignotants fins, bandeau lumineux, plaques, rétroviseurs, joints de capot.
