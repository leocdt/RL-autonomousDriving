# Recherche bibliographique : apprendre à s'arrêter au feu rouge en RL pur

*Rédigé le 21/12/2026. Toutes les références ci-dessous ont été vérifiées en ligne (page arXiv, actes, documentation
officielle ou texte intégral). Quand un chiffre vient seulement d'un résumé ou d'une source secondaire, c'est
indiqué par « (non vérifié dans le texte intégral) ». Les remarques sur notre code viennent d'une lecture rapide de
`src/autodrive/sim/drive_env.py`, `src/autodrive/rl/ppo.py` et de `docs/journal.md`.*

---

## Résumé exécutif

1. **Notre blocage est connu.** Roach (Zhang et al., 2021) montre que PPO avec une gaussienne et un bonus d'entropie
   reste coincé dans un optimum local en conduite urbaine CARLA. Le leur est l'immobilité, le nôtre « ne jamais
   s'arrêter », mais le mécanisme est le même : l'exploration ne produit jamais la séquence d'actions qui révèle le
   bon comportement. Ils s'en sortent avec **(a)** une loi **Beta**, **(b)** une récompense de vitesse dont la
   consigne descend linéairement à 0 devant un feu rouge, **(c)** une pénalité terminale **proportionnelle à la
   vitesse** au franchissement du rouge (−1 − v), et **(d)** une « perte d'exploration » qui pousse vers le freinage
   les 10 dernières secondes avant une infraction.
2. **CaRL (Jaeger et al., CoRL 2025)** montre l'autre voie : une récompense très simple (progression, fin d'épisode
   sur feu rouge grillé), une loi Beta, 300 M d'échantillons et de très gros lots. Une récompense « riche » à la Roach
   crée des failles (attendre au feu vert).
3. **La puissance de calcul n'est pas notre goulot.** À environ 5 000 décisions/s de 0,4 s, une heure d'entraînement
   simule environ 2 000 h de conduite, soit environ 7 fois tout l'entraînement de Roach (10 M pas à 10 Hz ≈ 280 h).
   Le problème vient de l'optimisation et de l'exploration, comme le conclut déjà le journal.
4. Notre journal a mesuré un **plateau suivi d'une falaise** : foncer et ralentir donnent presque le même retour,
   s'arrêter complètement rapporte beaucoup plus. Les solutions qui comptent sont donc celles qui **donnent une pente
   jusqu'à l'arrêt** : pénalité dépendant de la vitesse, potentiel de freinage, curriculum sur la **durée d'attente**.
5. **Recommandation principale :** un curriculum inversé *dans le temps*, où le temps restant avant le vert passe
   progressivement de 2 s à 30 s, avec un critique qui connaît ce temps restant (critique asymétrique). Ensuite, une
   pénalité de violation proportionnelle à la vitesse, la loi Beta (déjà codée), puis éventuellement la perte
   d'exploration de Roach ou une action longitudinale discrète.

---

## 1. Conduite urbaine en RL : comment les travaux obtiennent l'arrêt aux feux

### 1.1 Vue d'ensemble

| Travail | Algo | Actions | Traitement du feu rouge | Échantillons |
|---|---|---|---|---|
| Roach (2021) | PPO | continu [direction, accél./frein], **Beta** | consigne de vitesse → 0 devant le feu ; fin d'épisode −1 − v ; perte d'exploration vers le freinage | 10 M pas à 10 Hz |
| CaRL (2025) | PPO | continu [direction, accél./frein], **Beta** (α, β ≥ 1) | fin d'épisode, pénalité T = 1 ; récompense = progression × facteurs de pénalité | 300 M (CARLA) |
| Toromanoff (2020) | Rainbow-IQN Ape-X | **discret** : 9 ou 27 directions × (3 accélérations + 1 frein) | consigne de vitesse → 0 près d'un feu rouge ; fin d'épisode −1 | 20 M pas à 10 i/s |
| Think2Drive (2024) | RL à modèle (monde latent) | **discret** : 30 actions dont un freinage total | fin d'épisode prédite par le modèle ; échantillonnage prioritaire des fins d'épisode | ~3 jours, 1 GPU |
| highway-env intersection | (env.) | **discret** : vitesses visées {0 ; 4,5 ; 9} m/s | (pas de feu documenté) | — |
| Isele et al. (2018) | DQN | **discret** : attendre / avancer doucement / passer ; durées 1, 2, 4, 8 pas | intersections non signalisées | — |

### 1.2 Roach : Zhang et al., 2021, *End-to-End Urban Driving by Imitating a Reinforcement Learning Coach* (ICCV 2021)
Lien : <https://arxiv.org/abs/2108.08265>. Code : <https://github.com/zhejz/carla-roach>.
Seul le « coach » RL nous intéresse ici. L'élève imite ce coach, ce qui nous est interdit, mais le coach est
entraîné en RL pur.
- **Actions** : a ∈ [−1, 1]² (direction, accélération ; une accélération négative signifie freiner), loi **Beta**.
  Motivation : support borné (pas d'écrêtage ni de tanh), entropie et KL calculables, et une distribution
  « adaptée à la conduite, où l'on prend souvent des manœuvres extrêmes comme le freinage d'urgence ».
- **Récompense** (annexe) : r_speed = 1 − |v − v_désirée| / v_max, avec v_max = 6 m/s. **La vitesse désirée descend
  linéairement jusqu'à 0** selon la distance au danger détecté (feux rouges, stops, piétons, véhicules). S'y
  ajoutent une pénalité d'écart latéral (−0,5·Δp), une pénalité de cap (−Δr), −0,1 si la direction change de plus de
  0,01, et une pénalité proportionnelle à la vitesse.
  **Conséquence importante** : à l'arrêt devant un rouge, r_speed vaut 1 à chaque pas, donc **attendre rapporte**.
- **Fins d'épisode** : feu rouge grillé, stop grillé ou collision donnent **−1 − v** (v = vitesse de l'ego). Écart à
  l'itinéraire > 3,5 m : −1. « Bloqué » (< 0,1 m/s pendant plus de 90 s) : −1.
- **Perte d'exploration** : L_exp = λ_exp · 1[k ∈ les N_z derniers pas] · KL(π(·|s_k) ‖ p_z), avec **N_z = 100 pas
  (10 s)**. Après une collision ou un feu grillé, le prior est **Beta(1 ; 2,5) sur l'accélération** (pousse à
  ralentir, la direction n'est pas touchée). Après un blocage, Beta(2,5 ; 1). Après une sortie d'itinéraire, Beta(1, 1)
  sur la direction. λ_exp = 0,05, λ_ent = 0,01, γ = 0,99, GAE λ = 0,9, 20 époques.
- **Ablation clé (fig. 4)** : « le PPO de base avec loi gaussienne et perte d'entropie est piégé dans un minimum local
  où rester immobile est la stratégie la plus rentable ». La perte d'exploration seule permet d'apprendre, avec une
  variance élevée. La Beta « aide substantiellement », mais sans perte d'exploration certains entraînements
  s'effondrent encore. La combinaison des deux est stable.
- **Budget** : 10 M pas au total (1,7 M par serveur CARLA × 6), environ une semaine sur une instance AWS g4dn.4xlarge.

**À retenir** : Roach résout exactement notre classe de problème avec trois leviers : une distribution qui atteint
facilement « freinage maximal », une récompense qui **paie l'attente** et une pénalité de violation **qui croît avec
la vitesse**, ce qui donne une pente au lieu d'une falaise.

