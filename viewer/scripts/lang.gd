extends RefCounted
## Langue de l'interface. Les textes du code sont en français et servent de clés ; cette table donne l'anglais.
## Godot traduit seul le texte des Label et des Button ; un texte composé (« %d m ») ou dessiné passe par tr().
## Ajouter un texte à l'écran = ajouter sa ligne ici (vérifié par tests/test_lang.py).

const FILE := "user://langue.cfg"
const CODES := ["fr", "en"]

const EN := {
	# menu
	"Le modèle conduit en direct, sur une carte qu'il n'a jamais vue.": "The model drives live, on a map it has never seen.",
	"Épreuve": "Task", "Conduire": "Drive", "Se garer": "Park", "Les deux": "Both", "Taxi": "Taxi",
	"Décor": "Setting", "Ville": "City", "Campagne": "Countryside", "Autoroute": "Highway",
	"Région": "Region", "Région 1": "Region 1", "Région 2": "Region 2", "Région 3": "Region 3",
	"Circulation": "Traffic", "Légère": "Light", "Dense": "Dense", "Très dense": "Very dense",
	"Places occupées": "Occupied spots", "Peu": "Few", "La plupart": "Most", "Presque toutes": "Almost all",
	"Piétons": "Pedestrians", "Foule légère": "Light crowd",
	"Imprévus": "Hazards", "Aucun": "None", "Rares": "Rare", "Fréquents": "Frequent",
	"Stationnement": "Parking", "Créneau": "Parallel", "Bataille": "Perpendicular", "Épi": "Angled",
	"Moment": "Time of day", "Jour": "Day", "Soir": "Evening", "Nuit": "Night",
	"Météo": "Weather", "Dégagé": "Clear", "Pluie": "Rain", "Brouillard": "Fog",
	"Modèle": "Model", "Lidar": "Lidar", "Priorités": "Priorities", "Caméra": "Camera", "Ancien": "Old",
	"Décisions du modèle": "Model decisions", "Affichées": "Shown", "Masquées": "Hidden",
	"Scénario n°": "Scenario no.", "au hasard": "random",
	"Même numéro et mêmes réglages : même course.": "Same number and same settings: same run.",
	"Lancer": "Start", "Démonstration": "Demo",
	"Enchaîne des scénarios variés, jusqu'à ce que tu appuies sur Échap": "Plays varied scenarios one after another, until you press Esc",
	"Courses gardées": "Saved runs", "Revoir": "Replay",
	"%s à %s  ·  %s": "%s at %s  ·  %s", " h ": ":", "n° %s": "no. %s",
	"conduite": "drive", "conduite puis parking": "drive then park", "parking": "parking", "course": "run",
	"Modèle absent de cette machine": "Model not available on this machine",
	"Taxi : tu choisis sur la carte où attend le passager et où il va. La voiture va le chercher, trouve son itinéraire à travers deux villes, la campagne et l'autoroute, et le dépose. Deux modèles se relaient, en roulant.":
		"Taxi: pick on the map where the passenger is waiting and where they are going. The car picks them up, finds its way through two cities, the countryside and the highway, and drops them off. Two models take turns, on the move.",
	"Autoroute : la voiture s'insère, double les camions et les voitures lentes quand la fenêtre est bonne, se rabat, puis prend sa sortie. Un modèle à part, entraîné pour ça. Tu peux faire arriver un bolide à gauche au pire moment.":
		"Highway: the car merges, overtakes trucks and slow cars when the gap is right, moves back over, then takes its exit. A separate model, trained for this. You can send a speeding car up the left lane at the worst moment.",
	"Carrefours à stop et à cédez-le-passage : les voitures de la route prioritaire ne s'arrêtent plus pour nous. Le modèle regarde, attend un intervalle suffisant et décide quand y aller. Les bâtiments lui cachent la vue.":
		"Stop and yield junctions: cars on the priority road no longer stop for us. The model looks, waits for a large enough gap and decides when to go. Buildings block its view.",
	"Ce modèle n'a ni lidar ni information toute faite : il conduit en regardant deux petites images de caméra, affichées pendant la course. Au stationnement, l'autre modèle prend le relais, au lidar.":
		"This model has no lidar and no ready-made information: it drives by looking at two small camera images, shown during the run. For parking, the other model takes over, using lidar.",
	"Ancien modèle, qui n'a jamais appris les imprévus ni les parkings mal rangés. Avec le même numéro de scénario, la comparaison est directe.":
		"Old model, which never learned hazards or messy car parks. With the same scenario number, the comparison is direct.",
	"Un second modèle, entraîné séparément, gare la voiture sur un parking.": "A second model, trained separately, parks the car in a car park.",
	"Pluie : 30 % d'adhérence en moins et capteurs un peu brouillés. Le modèle sait que la route glisse.":
		"Rain: 30% less grip and slightly noisy sensors. The model knows the road is slippery.",
	"Brouillard : les distances perçues par le modèle deviennent imprécises (erreurs de 1 à 2 m).":
		"Fog: the distances the model perceives become imprecise (errors of 1 to 2 m).",
	"Le modèle de conduite roule et s'arrête devant les places, puis passe la main au modèle de stationnement. Plus la rue est chargée, plus il y a de voitures garées.":
		"The driving model drives and stops by the spots, then hands over to the parking model. The busier the street, the more parked cars there are.",
	"À la campagne, on croise peu de piétons. Imprévus : un chevreuil, un sanglier ou un renard traverse, une voiture mal garée déborde, ou celle de devant pile.":
		"There are few pedestrians in the countryside. Hazards: a deer, a wild boar or a fox crosses, a badly parked car sticks out, or the car in front slams on the brakes.",
	"Imprévus : un enfant surgit sans regarder, une voiture mal garée déborde, ou la voiture de devant pile. Tu peux aussi les provoquer pendant la course.":
		"Hazards: a child runs out without looking, a badly parked car sticks out, or the car in front slams on the brakes. You can also trigger them during the run.",
	"Le numéro de scénario doit être un nombre entier.": "The scenario number must be a whole number.",
	# états et erreurs
	"Chargement du modèle…": "Loading the model…", "Préparation du scénario…": "Preparing the scenario…",
	"Course illisible.": "This run cannot be read.", "Erreur : %s": "Error: %s",
	"modèle absent de cette machine": "model not available on this machine",
	"aucun emplacement de stationnement sur ces cartes": "no parking spot on these maps",
	"options invalides": "invalid options",
	"aucun itinéraire entre ces endroits": "no route between these places", "choisis une autre rue": "choose another street",
	"Environnement Python introuvable : %s\nVoir « Installation » dans README.md.": "Python environment not found: %s\nSee “Try it” in README.en.md.",
	"Impossible d'ouvrir une connexion locale.": "Cannot open a local connection.",
	"Impossible de lancer la simulation Python.": "Cannot start the Python simulation.",
	"La simulation Python ne démarre pas (voir la console).": "The Python simulation does not start (see the console).",
	"La simulation Python s'est arrêtée (voir la console).": "The Python simulation has stopped (see the console).",
	# carte du taxi
	"La voiture se prépare…": "The car is getting ready…",
	"Itinéraire, circulation et décor de toute la région.": "Route, traffic and scenery for the whole region.",
	"Chargement de la région…": "Loading the region…",
	"La première fois, elle met une quinzaine de secondes à se construire.": "The first time, it takes about fifteen seconds to build.",
	"Appeler la voiture": "Call the car", "Recommencer": "Start over", "Au hasard": "Random", "Menu": "Menu",
	"M ou Échap : fermer · molette : zoom · glisser : déplacer": "M or Esc: close · wheel: zoom · drag: move",
	"Où est le passager ?": "Where is the passenger?", "Où veut-il aller ?": "Where do they want to go?", "Prêt": "Ready",
	"Clique sur une rue. Molette : zoom, glisser : déplacer la carte.": "Click on a street. Wheel: zoom, drag: move the map.",
	"Clique sur sa destination, dans une ville, à la campagne, où tu veux.": "Click on their destination, in a city, in the countryside, anywhere.",
	"La voiture choisit seule son itinéraire, par la route ou par l'autoroute.": "The car chooses its own route, by road or by highway.",
	"Trop près du passager : choisis un endroit plus loin.": "Too close to the passenger: choose a place further away.",
	"Passager": "Passenger", "Destination": "Destination",
	# barre d'outils et aide
	"Poursuite": "Chase", "Dessus": "Top", "Orbite": "Orbit", "Cinéma": "Cinema", "Conducteur": "Driver",
	"L  Décisions": "L  Decisions", "B  Cerveau": "B  Brain", "Y  Yeux": "Y  Eyes", "S  Son": "S  Sound",
	"Espace pause · ← → ±5 s · + − vitesse · 1 poursuite · 2 dessus · 3 orbite · 4 cinéma · 5 conducteur · M carte · I itinéraire · L lidar · R début · H aide":
		"Space pause · ← → ±5 s · + − speed · 1 chase · 2 top · 3 orbit · 4 cinema · 5 driver · M map · I route · L lidar · R start · H help",
	"Espace pause · ← → ±5 s · + − vitesse · I itinéraire · M carte · B cerveau · G ralenti · P garder la course · R revoir · N nouvelle · Échap menu":
		"Space pause · ← → ±5 s · + − speed · I route · M map · B brain · G slow motion · P save the run · R replay · N new · Esc menu",
	"Provoquer": "Trigger",
	"E   Un enfant surgit": "E   A child runs out", "E   Un animal surgit": "E   An animal runs out",
	"E   Un enfant ou animal surgit": "E   A child or animal runs out",
	"F   La voiture devant pile": "F   Car in front brakes hard", "V   Voiture mal garée": "V   Badly parked car", "O   Feu orange": "O   Amber light",
	"E   Un bolide arrive à gauche": "E   Speeding car on the left", "V   Un camion déboîte": "V   A truck pulls out",
	# messages brefs
	"La course est terminée": "The run is over", "Pas pendant le stationnement": "Not while parking",
	"Enregistrement impossible": "Could not save", "Course gardée : à revoir depuis le menu": "Run saved: replay it from the menu",
	"Ce réseau n'a pas été cartographié": "This network has not been mapped",
	"Ce modèle conduit au lidar, sans caméra": "This model drives with lidar, no camera",
	"Course enregistrée : ses neurones ne changent plus": "Recorded run: its neurons no longer change",
	"Ce sera pour la prochaine course (N)": "This will apply to the next run (N)",
	"Ralenti automatique activé": "Automatic slow motion on", "Ralenti automatique désactivé": "Automatic slow motion off",
	"Évité !": "Avoided!",
	"Impossible ici : une voiture ou un arrêt gêne": "Not possible here: a car or a stop is in the way",
	"Aucune voiture qui roule juste devant": "No car driving just ahead",
	"Une voiture mal garée t'attend plus loin": "A badly parked car awaits you further on",
	"Impossible ici : pas de place plus loin": "Not possible here: no room further on",
	"Aucun feu vert à moins de 90 m": "No green light within 90 m",
	"Aucune voiture assez proche devant": "No car close enough ahead",
	"Impossible maintenant : la voie de gauche est occupée derrière": "Not possible now: the left lane is occupied behind",
	"Il faut être à gauche, avec quelqu'un à dépasser devant": "You must be in the left lane, with someone to overtake ahead",
	# frise
	"Zone éteinte : %s": "Zone off: %s", "Zone rallumée : %s": "Zone back on: %s", "« %s »": "“%s”",
	"Feu": "Light", "Stop": "Stop", "Cédez le passage": "Yield",
	# fin de course
	"Arrivée à destination": "Destination reached", "Sortie de route": "Off the road", "Voie d'en face": "Oncoming lane",
	"Contresens": "Wrong way", "Bloqué": "Stuck", "Temps écoulé": "Time is up", "Feu rouge grillé": "Ran a red light",
	"Stop non marqué": "Ran a stop sign", "Refus de priorité à un piéton": "Failed to yield to a pedestrian",
	"Piéton percuté": "Pedestrian hit", "Accrochage": "Collision with a car", "Obstacle percuté": "Obstacle hit",
	"Refus de priorité": "Failed to yield", "Orange grillé": "Ran an amber light", "Queue de poisson": "Cut someone off",
	"Dépassement par la droite": "Overtook on the right", "Sortie manquée": "Missed the exit", "Garé !": "Parked!",
	"Arrivé à destination": "Arrived at destination", "Collision en se garant": "Collision while parking",
	"Sortie du parking": "Left the car park", "%s percuté": "%s hit",
	"R : revoir   ·   N : nouvelle course   ·   Échap : menu": "R: replay   ·   N: new run   ·   Esc: menu",
	"Zone éteinte : %s\nC : la même course, cerveau intact   ·   ": "Zone off: %s\nC: the same run, brain intact   ·   ",
	"parcourus": "driven", "de conduite": "driving time", "de moyenne": "on average",
	"arrêt (%d s d'attente)": "stop (%d s waiting)", "arrêts (%d s d'attente)": "stops (%d s waiting)",
	"véhicules dépassés": "vehicles overtaken", "freinage le plus fort": "hardest braking",
	"%d sur %d": "%d of %d", "aucun": "none", "imprévus évités": "hazards avoided", "imprévu": "hazards",
	"Au plus près d'un imprévu : %s de la carrosserie.": "Closest to a hazard: %s from the bodywork.",
	"Au plus près d'un imprévu : contact.": "Closest to a hazard: contact.",
	"Vitesse (bleu) et vitesse autorisée (gris)": "Speed (blue) and speed limit (grey)",
	"Vitesse (bleu) et vitesse autorisée (gris), imprévus en rose": "Speed (blue) and speed limit (grey), hazards in pink",
	# bandeau et compteur
	"t = %4.1f s   en direct": "t = %4.1f s   live", "n° %d   ": "no. %d   ",
	"Stationnement en bataille": "Perpendicular parking", "Stationnement en épi": "Angled parking", "Stationnement en créneau": "Parallel parking",
	"   manœuvres %d   récompense %5.1f": "   manoeuvres %d   reward %5.1f", "   récompense %6.1f": "   reward %6.1f",
	"   imprévus %d/%d": "   hazards %d/%d", "   dépassés %d": "   overtaken %d",
	"%s  ·  scénario « %s »": "%s  ·  scenario “%s”", "Conduite  ·  %s": "Driving  ·  %s",
	"autoroute": "highway", "route": "road",
	"Place : %.2f m · %d°": "Spot: %.2f m · %d°", "attend que la voie soit libre": "waiting for the lane to clear",
	"marche arrière": "reversing", "marche avant": "moving forward", "arrêt": "stopped",
	"Voiture mal garée": "Badly parked car", "Enfant": "Child", "Chevreuil": "Deer", "Sanglier": "Wild boar", "Renard": "Fox",
	"ensuite : %s": "then: %s",
	"Voie libre": "Clear road",
	"Feu   ·  %d m": "Light  ·  %d m", "Feu vert  ·  %d m": "Green light  ·  %d m", "Feu orange  ·  %d m": "Amber light  ·  %d m", "Feu rouge  ·  %d m": "Red light  ·  %d m",
	"Cédez le passage  ·  %d m": "Yield  ·  %d m", "À gauche : laisser passer en face  ·  %d m": "Turning left: yield to oncoming traffic  ·  %d m",
	"Stop  ·  %d m": "Stop  ·  %d m", "Passage piéton  ·  %d m": "Pedestrian crossing  ·  %d m",
	"Route prioritaire  ·  %d voiture": "Priority road  ·  %d car", "Route prioritaire  ·  %d voitures": "Priority road  ·  %d cars",
	"%d cachée par un bâtiment": "%d hidden by a building", "%d cachées par un bâtiment": "%d hidden by a building",
	"attend un intervalle suffisant": "waiting for a large enough gap", "regarde si la voie est libre": "checking whether the way is clear",
	"Voiture mal garée  ·  %d m": "Badly parked car  ·  %d m", "se décaler pour passer": "move over to get past",
	"%s sur la route !  ·  %d m": "%s on the road!  ·  %d m", "freinage d'urgence ou évitement": "emergency braking or swerve",
	"Places à droite  ·  %d m": "Spots on the right  ·  %d m", "arrêt demandé, puis stationnement": "stop requested, then parking",
	# taxi en course
	"Taxi  ·  %s": "Taxi  ·  %s", "passager dans %.1f km": "passenger in %.1f km", "arrivée dans %.1f km": "arrival in %.1f km", "à l'arrêt": "stopped",
	"Le passager monte": "The passenger gets in", "portière arrière droite": "rear right door",
	"Paiement accepté  ·  %s": "Payment accepted  ·  %s", "merci, bonne journée !": "thank you, have a nice day!",
	"Paiement par carte  ·  %s": "Card payment  ·  %s", "présentez votre carte": "present your card",
	"Le passager s'en va": "The passenger leaves", "Le passager descend": "The passenger gets out", "bonne journée !": "have a nice day!",
	"Passager  ·  %d m": "Passenger  ·  %d m", "Destination  ·  %d m": "Destination  ·  %d m", "arrêt demandé": "stop requested",
	# autoroute
	"Voie d'insertion  ·  encore %d m": "Merging lane  ·  %d m left", "Voie de sortie": "Exit lane", "90 km/h, puis la bretelle": "90 km/h, then the ramp",
	"Sortie  ·  %d m": "Exit  ·  %d m", "rejoindre la voie de droite": "move to the right lane", "rester à droite": "stay on the right",
	"Camion devant  ·  %d m  ·  %d km/h": "Truck ahead  ·  %d m  ·  %d km/h", "Utilitaire devant  ·  %d m  ·  %d km/h": "Van ahead  ·  %d m  ·  %d km/h",
	"Voiture devant  ·  %d m  ·  %d km/h": "Car ahead  ·  %d m  ·  %d km/h",
	"voie de gauche : pas d'autre voie pour doubler": "left lane: no other lane to overtake in", "Voie de gauche": "Left lane",
	"sortie dans %.1f km": "exit in %.1f km",
	"doubler": "overtake", "s'insérer": "merge", "se rabattre": "move back over",
	"fenêtre bonne pour %s": "good gap to %s", "une voiture est à notre hauteur": "a car is alongside",
	"quelqu'un arrive derrière dans %.1f s": "someone is coming up behind in %.1f s", "pas la place pour %s": "no room to %s",
	# panneau des décisions
	"Feu ou stop": "Light or stop", "Voitures": "Cars", "Imprévu": "Hazard",
	"Devant": "Ahead", "À gauche": "On the left", "À droite": "On the right", "La sortie": "The exit",
	"Volant": "Steering", "gauche": "left", "droite": "right", "droit": "straight",
	"Accélérateur": "Throttle", "vers l'avant": "forward", "vers l'arrière": "backward", "neutre": "neutral",
	"Vise l'arrêt": "Target: stop", "Vise %d km/h": "Target: %d km/h",
	"accélère": "speeding up", "freine": "braking", "maintient": "holding speed", "Ce qui le fait ralentir": "What slows it down",
	# cerveau
	"Feux et stops": "Lights and stops", "Piétons, voitures, imprévus": "Pedestrians, cars, hazards",
	"Feux, priorités, imprévus": "Lights, priorities, hazards", "Piétons, voitures": "Pedestrians, cars", "20 au hasard": "20 at random",
	"Le réseau de stationnement conduit : c'est un autre cerveau.": "The parking network is driving: it is another brain.",
	"Le réseau de l'autoroute conduit : c'est un autre cerveau.": "The highway network is driving: it is another brain.",
	"l'arrêt": "a stop", "tout droit": "straight ahead", "%d %% à gauche": "%d%% left", "%d %% à droite": "%d%% right", "aucun effet": "no effect",
	"Ce qu'il perçoit": "What it perceives", "Ce qu'il en fait": "What it makes of it", "Effet sur la conduite": "Effect on driving",
	"256 neurones": "256 neurons", "256 neurones · clic pour éteindre": "256 neurons · click to switch off", "les %d autres": "the other %d",
	"Il vise %s": "It aims for %s", "volant : %s": "steering: %s", "intact, il viserait %s, %s": "intact, it would aim for %s, %s",
	"en sommeil": "asleep", "s'éteint…": "switching off…", "se rallume…": "switching on…", "éteinte": "off",
	"ferait %s": "would give %s", "ne ferait rien ici": "would do nothing here",
	# caméra et habitacle
	"Ce que voit la voiture": "What the car sees", "Grand-angle (115°)": "Wide angle (115°)", "Longue portée (33°)": "Long range (33°)",
	"autonome": "self-driving",
}

static var _table: Translation


## Langue de départ : --lang=fr ou --lang=en, sinon la dernière choisie dans le menu, sinon le français.
static func start() -> void:
	if _table == null:
		_table = Translation.new()
		_table.locale = "en"
		for key in EN:
			_table.add_message(key, EN[key])
		TranslationServer.add_translation(_table)
	var code := "fr"
	var kept := ConfigFile.new()
	if kept.load(FILE) == OK:
		code = str(kept.get_value("interface", "langue", code))
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--lang="):
			code = a.substr(7)
	TranslationServer.set_locale(code if code in CODES else "fr")


## Change la langue tout de suite, et la garde pour les prochains lancements.
static func choose(code: String) -> void:
	TranslationServer.set_locale(code)
	var kept := ConfigFile.new()
	kept.set_value("interface", "langue", code)
	kept.save(FILE)


static func current() -> String:
	return "en" if TranslationServer.get_locale().begins_with("en") else "fr"
