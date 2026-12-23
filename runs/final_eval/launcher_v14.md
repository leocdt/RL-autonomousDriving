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