### 1.3 CaRL : Jaeger, Dauner et al., 2025, *CaRL: Learning Scalable Planning Policies with Simple Rewards* (CoRL 2025, PMLR 305)
Liens : <https://arxiv.org/abs/2504.17838>, <https://proceedings.mlr.press/v305/jaeger25a.html>.
Code : <https://github.com/autonomousvision/CaRL>.
- **Récompense** : r_t = RC_t × ∏ p_t − T, où RC_t est la progression sur l'itinéraire pendant le pas et
  p_t ∈ [0, 1] des facteurs de pénalité « douce » (excès de vitesse, confort). Les infractions majeures, collision
  et **feu rouge**, **terminent l'épisode** avec T = 1. Le total maximal est de 100 (route complète). Aucune
  récompense positive pour l'attente.
- **Actions** : direction et accélérateur/frein sur une seule dimension [−1, 1], **Beta avec α, β ≥ 1** (softplus
  + 1, donc unimodale). En évaluation, ils prennent la **moyenne**, environ 1 point de DS de plus que le mode.
- **Échelle** : 300 M d'échantillons sur CARLA, 128 environnements, lot de 65 536, mini-lot de 16 384, 3 époques,
  entropie 0,01, γ = 0,99, λ = 0,95, clip 0,1. Entraînement à 10 Hz. Le critique reçoit des informations
  privilégiées (temps avant la limite, longueur d'itinéraire restante) que la politique ne voit pas.
- **Constat** : la récompense « riche » de Roach (somme de termes vitesse, position, cap) « introduit des failles et
  des minima locaux ». Avec un mini-lot de 1 024, elle tombe à 2 de DS et la politique reste dans le minimum local
  « ne pas rouler ». Un premier modèle Roach a aussi **appris à attendre aux feux verts** pour toucher plus tard la
  récompense de vitesse.
- **Résultat** : 64 DS sur longest6 v2, soit 42 points de plus que Roach.

**À retenir** : sans mise en forme de la récompense, il faut beaucoup d'échantillons et de gros lots, et la loi Beta
est aussi présente. Toute récompense qui paie l'attente doit être bornée ou à potentiel, sinon l'agent apprend à
attendre là où il ne faut pas.

### 1.4 Toromanoff, Wirbel, Moutarde, 2020, *End-to-End Model-Free Reinforcement Learning for Urban Driving using Implicit Affordances* (CVPR 2020)
Lien : <https://arxiv.org/abs/1911.10868>.
- Présenté comme le premier agent RL qui gère les feux dans CARLA (vainqueur de la catégorie « Camera Only » du
  CARLA Challenge 2019).
- **Actions discrètes** : 9 ou 27 valeurs de direction ; « 3 valeurs d'accélérateur plus une de frein ».
- **Récompense** : la vitesse désirée vaut 1 en récompense quand elle est atteinte et décroît linéairement autour.
  **Près d'un feu rouge, la vitesse désirée descend linéairement vers 0.** S'y ajoutent une position et un cap
  désirés. Fins d'épisode (−1) : collision, feu rouge grillé, trop loin de la trajectoire, **vitesse nulle sans
  raison** (ni obstacle devant, ni feu rouge).
- 20 M pas à 10 images/s (environ 23 jours). L'encodeur est pré-entraîné en supervisé sur des « affordances »
  (état du feu, distance), c'est-à-dire de la perception et non de l'imitation d'actions.

**À retenir** : même idée que Roach (consigne de vitesse à 0 devant le rouge, donc l'arrêt est payé), avec des
actions longitudinales **discrètes** où « freiner » est une action à part entière.

### 1.5 Think2Drive : Li et al., 2024, *Think2Drive: Efficient RL by Thinking with Latent World Model for Autonomous Driving (in CARLA-v2)* (ECCV 2024)
Lien : <https://arxiv.org/abs/2402.16720>.
- RL à modèle (monde latent). Les commandes continues sont **discrétisées en 30 actions**, dont un freinage total
  (frein = 1).
- Récompense : vitesse sûre selon la distance aux objets + progression + écart latéral + coût de direction.
- Astuces utiles chez nous : **échantillonnage prioritaire des états proches d'une fin d'épisode** (moitié au
  hasard, moitié autour des fins d'épisode), **réinitialisation des poids du planificateur** à mi-parcours pour sortir
  d'un optimum local, et échauffement sur des scénarios simples (curriculum).

### 1.6 highway-env, MetaDrive, SMARTS (documentation des simulateurs)
- **highway-env intersection** (<https://highway-env.farama.org/environments/intersection/>) : action
  `DiscreteMetaAction`, longitudinale seulement, **vitesses visées {0 ; 4,5 ; 9} m/s**. Récompenses : collision −5,
  vitesse élevée +1, arrivée +1. Durée 13 s. Les méta-actions générales
  (<https://highway-env.farama.org/actions/>) sont LANE_LEFT, IDLE, LANE_RIGHT, FASTER et SLOWER : des consignes
  données à des régulateurs bas niveau, comme notre régulateur P.
- **MetaDrive** (<https://metadrive-simulator.readthedocs.io/en/latest/reward_cost_done.html>) :
  R = c₁·R_conduite + c₂·R_vitesse + R_fin, avec R_conduite = d_t − d_{t−1} (progression), driving_reward = 1,0,
  speed_reward = 0,1, succès +10, sortie de route ou collision −5. Actions continues. C'est une récompense de
  progression proche de la nôtre.
- **SMARTS**, Zhou et al., 2020, CoRL (<https://arxiv.org/abs/2010.09776>) ; espaces d'actions documentés sur
  <https://smarts.readthedocs.io/en/latest/api/smarts.core.controllers.action_space_type.html> : `Lane` (discret :
  keep_lane, **slow_down**, change_lane_left, change_lane_right) et `LaneWithContinuousSpeed` (vitesse visée
  continue + changement de voie discret). Les simulateurs orientés décision proposent donc presque tous des
  **méta-actions longitudinales**.

### 1.7 Intersections : Isele et al., 2018, *Navigating Occluded Intersections with Autonomous Vehicles using Deep RL* (ICRA 2018)
Lien : <https://arxiv.org/abs/1705.01196>.
- Trois représentations d'actions comparées : **Time-to-Go** (attendre ou partir, sans retour possible),
  **Sequential** (accélérer, décélérer ou maintenir à chaque pas) et **Creep-and-Go** (attendre, avancer doucement,
  partir). Les actions séquentielles sont proposées **à 4 échelles de temps (1, 2, 4, 8 pas de 0,2 s)**, une forme
  de répétition d'action choisie par l'agent.
- Récompense : +1 succès, −10 collision, −0,01 par pas.
- Citation utile : « une recherche exploratoire a montré que **le choix de la représentation avait un impact
  significatif sur la capacité de l'agent à apprendre** ».

### 1.8 Une astuce de représentation : le « véhicule virtuel arrêté »
Kumar et al., 2025, *Deep reinforcement learning-based longitudinal control strategy for automated vehicles at
signalised intersections* (prépublication arXiv, DDPG et SAC) : <https://arxiv.org/abs/2505.08896>.
« Quand le feu passe au rouge, un véhicule virtuel arrêté de longueur nulle est placé sur la ligne d'arrêt, et retiré
quand le feu passe au vert » (section 3.2). Le feu rouge devient un cas particulier du suivi de véhicule.

### 1.9 Ce qu'il faut retenir pour nous
- **Toutes les approches qui réussissent avec peu d'échantillons rendent l'arrêt immédiatement rentable** : consigne
  de vitesse à 0 (Roach, Toromanoff), vitesse sûre (Think2Drive). Sinon, elles utilisent énormément de données
  (CaRL, 300 M).
- **L'action « freiner ou rester à l'arrêt » est facile à produire** dans toutes ces approches : c'est une borne de la
  Beta (Roach, CaRL) ou une action discrète (Toromanoff, Think2Drive, highway-env, SMARTS, Isele). Chez nous, avec
  une gaussienne de moyenne +0,83 et un écart-type de 0,24, P(a ≤ −0,6) ≈ Φ(−6) ≈ 10⁻⁹ par décision.
- Les pénalités de violation **proportionnelles à la vitesse** (Roach : −1 − v) donnent une pente là où nous avons un
  plateau.
- **Ordre de grandeur des échantillons** : Roach ≈ 10 M pas à 10 Hz (≈ 280 h simulées), Toromanoff ≈ 20 M pas
  (≈ 560 h), CaRL ≈ 300 M (≈ 8 300 h). Nous simulons environ 2 000 h par heure de calcul. Ces scénarios CARLA sont
  plus riches que les nôtres, mais l'ordre de grandeur confirme que le budget n'est pas le facteur limitant.

---

## 2. Exploration pour des comportements temporellement étendus (actions continues, PPO)

### 2.1 Paramétrer la politique
- **Loi Beta** : Chou, Maturana, Scherer, 2017, *Improving Stochastic Policy Gradients in Continuous Control with
  Deep RL using the Beta Distribution* (ICML 2017, PMLR 70) : <https://proceedings.mlr.press/v70/chou17a.html>.
  Avec des actions bornées, la gaussienne écrêtée introduit un **biais** dans le gradient. La Beta est sans biais et
  converge plus vite (TRPO, ACER). Elle est reprise par Roach et CaRL en conduite.
  **Pour nous** : la Beta peut concentrer sa masse près de −1, donc dans la zone « vitesse visée 0 », **état par
  état**. La loi est bornée et la concentration se règle séparément pour chaque état.
- **Biais de l'écrêtage** : Fujita et Maeda, 2018, *Clipped Action Policy Gradient* (ICML 2018, PMLR 80) :
  <https://arxiv.org/abs/1802.07564> (code PPO : <https://github.com/pfnet-research/capg>). Estimateur sans biais et à
  variance plus faible quand les actions sont écrêtées. Notre zone morte (a ≤ −0,6 donne 0) est une forme
  d'écrêtage : toute la masse sous −0,6 est équivalente. CAPG remplacerait la densité de cette zone par sa masse
  cumulée. C'est une option intermédiaire si l'on garde la gaussienne.
- **Écart-type dépendant de l'état ou global** : Andrychowicz et al., 2021, *What Matters in On-Policy RL? A
  Large-Scale Empirical Study* (ICLR 2021) : <https://arxiv.org/abs/2006.05990>. Sur MuJoCo, **pas de différence
  nette** entre les deux. L'initialisation compte beaucoup (écart-type initial ≈ 0,5, softplus). Le bonus d'entropie
  n'aide pas significativement (sauf HalfCheetah). γ est l'un des hyperparamètres les plus importants. Le saut
  d'images (« frame skip ») aide dans 2 environnements sur 5. Voir aussi Huang et al., 2022, *The 37 Implementation
  Details of PPO* (ICLR Blog Track) : <https://iclr-blog-track.github.io/2022/03/25/ppo-implementation-details>.
  CleanRL utilise un log-écart-type global initialisé à 0 et un coefficient d'entropie de 0 sur MuJoCo, et cite la
  Beta comme piste de recherche.
  **Nuance pour nous** : les tâches MuJoCo n'exigent pas d'explorer un comportement rare dans un sous-ensemble
  d'états. Chez nous, le maintien de voie veut un bruit faible partout, et le feu rouge un bruit fort à quelques
  endroits. Un écart-type global ne peut pas satisfaire les deux. C'est un argument (non démontré dans la
  littérature) pour l'écart-type par état ou la Beta.

### 2.2 Bruit corrélé dans le temps
- **gSDE** : Raffin, Kober, Stulp, *Smooth Exploration for Robotic Reinforcement Learning* (CoRL 2021, PMLR 164) :
  <https://arxiv.org/abs/2005.05719>. Le bruit dépend de l'état (bruit = θ_ε · z(s)) et la matrice θ_ε est
  **retirée tous les n pas**. Les actions sont donc cohérentes sur n pas, ce qui donne des « écarts prolongés ». Il
  existe une implémentation pour PPO dans Stable-Baselines3 (`use_sde`, `sde_sample_freq`) :
  <https://stable-baselines3.readthedocs.io/en/master/modules/ppo.html>.
- **Bruit coloré pour PPO** : Hollenstein, Martius, Piater, 2024, *Colored Noise in PPO: Improved Exploration and
  Performance through Correlated Action Sampling* (AAAI 2024) : <https://arxiv.org/abs/2312.11091>. On garde
  a = μ + σ·ε, avec ε tiré d'un processus coloré (spectre 1/f^β). **La loi marginale à chaque pas reste
  gaussienne**, donc le ratio de PPO est inchangé (données « asymptotiquement on-policy »). **β = 0,5** (entre bruit
  blanc et bruit rose) est recommandé par défaut. Plus il y a d'environnements en parallèle, plus un bruit corrélé
  aide. gSDE se comporte comme un bruit plus corrélé (β ≈ 1,25 à 2).
- **Bruit rose (hors-politique)** : Eberhard et al., 2023, *Pink Noise Is All You Need* (ICLR 2023) :
  <https://al.is.mpg.de/publications/eberhardetal2023-pinknoise>. Le bruit rose bat le bruit blanc et le bruit
  d'Ornstein-Uhlenbeck sur un large éventail d'environnements, pour des méthodes hors politique.
- **ε-greedy étendu dans le temps** : Dabney, Ostrovski, Barreto, 2021, *Temporally-Extended ε-Greedy Exploration*
  (ICLR 2021) : <https://arxiv.org/abs/2006.01782>. On répète une action aléatoire pendant une durée tirée d'une loi
  à queue lourde. **Attention : incompatible tel quel avec PPO**, car ces actions ne suivent pas la loi de la
  politique et le ratio d'importance serait faux.
- **Limite pour nous** : il faut tenir l'arrêt environ 30 décisions (12 s). Un bruit corrélé à β = 0,5 aide à
  produire des freinages cohérents de quelques décisions, pas une attente complète. C'est un **complément**, pas une
  solution.

### 2.3 Abstraction temporelle : répétition, options
- **Répétition apprise** : Sharma, Lakshminarayanan, Ravindran, 2017, *Learning to Repeat: Fine Grained Action
  Repetition for Deep RL* (FiGAR, ICLR 2017) : <https://arxiv.org/abs/1702.06054>. La politique produit l'action **et
  son nombre de répétitions**. Compatible avec les méthodes à politique explicite (testé avec A3C, TRPO, DDPG).
- Biedenkapp et al., 2021, *TempoRL: Learning When to Act* (ICML 2021, PMLR 139) : <https://arxiv.org/abs/2106.05262>.
  Une politique de « saut » conditionnée par l'action choisie apprend combien de temps la maintenir. Conçu surtout
  pour des méthodes à valeur (Q-learning, DQN).
- **Options** : Sutton, Precup, Singh, 1999, *Between MDPs and semi-MDPs: A framework for temporal abstraction in RL*
  (Artificial Intelligence 112) : <https://people.cs.umass.edu/~barto/courses/cs687/Sutton-Precup-Singh-AIJ99.pdf>.
  Une option « attendre jusqu'au vert » est une action macro avec sa propre condition de fin. Pour l'utiliser avec
  PPO, une option de k pas compte comme **une transition** dont la récompense est la somme actualisée des récompenses
  et dont le facteur d'actualisation vaut γ^k (cadre semi-markovien).
- **Pour nous** : une option « maintenir l'arrêt » supprime le besoin de 30 décisions consécutives identiques : une
  seule décision suffit. Isele et al. proposaient déjà des durées 1/2/4/8 pas. C'est puissant, mais plus lourd à
  implémenter (GAE semi-markovien) et plus « ingénierie ».

### 2.4 Actions discrètes ou hybrides
- **H-PPO** : Fan, Su, Zhang, Yu, 2019, *Hybrid Actor-Critic RL in Parameterized Action Space* (IJCAI 2019) :
  <https://arxiv.org/abs/1903.01344>. PPO avec plusieurs sous-acteurs (discret et continu) et un critique commun.
- Delavari, Khanzada, Kwon, 2025, *Action Space Reduction Strategies for RL in Autonomous Driving* (prépublication) :
  <https://arxiv.org/abs/2507.05251>. Avec PPO, réduire ou masquer l'espace d'actions « améliore significativement la
  stabilité et la performance ».
- Les exemples de conduite de la section 1 (Toromanoff, Think2Drive, highway-env, SMARTS, Isele) utilisent tous un
  longitudinal discret ou des méta-actions.
- **Pour nous** : une catégorie « vitesse visée 0 » a sa propre probabilité **dans chaque état**, et le bonus
  d'entropie d'une catégorielle maintient de la masse sur chaque choix sans ajouter de bruit au volant.

### 2.5 Bonus d'entropie
- Andrychowicz et al. (2021) : peu d'effet sur MuJoCo. Roach et CaRL utilisent 0,01. **Avec un log-écart-type
  global**, le bonus d'entropie ne peut qu'élargir le bruit **partout**, ce qui dégrade le maintien de voie. Il ne
  peut pas cibler les situations de feu rouge. C'est pourquoi monter `ent_coef` seul a peu de chances d'aider.

### 2.6 Motivation intrinsèque
- Burda et al., 2019, *Exploration by Random Network Distillation* (ICLR 2019) : <https://arxiv.org/abs/1810.12894>.
  Utilisé avec PPO (deux têtes de valeur : intrinsèque et extrinsèque).
- Tang et al., 2017, *#Exploration: A Study of Count-Based Exploration for Deep RL* (NeurIPS 2017) :
  <https://arxiv.org/abs/1611.04717>. Bonus β/√n(φ(s)) sur des états hachés.
- **Pour nous** : un bonus de nouveauté sur (feu, distance, vitesse) discrétisés ferait visiter « arrêté au rouge ».
  Mais il est non stationnaire, il peut être exploité (rester dans des cases rares) et le **comportement à
  découvrir est déjà connu**. Les leviers ciblés (curriculum, pente de récompense) sont plus directs. **Priorité
  faible.**

### 2.7 Synthèse

| Technique | Compatible avec PPO ? | Ce qu'elle résout chez nous | Coût |
|---|---|---|---|
| Loi Beta | oui (Roach, CaRL) | bruit par état, borne « arrêt » atteignable | faible (déjà codé) |
| Écart-type par état | oui | bruit par état | faible (déjà codé) |
| Bruit coloré β = 0,5 / gSDE | oui (loi marginale inchangée) | freinages cohérents sur quelques décisions | faible |
| ε-greedy étendu dans le temps | **non** (hors politique) | — | — |
| Répétition apprise (FiGAR) / options | oui (cadre semi-markovien) | maintien de l'arrêt en une décision | moyen à élevé |
| Longitudinal discret (H-PPO) | oui | « arrêt » = une catégorie | moyen |
| RND / comptage | oui | visite d'états rares | moyen, risque d'exploitation |

---

## 3. Mise en forme de la récompense, contraintes, curriculum et pièges

### 3.1 Récompense à potentiel (PBRS)
- Ng, Harada, Russell, 1999, *Policy invariance under reward transformations: Theory and application to reward
  shaping* (ICML 1999) : <https://andrewng.org/publications/policy-invariance-under-reward-transformations-theory-and-application-to-reward-shaping>.
  F(s, s') = γΦ(s') − Φ(s) laisse la politique optimale inchangée. C'est la seule forme qui le garantit sans
  hypothèse supplémentaire.
- Wiewiora, 2003, *Potential-Based Shaping and Q-Value Initialization are Equivalent* (JAIR 19) :
  <https://www.jair.org/index.php/jair/article/view/10338>. Ajouter F revient à **initialiser la valeur avec Φ**.
  Pour nous : un potentiel qui dit « être arrêté devant un rouge vaut cher » apporte exactement ce que notre critique
  n'apprend pas (diagnostic 4).
- Grześ, 2017, *Reward Shaping in Episodic Reinforcement Learning* (AAMAS 2017) :
  <https://www.cs.kent.ac.uk/people/staff/mg483/documents/grzes17goals-in-pbrs.pdf>. En épisodique, l'invariance exige
  **Φ = 0 sur les états terminaux** (non vérifié dans le texte intégral ; énoncé repris par plusieurs sources
  secondaires).
- Khabibullaev et Dandekar, 2026, *Policy Invariance Is Not Learning Invariance: PBRS for Navigation with a Limited
  View* (prépublication) : <https://arxiv.org/abs/2611.30492>. Avec PPO, un bon potentiel accélère l'apprentissage,
  un mauvais peut le bloquer. L'invariance ne dit rien de la vitesse d'apprentissage.

**Application à notre cas.**
- Le terme actuel `w_zone_decel` (+0,1 par m/s perdu dans la zone, −0,1 par m/s gagné) est **presque** une PBRS avec
  Φ = −w·v dans la zone (sans le facteur γ, dont l'effet est négligeable : (1−γ)·w·v).
  **Effet de bord** : la récompense n'est pas reprise à la sortie de la zone (passage au vert, ou fin d'épisode
  exclue par `reason == RUNNING`). Chaque arrêt au rouge rapporte donc net **+w·v_entrée** (≈ +1 à 36 km/h). C'est une
  petite « prime au rouge », bornée et sans gravité, mais à connaître.
- **Limite** : Φ = −w·v ne dépend pas de la distance. Une fois arrêté, avancer doucement vers la ligne ne coûte que
  0,1 par m/s. Rien n'indique qu'il faut **rester** arrêté, sauf la sanction terminale.
- **Potentiel proposé (« enveloppe de freinage »)** : Φ(s) = −k · min(c, max(0, v − v_env(d))), avec
  v_env(d) = √(2·b·max(0, d − d₀)) quand il faut s'arrêter (feu rouge, orange franchissable, stop non marqué, passage
  occupé), et Φ = 0 sinon.
  - Être au-dessus de l'enveloppe coûte. Revenir dessous rapporte immédiatement.
  - À l'arrêt, Φ = 0 qu'il soit rouge ou vert, donc **pas de saut au passage au vert**.
  - Près de la ligne, v_env tend vers 0 : avancer, même doucement, est signalé tout de suite.
  - Au pas terminal d'une violation, la théorie demande Φ = 0, ce qui **rembourserait** k·excès. On recommande de ne
    **pas** rembourser. Cela revient à une pénalité de violation un peu plus forte quand on arrive vite, exactement
    l'esprit du −1 − v de Roach. On s'écarte de l'invariance, mais dans le sens prudent.
  - Notre terme `w_safe` est déjà cette enveloppe, sous forme de **pénalité par pas** (non potentielle). Avec
    b = 3 m/s², elle ne mord que dans les derniers mètres : à 22 km/h, seulement sous environ 6 m de la ligne. Une
    version potentielle et un b plus doux (≈ 2 m/s²) donnent un signal plus tôt.

### 3.2 Récompense « vitesse désirée » (Roach, Toromanoff) ou récompense simple (CaRL)
- Avec r_speed = 1 − |v − v_dés|/v_max et v_dés → 0 au rouge, chaque pas d'attente rapporte. Le critique apprend
  directement que l'arrêt au rouge vaut cher. **Risque documenté** : attendre au vert pour être payé plus tard
  (CaRL, annexe C.1). Roach borne ce risque par la fin d'épisode « bloqué » après 90 s.
- Chez nous, l'équivalent serait un **bonus par pas d'arrêt devant un rouge**. Il est plus dangereux qu'un potentiel
  (l'agent peut chercher à « attraper » des rouges) et devrait rester petit par rapport à la progression. La PBRS de
  la section 3.1 donne l'information sans créer de faille.

### 3.3 Pénalité de violation dépendant de la vitesse
- Roach : feu grillé = **−1 − v**, avec v ≤ 6 m/s, donc de −1 à −7. Le terme en vitesse domine.
- **Pour nous** : le journal mesure un plateau (« foncer » 10,1, « ralentir » 12,0) puis une falaise (« s'arrêter »
  21,5). Avec r_violation = −3 − c·v_franchissement (c ≈ 0,3 par m/s), franchir à 10 m/s coûte −6 et franchir à 2 m/s
  coûte −3,6. La pente continue jusqu'à v → 0 au niveau de la ligne. Là, la différence entre « franchir à 0,5 m/s »
  et « s'arrêter » ne tient plus qu'à un petit écart d'action, que le bruit d'exploration produit naturellement.

### 3.4 Contraintes lagrangiennes (safe RL)
- Ray, Achiam, Amodei, 2019, *Benchmarking Safe Exploration in Deep RL* (Safety Gym, OpenAI) :
  <https://cdn.openai.com/safexp-short.pdf>. PPO-Lagrangien comme référence. CPO fait moins bien que les méthodes
  lagrangiennes.
- Stooke, Achiam, Abbeel, 2020, *Responsive Safety in RL by PID Lagrangian Methods* (ICML 2020) :
  <https://arxiv.org/abs/2007.03964>. La mise à jour classique du multiplicateur est un contrôle intégral qui oscille
  et dépasse. Les termes P et D l'amortissent.
- **Pour nous** : un coût c = 1 par feu grillé et une contrainte « taux ≤ 2 % ». λ monte automatiquement tant que la
  contrainte est violée. **Cela n'aide pas à explorer** : le problème n'est pas que −3 soit trop faible, puisque la
  récompense favorise déjà l'attente. C'est en revanche utile plus tard pour équilibrer automatiquement feux, stops,
  piétons et trafic sans régler cinq poids à la main.

### 3.5 Curriculum inversé et « Go-Explore »
- Florensa, Held, Wulfmeier, Zhang, Abbeel, 2017, *Reverse Curriculum Generation for RL* (CoRL 2017, PMLR 78) :
  <https://arxiv.org/abs/1707.05300> ; billet BAIR : <https://bair.berkeley.edu/blog/2017/12/20/reverse-curriculum>.
  On part d'états proches du but et on s'en éloigne. On ne garde que les départs de **difficulté intermédiaire**
  (taux de réussite entre **10 % et 90 %**), parce que les départs toujours réussis ou toujours ratés n'apportent
  aucun gradient. Les nouveaux départs sont tirés par des actions aléatoires depuis les bons départs. La récompense
  reste éparse.
- Ecoffet, Huizinga, Lehman, Stanley, Clune, 2021, *First return, then explore* (Nature 590) :
  <https://www.nature.com/articles/s41586-020-03157-9>. On archive des états prometteurs, **on y revient** (en
  restaurant l'état du simulateur), puis on explore à partir d'eux.
- **Pour nous** : notre `event_start` est un curriculum inversé **dans l'espace** (distance à la ligne), mais pas
  **dans le temps**. Partir arrêté à 13 m d'un rouge qui dure encore 10 s reste un départ « toujours raté » pour la
  politique actuelle : 88 % des violations ont lieu au feu de départ, 3,3 s médianes après le départ. Selon
  Florensa, ce départ ne donne aucun gradient. Il faut tirer le **temps restant avant le vert** de sorte que le taux
  de réussite soit entre 10 et 90 %. Avec 1 à 3 s restantes, même un démarrage doux réussit. On allonge ensuite.
  Version « Go-Explore » : restaurer des instantanés où l'agent roulait à moins de 1 m/s près d'une ligne rouge.

### 3.6 Critique asymétrique (informations privilégiées)
- Pinto et al., 2018, *Asymmetric Actor Critic for Image-Based Robot Learning* (RSS 2018) :
  <https://arxiv.org/abs/1710.06542>. Le critique voit l'état complet du simulateur, l'acteur ne voit que son
  observation. CaRL donne aussi au critique des scalaires privilégiés.
- **Pour nous** : la valeur de « arrêté au rouge » dépend surtout du **temps restant avant le vert**, que ni l'acteur
  ni le critique ne voient. Les cibles de valeur sont donc très bruitées. Donner ce temps (et la phase du cycle) **au
  critique seulement** réduit cette variance sans rien changer à ce que la politique peut utiliser en conduite.

### 3.7 Pièges connus
1. **Effet « suicide »** (finir l'épisode pour stopper des pénalités). Knox, Allievi, Banzhaf, Schmitt, Stone, 2023,
   *Reward (Mis)design for Autonomous Driving* (Artificial Intelligence 316) : <https://arxiv.org/abs/2104.13906>.
   Ils proposent 8 tests de cohérence. Sur 9 fonctions de récompense publiées, **7 préfèrent un trajet qui s'écrase à
   mi-chemin à rester immobile**. Notre code l'a déjà constaté (`urban_v3` : sortie de route volontaire) et l'a
   corrigé par des pénalités bornées.
   **Recommandations de Knox à garder** : séparer la « vraie » récompense de la mise en forme et **rapporter les deux
   retours**. Nos comparaisons de conducteurs scriptés appliquent déjà leur test n° 2 (ordre des préférences).
2. **Plateau + falaise.** Mesuré dans notre journal. Sullivan, Terry, Black, Dickerson, 2022, *Cliff Diving:
   Exploring Reward Surfaces in RL Environments* (ICML 2022) : <https://arxiv.org/abs/2205.07015>. Ils montrent des
   « falaises » fréquentes dans l'espace des paramètres, dont PPO s'écarte mieux qu'A2C. Le phénomène est voisin mais
   pas identique : chez nous, la falaise est sur le comportement, et le remède est de créer une pente (3.1, 3.3, 3.5).
3. **Pénalités plafonnées par pas.** Une pénalité w·v par pas équivaut à w/Δt par **mètre** parcouru, quelle que soit
   la vitesse. Avec un plafond, au-delà de v_plafond, **rouler plus vite coûte moins cher par mètre**. Exemple avec
   l'ancien `w_zone_speed` (0,02 par m/s, plafonné à 0,15) : v_plafond = 7,5 m/s, soit 27 km/h. Le code l'a désactivé
   (`w_zone_speed = 0`, « PIÈGE »). Le même raisonnement s'applique à `w_safe` plafonné à `safe_cap`.
4. **Limites de temps.** Pardo, Tavakoli, Levdik, Kormushev, 2018, *Time Limits in Reinforcement Learning* (ICML
   2018) : <https://arxiv.org/abs/1712.00378>. Traiter une limite de temps comme une vraie fin d'épisode pénalise
   les comportements lents, dont l'attente. `ppo.py` amorce déjà la valeur sur les épisodes tronqués : c'est correct.
5. **Récompense d'attente non bornée** : attendre au vert (CaRL, Roach). Voir 3.2.
6. **Écart-type global qui fond** : voir 2.1 et 2.5.

---

## 4. Stationnement autonome en RL (comparaison)

- **highway-env `parking`** (<https://highway-env.farama.org/environments/parking/>, code :
  <https://highway-env.farama.org/_modules/highway_env/envs/parking_env/>) : tâche **conditionnée par un but**, à
  actions continues. Récompense = −(Σ wᵢ·|sᵢ − gᵢ|)^p avec **p = 0,5** (un pic étroit au but) et des poids
  [1 ; 0,3 ; 0 ; 0 ; 0,02 ; 0,02] sur (x, y, vx, vy, cos ψ, sin ψ). Succès si la récompense dépasse −0,12. Collision
  −5. Durée 100. Exemple officiel avec **HER**.
- **HER** : Andrychowicz et al., 2017, *Hindsight Experience Replay* (NeurIPS 2017) : <https://arxiv.org/abs/1707.01495>.
  On ré-étiquette les buts a posteriori, ce qui rend apprenable une récompense binaire. **Uniquement hors politique**
  (DDPG, SAC) : non utilisable avec notre PPO. Notre curriculum inversé joue un rôle comparable, en produisant des
  succès tôt.
- **HOPE** : Jiang et al., 2024, *HOPE: A Reinforcement Learning-based Hybrid Policy Path Planner for Diverse Parking
  Scenarios* (arXiv 2405.20579, v4) : <https://arxiv.org/abs/2405.20579> ; code :
  <https://github.com/smallwhite-cy/HOPE>. Une politique hybride, RL et courbes de Reeds-Shepp, avec masque
  d'actions. Leurs références « RL naïf » (tableau II, taux de réussite) :

| Scénario | PPO naïf | SAC naïf | HOPE (PPO + Reeds-Shepp) |
|---|---|---|---|
| Bataille (« vertical »), normal | 93,2 % | 93,8 % | 100 % |
| Créneau, normal | 74,2 % | 33,7 % | 99,4 % |
| Créneau, extrême | 58,4 % | 18,9 % | 94,2 % |

- **Notre résultat** (PPO pur + curriculum inversé, difficulté maximale, départs normaux) : bataille **91 %**, créneau
  (place de 5,6 m) **87 %**, épi **99 %**. C'est **au niveau du PPO naïf de HOPE en bataille, au-dessus en créneau**,
  et en dessous des méthodes hybrides (≈ 97-100 %). Celles-ci utilisent un planificateur géométrique, donc ne sont pas
  du RL pur.
  **Prudence** : scénarios, capteurs, géométrie des places et définitions du succès diffèrent. La comparaison donne
  un ordre de grandeur, pas un classement. Pour un rapport, la formulation honnête serait : « comparable aux
  références PPO publiées, sans planificateur ni démonstrations ».

---

## 5. Recommandations classées pour notre projet

Classées de la plus à la moins prometteuse, au vu de la littérature et de nos mesures (plateau + falaise, critique
qui n'apprend pas la valeur de l'attente). Les recommandations 1 et 2 sont peu coûteuses et peuvent être combinées
dans un même run. La 3 est déjà en cours d'essai (`rl_decel_beta`).

### 1. Curriculum inversé sur le temps restant avant le vert, avec critique asymétrique
- **Changement** : dans `event_start`, régler l'horloge du feu pour que le **temps restant avant le vert**,
  t_r ~ U(0, T_max), soit contrôlé. Commencer à T_max ≈ 3 s, puis l'augmenter (3 → 6 → 12 → 30 s) dès que le taux de
  réussite des départs dépasse environ 80 %. Le reculer si ce taux passe sous environ 20 % : c'est la règle des
  « départs de difficulté intermédiaire » de Florensa. Ajouter **à l'entrée du critique seulement** : t_r normalisé,
  la phase du feu et le temps écoulé dans la phase.
- **Pourquoi** : la falaise vient de ce que l'attente utile dure environ 30 décisions. Avec t_r court, ralentir
  suffit à réussir, et la politique actuelle (qui ralentit déjà) obtient des succès. Chaque allongement demande
  « un peu plus d'attente » : la pente est artificielle mais continue. Le critique privilégié rend la valeur de
  « arrêté au rouge » apprenable (diagnostic 4), comme le font CaRL et Pinto et al. (2018).
- **Coût** : faible. Quelques dizaines de lignes : horloge du feu par environnement, entrée supplémentaire du
  critique, règle d'avancement.
- **Risque** : faible. Il faut que l'acteur ne reçoive **pas** t_r (sinon il ne généralise pas). Il faut aussi
  garder une part de départs « normaux » pour ne pas oublier la conduite.

### 2. Pénalité de violation proportionnelle à la vitesse (et enveloppe de freinage en potentiel)
- **Changement** : r_violation = −3 − c·v_franchissement, avec c ≈ 0,3 s/m (pour feu rouge, stop, refus de priorité ;
  comme le −1 − v de Roach). En option, remplacer `w_safe` (pénalité par pas) par la PBRS « enveloppe de freinage »
  de la section 3.1 : F = γΦ(s') − Φ(s), Φ = −k·min(c, max(0, v − v_env(d))), k ≈ 0,5 à 1, b ≈ 2 m/s², sans
  remboursement au pas terminal de violation.
- **Pourquoi** : cela transforme le plateau « foncer ≈ ralentir » en pente jusqu'à v → 0 sur la ligne. Le dernier pas
  (ne pas franchir) devient un petit écart d'action, que le bruit explore. C'est documenté par Roach, et compatible
  avec la théorie de Ng et al. pour la partie potentielle.
- **Coût** : très faible pour la pénalité (une ligne), faible pour la PBRS (environ 20 lignes, mais attention à la
  répétition d'action : calculer F au niveau de la décision, ou utiliser γ_sim = γ^(1/4) à chaque pas de simulation).
- **Risque** : faible. Il faut vérifier avec les conducteurs scriptés que l'ordre « s'arrête > ralentit > ignore »
  reste net. Il faut aussi surveiller des freinages tardifs et brusques (régler b et la pénalité de confort).

### 3. Loi Beta sur la dimension vitesse (ou les deux), α, β ≥ 1, moyenne en évaluation
- **Changement** : `dist="beta"` (déjà codé, run `rl_decel_beta` en cours). Garder la zone « ≤ −0,6 → vitesse visée
  0 », qui représente 20 % du support : la Beta y met facilement de la masse. Évaluer avec la **moyenne** comme CaRL.
  Le mode est moins bon chez eux, et il devient dégénéré si α = 1.
- **Pourquoi** : l'ablation de Roach donne Gaussienne + entropie coincée, Beta qui « aide substantiellement ». CaRL
  l'utilise aussi. Le bruit devient propre à chaque état, ce qui règle la fonte globale de l'écart-type.
  Andrychowicz et al. ne trouvent pas d'effet de l'écart-type par état sur MuJoCo. L'argument fort est donc celui des
  travaux de conduite, pas un résultat général.
- **Coût** : nul (fait). Alternative si la Beta pose problème : `state_std=True` avec un plancher d'écart-type
  (par exemple ≥ 0,3) sur la seule dimension vitesse.
- **Risque** : faible. Il faut gérer la stabilité numérique près des bornes (écrêter dans [ε, 1 − ε] avant le
  log-prob).

### 4. Perte d'exploration à la Roach après une infraction
- **Changement** : pour les N ≈ 25 dernières décisions (environ 10 s, comme les 100 pas à 10 Hz de Roach) avant une
  fin d'épisode par feu rouge, stop ou piéton, ajouter à la perte λ_exp·KL(π_vitesse(·|s) ‖ Beta(1 ; 2,5)), avec
  λ_exp = 0,05. Avec notre zone morte, Beta(1 ; 4 à 5) est peut-être plus adaptée : P(a ≤ −0,6) passe de 43 % à
  environ 67 %. Nécessite la loi Beta.
- **Pourquoi** : c'est le levier qui a rendu l'entraînement de Roach **stable**. Il cible exactement les états où
  l'exploration manque, sans toucher au volant ni aux autres états.
- **Coût** : faible (mémoriser la cause de fin et l'indice depuis la fin d'épisode dans le tampon).
- **Risque** : moyen. Ce n'est **pas** de l'imitation (aucun expert, aucune démonstration, aucune action cible par
  état). C'est un a priori fixe sur les actions, appliqué après un échec, que Roach présente comme une généralisation
  du bonus d'entropie. Mais c'est une **connaissance du domaine injectée** : à valider avec l'enseignant au regard de
  la contrainte « RL pur ». Il y a aussi un risque de sur-freinage : réduire λ_exp au fil de l'entraînement.

### 5. Action longitudinale discrète (politique hybride)
- **Changement** : remplacer la composante vitesse par une catégorielle sur des vitesses visées
  {0 ; 0,25 ; 0,5 ; 0,75 ; 1} × v_conseillée (comme les {0 ; 4,5 ; 9} m/s de highway-env), suivie par le régulateur P
  existant. Garder le volant en gaussien. log π = log π_cat + log π_gauss, entropies additionnées (H-PPO, Fan et al.,
  2019).
- **Pourquoi** : « vitesse visée 0 » devient une action explicite dont la probabilité est apprise par état et
  maintenue par l'entropie de la catégorielle. Le maintien de l'arrêt revient à choisir la même catégorie. C'est le
  choix de Toromanoff, Think2Drive, highway-env, SMARTS et Isele.
- **Coût** : moyen (tête de réseau, log-prob et entropie, évaluation, export).
- **Risque** : moyen. Vitesse plus « en escalier », interaction avec la pénalité de confort (les changements de
  catégorie font des à-coups). C'est une refonte : à garder si 1 à 4 ne suffisent pas.

### 6. Abstraction temporelle : durée de maintien choisie par l'agent
- **Changement** : ajouter une tête catégorielle k ∈ {1, 2, 4, 8} décisions pendant lesquelles la consigne de vitesse
  est maintenue (FiGAR ; Isele utilisait 1/2/4/8 pas). Ou une option « attendre jusqu'au vert (max 30 s) ». Une
  transition semi-markovienne : R = Σ γ^i r_i, actualisation γ^k dans la GAE.
- **Pourquoi** : une seule décision produit une attente longue, donc il n'y a plus besoin de 30 tirages consécutifs
  favorables.
- **Coût** : élevé (GAE semi-markovien, gestion asynchrone des 256 environnements).
- **Risque** : moyen à élevé (bugs subtils d'actualisation). L'option « attendre » peut être vue comme un comportement
  codé à la main.

### 7. Bruit corrélé dans le temps (si l'on reste en gaussien)
- **Changement** : bruit coloré β = 0,5 par environnement sur la dimension vitesse (Hollenstein et al., 2024 :
  séquences 1/f^β pré-générées, a = μ + σ·ε, log-prob inchangé), ou gSDE avec rééchantillonnage tous les 4 à 8 pas.
- **Pourquoi** : produit des ralentissements cohérents sur plusieurs décisions. Compatible avec PPO, et recommandé
  par défaut pour PPO par ses auteurs.
- **Coût** : faible.
- **Risque** : faible, mais le bénéfice attendu est limité pour une attente de 30 décisions. Pas directement
  compatible avec la Beta.

### 8. PPO-Lagrangien (PID) pour les taux d'infraction (plus tard)
- **Changement** : un coût par type d'infraction et un multiplicateur λ_j par type, mis à jour par un régulateur PID
  (Stooke et al., 2020) vers une cible (par exemple ≤ 2 % de feux grillés, ≤ 0,5 % de piétons percutés).
- **Pourquoi** : équilibre automatiquement feux, stops, piétons et trafic quand tous les paliers sont actifs. N'aide
  pas l'exploration du feu rouge lui-même.
- **Coût** : moyen. **Risque** : oscillations de λ (d'où le PID).

### À éviter ou de faible priorité
- **Monter seulement `ent_coef`** avec l'écart-type global : élargit le bruit partout, ce qui dégrade la conduite sans
  cibler les feux (2.5).
- **ε-greedy étendu dans le temps** ou toute action « forcée » hors politique dans les données de PPO : ratios
  d'importance faux (2.2). Si l'on veut des attentes forcées, il vaut mieux **démarrer** dans ces états (recommandation
  1, Go-Explore).
- **RND ou bonus de comptage** : non ciblé, exploitable (2.6).
- **Bonus par pas d'attente au rouge non borné** : faille « attendre au vert » (3.2).
- **HER** : hors politique, incompatible avec PPO (4).

### Ordre d'expériences suggéré
1. Run A : recommandation 1 + recommandation 2 (pénalité seule) + Beta. Run B : identique avec une gaussienne à
   écart-type par état, pour isoler l'effet de la distribution.
2. Si l'arrêt apparaît mais reste fragile : ajouter la recommandation 4 (perte d'exploration).
3. Si rien n'apparaît après environ 5 M de décisions au palier feux : passer à la recommandation 5 (discret).

Dans tous les cas, suivre le **taux d'arrêts complets**, l'**action longitudinale moyenne à moins de 15 m d'un
rouge**, l'**écart-type ou la concentration de la politique dans ces états**, et le **retour réel séparé du retour
mis en forme** (Knox et al.).

---

## Références (vérifiées en ligne le 21/12/2026)

**Conduite urbaine et simulateurs**
- Zhang, Liniger, Dai, Yu, Van Gool (2021). *End-to-End Urban Driving by Imitating a Reinforcement Learning Coach*.
  ICCV. <https://arxiv.org/abs/2108.08265>
- Jaeger, Dauner, Beißwenger, Gerstenecker, Chitta, Geiger (2025). *CaRL: Learning Scalable Planning Policies with
  Simple Rewards*. CoRL, PMLR 305. <https://arxiv.org/abs/2504.17838>
- Toromanoff, Wirbel, Moutarde (2020). *End-to-End Model-Free Reinforcement Learning for Urban Driving using Implicit
  Affordances*. CVPR. <https://arxiv.org/abs/1911.10868>
- Li, Jia, Wang, Yan (2024). *Think2Drive: Efficient Reinforcement Learning by Thinking with Latent World
  Model for Autonomous Driving (in CARLA-v2)*. ECCV. <https://arxiv.org/abs/2402.16720>
- Isele, Rahimi, Cosgun, Subramanian, Fujimura (2018). *Navigating Occluded Intersections with Autonomous Vehicles
  using Deep Reinforcement Learning*. ICRA. <https://arxiv.org/abs/1705.01196>
- Kumar, Mishra, Chakraborty, Peruru (2025). *Deep RL-based longitudinal control strategy for automated vehicles at
  signalised intersections*. Prépublication arXiv. <https://arxiv.org/abs/2505.08896>
- Zhou et al. (2020). *SMARTS: Scalable Multi-Agent RL Training School for Autonomous Driving*. CoRL.
  <https://arxiv.org/abs/2010.09776>
- Documentation highway-env (actions, intersection, parking) : <https://highway-env.farama.org/>
- Documentation MetaDrive (récompense) : <https://metadrive-simulator.readthedocs.io/en/latest/reward_cost_done.html>
- Delavari, Khanzada, Kwon (2025). *Action Space Reduction Strategies for RL in Autonomous Driving*. Prépublication
  arXiv. <https://arxiv.org/abs/2507.05251>
- Knox, Allievi, Banzhaf, Schmitt, Stone (2023). *Reward (Mis)design for Autonomous Driving*. Artificial
  Intelligence 316. <https://arxiv.org/abs/2104.13906>

**Exploration et paramétrage de la politique**
- Chou, Maturana, Scherer (2017). *Improving Stochastic Policy Gradients in Continuous Control with Deep RL using the
  Beta Distribution*. ICML. <https://proceedings.mlr.press/v70/chou17a.html>
- Fujita, Maeda (2018). *Clipped Action Policy Gradient*. ICML. <https://arxiv.org/abs/1802.07564>
- Andrychowicz et al. (2021). *What Matters in On-Policy RL? A Large-Scale Empirical Study*. ICLR.
  <https://arxiv.org/abs/2006.05990>
- Huang, Dossa, Raffin, Kanervisto, Wang (2022). *The 37 Implementation Details of PPO*. ICLR Blog Track.
  <https://iclr-blog-track.github.io/2022/03/25/ppo-implementation-details>
- Raffin, Kober, Stulp (2021). *Smooth Exploration for Robotic Reinforcement Learning* (gSDE). CoRL, PMLR 164.
  <https://arxiv.org/abs/2005.05719>
- Hollenstein, Martius, Piater (2024). *Colored Noise in PPO: Improved Exploration and Performance through Correlated
  Action Sampling*. AAAI. <https://arxiv.org/abs/2312.11091>
- Eberhard, Hollenstein, Pinneri, Martius (2023). *Pink Noise Is All You Need: Colored Noise Exploration in Deep RL*.
  ICLR. <https://al.is.mpg.de/publications/eberhardetal2023-pinknoise>
- Dabney, Ostrovski, Barreto (2021). *Temporally-Extended ε-Greedy Exploration*. ICLR.
  <https://arxiv.org/abs/2006.01782>
- Sharma, Lakshminarayanan, Ravindran (2017). *Learning to Repeat: Fine Grained Action Repetition for Deep RL*.
  ICLR. <https://arxiv.org/abs/1702.06054>
- Biedenkapp, Rajan, Hutter, Lindauer (2021). *TempoRL: Learning When to Act*. ICML.
  <https://arxiv.org/abs/2106.05262>
- Sutton, Precup, Singh (1999). *Between MDPs and semi-MDPs: A framework for temporal abstraction in RL*. Artificial
  Intelligence 112. <https://people.cs.umass.edu/~barto/courses/cs687/Sutton-Precup-Singh-AIJ99.pdf>
- Fan, Su, Zhang, Yu (2019). *Hybrid Actor-Critic RL in Parameterized Action Space*. IJCAI.
  <https://arxiv.org/abs/1903.01344>
- Burda, Edwards, Storkey, Klimov (2019). *Exploration by Random Network Distillation*. ICLR.
  <https://arxiv.org/abs/1810.12894>
- Tang et al. (2017). *#Exploration: A Study of Count-Based Exploration for Deep RL*. NeurIPS.
  <https://arxiv.org/abs/1611.04717>

**Récompense, contraintes, curriculum**
- Ng, Harada, Russell (1999). *Policy invariance under reward transformations: Theory and application to reward
  shaping*. ICML. <https://andrewng.org/publications/policy-invariance-under-reward-transformations-theory-and-application-to-reward-shaping>
- Wiewiora (2003). *Potential-Based Shaping and Q-Value Initialization are Equivalent*. JAIR 19.
  <https://www.jair.org/index.php/jair/article/view/10338>
- Grześ (2017). *Reward Shaping in Episodic Reinforcement Learning*. AAMAS.
  <https://www.cs.kent.ac.uk/people/staff/mg483/documents/grzes17goals-in-pbrs.pdf>
- Khabibullaev, Dandekar (2026). *Policy Invariance Is Not Learning Invariance: Potential-Based Reward Shaping for
  Navigation with a Limited View*. Prépublication arXiv. <https://arxiv.org/abs/2611.30492>
- Ray, Achiam, Amodei (2019). *Benchmarking Safe Exploration in Deep RL* (Safety Gym). OpenAI.
  <https://cdn.openai.com/safexp-short.pdf>
- Stooke, Achiam, Abbeel (2020). *Responsive Safety in RL by PID Lagrangian Methods*. ICML.
  <https://arxiv.org/abs/2007.03964>
- Florensa, Held, Wulfmeier, Zhang, Abbeel (2017). *Reverse Curriculum Generation for Reinforcement Learning*. CoRL.
  <https://arxiv.org/abs/1707.05300>
- Ecoffet, Huizinga, Lehman, Stanley, Clune (2021). *First return, then explore*. Nature 590.
  <https://www.nature.com/articles/s41586-020-03157-9>
- Pinto, Andrychowicz, Welinder, Zaremba, Abbeel (2018). *Asymmetric Actor Critic for Image-Based Robot Learning*.
  RSS. <https://arxiv.org/abs/1710.06542>
- Pardo, Tavakoli, Levdik, Kormushev (2018). *Time Limits in Reinforcement Learning*. ICML.
  <https://arxiv.org/abs/1712.00378>
- Sullivan, Terry, Black, Dickerson (2022). *Cliff Diving: Exploring Reward Surfaces in RL Environments*. ICML.
  <https://arxiv.org/abs/2205.07015>

**Stationnement**
- Andrychowicz et al. (2017). *Hindsight Experience Replay*. NeurIPS. <https://arxiv.org/abs/1707.01495>
- Jiang, Li, Zhang, Chen, Wang, Yang (2024). *HOPE: A Reinforcement Learning-based Hybrid Policy Path Planner for
  Diverse Parking Scenarios*. arXiv 2405.20579. <https://arxiv.org/abs/2405.20579>
