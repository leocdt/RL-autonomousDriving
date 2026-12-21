extends RefCounted
## Piétons articulés générés entièrement par code (aucun fichier externe), style low-poly propre.
##
## API (appelée par main.gd) :
##   make_ped(id) -> Node3D : piéton n° id. L'apparence (sexe, âge, taille, corpulence, peau, coiffure,
##       vêtements, chaussures, accessoires, manière de marcher) est tirée de façon déterministe de id.
##       Pieds au sol en y = 0 ; l'avant du piéton est l'axe +X local (rotation.y = cap de la simulation).
##   animate_ped(p, phase, walking, time) : à appeler à chaque image (phase du cycle de marche en rad,
##       marche / attente, temps de lecture en s). Transition marche ⇄ attente lissée.
##
## Maillages : surfaces lisses construites par « loft » de sections elliptiques (membres effilés, torse,
## tête, cheveux, chaussures…). Chaque maillage est généré une seule fois puis partagé par tous les
## piétons (cache statique) ; les matériaux sont partagés par couleur. Un piéton = un squelette de
## nœuds (bassin, colonne, tête, épaules/coudes/poignets, hanches/genoux/chevilles) + ~20 instances.
##
## Marche : cinématique inverse à deux segments par jambe. Le pied d'appui reste posé au sol avec un
## déroulé talon → pied à plat → orteils ; le pied oscillant suit une trajectoire lissée (Hermite)
## qui dégage les orteils ; la hauteur du bassin découle des jambes d'appui (pendule inversé : 2
## rebonds par cycle) ; rotation, inclinaison et translation latérale du bassin, contre-rotation des
## épaules, bras en opposition avec flexion du coude, tête stabilisée. Quand le piéton se déplace
## réellement, la phase est intégrée à partir de la distance parcourue (pas de glissement des pieds,
## longueur de foulée selon la vitesse et la taille) ; à l'arrêt (marche sur place) elle suit `phase`.

# --------------------------------------------------------------------------------------------------
# Palettes (sRGB)
# --------------------------------------------------------------------------------------------------
const SKINS := [Color(0.98, 0.85, 0.75), Color(0.95, 0.78, 0.65), Color(0.89, 0.69, 0.55),
		Color(0.80, 0.59, 0.43), Color(0.67, 0.47, 0.32), Color(0.52, 0.35, 0.23),
		Color(0.39, 0.26, 0.17), Color(0.30, 0.20, 0.14)]
const HAIRS := [Color(0.05, 0.045, 0.04), Color(0.13, 0.085, 0.055), Color(0.24, 0.15, 0.08),
		Color(0.40, 0.27, 0.15), Color(0.72, 0.56, 0.32), Color(0.85, 0.72, 0.45),
		Color(0.55, 0.24, 0.10)]
const GREYS := [Color(0.52, 0.51, 0.50), Color(0.72, 0.71, 0.69), Color(0.86, 0.85, 0.83)]
const TOPS := [Color(0.12, 0.16, 0.30), Color(0.09, 0.09, 0.10), Color(0.26, 0.27, 0.29),
		Color(0.55, 0.56, 0.58), Color(0.90, 0.90, 0.88), Color(0.86, 0.80, 0.68),
		Color(0.38, 0.41, 0.22), Color(0.16, 0.33, 0.24), Color(0.47, 0.11, 0.15),
		Color(0.78, 0.18, 0.15), Color(0.86, 0.64, 0.17), Color(0.90, 0.46, 0.14),
		Color(0.12, 0.45, 0.50), Color(0.46, 0.64, 0.84), Color(0.20, 0.33, 0.70),
		Color(0.90, 0.58, 0.67), Color(0.58, 0.51, 0.74), Color(0.42, 0.28, 0.18)]
const COATS := [Color(0.70, 0.52, 0.32), Color(0.10, 0.10, 0.11), Color(0.13, 0.17, 0.29),
		Color(0.28, 0.29, 0.31), Color(0.34, 0.37, 0.22), Color(0.43, 0.13, 0.15),
		Color(0.78, 0.70, 0.56), Color(0.36, 0.43, 0.52), Color(0.50, 0.33, 0.20)]
const KIDS := [Color(0.88, 0.18, 0.15), Color(0.96, 0.78, 0.15), Color(0.18, 0.40, 0.82),
		Color(0.25, 0.65, 0.32), Color(0.95, 0.52, 0.68), Color(0.96, 0.50, 0.12),
		Color(0.40, 0.72, 0.90), Color(0.55, 0.35, 0.75)]
const PANTS := [Color(0.20, 0.29, 0.46), Color(0.13, 0.17, 0.28), Color(0.42, 0.52, 0.66),
		Color(0.09, 0.09, 0.10), Color(0.26, 0.27, 0.29), Color(0.66, 0.59, 0.43),
		Color(0.14, 0.17, 0.27), Color(0.36, 0.26, 0.18), Color(0.46, 0.46, 0.48),
		Color(0.33, 0.35, 0.22)]
const SKIRTS := [Color(0.09, 0.09, 0.10), Color(0.13, 0.16, 0.29), Color(0.47, 0.12, 0.16),
		Color(0.68, 0.52, 0.34), Color(0.40, 0.40, 0.42), Color(0.24, 0.33, 0.50),
		Color(0.20, 0.36, 0.28)]
const DRESSES := [Color(0.75, 0.16, 0.16), Color(0.13, 0.17, 0.32), Color(0.09, 0.09, 0.10),
		Color(0.12, 0.45, 0.48), Color(0.85, 0.62, 0.18), Color(0.22, 0.42, 0.30),
		Color(0.58, 0.45, 0.72), Color(0.92, 0.88, 0.80)]
const TIGHTS := [Color(0.06, 0.06, 0.07), Color(0.06, 0.06, 0.07), Color(0.20, 0.20, 0.22),
		Color(0.30, 0.18, 0.16)]
const SNEAKERS := [Color(0.93, 0.93, 0.92), Color(0.93, 0.93, 0.92), Color(0.10, 0.10, 0.11),
		Color(0.45, 0.46, 0.48), Color(0.15, 0.20, 0.35), Color(0.75, 0.16, 0.14),
		Color(0.80, 0.76, 0.66)]
const LEATHER := [Color(0.08, 0.07, 0.07), Color(0.30, 0.17, 0.09), Color(0.45, 0.28, 0.14),
		Color(0.16, 0.10, 0.07)]
const HATS := [Color(0.75, 0.15, 0.13), Color(0.13, 0.16, 0.29), Color(0.45, 0.45, 0.47),
		Color(0.86, 0.64, 0.17), Color(0.09, 0.09, 0.10), Color(0.12, 0.45, 0.50),
		Color(0.90, 0.90, 0.88), Color(0.76, 0.68, 0.52)]
const BAGS := [Color(0.09, 0.09, 0.10), Color(0.32, 0.19, 0.10), Color(0.62, 0.43, 0.24),
		Color(0.14, 0.18, 0.32), Color(0.62, 0.14, 0.14), Color(0.34, 0.37, 0.24),
		Color(0.45, 0.46, 0.48), Color(0.80, 0.74, 0.62)]

# --------------------------------------------------------------------------------------------------
# Géométrie de référence (piéton de 1,75 m). Lignes : [y, cx, cz, ra (avant-arrière), rb (latéral), n]
# (n = exposant de super-ellipse : 2 = ellipse, plus grand = plus « carré »). ra = rb = 0 : pointe.
# --------------------------------------------------------------------------------------------------
const TORSO_M := [[-0.035, 0.0, 0.0, 0.0, 0.0], [-0.03, 0.0, 0.0, 0.096, 0.144, 2.3],
		[-0.02, 0.0, 0.0, 0.101, 0.149, 2.3], [0.04, 0.002, 0.0, 0.104, 0.152, 2.3],
		[0.12, 0.006, 0.0, 0.110, 0.157, 2.3], [0.20, 0.012, 0.0, 0.118, 0.168, 2.35],
		[0.28, 0.012, 0.0, 0.120, 0.181, 2.4], [0.34, 0.006, 0.0, 0.113, 0.190, 2.4],
		[0.38, -0.004, 0.0, 0.102, 0.196, 2.4], [0.41, -0.010, 0.0, 0.088, 0.188, 2.5],
		[0.432, -0.013, 0.0, 0.073, 0.155, 2.3], [0.452, -0.013, 0.0, 0.058, 0.098, 2.1],
		[0.465, -0.013, 0.0, 0.050, 0.062, 2.0], [0.471, -0.013, 0.0, 0.0, 0.0]]
const TORSO_F := [[-0.005, 0.0, 0.0, 0.0, 0.0], [0.0, 0.0, 0.0, 0.082, 0.118, 2.2],
		[0.01, 0.0, 0.0, 0.086, 0.122, 2.2], [0.05, 0.002, 0.0, 0.090, 0.126, 2.2],
		[0.13, 0.008, 0.0, 0.096, 0.134, 2.2], [0.20, 0.022, 0.0, 0.112, 0.146, 2.2],
		[0.25, 0.024, 0.0, 0.114, 0.152, 2.25], [0.30, 0.010, 0.0, 0.104, 0.162, 2.3],
		[0.35, -0.004, 0.0, 0.092, 0.174, 2.35], [0.385, -0.010, 0.0, 0.078, 0.168, 2.45],
		[0.41, -0.013, 0.0, 0.064, 0.135, 2.25], [0.428, -0.013, 0.0, 0.050, 0.085, 2.05],
		[0.44, -0.013, 0.0, 0.044, 0.054, 2.0], [0.446, -0.013, 0.0, 0.0, 0.0]]
const PELVIS_M := [[-0.118, -0.004, 0.0, 0.0, 0.0], [-0.11, -0.004, 0.0, 0.045, 0.065],
		[-0.09, -0.006, 0.0, 0.082, 0.122], [-0.055, -0.010, 0.0, 0.104, 0.152],
		[0.0, -0.008, 0.0, 0.110, 0.164], [0.06, -0.004, 0.0, 0.106, 0.158],
		[0.12, 0.0, 0.0, 0.102, 0.149], [0.145, 0.0, 0.0, 0.090, 0.130], [0.152, 0.0, 0.0, 0.0, 0.0]]
const PELVIS_F := [[-0.118, -0.006, 0.0, 0.0, 0.0], [-0.11, -0.006, 0.0, 0.047, 0.07],
		[-0.09, -0.009, 0.0, 0.088, 0.13], [-0.055, -0.014, 0.0, 0.112, 0.165],
		[0.0, -0.010, 0.0, 0.116, 0.177], [0.06, -0.004, 0.0, 0.106, 0.160],
		[0.12, 0.0, 0.0, 0.094, 0.134], [0.145, 0.0, 0.0, 0.082, 0.116], [0.152, 0.0, 0.0, 0.0, 0.0]]
const THIGH := [[0.062, 0.0, 0.0, 0.0, 0.0], [0.055, 0.0, 0.0, 0.05, 0.05],
		[0.035, 0.0, 0.0, 0.079, 0.077], [0.0, 0.003, 0.0, 0.088, 0.084],
		[-0.08, 0.005, 0.0, 0.086, 0.080], [-0.18, 0.005, 0.0, 0.078, 0.072],
		[-0.30, 0.004, 0.0, 0.068, 0.063], [-0.40, 0.003, 0.0, 0.058, 0.054],
		[-0.425, 0.002, 0.0, 0.050, 0.047], [-0.44, 0.002, 0.0, 0.036, 0.034],
		[-0.45, 0.002, 0.0, 0.0, 0.0]]
const SHIN_PANTS := [[0.055, 0.0, 0.0, 0.0, 0.0], [0.048, 0.0, 0.0, 0.042, 0.040],
		[0.032, 0.0, 0.0, 0.064, 0.060], [0.0, 0.0, 0.0, 0.066, 0.061],
		[-0.12, -0.004, 0.0, 0.063, 0.058], [-0.26, -0.002, 0.0, 0.059, 0.055],
		[-0.405, 0.006, 0.0, 0.058, 0.054], [-0.413, 0.006, 0.0, 0.050, 0.046],
		[-0.416, 0.006, 0.0, 0.0, 0.0]]
const SHIN_BARE := [[0.06, 0.002, 0.0, 0.0, 0.0], [0.05, 0.002, 0.0, 0.036, 0.034],
		[0.03, 0.003, 0.0, 0.046, 0.044], [0.0, 0.002, 0.0, 0.048, 0.045],
		[-0.04, 0.0, 0.0, 0.050, 0.046], [-0.10, -0.008, 0.0, 0.055, 0.049],
		[-0.16, -0.008, 0.0, 0.053, 0.047], [-0.26, -0.003, 0.0, 0.041, 0.037],
		[-0.36, 0.0, 0.0, 0.032, 0.029], [-0.44, 0.004, 0.0, 0.031, 0.028],
		[-0.452, 0.004, 0.0, 0.0, 0.0]]
const THIGH_BARE := [[0.062, 0.0, 0.0, 0.0, 0.0], [0.055, 0.0, 0.0, 0.045, 0.045],
		[0.035, 0.0, 0.0, 0.069, 0.065], [0.0, 0.003, 0.0, 0.079, 0.073],
		[-0.08, 0.005, 0.0, 0.079, 0.072], [-0.18, 0.006, 0.0, 0.071, 0.066],
		[-0.30, 0.006, 0.0, 0.058, 0.054], [-0.38, 0.006, 0.0, 0.050, 0.047],
		[-0.42, 0.006, 0.0, 0.046, 0.044], [-0.44, 0.006, 0.0, 0.036, 0.034],
		[-0.452, 0.006, 0.0, 0.0, 0.0]]
const UARM := [[0.03, 0.0, 0.0, 0.0, 0.0], [0.026, 0.0, 0.0, 0.022, 0.024],
		[0.016, 0.0, 0.0, 0.040, 0.042], [0.0, 0.0, 0.0, 0.047, 0.048],
		[-0.03, 0.002, 0.0, 0.048, 0.046], [-0.10, 0.0, 0.0, 0.044, 0.041],
		[-0.20, 0.0, 0.0, 0.040, 0.036], [-0.29, 0.0, 0.0, 0.037, 0.034],
		[-0.32, 0.0, 0.0, 0.031, 0.029], [-0.34, 0.0, 0.0, 0.018, 0.016], [-0.348, 0.0, 0.0, 0.0, 0.0]]
const FARM := [[0.04, 0.0, 0.0, 0.0, 0.0], [0.03, 0.0, 0.0, 0.028, 0.028],
		[0.01, 0.0, 0.0, 0.038, 0.036], [-0.04, 0.0, 0.0, 0.041, 0.037],
		[-0.12, 0.0, 0.0, 0.035, 0.031], [-0.20, 0.0, 0.0, 0.028, 0.024],
		[-0.25, 0.0, 0.0, 0.025, 0.021], [-0.262, 0.0, 0.0, 0.019, 0.015], [-0.268, 0.0, 0.0, 0.0, 0.0]]
const HAND := [[0.016, 0.0, 0.0, 0.0, 0.0], [0.01, 0.0, 0.0, 0.020, 0.014, 2.4],
		[-0.01, 0.0, 0.0, 0.031, 0.017, 2.6], [-0.05, 0.002, 0.0, 0.042, 0.019, 2.8],
		[-0.09, 0.0, 0.003, 0.042, 0.017, 2.8], [-0.13, -0.002, 0.008, 0.037, 0.014, 2.6],
		[-0.16, -0.004, 0.013, 0.027, 0.012, 2.4], [-0.172, -0.004, 0.015, 0.015, 0.009],
		[-0.178, -0.004, 0.016, 0.0, 0.0]]
# Chaussure : lignes [x, cy, cz, ry (vertical), rz (latéral), n], loft vers l'avant (+X).
const SHOE := [[-0.079, -0.032, 0.0, 0.0, 0.0], [-0.075, -0.032, 0.0, 0.030, 0.027, 2.5],
		[-0.063, -0.029, 0.0, 0.046, 0.038, 2.6], [-0.035, -0.027, 0.0, 0.051, 0.044, 2.6],
		[0.0, -0.030, 0.0, 0.048, 0.046, 2.6], [0.05, -0.042, 0.0, 0.036, 0.048, 2.6],
		[0.10, -0.050, 0.0, 0.028, 0.050, 2.6], [0.15, -0.054, 0.0, 0.024, 0.048, 2.6],
		[0.185, -0.056, 0.0, 0.020, 0.042, 2.5], [0.207, -0.057, 0.0, 0.015, 0.032, 2.4],
		[0.216, -0.058, 0.0, 0.010, 0.020], [0.221, -0.058, 0.0, 0.0, 0.0]]
const SOLE := [[-0.081, -0.071, 0.0, 0.0, 0.0], [-0.078, -0.071, 0.0, 0.009, 0.030, 4.0],
		[-0.066, -0.071, 0.0, 0.010, 0.042, 4.0], [-0.03, -0.071, 0.0, 0.010, 0.047, 4.0],
		[0.03, -0.071, 0.0, 0.010, 0.050, 4.0], [0.10, -0.071, 0.0, 0.010, 0.054, 4.0],
		[0.16, -0.070, 0.0, 0.0095, 0.051, 4.0], [0.20, -0.068, 0.0, 0.009, 0.039, 4.0],
		[0.218, -0.066, 0.0, 0.008, 0.025, 4.0], [0.225, -0.066, 0.0, 0.0, 0.0]]
const HEAD := [[0.0, 0.042, 0.0, 0.0, 0.0], [0.004, 0.040, 0.0, 0.018, 0.022],
		[0.016, 0.034, 0.0, 0.040, 0.042], [0.038, 0.022, 0.0, 0.068, 0.058],
		[0.068, 0.010, 0.0, 0.088, 0.070], [0.10, 0.004, 0.0, 0.098, 0.077],
		[0.135, 0.0, 0.0, 0.103, 0.080], [0.17, -0.004, 0.0, 0.101, 0.079],
		[0.20, -0.007, 0.0, 0.088, 0.070], [0.222, -0.009, 0.0, 0.062, 0.050],
		[0.234, -0.010, 0.0, 0.030, 0.024], [0.238, -0.010, 0.0, 0.0, 0.0]]
const NOSE := [[0.073, 0.104, 0.0, 0.0, 0.0], [0.076, 0.106, 0.0, 0.012, 0.014],
		[0.086, 0.108, 0.0, 0.016, 0.013], [0.10, 0.104, 0.0, 0.013, 0.010],
		[0.114, 0.099, 0.0, 0.008, 0.007], [0.12, 0.097, 0.0, 0.0, 0.0]]
const NECK := [[-0.115, -0.012, 0.0, 0.0, 0.0], [-0.105, -0.012, 0.0, 0.044, 0.048],
		[0.0, -0.012, 0.0, 0.045, 0.048], [0.05, -0.010, 0.0, 0.046, 0.050], [0.07, -0.010, 0.0, 0.0, 0.0]]
const HAIR_MID := [[-0.005, -0.05, 0.0, 0.0, 0.0], [0.0, -0.05, 0.0, 0.050, 0.075],
		[0.03, -0.045, 0.0, 0.068, 0.092], [0.07, -0.035, 0.0, 0.082, 0.096],
		[0.10, -0.028, 0.0, 0.090, 0.096], [0.13, -0.020, 0.0, 0.100, 0.095],
		[0.16, -0.024, 0.0, 0.102, 0.094], [0.175, -0.008, 0.0, 0.110, 0.090],
		[0.19, -0.008, 0.0, 0.108, 0.087],
		[0.212, -0.010, 0.0, 0.097, 0.077], [0.232, -0.012, 0.0, 0.070, 0.056],
		[0.247, -0.012, 0.0, 0.032, 0.026], [0.251, -0.012, 0.0, 0.0, 0.0]]
const HAIR_LONG := [[-0.135, -0.078, 0.0, 0.0, 0.0], [-0.125, -0.078, 0.0, 0.028, 0.070],
		[-0.08, -0.074, 0.0, 0.044, 0.098], [-0.04, -0.068, 0.0, 0.054, 0.102],
		[0.0, -0.060, 0.0, 0.062, 0.100], [0.03, -0.050, 0.0, 0.072, 0.098],
		[0.07, -0.036, 0.0, 0.083, 0.097], [0.10, -0.028, 0.0, 0.090, 0.096],
		[0.13, -0.020, 0.0, 0.100, 0.095], [0.16, -0.024, 0.0, 0.102, 0.094], [0.175, -0.008, 0.0, 0.110, 0.090],
		[0.19, -0.008, 0.0, 0.108, 0.087], [0.212, -0.010, 0.0, 0.097, 0.077],
		[0.232, -0.012, 0.0, 0.070, 0.056], [0.247, -0.012, 0.0, 0.032, 0.026],
		[0.251, -0.012, 0.0, 0.0, 0.0]]
const HAIR_FRINGE := [[0.07, -0.04, 0.0, 0.0, 0.0], [0.08, -0.045, 0.0, 0.050, 0.060],
		[0.10, -0.035, 0.0, 0.072, 0.079], [0.13, -0.022, 0.0, 0.088, 0.085],
		[0.15, -0.020, 0.0, 0.091, 0.084], [0.158, -0.020, 0.0, 0.0, 0.0]]
# Coupes courtes « calotte » : ligne d'implantation [angle autour de la tête (°, 0 = front,
# 90 = côté droit, 180 = nuque), hauteur du bord, épaisseur sur les côtés] ; symétrique.
const CAP_SHORT := [[0.0, 0.182, 0.010], [22.0, 0.178, 0.009], [42.0, 0.163, 0.007],
		[58.0, 0.150, 0.006], [70.0, 0.118, 0.005], [80.0, 0.128, 0.005], [95.0, 0.141, 0.005],
		[112.0, 0.128, 0.006], [130.0, 0.098, 0.007], [155.0, 0.080, 0.007], [180.0, 0.074, 0.007]]
const CAP_TIGHT := [[0.0, 0.176, 0.008], [25.0, 0.170, 0.008], [45.0, 0.155, 0.007],
		[62.0, 0.130, 0.006], [75.0, 0.112, 0.006], [95.0, 0.118, 0.006], [115.0, 0.105, 0.007],
		[140.0, 0.088, 0.008], [180.0, 0.080, 0.008]]
const TAIL := [[0.012, 0.004, 0.0, 0.0, 0.0], [0.006, 0.0, 0.0, 0.017, 0.019],
		[-0.01, -0.012, 0.0, 0.026, 0.028], [-0.05, -0.022, 0.0, 0.032, 0.030],
		[-0.10, -0.022, 0.0, 0.028, 0.026], [-0.15, -0.015, 0.0, 0.018, 0.017],
		[-0.18, -0.008, 0.0, 0.008, 0.008], [-0.188, -0.006, 0.0, 0.0, 0.0]]
const BEARD := [[-0.004, 0.042, 0.0, 0.0, 0.0], [0.0, 0.042, 0.0, 0.022, 0.026],
		[0.012, 0.036, 0.0, 0.046, 0.047], [0.035, 0.024, 0.0, 0.074, 0.062],
		[0.06, 0.012, 0.0, 0.093, 0.074], [0.072, 0.007, 0.0, 0.099, 0.078],
		[0.08, 0.0, 0.0, 0.0, 0.0]]
const CAP := [[0.148, -0.012, 0.0, 0.0, 0.0], [0.151, -0.012, 0.0, 0.094, 0.075],
		[0.155, -0.012, 0.0, 0.111, 0.089], [0.185, -0.012, 0.0, 0.113, 0.089],
		[0.21, -0.012, 0.0, 0.103, 0.081], [0.232, -0.013, 0.0, 0.081, 0.064],
		[0.248, -0.013, 0.0, 0.046, 0.037], [0.255, -0.013, 0.0, 0.0, 0.0]]
const BRIM := [[0.04, 0.158, 0.0, 0.006, 0.088], [0.10, 0.157, 0.0, 0.0055, 0.083],
		[0.14, 0.155, 0.0, 0.005, 0.067], [0.17, 0.153, 0.0, 0.0048, 0.046],
		[0.186, 0.152, 0.0, 0.004, 0.022], [0.191, 0.152, 0.0, 0.0, 0.0]]
const BEANIE := [[0.128, -0.014, 0.0, 0.0, 0.0], [0.132, -0.014, 0.0, 0.096, 0.077],
		[0.137, -0.014, 0.0, 0.115, 0.093], [0.172, -0.014, 0.0, 0.117, 0.093],
		[0.178, -0.014, 0.0, 0.110, 0.087], [0.21, -0.014, 0.0, 0.105, 0.083],
		[0.235, -0.016, 0.0, 0.081, 0.065], [0.252, -0.018, 0.0, 0.046, 0.037],
		[0.26, -0.018, 0.0, 0.0, 0.0]]
const SKIRT := [[0.12, 0.0, 0.0, 0.085, 0.120], [0.06, -0.004, 0.0, 0.098, 0.148],
		[0.03, -0.007, 0.0, 0.110, 0.168], [0.0, -0.007, 0.0, 0.128, 0.196], [-0.10, -0.007, 0.0, 0.143, 0.203],
		[-0.20, -0.005, 0.0, 0.156, 0.209], [-0.30, 0.0, 0.0, 0.168, 0.215]]
const COAT_SKIRT := [[0.15, 0.0, 0.0, 0.108, 0.152], [0.06, -0.004, 0.0, 0.118, 0.182],
		[0.0, -0.007, 0.0, 0.122, 0.203], [-0.12, -0.007, 0.0, 0.130, 0.207],
		[-0.24, -0.005, 0.0, 0.139, 0.210], [-0.33, 0.0, 0.0, 0.147, 0.213]]
const COLLAR := [[0.415, -0.016, 0.0, 0.078, 0.090], [0.45, -0.018, 0.0, 0.070, 0.080],
		[0.485, -0.022, 0.0, 0.061, 0.070]]
const BACKPACK := [[0.085, -0.165, 0.0, 0.0, 0.0], [0.09, -0.165, 0.0, 0.045, 0.10, 4.0],
		[0.097, -0.168, 0.0, 0.066, 0.13, 4.0], [0.12, -0.172, 0.0, 0.076, 0.14, 4.0],
		[0.30, -0.172, 0.0, 0.076, 0.14, 4.0], [0.36, -0.167, 0.0, 0.068, 0.13, 4.0],
		[0.385, -0.162, 0.0, 0.05, 0.10, 3.0], [0.392, -0.158, 0.0, 0.0, 0.0]]
const POCKET := [[0.11, -0.235, 0.0, 0.0, 0.0], [0.115, -0.235, 0.0, 0.02, 0.085, 4.0],
		[0.125, -0.24, 0.0, 0.026, 0.10, 4.0], [0.24, -0.24, 0.0, 0.026, 0.10, 4.0],
		[0.25, -0.235, 0.0, 0.02, 0.085, 4.0], [0.255, -0.235, 0.0, 0.0, 0.0]]
const HANDBAG := [[-0.362, 0.0, 0.0, 0.0, 0.0], [-0.36, 0.0, 0.0, 0.09, 0.03, 4.0],
		[-0.354, 0.0, 0.0, 0.122, 0.044, 4.0], [-0.30, 0.0, 0.0, 0.128, 0.050, 4.0],
		[-0.20, 0.0, 0.0, 0.118, 0.046, 4.0], [-0.168, 0.0, 0.0, 0.108, 0.040, 4.0],
		[-0.162, 0.0, 0.0, 0.0, 0.0]]
const SATCHEL := [[-0.10, 0.0, 0.0, 0.0, 0.0], [-0.097, 0.0, 0.0, 0.10, 0.028, 4.0],
		[-0.09, 0.0, 0.0, 0.125, 0.04, 4.0], [0.10, 0.0, 0.0, 0.125, 0.04, 4.0],
		[0.11, 0.0, 0.0, 0.10, 0.03, 4.0], [0.113, 0.0, 0.0, 0.0, 0.0]]
const PHONE := [[-0.115, 0.0, 0.0, 0.0, 0.0], [-0.113, 0.0, 0.0, 0.03, 0.005, 6.0],
		[-0.11, 0.0, 0.0, 0.036, 0.0055, 6.0], [-0.0, 0.0, 0.0, 0.036, 0.0055, 6.0],
		[0.003, 0.0, 0.0, 0.03, 0.005, 6.0], [0.005, 0.0, 0.0, 0.0, 0.0]]

# Proportions de référence (H = 1,75 m) utilisées pour mettre les maillages à l'échelle.
const REF_THIGH := 0.41
const REF_SHIN := 0.424
const REF_UARM := 0.326
const REF_FARM := 0.255
const REF_HEAD := 0.233
const REF_ANKLE := 0.08

# Indices du vecteur de pose du haut du corps (mélangé entre marche et attente).
const U_PZ := 0
const U_PYAW := 1
const U_PLIST := 2
const U_LEAN := 3
const U_SYAW := 4
const U_SROLL := 5
const U_HYAW := 6
const U_HPITCH := 7
const U_HROLL := 8
const U_SHL := 9
const U_ABL := 10
const U_ELL := 11
const U_SHR := 12
const U_ABR := 13
const U_ELR := 14
const U_TWR := 15
const U_YWR := 16
const U_BREATH := 17
const U_TAILP := 18
const U_TAILR := 19
const U_WRL := 20
const U_WRR := 21
const U_N := 22

# Jupes / bas de manteau : s'évasent et suivent les cuisses (déformation au sommet, taille fixe).
const SKIRT_SHADER := """
shader_type spatial;
render_mode cull_disabled;
uniform vec4 albedo : source_color = vec4(1.0);
uniform float roughness = 0.9;
instance uniform float k_mid = 0.0;
instance uniform float k_hem = 0.0;
instance uniform float shift = 0.0;
instance uniform float hem = -0.3;
void vertex() {
	float t = clamp(VERTEX.y / hem, 0.0, 1.2);
	float k = t < 0.5 ? k_mid * t * 2.0 : mix(k_mid, k_hem, t * 2.0 - 1.0);
	VERTEX.x = VERTEX.x * (1.0 + k) + shift * t * (-hem);
}
void fragment() {
	ALBEDO = albedo.rgb;
	ROUGHNESS = roughness;
	SPECULAR = 0.25;
}
"""

static var _meshes := {}
static var _mats := {}
static var _skirt_shader: Shader


class Acc:
	var v := PackedVector3Array()
	var n := PackedVector3Array()
	var c := PackedColorArray()
	var idx := PackedInt32Array()
	var cur := Color.WHITE
	var colored := false


# ==================================================================================================
# Construction de maillages
# ==================================================================================================

## Ajoute un loft : suite d'anneaux [centre, ra, rb, (n), (axeA), (axeB)] reliés par des triangles.
## Un anneau de rayon nul est une pointe (un seul sommet). Les normales sont lissées dans le loft.
static func _loft(acc: Acc, rings: Array, seg: int, ax_a := Vector3.RIGHT, ax_b := Vector3.BACK) -> void:
	var nr := rings.size()
	var starts := PackedInt32Array()
	var tips: Array[bool] = []
	var centers := PackedVector3Array()
	for k in nr:
		var r: Array = rings[k]
		var c: Vector3 = r[0]
		var ra: float = r[1]
		var rb: float = r[2]
		var ex: float = r[3] if r.size() > 3 else 2.0
		var a: Vector3 = r[4] if r.size() > 4 else ax_a
		var b: Vector3 = r[5] if r.size() > 5 else ax_b
		centers.append(c)
		starts.append(acc.v.size())
		if ra < 1e-6 and rb < 1e-6:
			tips.append(true)
			acc.v.append(c)
			acc.n.append(Vector3.ZERO)
			acc.c.append(acc.cur)
		else:
			tips.append(false)
			for j in seg:
				var th := TAU * float(j) / float(seg)
				var cs := cos(th)
				var sn := sin(th)
				var fa := signf(cs) * pow(absf(cs), 2.0 / ex)
				var fb := signf(sn) * pow(absf(sn), 2.0 / ex)
				acc.v.append(c + a * (ra * fa) + b * (rb * fb))
				acc.n.append(Vector3.ZERO)
				acc.c.append(acc.cur)
	for k in nr - 1:
		var mid := (centers[k] + centers[k + 1]) * 0.5
		var s0 := starts[k]
		var s1 := starts[k + 1]
		if tips[k] and tips[k + 1]:
			continue
		for j in seg:
			var j2 := (j + 1) % seg
			if tips[k]:
				_tri(acc, s0, s1 + j, s1 + j2, mid)
			elif tips[k + 1]:
				_tri(acc, s0 + j, s0 + j2, s1, mid)
			else:
				_tri(acc, s0 + j, s0 + j2, s1 + j2, mid)
				_tri(acc, s0 + j, s1 + j2, s1 + j, mid)


## Triangle orienté vers l'extérieur (sens horaire vu de l'extérieur = face avant pour Godot).
static func _tri(acc: Acc, i0: int, i1: int, i2: int, inside: Vector3) -> void:
	var p0 := acc.v[i0]
	var p1 := acc.v[i1]
	var p2 := acc.v[i2]
	var fn := (p1 - p0).cross(p2 - p0)
	if fn.length_squared() < 1e-16:
		return
	var out := (p0 + p1 + p2) / 3.0 - inside
	if fn.dot(out) > 0.0:
		acc.idx.append(i0)
		acc.idx.append(i2)
		acc.idx.append(i1)
	else:
		acc.idx.append(i0)
		acc.idx.append(i1)
		acc.idx.append(i2)
		fn = -fn
	acc.n[i0] += fn
	acc.n[i1] += fn
	acc.n[i2] += fn


## Lignes [y, cx, cz, ra, rb, (n)] → anneaux le long de Y (sections dans le plan X/Z).
static func _yr(rows: Array, grow := 0.0, mirror := false, off := Vector3.ZERO) -> Array:
	var out := []
	for row in rows:
		var rr: Array = row
		var ra: float = rr[3]
		var rb: float = rr[4]
		if ra > 0.0 or rb > 0.0:
			ra = maxf(ra + grow, 0.001)
			rb = maxf(rb + grow, 0.001)
		var cz: float = rr[2]
		if mirror:
			cz = -cz
		var ring := [Vector3(rr[1], rr[0], cz) + off, ra, rb]
		if rr.size() > 5:
			ring.append(rr[5])
		out.append(ring)
	return out


## Lignes [x, cy, cz, ry, rz, (n)] → anneaux le long de X (sections dans le plan Y/Z).
static func _xr(rows: Array, grow := 0.0) -> Array:
	var out := []
	for row in rows:
		var rr: Array = row
		var ry: float = rr[3]
		var rz: float = rr[4]
		if ry > 0.0 or rz > 0.0:
			ry += grow
			rz += grow
		var ring := [Vector3(rr[0], rr[1], rr[2]), ry, rz]
		if rr.size() > 5:
			ring.append(rr[5])
		out.append(ring)
	return out


## Ne garde que les lignes dont y est dans [y0, y1] (bandes d'un vêtement).
static func _band(rows: Array, y0: float, y1: float) -> Array:
	var out := []
	for row in rows:
		var rr: Array = row
		var y: float = rr[0]
		if y >= y0 - 1e-6 and y <= y1 + 1e-6:
			out.append(rr)
	return out


static func _ellipsoid(acc: Acc, c: Vector3, r: Vector3, seg := 10, rings := 6) -> void:
	var rr := []
	for k in rings + 1:
		var t := PI * float(k) / float(rings)
		var y := -cos(t)
		var s := sin(t)
		if k == 0 or k == rings:
			rr.append([c + Vector3(0, y * r.y, 0), 0.0, 0.0])
		else:
			rr.append([c + Vector3(0, y * r.y, 0), r.x * s, r.z * s])
	_loft(acc, rr, seg)


## Tube/ruban le long d'un chemin ; hints = direction « normale » souhaitée de l'axe A à chaque point.
static func _path(acc: Acc, pts: Array, hints: Array, ra: float, rb: float, ex: float, seg: int) -> void:
	var rings := []
	var n := pts.size()
	for i in n:
		var p: Vector3 = pts[i]
		var pa: Vector3 = pts[maxi(i - 1, 0)]
		var pb: Vector3 = pts[mini(i + 1, n - 1)]
		var t := (pb - pa).normalized()
		var h: Vector3 = hints[i]
		var a := (h - t * h.dot(t)).normalized()
		var b := t.cross(a).normalized()
		if i == 0:
			rings.append([p - t * 0.004, 0.0, 0.0])
		rings.append([p, ra, rb, ex, a, b])
		if i == n - 1:
			rings.append([p + t * 0.004, 0.0, 0.0])
	_loft(acc, rings, seg)


## Calotte de cheveux qui épouse le crâne : bord inférieur = ligne d'implantation (interpolée en
## angle), épaisseur croissante vers le sommet ; un petit rebord donne de l'épaisseur au bord.
static func _hair_cap(acc: Acc, line: Array, t_top: float, t_scale := 1.0, nth := 32, nrow := 9) -> void:
	var center := Vector3(0.0, 0.125, 0.0)
	var y_end := 0.229
	var cols := []
	for j in nth:
		var th := TAU * float(j) / float(nth)
		var deg := rad_to_deg(th)
		if deg > 180.0:
			deg = 360.0 - deg
		var yb := 0.0
		var ts := 0.0
		for k in line.size() - 1:
			var a: Array = line[k]
			var b: Array = line[k + 1]
			if deg >= float(a[0]) and deg <= float(b[0]):
				var w := (deg - float(a[0])) / maxf(float(b[0]) - float(a[0]), 1e-4)
				w = w * w * (3.0 - 2.0 * w)
				yb = lerpf(a[1], b[1], w)
				ts = lerpf(a[2], b[2], w) * t_scale
				break
		var col := PackedInt32Array()
		for r in nrow + 1:
			var f := float(r) / float(nrow)
			var y := lerpf(yb, y_end, f)
			var ring := _ring_at(HEAD, y)
			var base := Vector3(float(ring[0]) + float(ring[1]) * cos(th), y, float(ring[2]) * sin(th))
			var dir := (base - center).normalized()
			var t := lerpf(ts, t_top * t_scale, smoothstep(0.0, 1.0, f))
			if r == 0:
				col.append(acc.v.size())
				acc.v.append(base + dir * 0.0015)
				acc.n.append(Vector3.ZERO)
				acc.c.append(acc.cur)
			col.append(acc.v.size())
			acc.v.append(base + dir * t)
			acc.n.append(Vector3.ZERO)
			acc.c.append(acc.cur)
		cols.append(col)
	var apex := acc.v.size()
	var top_ring := _ring_at(HEAD, 0.236)
	acc.v.append(Vector3(top_ring[0], 0.238 + t_top * t_scale, 0.0))
	acc.n.append(Vector3.ZERO)
	acc.c.append(acc.cur)
	for j in nth:
		var c0: PackedInt32Array = cols[j]
		var c1: PackedInt32Array = cols[(j + 1) % nth]
		for r in c0.size() - 1:
			_tri(acc, c0[r], c1[r], c1[r + 1], center)
			_tri(acc, c0[r], c1[r + 1], c0[r + 1], center)
		_tri(acc, c0[c0.size() - 1], c1[c1.size() - 1], apex, center)


static func _finish(parts: Array) -> Dictionary:
	var mesh := ArrayMesh.new()
	var roles := []
	for part in parts:
		var pa: Array = part
		var acc: Acc = pa[1]
		if acc.idx.is_empty():
			continue
		var nrm := acc.n
		for i in nrm.size():
			var nv := nrm[i]
			nrm[i] = nv.normalized() if nv.length_squared() > 1e-20 else Vector3.UP
		var arr := []
		arr.resize(Mesh.ARRAY_MAX)
		arr[Mesh.ARRAY_VERTEX] = acc.v
		arr[Mesh.ARRAY_NORMAL] = nrm
		if acc.colored:
			arr[Mesh.ARRAY_COLOR] = acc.c
		arr[Mesh.ARRAY_INDEX] = acc.idx
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
		roles.append(pa[0])
	return {"mesh": mesh, "roles": roles}


## Interpole une ligne de profil à la hauteur y : [cx, ra, rb, n].
static func _ring_at(rows: Array, y: float) -> Array:
	for i in rows.size() - 1:
		var a: Array = rows[i]
		var b: Array = rows[i + 1]
		var ya: float = a[0]
		var yb: float = b[0]
		if y >= ya and y <= yb:
			var t := (y - ya) / maxf(yb - ya, 1e-6)
			var na: float = a[5] if a.size() > 5 else 2.0
			var nb: float = b[5] if b.size() > 5 else 2.0
			return [lerpf(a[1], b[1], t), lerpf(a[3], b[3], t), lerpf(a[4], b[4], t), lerpf(na, nb, t)]
	var e: Array = rows[0] if y < float(rows[0][0]) else rows[rows.size() - 1]
	return [e[1], e[3], e[4], 2.0]


## Position x de la surface d'un profil (avant si sgn > 0, arrière sinon) à la hauteur y, latéral z.
static func _surf_x(rows: Array, y: float, z: float, sgn: float) -> float:
	var r := _ring_at(rows, y)
	var rb: float = r[2]
	var ex: float = r[3]
	var q := clampf(absf(z) / maxf(rb, 1e-4), 0.0, 1.0)
	var x: float = float(r[1]) * pow(maxf(1.0 - pow(q, ex), 0.0), 1.0 / ex)
	return float(r[0]) + sgn * x


## Plus grande hauteur y où (x, z) est dans la section du profil (dessus des épaules).
static func _surf_y(rows: Array, x: float, z: float) -> float:
	var y: float = rows[rows.size() - 1][0]
	var y_min: float = rows[0][0]
	while y > y_min:
		var r := _ring_at(rows, y)
		var ra: float = r[1]
		var rb: float = r[2]
		var ex: float = r[3]
		if ra > 1e-4 and rb > 1e-4:
			if pow(absf(x - float(r[0])) / ra, ex) + pow(absf(z) / rb, ex) <= 1.0:
				return y
		y -= 0.002
	return y_min


## Profil du bas du haut (accroché au bassin) : englobe le bassin et le bas du torse avec une marge,
## ourlet évasé en y0, puis rentre franchement dans le torse au-dessus de y_top (couture nette).
static func _hem_rows(pel: Array, tor: Array, y0: float, y_top: float, extra := 0.0) -> Array:
	const SPINE_OFF := 0.114  # hauteur de la base du torse au-dessus de la hanche (réf. 1,75 m)
	# encombrement (avant, arrière, demi-largeur) du bassin et du torse à la hauteur y
	var env := func(y: float) -> Vector3:
		var pr := _ring_at(pel, y)
		var front: float = float(pr[0]) + float(pr[1])
		var back: float = float(pr[0]) - float(pr[1])
		var half: float = pr[2]
		var yt := y - SPINE_OFF
		if yt >= float(tor[0][0]):
			var tr := _ring_at(tor, yt)
			front = maxf(front, float(tr[0]) + float(tr[1]))
			back = minf(back, float(tr[0]) - float(tr[1]))
			half = maxf(half, tr[2])
		return Vector3(front, back, half)
	var e_bot: Vector3 = env.call(y0 + 0.004)
	var e_top: Vector3 = env.call(y_top)
	var bot := Vector3(e_bot.x + 0.024 + extra, e_bot.y - 0.019 - extra, e_bot.z + 0.027 + extra)
	var top := Vector3(e_top.x + 0.0025, e_top.y - 0.0025, e_top.z + 0.003)
	var rows := []
	# rebord intérieur de l'ourlet (épaisseur du tissu), puis fermeture vers l'intérieur
	rows.append([y0 - 0.002, (bot.x + bot.y) * 0.5, 0.0, 0.0, 0.0])
	rows.append([y0, (bot.x + bot.y) * 0.5, 0.0, (bot.x - bot.y) * 0.5 - 0.006, bot.z - 0.006, 2.3])
	# du bas évasé au torse en ligne droite (t-shirt qui tombe), sans jamais toucher le corps
	for k in 6:
		var t := float(k) / 5.0
		var y := lerpf(y0 + 0.004, y_top, t)
		var e: Vector3 = env.call(y)
		var m := (0.006 + extra) * (1.0 - t) + 0.0025 * t
		var f := maxf(lerpf(bot.x, top.x, t), e.x + m)
		var b := minf(lerpf(bot.y, top.y, t), e.y - m)
		var h := maxf(lerpf(bot.z, top.z, t), e.z + m)
		rows.append([y, (f + b) * 0.5, 0.0, (f - b) * 0.5, h, 2.3])
	var tt := _ring_at(tor, y_top + 0.012 - SPINE_OFF)
	rows.append([y_top + 0.02, tt[0], 0.0, float(tt[1]) - 0.005, float(tt[2]) - 0.006, 2.3])
	rows.append([y_top + 0.026, tt[0], 0.0, 0.0, 0.0])
	return rows


static func _get_mesh(key: String) -> Dictionary:
	if not _meshes.has(key):
		_meshes[key] = _build_mesh(key)
	return _meshes[key]


static func _build_mesh(key: String) -> Dictionary:
	match key:
		"torso_m":
			var a := Acc.new()
			_loft(a, _yr(TORSO_M), 16)
			return _finish([["top", a]])
		"torso_f":
			var a := Acc.new()
			_loft(a, _yr(TORSO_F), 16)
			return _finish([["top", a]])
		"hem_m":
			var a := Acc.new()
			_loft(a, _yr(_hem_rows(PELVIS_M, TORSO_M, 0.0, 0.15)), 20)
			return _finish([["top", a]])
		"hem_f":
			var a := Acc.new()
			_loft(a, _yr(_hem_rows(PELVIS_F, TORSO_F, 0.03, 0.165, 0.004)), 20)
			return _finish([["top", a]])
		"pelvis_m":
			var a := Acc.new()
			_loft(a, _yr(PELVIS_M), 14)
			return _finish([["bottom", a]])
		"pelvis_f":
			var a := Acc.new()
			_loft(a, _yr(PELVIS_F), 14)
			return _finish([["bottom", a]])
		"thigh_pants":
			var a := Acc.new()
			_loft(a, _yr(THIGH, 0.004), 12)
			return _finish([["bottom", a]])
		"thigh_bare":
			var a := Acc.new()
			_loft(a, _yr(THIGH_BARE), 12)
			return _finish([["legs", a]])
		"thigh_shorts":
			var a := Acc.new()
			var rows := _band(THIGH, -0.20, 1.0)
			rows.append([-0.205, 0.006, 0.0, 0.078, 0.073])
			rows.append([-0.21, 0.006, 0.0, 0.0, 0.0])
			_loft(a, _yr(rows, 0.009), 12)
			var b := Acc.new()
			var low := [[-0.17, 0.006, 0.0, 0.0, 0.0], [-0.172, 0.006, 0.0, 0.071, 0.066]]
			low.append_array(_band(THIGH_BARE, -1.0, -0.18))
			_loft(b, _yr(low), 12)
			return _finish([["bottom", a], ["legs", b]])
		"shin_pants":
			var a := Acc.new()
			_loft(a, _yr(SHIN_PANTS), 12)
			return _finish([["bottom", a]])
		"shin_bare":
			var a := Acc.new()
			_loft(a, _yr(SHIN_BARE), 12)
			return _finish([["legs", a]])
		"shin_boot":
			var a := Acc.new()
			var top := _band(SHIN_BARE, -0.24, 1.0)
			top.append([-0.25, -0.004, 0.0, 0.0, 0.0])
			_loft(a, _yr(top), 12)
			var b := Acc.new()
			var low := [[-0.215, -0.006, 0.0, 0.0, 0.0], [-0.22, -0.006, 0.0, 0.040, 0.037],
					[-0.225, -0.006, 0.0, 0.050, 0.046]]
			low.append_array(_band(SHIN_BARE, -1.0, -0.26))
			_loft(b, _yr(low, 0.008), 12)
			return _finish([["legs", a], ["shoe", b]])
		"uarm_long":
			var a := Acc.new()
			_loft(a, _yr(UARM, 0.008), 12)
			return _finish([["top", a]])
		"uarm_bulky":
			var a := Acc.new()
			_loft(a, _yr(UARM, 0.011), 12)
			return _finish([["top", a]])
		"uarm_short":
			var a := Acc.new()
			var rows := _band(UARM, -0.13, 1.0)
			rows.append([-0.138, 0.0, 0.0, 0.043, 0.039])
			rows.append([-0.14, 0.0, 0.0, 0.0, 0.0])
			_loft(a, _yr(rows, 0.007), 12)
			var b := Acc.new()
			var low := [[-0.11, 0.0, 0.0, 0.0, 0.0], [-0.112, 0.0, 0.0, 0.043, 0.039]]
			low.append_array(_band(UARM, -1.0, -0.12))
			_loft(b, _yr(low), 12)
			return _finish([["top", a], ["skin", b]])
		"farm_long", "farm_bulky":
			var g := 0.008 if key == "farm_long" else 0.011
			var a := Acc.new()
			var rows := _band(FARM, -0.2, 1.0)
			rows.append([-0.228, 0.0, 0.0, 0.030, 0.026])
			rows.append([-0.232, 0.0, 0.0, 0.022, 0.018])
			rows.append([-0.233, 0.0, 0.0, 0.0, 0.0])
			_loft(a, _yr(rows, g), 12)
			var b := Acc.new()
			var low := [[-0.205, 0.0, 0.0, 0.0, 0.0], [-0.208, 0.0, 0.0, 0.029, 0.025]]
			low.append_array(_band(FARM, -1.0, -0.22))
			_loft(b, _yr(low), 12)
			return _finish([["top", a], ["skin", b]])
		"farm_bare":
			var a := Acc.new()
			_loft(a, _yr(FARM), 12)
			return _finish([["skin", a]])
		"hand_l", "hand_r":
			var m := key == "hand_r"
			var a := Acc.new()
			_loft(a, _yr(HAND, 0.0, m), 10)
			var sz := -1.0 if m else 1.0
			_loft(a, _yr([[-0.012, 0.022, 0.004 * sz, 0.0, 0.0], [-0.02, 0.026, 0.006 * sz, 0.012, 0.011],
					[-0.045, 0.038, 0.010 * sz, 0.012, 0.010], [-0.068, 0.046, 0.016 * sz, 0.010, 0.009],
					[-0.078, 0.047, 0.018 * sz, 0.0, 0.0]]), 8)
			return _finish([["skin", a]])
		"shoe":
			var a := Acc.new()
			_loft(a, _xr(SHOE), 12, Vector3.UP, Vector3.BACK)
			var b := Acc.new()
			_loft(b, _xr(SOLE), 12, Vector3.UP, Vector3.BACK)
			return _finish([["shoe", a], ["sole", b]])
		"head":
			var a := Acc.new()
			_loft(a, _yr(HEAD), 16)
			_loft(a, _yr(NOSE), 8)
			for s in [-1.0, 1.0]:
				_ellipsoid(a, Vector3(-0.008, 0.112, 0.077 * s), Vector3(0.020, 0.029, 0.010), 8, 5)
			# yeux, sourcils, lèvres : même surface, teinte par couleur de sommet (× couleur de peau)
			a.colored = true
			for s in [-1.0, 1.0]:
				a.cur = Color(0.06, 0.05, 0.05)
				_ellipsoid(a, Vector3(0.0905, 0.122, 0.032 * s), Vector3(0.010, 0.0115, 0.011), 8, 5)
				a.cur = Color(0.2, 0.14, 0.11)
				_ellipsoid(a, Vector3(0.0955, 0.1435, 0.033 * s), Vector3(0.006, 0.0042, 0.017), 8, 4)
			a.cur = Color(0.8, 0.55, 0.52)
			_ellipsoid(a, Vector3(0.0985, 0.052, 0.0), Vector3(0.006, 0.0035, 0.019), 8, 4)
			return _finish([["face", a]])
		"neck":
			var a := Acc.new()
			_loft(a, _yr(NECK), 10)
			return _finish([["skin", a]])
		"hair_short":
			var a := Acc.new()
			_hair_cap(a, CAP_SHORT, 0.017)
			return _finish([["hair", a]])
		"hair_buzz":
			var a := Acc.new()
			_hair_cap(a, CAP_SHORT, 0.006, 0.55)
			return _finish([["hair", a]])
		"hair_mid":
			var a := Acc.new()
			_loft(a, _yr(HAIR_MID), 16)
			return _finish([["hair", a]])
		"hair_long":
			var a := Acc.new()
			_loft(a, _yr(HAIR_LONG), 16)
			return _finish([["hair", a]])
		"hair_fringe":
			var a := Acc.new()
			_loft(a, _yr(HAIR_FRINGE), 16)
			return _finish([["hair", a]])
		"hair_bun":
			var a := Acc.new()
			_hair_cap(a, CAP_TIGHT, 0.014)
			_ellipsoid(a, Vector3(-0.085, 0.212, 0.0), Vector3(0.046, 0.042, 0.048), 12, 7)
			return _finish([["hair", a]])
		"hair_tailbase":
			var a := Acc.new()
			_hair_cap(a, CAP_TIGHT, 0.014)
			_ellipsoid(a, Vector3(-0.098, 0.168, 0.0), Vector3(0.024, 0.026, 0.026), 8, 5)
			return _finish([["hair", a]])
		"tail":
			var a := Acc.new()
			_loft(a, _yr(TAIL), 10)
			return _finish([["hair", a]])
		"beard":
			var a := Acc.new()
			_loft(a, _yr(BEARD), 14)
			return _finish([["hair", a]])
		"cap":
			var a := Acc.new()
			_loft(a, _yr(CAP), 16)
			var b := Acc.new()
			_loft(b, _xr(BRIM), 12, Vector3.UP, Vector3.BACK)
			return _finish([["hat", a], ["hat2", b]])
		"beanie":
			var a := Acc.new()
			_loft(a, _yr(BEANIE), 16)
			return _finish([["hat", a]])
		"pompom":
			var a := Acc.new()
			_ellipsoid(a, Vector3(-0.018, 0.268, 0.0), Vector3(0.03, 0.028, 0.03), 10, 6)
			return _finish([["hat2", a]])
		"glasses":
			var a := Acc.new()
			for s in [-1.0, 1.0]:
				var pts := []
				var hs := []
				for k in 13:
					var t := TAU * float(k) / 12.0
					pts.append(Vector3(0.108, 0.123 + 0.0135 * sin(t), 0.033 * s + 0.019 * cos(t)))
					hs.append(Vector3(1, 0, 0))
				_path(a, pts, hs, 0.0018, 0.0028, 2.0, 6)
				_path(a, [Vector3(0.104, 0.128, 0.052 * s), Vector3(0.06, 0.13, 0.081 * s),
						Vector3(-0.01, 0.124, 0.083 * s)], [Vector3(0, 1, 0), Vector3(0, 1, 0), Vector3(0, 1, 0)],
						0.0025, 0.0018, 2.0, 6)
			_path(a, [Vector3(0.112, 0.127, -0.014), Vector3(0.116, 0.130, 0.0), Vector3(0.112, 0.127, 0.014)],
					[Vector3(1, 0, 0), Vector3(1, 0, 0), Vector3(1, 0, 0)], 0.0018, 0.0025, 2.0, 6)
			return _finish([["frame", a]])
		"skirt":
			var a := Acc.new()
			_loft(a, _yr(SKIRT), 16)
			return _finish([["bottom_ds", a]])
		"coat_skirt":
			var a := Acc.new()
			_loft(a, _yr(COAT_SKIRT), 16)
			return _finish([["top_ds", a]])
		"collar":
			var a := Acc.new()
			_loft(a, _yr(COLLAR), 14)
			return _finish([["top_ds", a]])
		"hood":
			var a := Acc.new()
			_ellipsoid(a, Vector3(-0.112, 0.43, 0.0), Vector3(0.05, 0.055, 0.105), 12, 6)
			return _finish([["top", a]])
		"backpack_m", "backpack_f":
			var rows: Array = TORSO_M if key == "backpack_m" else TORSO_F
			var bk := 0.0 if key == "backpack_m" else 0.008
			var a := Acc.new()
			_loft(a, _yr(BACKPACK, 0.0, false, Vector3(bk, 0, 0)), 12)
			var b := Acc.new()
			_loft(b, _yr(POCKET, 0.0, false, Vector3(bk, 0, 0)), 10)
			var top_y: float = rows[rows.size() - 2][0]
			for s: float in [-1.0, 1.0]:
				var z: float = 0.104 * s if key == "backpack_m" else 0.096 * s
				var pts := [Vector3(-0.125, top_y - 0.075, z)]
				var hs := [Vector3(-0.3, 1, 0)]
				for x: float in [-0.085, -0.05, -0.015, 0.02, 0.05]:
					pts.append(Vector3(x, _surf_y(rows, x, z) + 0.008, z))
					hs.append(Vector3(x * 4.0, 1, 0))
				var yy := top_y - 0.07
				while yy > 0.14:
					pts.append(Vector3(_surf_x(rows, yy, z, 1.0) + 0.008, yy, z))
					hs.append(Vector3(1, 0, 0))
					yy -= 0.06
				_path(b, pts, hs, 0.004, 0.019, 4.0, 8)
			return _finish([["acc", a], ["acc2", b]])
		"satchel_m", "satchel_f":
			# bandoulière : épaule gauche → poitrine → hanche droite, et dans le dos jusqu'au sac
			var rows: Array = TORSO_M if key == "satchel_m" else TORSO_F
			var b := Acc.new()
			var n := 9
			var back := []
			var bhs := []
			for k in n:
				var t := float(n - 1 - k) / float(n - 1)
				var y := lerpf(0.36, 0.07, t)
				var z := lerpf(-0.115, 0.10, t)
				back.append(Vector3(_surf_x(rows, y, z, -1.0) - 0.008, y, z))
				bhs.append(Vector3(-1, 0, 0))
			for x: float in [-0.06, -0.03, 0.0, 0.03]:
				back.append(Vector3(x, _surf_y(rows, x, -0.12) + 0.008, -0.12))
				bhs.append(Vector3(0, 1, 0))
			for k in n:
				var t := float(k) / float(n - 1)
				var y := lerpf(0.36, 0.03, t)
				var z := lerpf(-0.115, 0.15, t)
				back.append(Vector3(_surf_x(rows, y, z, 1.0) + 0.008, y, z))
				bhs.append(Vector3(1, 0, 0))
			_path(b, back, bhs, 0.004, 0.017, 4.0, 8)
			return _finish([["acc2", b]])
		"satchel_bag":
			var a := Acc.new()
			_loft(a, _yr(SATCHEL), 10)
			var b := Acc.new()
			_loft(b, _yr([[0.04, 0.0, 0.0, 0.0, 0.0], [0.045, 0.0, 0.0, 0.118, 0.043, 4.0],
					[0.118, 0.0, 0.0, 0.13, 0.045, 4.0], [0.122, 0.0, 0.0, 0.0, 0.0]]), 10)
			return _finish([["acc", a], ["acc2", b]])
		"handbag":
			var a := Acc.new()
			_loft(a, _yr(HANDBAG), 10)
			var b := Acc.new()
			var pts := []
			var hs := []
			for k in 9:
				var t := PI * float(k) / 8.0
				pts.append(Vector3(-0.07 * cos(t), -0.165 + 0.085 * sin(t), 0.0))
				hs.append(Vector3(0, 0, 1))
			_path(b, pts, hs, 0.006, 0.006, 2.0, 6)
			return _finish([["acc", a], ["acc2", b]])
		"phone":
			var a := Acc.new()
			_loft(a, _yr(PHONE), 8)
			return _finish([["phone", a]])
	push_error("ped_factory : maillage inconnu " + key)
	return _finish([])


# ==================================================================================================
# Matériaux (partagés par couleur)
# ==================================================================================================
static func _mat(c: Color, rough: float, spec := 0.5) -> StandardMaterial3D:
	var key := "%s|%.2f|%.2f" % [c.to_html(false), rough, spec]
	if _mats.has(key):
		return _mats[key]
	var m := StandardMaterial3D.new()
	m.albedo_color = c
	m.roughness = rough
	m.metallic_specular = spec
	_mats[key] = m
	return m


static func _face_mat(skin: Color) -> StandardMaterial3D:
	var key := "face|" + skin.to_html(false)
	if _mats.has(key):
		return _mats[key]
	var m := StandardMaterial3D.new()
	m.albedo_color = skin
	m.vertex_color_use_as_albedo = true
	m.roughness = 0.58
	m.metallic_specular = 0.45
	_mats[key] = m
	return m


static func _cloth_ds(c: Color) -> ShaderMaterial:
	var key := "ds|" + c.to_html(false)
	if _mats.has(key):
		return _mats[key]
	if _skirt_shader == null:
		_skirt_shader = Shader.new()
		_skirt_shader.code = SKIRT_SHADER
	var m := ShaderMaterial.new()
	m.shader = _skirt_shader
	m.set_shader_parameter("albedo", c)
	_mats[key] = m
	return m


# ==================================================================================================
# Apparence (déterministe à partir de id)
# ==================================================================================================
static func _pick(r: RandomNumberGenerator, arr: Array) -> Variant:
	return arr[r.randi_range(0, arr.size() - 1)]


static func _choice(r: RandomNumberGenerator, opts: Dictionary) -> String:
	var tot := 0.0
	for k in opts:
		tot += float(opts[k])
	var x := r.randf() * tot
	for k in opts:
		x -= float(opts[k])
		if x <= 0.0:
			return k
	return opts.keys()[0]


static func _design(id: int) -> Dictionary:
	var r := RandomNumberGenerator.new()
	r.seed = hash("pieton-%d" % id)
	var d := {}
	var age := r.randf()
	var kind := "child" if age < 0.13 else ("senior" if age < 0.28 else "adult")
	var fem := r.randf() < 0.5
	d["kind"] = kind
	d["female"] = fem
	var h: float
	if kind == "child":
		h = r.randf_range(1.05, 1.38)
	elif fem:
		h = clampf(1.645 + r.randfn(0.0, 0.06), 1.53, 1.80)
	else:
		h = clampf(1.775 + r.randfn(0.0, 0.065), 1.63, 1.93)
	if kind == "senior":
		h -= 0.03
	d["H"] = h
	d["girth"] = r.randf_range(0.96, 1.06) if kind == "child" else (
			r.randf_range(0.98, 1.16) if kind == "senior" else r.randf_range(0.92, 1.12))
	var skin_i := r.randi_range(0, SKINS.size() - 1)
	d["skin"] = SKINS[skin_i]
	# cheveux
	var hc: Color = _pick(r, HAIRS)
	if skin_i >= 5 and hc.v > 0.35:
		hc = HAIRS[r.randi_range(0, 2)]
	if kind == "senior" and r.randf() < 0.8:
		hc = _pick(r, GREYS)
	d["hair_color"] = hc
	var hs: String
	if kind == "child":
		hs = _choice(r, {"tail": 3, "long": 3, "mid": 2, "bun": 1, "beanie": 0.5}) if fem else \
				_choice(r, {"short": 6, "cap": 1.5, "beanie": 1, "mid": 1.5})
	elif fem:
		hs = _choice(r, {"long": 3, "tail": 2.2, "bun": 1.4, "mid": 1.8, "short": 0.6, "beanie": 0.7,
				"cap": 0.3})
		if kind == "senior":
			hs = _choice(r, {"short": 3, "mid": 2, "bun": 2, "beanie": 0.5})
	else:
		hs = _choice(r, {"short": 4.5, "buzz": 1.5, "cap": 1.0, "beanie": 0.8, "bald": 0.6, "mid": 0.7,
				"tail": 0.15})
		if kind == "senior":
			hs = _choice(r, {"short": 3, "bald": 3, "cap": 1, "beanie": 0.5})
	d["hair"] = hs
	d["beard"] = (not fem) and kind != "child" and r.randf() < (0.28 if kind == "senior" else 0.2)
	d["glasses"] = kind != "child" and r.randf() < (0.35 if kind == "senior" else 0.12)
	d["hat_color"] = _pick(r, HATS)
	d["hat2_color"] = _pick(r, HATS)
	d["pompom"] = hs == "beanie" and r.randf() < 0.4
	# haut
	var top: String
	if kind == "child":
		top = _choice(r, {"tshirt": 2, "sweater": 2, "hoodie": 2, "jacket": 2})
	elif kind == "senior":
		top = _choice(r, {"sweater": 2, "jacket": 2, "coat": 3, "tshirt": 0.6})
	else:
		top = _choice(r, {"tshirt": 2.2, "sweater": 2, "hoodie": 1.3, "jacket": 2, "coat": 1.5})
	d["top"] = top
	var tc: Color
	if kind == "child":
		tc = _pick(r, KIDS)
	elif top == "coat":
		tc = _pick(r, COATS)
	else:
		tc = _pick(r, TOPS)
	d["top_color"] = tc
	d["top2_color"] = _pick(r, TOPS)
	# bas
	var bottom: String
	if fem and kind != "child":
		bottom = _choice(r, {"pants": 4.5, "skirt": 2.2, "dress": 1.6, "shorts": 0.6})
	elif fem:
		bottom = _choice(r, {"pants": 4, "skirt": 2, "dress": 1.5, "shorts": 1})
	else:
		bottom = _choice(r, {"pants": 8.5, "shorts": 1.2})
	if bottom == "dress" and top == "tshirt" and r.randf() < 0.5:
		top = "dress"
		d["top"] = top
	if top == "coat" and (bottom == "skirt" or bottom == "dress"):
		top = "jacket"  # veste courte (couleur de manteau) : pas de pan de manteau sur la jupe
		d["top"] = top
	d["bottom"] = bottom
	var bc: Color
	match bottom:
		"skirt":
			bc = _pick(r, SKIRTS)
		"dress":
			bc = _pick(r, DRESSES)
			if top == "dress" or top == "tshirt":
				d["top_color"] = bc
		_:
			bc = _pick(r, PANTS)
	d["bottom_color"] = bc
	var bare := bottom == "skirt" or bottom == "dress" or bottom == "shorts"
	d["legs_color"] = d["skin"]
	d["tights"] = false
	if bare and fem and r.randf() < 0.55:
		d["legs_color"] = _pick(r, TIGHTS)
		d["tights"] = true
	# chaussures
	var shoe := _choice(r, {"sneaker": 6, "leather": 2.5, "boot": 1.5 if fem else 0.0})
	if kind == "child":
		shoe = "sneaker"
	if shoe == "boot" and bottom == "shorts":
		shoe = "sneaker"
	d["shoe"] = shoe
	match shoe:
		"sneaker":
			d["shoe_color"] = _pick(r, SNEAKERS) if kind != "child" else _pick(r, KIDS + SNEAKERS)
			var sc: Color = d["shoe_color"]
			d["sole_color"] = Color(0.95, 0.95, 0.94) if sc.v < 0.85 or r.randf() < 0.6 else Color(0.62, 0.47, 0.28)
		_:
			d["shoe_color"] = _pick(r, LEATHER)
			d["sole_color"] = Color(0.07, 0.06, 0.06)
	# accessoires
	var acc := "none"
	if kind == "child":
		acc = _choice(r, {"backpack": 5, "none": 5})
	elif kind == "senior":
		acc = _choice(r, {"none": 6, "handbag": 2.5 if fem else 0.4, "satchel": 1})
	else:
		acc = _choice(r, {"none": 4.5, "backpack": 2, "handbag": 2.6 if fem else 0.2, "satchel": 1.4})
	d["acc"] = acc
	d["acc_color"] = _pick(r, KIDS) if kind == "child" else _pick(r, BAGS)
	d["acc2_color"] = (d["acc_color"] as Color).darkened(0.35)
	d["bag_side"] = -1.0 if r.randf() < 0.5 else 1.0
	d["phone"] = kind == "adult" and acc != "handbag" and r.randf() < 0.12
	# manière de marcher / d'attendre
	d["phase_off"] = r.randf() * TAU
	d["arm_amp"] = r.randf_range(0.8, 1.2) * (0.65 if kind == "senior" else 1.0)
	d["stride_k"] = r.randf_range(0.94, 1.06) * (0.88 if kind == "senior" else 1.0)
	d["lean"] = deg_to_rad(r.randf_range(2.0, 5.0) + (6.0 if kind == "senior" else 0.0))
	d["crouch"] = deg_to_rad(4.0 if kind == "senior" else 0.0)
	d["idle_T"] = r.randf_range(5.5, 9.0)
	d["idle_off"] = r.randf() * TAU
	d["look_off"] = r.randf() * TAU
	d["breath_T"] = r.randf_range(3.4, 4.6)
	d["foot_fwd"] = r.randf_range(-0.05, 0.07)
	d["toe_out"] = deg_to_rad(r.randf_range(4.0, 10.0))
	return d


# ==================================================================================================
# Construction d'un piéton
# ==================================================================================================
static func _node(parent: Node3D, pos: Vector3) -> Node3D:
	var n := Node3D.new()
	n.position = pos
	parent.add_child(n)
	return n


static func _inst(parent: Node3D, key: String, mats: Dictionary, pos := Vector3.ZERO,
		scl := Vector3.ONE, shadow := true) -> MeshInstance3D:
	var e := _get_mesh(key)
	var mi := MeshInstance3D.new()
	mi.mesh = e["mesh"]
	var roles: Array = e["roles"]
	for s in roles.size():
		mi.set_surface_override_material(s, mats[roles[s]])
	mi.position = pos
	mi.scale = scl
	if not shadow:
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent.add_child(mi)
	return mi


## Piéton n° id (l'apparence est tirée de façon déterministe à partir de id).
static func make_ped(id: int) -> Node3D:
	var d := _design(id)
	var H: float = d["H"]
	var fem: bool = d["female"]
	var child: bool = d["kind"] == "child"
	var girth: float = d["girth"]
	var s := H / 1.75
	var fm := fem and not child

	# --- proportions (m) ---
	var head_h := H / 6.2 if child else H / 7.6
	var fs := s * (0.93 if fm else 1.0) * (1.04 if child else 1.0)
	var ah := REF_ANKLE * fs
	var knee_y := H * (0.272 if child else 0.285)
	var hip_y := H * (0.49 if child else 0.52)
	var spine_y := hip_y + H * (0.06 if child else 0.065)
	var shoulder_y := H - head_h - H * (0.04 if child else 0.052)
	var sh_half := H * (0.1 if child else (0.094 if fm else 0.104)) * pow(girth, 0.4)
	var hip_half := H * (0.05 if child else (0.055 if fm else 0.05)) * pow(girth, 0.5)
	var l_uarm := H * (0.17 if child else 0.186)
	var l_farm := H * (0.14 if child else 0.146)
	var l1 := hip_y - knee_y
	var l2 := knee_y - ah
	var leg_g := s * pow(girth, 0.75) * (0.97 if fm else 1.0) * (0.95 if child else 1.0)
	var arm_g := s * pow(girth, 0.6) * (0.86 if fm else 1.0) * (0.95 if child else 1.0)
	var top: String = d["top"]
	var bulky := top == "coat" or top == "jacket"

	# --- matériaux ---
	var skin: Color = d["skin"]
	var hairc: Color = d["hair_color"]
	var cloth_r := 0.92
	var mats := {
		"skin": _mat(skin, 0.58, 0.45),
		"face": _face_mat(skin),
		"hair": _mat(hairc, 0.62, 0.45),
		"top": _mat(d["top_color"], cloth_r, 0.25),
		"top_ds": _cloth_ds(d["top_color"]),
		"top2": _mat(d["top2_color"], cloth_r, 0.25),
		"bottom": _mat(d["bottom_color"], 0.9, 0.25),
		"bottom_ds": _cloth_ds(d["bottom_color"]),
		"legs": _mat(d["legs_color"], 0.55 if d["tights"] else 0.58, 0.45),
		"shoe": _mat(d["shoe_color"], 0.55 if d["shoe"] == "sneaker" else 0.35, 0.5),
		"sole": _mat(d["sole_color"], 0.8, 0.3),
		"hat": _mat(d["hat_color"], 0.9, 0.25),
		"hat2": _mat(d["hat2_color"] if d["hair"] == "cap" else (d["hat_color"] as Color).lightened(0.15), 0.9, 0.25),
		"acc": _mat(d["acc_color"], 0.6, 0.4),
		"acc2": _mat(d["acc2_color"], 0.7, 0.3),
		"frame": _mat(Color(0.06, 0.06, 0.07), 0.35, 0.6),
		"phone": _mat(Color(0.05, 0.05, 0.06), 0.25, 0.7),
	}
	if top == "dress":
		mats["top"] = mats["bottom"]

	# --- squelette ---
	var root := Node3D.new()
	root.name = "Pieton%d" % id
	var pelvis := _node(root, Vector3(0, hip_y, 0))
	var spine := _node(pelvis, Vector3(0, spine_y - hip_y, 0))
	# « poitrine » : porte bras et tête ; reçoit l'essentiel de la contre-rotation des épaules
	# (le maillage du torse reste sur la colonne pour que la taille bouge peu par rapport au bassin)
	var chest_y := 0.3 * (shoulder_y - spine_y)
	var chest := _node(spine, Vector3(0, chest_y, 0))
	var head := _node(chest, Vector3(0, H - head_h - spine_y - chest_y, 0))
	var head_geo := _node(head, Vector3.ZERO)
	head_geo.scale = Vector3.ONE * (head_h / REF_HEAD)

	# bassin / jambes
	var bottom: String = d["bottom"]
	var pel_key := "pelvis_f" if fm else "pelvis_m"
	var pel_ref_half := 0.0963 if fm else 0.0875
	_inst(pelvis, pel_key, mats, Vector3.ZERO, Vector3(s * girth, s, hip_half / pel_ref_half))
	var legs := {}
	for side in [-1.0, 1.0]:
		var hip := _node(pelvis, Vector3(0, 0, hip_half * side))
		var thigh_key := "thigh_pants"
		var shin_key := "shin_pants"
		if bottom == "shorts":
			thigh_key = "thigh_shorts"
			shin_key = "shin_bare"
		elif bottom == "skirt" or bottom == "dress":
			thigh_key = "thigh_bare"
			shin_key = "shin_bare"
		if d["shoe"] == "boot" and shin_key == "shin_bare":
			shin_key = "shin_boot"
		_inst(hip, thigh_key, mats, Vector3.ZERO, Vector3(leg_g, l1 / REF_THIGH, leg_g))
		var knee := _node(hip, Vector3(0, -l1, 0))
		_inst(knee, shin_key, mats, Vector3.ZERO, Vector3(leg_g, l2 / REF_SHIN, leg_g))
		var ankle := _node(knee, Vector3(0, -l2, 0))
		_inst(ankle, "shoe", mats, Vector3.ZERO, Vector3.ONE * fs)
		legs[side] = [hip, knee, ankle]
	var skirt: MeshInstance3D = null
	var skirt_scale := Vector3.ONE
	var skirt_hem := 0.0
	var skirt_ra := 0.0
	var skirt_ra0 := 0.0
	var skirt_rb := 0.0
	var skirt_rb0 := 0.0
	var skirt_r := Vector2.ZERO
	if bottom == "skirt" or bottom == "dress":
		skirt_scale = Vector3(s * girth, s * (1.08 if bottom == "dress" else 1.0), hip_half / pel_ref_half)
		skirt = _inst(pelvis, "skirt", mats, Vector3.ZERO, skirt_scale)
		skirt.set_instance_shader_parameter("hem", -0.30)
		skirt_hem = 0.30 * skirt_scale.y
		skirt_ra = 0.168 * skirt_scale.x
		skirt_ra0 = 0.128 * skirt_scale.x
		skirt_rb = 0.215 * skirt_scale.z
		skirt_rb0 = 0.196 * skirt_scale.z
		skirt_r = Vector2(0.081, 0.062) * leg_g
	elif top == "coat":
		skirt_scale = Vector3(s * girth, s, hip_half / pel_ref_half)
		skirt = _inst(pelvis, "coat_skirt", mats, Vector3.ZERO, skirt_scale)
		skirt.set_instance_shader_parameter("hem", -0.33)
		skirt_hem = 0.33 * skirt_scale.y
		skirt_ra = 0.147 * skirt_scale.x
		skirt_ra0 = 0.122 * skirt_scale.x
		skirt_rb = 0.213 * skirt_scale.z
		skirt_rb0 = 0.203 * skirt_scale.z
		skirt_r = Vector2(0.094, 0.068) * leg_g

	# torse
	var torso_key := "torso_f" if fm else "torso_m"
	var ref_len := 0.394 if fm else 0.402
	var ref_half := 0.1645 if fm else 0.182
	var bulk := 1.05 if bulky else (1.02 if top == "sweater" or top == "hoodie" else 1.0)
	var torso_scale := Vector3(s * girth * bulk * (0.95 if child else 1.0), (shoulder_y - spine_y) / ref_len,
			sh_half / ref_half * bulk)
	var torso := _inst(spine, torso_key, mats, Vector3.ZERO, torso_scale)
	if top != "coat":
		_inst(pelvis, "hem_f" if fm else "hem_m", mats, Vector3.ZERO,
				Vector3(s * girth * bulk, s, hip_half / pel_ref_half * bulk))
	if top == "coat" or top == "jacket":
		_inst(spine, "collar", mats, Vector3.ZERO, torso_scale)
	if top == "hoodie":
		_inst(spine, "hood", mats, Vector3.ZERO, torso_scale)
	var acc: String = d["acc"]
	if acc == "backpack":
		_inst(spine, "backpack_f" if fm else "backpack_m", mats, Vector3.ZERO, torso_scale)
	elif acc == "satchel":
		_inst(spine, "satchel_f" if fm else "satchel_m", mats, Vector3.ZERO, torso_scale)
		# le sac : sur la hanche droite, vers l'arrière (hors de la trajectoire du bras)
		var bag := _inst(spine, "satchel_bag", mats, Vector3(-0.115 * torso_scale.x, -0.035 * s,
				0.125 * torso_scale.z), Vector3.ONE * s)
		bag.rotation = Vector3(0, deg_to_rad(-58.0), 0)

	# cou + tête
	var neck_sc := 1.22 if not fem else 1.0
	if child:
		neck_sc = 1.0
	_inst(head_geo, "neck", mats, Vector3.ZERO, Vector3(neck_sc, 1.0, neck_sc))
	_inst(head_geo, "head", mats)
	var hair: String = d["hair"]
	var tail: Node3D = null
	match hair:
		"short":
			_inst(head_geo, "hair_short", mats)
		"buzz":
			_inst(head_geo, "hair_buzz", mats)
		"mid":
			_inst(head_geo, "hair_mid", mats)
		"long":
			_inst(head_geo, "hair_long", mats)
		"bald":
			_inst(head_geo, "hair_fringe", mats)
		"bun":
			_inst(head_geo, "hair_bun", mats)
		"tail":
			_inst(head_geo, "hair_tailbase", mats)
			tail = _node(head_geo, Vector3(-0.112, 0.172, 0.0))
			_inst(tail, "tail", mats)
		"cap":
			_inst(head_geo, "hair_short", mats)
			var cap := _inst(head_geo, "cap", mats)
			cap.rotation.z = 0.12
			cap.position = Vector3(0.0, -0.004, 0.0)
		"beanie":
			_inst(head_geo, "hair_short", mats)
			var bn := _inst(head_geo, "beanie", mats)
			bn.rotation.z = 0.1
			if d["pompom"]:
				var pp := _inst(head_geo, "pompom", mats)
				pp.rotation.z = 0.1
	if d["beard"]:
		_inst(head_geo, "beard", mats)
	if d["glasses"]:
		_inst(head_geo, "glasses", mats, Vector3.ZERO, Vector3.ONE, false)

	# bras
	var arms := {}
	var uarm_key := "uarm_short" if top == "tshirt" or top == "dress" else ("uarm_bulky" if bulky else "uarm_long")
	var farm_key := "farm_bare" if top == "tshirt" or top == "dress" else ("farm_bulky" if bulky else "farm_long")
	for side in [-1.0, 1.0]:
		var sh := _node(chest, Vector3(-0.008 * s, shoulder_y - spine_y - chest_y, sh_half * side))
		_inst(sh, uarm_key, mats, Vector3.ZERO, Vector3(arm_g, l_uarm / REF_UARM, arm_g))
		var el := _node(sh, Vector3(0, -l_uarm, 0))
		_inst(el, farm_key, mats, Vector3.ZERO, Vector3(arm_g, l_farm / REF_FARM, arm_g))
		var wr := _node(el, Vector3(0, -l_farm, 0))
		var hs := s * (0.84 if fm else 0.9)
		_inst(wr, "hand_l" if side < 0 else "hand_r", mats, Vector3.ZERO, Vector3.ONE * hs)
		arms[side] = [sh, el, wr]
	var bag_side: float = d["bag_side"]
	if acc == "handbag":
		var wr: Node3D = arms[bag_side][2]
		_inst(wr, "handbag", mats, Vector3(0.0, -0.03 * s, 0.0), Vector3.ONE * s)
	var phone: bool = d["phone"]
	if phone:
		var wr: Node3D = arms[1.0][2]
		var ph := _inst(wr, "phone", mats, Vector3(0.012 * s, -0.05 * s, -0.022 * s), Vector3.ONE, false)
		ph.rotation = Vector3(0, 0, 0)

	# --- données d'animation ---
	var abd := deg_to_rad(5.0) + (deg_to_rad(3.0) if bulky else 0.0) + maxf(0.0, girth - 1.0) * 0.5
	if bottom == "dress" or bottom == "skirt":
		abd += deg_to_rad(1.5)
	var gait := {
		"l1": l1, "l2": l2, "ah": ah, "heel": -0.07 * fs, "ball": 0.135 * fs, "toe": 0.21 * fs,
		"hip_half": hip_half, "leg": hip_y, "phase_off": d["phase_off"], "arm_amp": d["arm_amp"],
		"stride_k": d["stride_k"], "lean": d["lean"], "crouch": d["crouch"], "idle_T": d["idle_T"],
		"idle_off": d["idle_off"], "look_off": d["look_off"], "breath_T": d["breath_T"],
		"foot_fwd": d["foot_fwd"], "toe_out": d["toe_out"], "abd": abd, "phone": phone,
		"bag_arm": bag_side if acc == "handbag" else 0.0, "sh_y": shoulder_y - spine_y - chest_y,
		"torso_scale": torso_scale, "skirt_scale": skirt_scale, "skirt_hem": skirt_hem,
		"skirt_ra": skirt_ra, "skirt_ra0": skirt_ra0, "skirt_rb": skirt_rb, "skirt_rb0": skirt_rb0, "skirt_r": skirt_r, "child": child,
	}
	var rig := {
		"pelvis": pelvis, "spine": spine, "chest": chest, "head": head, "torso": torso, "tail": tail, "skirt": skirt,
		"hip_l": legs[-1.0][0], "knee_l": legs[-1.0][1], "ankle_l": legs[-1.0][2],
		"hip_r": legs[1.0][0], "knee_r": legs[1.0][1], "ankle_r": legs[1.0][2],
		"sh_l": arms[-1.0][0], "el_l": arms[-1.0][1], "wr_l": arms[-1.0][2],
		"sh_r": arms[1.0][0], "el_r": arms[1.0][1], "wr_r": arms[1.0][2],
	}
	root.set_meta("rig", rig)
	root.set_meta("gait", gait)
	root.set_meta("appearance", d)
	animate_ped(root, 0.0, false, 0.0)
	root.remove_meta("anim")
	return root


# ==================================================================================================
# Animation
# ==================================================================================================

## Longueur de foulée (2 pas, m) selon la vitesse (m/s) et la hauteur de hanche.
static func _stride(g: Dictionary, v: float) -> float:
	var leg: float = g["leg"]
	var k: float = g["stride_k"]
	return leg * (1.0 + 0.36 * clampf(v, 0.3, 2.4)) * k


static func _rot2(px: float, py: float, a: float) -> Vector2:
	return Vector2(px * cos(a) - py * sin(a), px * sin(a) + py * cos(a))


## Pied pendant l'appui (u dans [0, BETA[) : [x cheville, y cheville, tangage du pied] relatifs à la
## projection de la hanche au sol.
static func _stance_foot(u: float, S: float, g: Dictionary) -> Vector3:
	const BETA := 0.61
	const U_FF := 0.11
	const U_HO := 0.36
	var ah: float = g["ah"]
	var heel: float = g["heel"]
	var ball: float = g["ball"]
	var x0 := 0.5 * BETA * S - 0.035
	var gx := x0 - S * u
	var f_hs := deg_to_rad(17.0)
	var f_to := deg_to_rad(-48.0)
	if u < U_FF:
		var q := 1.0 - u / U_FF
		var f := f_hs * q * q
		var a := _rot2(-heel, ah, f)
		return Vector3(gx + heel + a.x, a.y, f)
	elif u < U_HO:
		return Vector3(gx, ah, 0.0)
	var q2 := clampf((u - U_HO) / (BETA - U_HO), 0.0, 1.2)
	var f2 := f_to * pow(q2, 1.7)
	var b := _rot2(-ball, ah, f2)
	return Vector3(gx + ball + b.x, b.y, f2)


## Pied pour une phase u quelconque : [x, y, tangage, flexion du genou d'appui, pénalité].
## La pénalité (> 0 en oscillation, nulle à l'attaque du talon) rend continue la contrainte de
## hauteur du bassin quand le pied oscillant reprend appui.
static func _foot(u: float, S: float, g: Dictionary) -> Array:
	const BETA := 0.61
	if u < BETA:
		var p := _stance_foot(u, S, g)
		var k := deg_to_rad(5.0 + 12.0 * exp(-pow((u - 0.13) / 0.075, 2.0)))
		return [p.x, p.y, p.z, k, 0.0]
	var s := (u - BETA) / (1.0 - BETA)
	var e := 0.004
	var p0 := _stance_foot(BETA - e, S, g)
	var pm := _stance_foot(BETA - 2.0 * e, S, g)
	var p1 := _stance_foot(0.0, S, g)
	var pn := _stance_foot(e, S, g)
	var sc := (1.0 - BETA) / e
	var d0 := (p0 - pm) * sc
	var d1 := (pn - p1) * sc
	var h00 := 2.0 * s * s * s - 3.0 * s * s + 1.0
	var h10 := s * s * s - 2.0 * s * s + s
	var h01 := -2.0 * s * s * s + 3.0 * s * s
	var h11 := s * s * s - s * s
	var x := h00 * p0.x + h10 * d0.x + h01 * p1.x + h11 * d1.x
	var y := h00 * p0.y + h10 * d0.y * 0.5 + h01 * p1.y + h11 * d1.y * 0.5
	var ah: float = g["ah"]
	y += ah * 0.45 * pow(sin(PI * s), 2.0) * (1.0 - 0.4 * s)
	# tangage : le pied revient vite à l'horizontale (dégagement des orteils) puis se relève pour
	# l'attaque du talon
	var f: float
	var f_mid := deg_to_rad(3.0)
	if s < 0.42:
		var q := s / 0.42
		f = lerpf(p0.z, f_mid, q * q * (3.0 - 2.0 * q))
	else:
		var q := (s - 0.42) / 0.58
		f = lerpf(f_mid, p1.z, q * q * (3.0 - 2.0 * q))
	return [x, y, f, deg_to_rad(5.0), 0.5 * (1.0 - s) * (1.0 - s)]


## Cinématique inverse 2 segments (genou vers l'avant) : renvoie (angle cuisse, flexion genou).
static func _ik(dx: float, dy: float, l1: float, l2: float) -> Vector2:
	var dd := clampf(sqrt(dx * dx + dy * dy), absf(l1 - l2) + 1e-4, (l1 + l2) * 0.99999)
	var ck := (dd * dd - l1 * l1 - l2 * l2) / (2.0 * l1 * l2)
	var k := acos(clampf(ck, -1.0, 1.0))
	var phi := atan2(dx, -dy)
	var ca := (l1 * l1 + dd * dd - l2 * l2) / (2.0 * l1 * dd)
	return Vector2(phi + acos(clampf(ca, -1.0, 1.0)), k)


static func _leg_len(l1: float, l2: float, k: float) -> float:
	return sqrt(l1 * l1 + l2 * l2 + 2.0 * l1 * l2 * cos(k))


## Hauteur max de hanche permise par un pied (x, y) avec une flexion de genou k.
static func _hip_limit(x: float, y: float, l: float) -> float:
	return y + sqrt(maxf(l * l - x * x, 0.0))


static func _smin(a: float, b: float, k: float) -> float:
	var h := clampf(0.5 + 0.5 * (b - a) / k, 0.0, 1.0)
	return lerpf(b, a, h) - k * h * (1.0 - h)


## phase : phase du cycle de marche (radians) ; walking : en marche ou à l'arrêt ;
## time : temps de lecture (s) pour la transition et les petits mouvements au repos.
static func animate_ped(p: Node3D, phase: float, walking: bool, time := 0.0) -> void:
	if not p.has_meta("rig"):
		return
	var rig: Dictionary = p.get_meta("rig")
	var g: Dictionary = p.get_meta("gait")
	var st: Dictionary
	if p.has_meta("anim"):
		st = p.get_meta("anim")
	else:
		st = {"w": 1.0 if walking else 0.0, "t": time, "ph": phase + float(g["phase_off"]),
				"lp": phase, "pos": p.position, "v": 1.3, "S": _stride(g, 1.3)}
		p.set_meta("anim", st)

	# --- phase interne : distance parcourue si le piéton se déplace, sinon `phase` ---
	var raw_dt := absf(time - float(st["t"]))
	var dt := minf(raw_dt, 0.1)
	st["t"] = time
	var pos := p.position
	var prev: Vector3 = st["pos"]
	var moved := Vector2(pos.x - prev.x, pos.z - prev.z).length()
	st["pos"] = pos
	var ph: float = st["ph"]
	var S: float = st["S"]
	var dphase := phase - float(st["lp"])
	st["lp"] = phase
	if walking:
		if moved > 1e-5 and moved < 0.8:
			if raw_dt > 1e-4 and raw_dt < 1.0:
				var v := lerpf(float(st["v"]), moved / raw_dt, clampf(raw_dt * 3.0, 0.0, 1.0))
				st["v"] = v
				S = lerpf(S, _stride(g, v), clampf(dt * 2.0, 0.0, 1.0))
				st["S"] = S
			ph += TAU * moved / S
		elif moved < 1e-5 and dphase > 0.0 and dphase < 3.0:
			ph += dphase
	st["ph"] = ph

	# --- poids de la marche (transition lissée) ---
	var w: float = st["w"]
	w = move_toward(w, 1.0 if walking else 0.0, dt * 3.2)
	st["w"] = w
	var ws := w * w * (3.0 - 2.0 * w)

	var l1: float = g["l1"]
	var l2: float = g["l2"]
	var ah: float = g["ah"]
	var hh: float = g["hip_half"]
	var crouch: float = g["crouch"]
	var up := PackedFloat32Array()
	up.resize(U_N)
	var feet_w := []  # [x, y, f, k] gauche, droite
	var hip_w := 0.0
	var amp := 1.0

	# --- pose de marche ---
	if ws > 0.0:
		var u_l := fposmod(ph / TAU, 1.0)
		var u_r := fposmod(u_l + 0.5, 1.0)
		var fl := _foot(u_l, S, g)
		var fr := _foot(u_r, S, g)
		feet_w = [fl, fr]
		amp = clampf(S / _stride(g, 1.3), 0.4, 1.4)
		var c := cos(TAU * u_l)
		var plist := deg_to_rad(3.0) * amp * sin(TAU * (u_l + 0.1))
		var lims := PackedFloat32Array([0.0, 0.0])
		for i in 2:
			var f: Array = feet_w[i]
			var kk: float = f[3]
			var pen: float = f[4]
			var hy := (hh if i == 0 else -hh) * sin(plist)
			lims[i] = _hip_limit(f[0], f[1], _leg_len(l1, l2, kk + crouch)) - hy + pen
		hip_w = _smin(lims[0], lims[1], 0.03)
		var yaw := -deg_to_rad(4.5) * amp * c
		var t_yaw := deg_to_rad(4.0) * amp * c
		up[U_PZ] = -0.016 * sin(TAU * u_l)
		up[U_PYAW] = yaw
		up[U_PLIST] = plist
		up[U_LEAN] = float(g["lean"]) + deg_to_rad(2.0) * (amp - 1.0)
		up[U_SYAW] = t_yaw - yaw
		up[U_SROLL] = -plist * 0.8
		up[U_HYAW] = -t_yaw * 0.9
		up[U_HPITCH] = deg_to_rad(-2.0) + 0.6 * deg_to_rad(1.5) * sin(2.0 * TAU * u_l)
		up[U_HROLL] = plist * 0.3
		var arm_a := deg_to_rad(17.0) * amp * float(g["arm_amp"])
		var al := -cos(TAU * (u_l - 0.04))
		var ar := -cos(TAU * (u_r - 0.04))
		var bag: float = g["bag_arm"]
		var ka := 0.45 if bag < 0.0 else 1.0
		var kb := 0.45 if bag > 0.0 else 1.0
		up[U_SHL] = arm_a * al * ka - deg_to_rad(3.0)
		up[U_SHR] = arm_a * ar * kb - deg_to_rad(3.0)
		up[U_ELL] = deg_to_rad(13.0) + deg_to_rad(16.0) * (0.5 + 0.5 * al) * amp * ka
		up[U_ELR] = deg_to_rad(13.0) + deg_to_rad(16.0) * (0.5 + 0.5 * ar) * amp * kb
		up[U_ABL] = 0.0
		up[U_ABR] = 0.0
		up[U_WRL] = deg_to_rad(6.0) * (0.5 + 0.5 * al)
		up[U_WRR] = deg_to_rad(6.0) * (0.5 + 0.5 * ar)
		up[U_TAILP] = 0.10 * sin(2.0 * TAU * u_l + 1.2) * amp
		up[U_TAILR] = 0.12 * sin(TAU * u_l + 1.0) * amp
		up[U_BREATH] = sin(time * TAU / float(g["breath_T"]) * 1.4)

	# --- pose d'attente ---
	var feet_i := []
	var hip_i := 0.0
	var ui := PackedFloat32Array()
	ui.resize(U_N)
	if ws < 1.0:
		var ws_raw := sin(time * TAU / float(g["idle_T"]) + float(g["idle_off"]))
		var sh := tanh(ws_raw * 2.2)  # > 0 : poids sur la jambe gauche
		var ff: float = g["foot_fwd"]
		feet_i = [[ff, ah, 0.0], [-ff * 0.3, ah, 0.0]]
		var plist := deg_to_rad(2.2) * sh
		var lk := _leg_len(l1, l2, deg_to_rad(3.0) + crouch)
		hip_i = minf(_hip_limit(ff, ah, lk), _hip_limit(-ff * 0.3, ah, lk)) - absf(hh * sin(plist))
		var look := sin(time * 0.23 + float(g["look_off"])) * 0.5 + sin(time * 0.61 + float(g["look_off"]) * 2.0) * 0.18
		ui[U_PZ] = -0.024 * sh
		ui[U_PYAW] = deg_to_rad(3.0) * sh
		ui[U_PLIST] = plist
		ui[U_LEAN] = float(g["lean"]) * 0.5
		ui[U_SYAW] = -deg_to_rad(4.0) * sh
		ui[U_SROLL] = -plist * 1.5
		ui[U_HYAW] = clampf(look, -0.7, 0.7)
		ui[U_HPITCH] = deg_to_rad(-3.0) + 0.04 * sin(time * 0.37 + 1.3)
		ui[U_HROLL] = plist * 0.4
		var sway := 0.02 * sin(time * 0.9 + float(g["idle_off"]))
		ui[U_SHL] = deg_to_rad(1.0) + sway
		ui[U_SHR] = deg_to_rad(1.0) - sway
		ui[U_ELL] = deg_to_rad(11.0)
		ui[U_ELR] = deg_to_rad(11.0)
		ui[U_ABL] = deg_to_rad(1.0) * sh
		ui[U_ABR] = deg_to_rad(1.0) * sh
		ui[U_WRL] = deg_to_rad(4.0)
		ui[U_WRR] = deg_to_rad(4.0)
		ui[U_BREATH] = sin(time * TAU / float(g["breath_T"]))
		ui[U_TAILP] = 0.02 * sin(time * 0.8)
		ui[U_TAILR] = 0.03 * sh

	# --- mélange ---
	var u := PackedFloat32Array()
	u.resize(U_N)
	for i in U_N:
		u[i] = lerpf(ui[i], up[i], ws)
	var feet := []
	for i in 2:
		if ws >= 1.0:
			feet.append(feet_w[i])
		elif ws <= 0.0:
			feet.append(feet_i[i])
		else:
			var a: Array = feet_i[i]
			var b: Array = feet_w[i]
			feet.append([lerpf(a[0], b[0], ws), lerpf(a[1], b[1], ws), lerpf(a[2], b[2], ws)])
	var hip_y := lerpf(hip_i, hip_w, ws)

	# téléphone : bras droit levé, tête penchée
	if g["phone"]:
		u[U_SHR] = deg_to_rad(18.0)
		u[U_ABR] = deg_to_rad(-12.0)
		u[U_ELR] = deg_to_rad(92.0)
		u[U_TWR] = deg_to_rad(-75.0)
		u[U_YWR] = deg_to_rad(24.0)
		u[U_WRR] = deg_to_rad(-12.0)
		u[U_HPITCH] = deg_to_rad(-24.0)
		u[U_HYAW] = u[U_HYAW] * 0.15 + 0.06

	# --- application ---
	var pelvis: Node3D = rig["pelvis"]
	var spine: Node3D = rig["spine"]
	var plist2 := u[U_PLIST]
	var pz := u[U_PZ]
	pelvis.position = Vector3(0.0, hip_y, pz)
	pelvis.rotation = Vector3(plist2, u[U_PYAW], 0.0)
	var leg_len := l1 + l2 + ah
	var roll := asin(clampf(pz / leg_len, -0.5, 0.5))
	var toe_out: float = g["toe_out"]
	var th_a := PackedFloat32Array([0.0, 0.0])
	var th_y := PackedFloat32Array([0.0, 0.0])
	for i in 2:
		var f: Array = feet[i]
		var sgn := -1.0 if i == 0 else 1.0
		var hy := hip_y + (hh if i == 0 else -hh) * sin(plist2)
		var ik := _ik(float(f[0]), float(f[1]) - hy, l1, l2)
		var hip: Node3D = rig["hip_l" if i == 0 else "hip_r"]
		var knee: Node3D = rig["knee_l" if i == 0 else "knee_r"]
		var ankle: Node3D = rig["ankle_l" if i == 0 else "ankle_r"]
		var rx := roll - plist2
		hip.rotation = Vector3(rx, -sgn * toe_out - u[U_PYAW], ik.x)
		knee.rotation = Vector3(0.0, 0.0, -ik.y)
		ankle.rotation = Vector3(-roll, 0.0, float(f[2]) - (ik.x - ik.y))
		th_a[i] = ik.x
		th_y[i] = -sgn * toe_out - u[U_PYAW]

	var lean := u[U_LEAN]
	spine.rotation = Vector3(u[U_SROLL] * 0.25, u[U_SYAW] * 0.2, -lean)
	(rig["chest"] as Node3D).rotation = Vector3(u[U_SROLL] * 0.75, u[U_SYAW] * 0.8, 0.0)
	var head: Node3D = rig["head"]
	head.rotation = Vector3(u[U_HROLL] - (u[U_SROLL] + plist2) * 0.6, u[U_HYAW], u[U_HPITCH] + lean * 0.8)
	var abd: float = g["abd"]
	var breath := u[U_BREATH]
	var sh_y: float = g["sh_y"]
	var sh_l: Node3D = rig["sh_l"]
	var sh_r: Node3D = rig["sh_r"]
	sh_l.position.y = sh_y + 0.0035 * breath
	sh_r.position.y = sh_y + 0.0035 * breath
	var roll_up := u[U_SROLL] + plist2
	sh_l.rotation = Vector3(abd + u[U_ABL] - roll_up, 0.0, u[U_SHL] + lean)
	sh_r.rotation = Vector3(-abd + u[U_ABR] - roll_up, u[U_YWR], u[U_SHR] + lean)
	(rig["el_l"] as Node3D).rotation = Vector3(0.0, 0.0, u[U_ELL])
	(rig["el_r"] as Node3D).rotation = Vector3(0.0, 0.0, u[U_ELR])
	(rig["wr_l"] as Node3D).rotation = Vector3(0.0, 0.0, u[U_WRL])
	(rig["wr_r"] as Node3D).rotation = Vector3(0.0, u[U_TWR], u[U_WRR])
	var torso: MeshInstance3D = rig["torso"]
	var ts: Vector3 = g["torso_scale"]
	torso.scale = Vector3(ts.x * (1.0 + 0.012 * breath), ts.y, ts.z * (1.0 + 0.006 * breath))
	var tail = rig["tail"]
	if tail != null:
		(tail as Node3D).rotation = Vector3(u[U_TAILR], 0.0, u[U_TAILP] + lean * 0.7 + 0.05)
	var skirt = rig["skirt"]
	if skirt != null:
		# l'étoffe doit contenir les deux cuisses : élargissement (avant/arrière) nécessaire à 6
		# profondeurs, profil linéaire par morceaux (mi-cuisse, ourlet) + décalage vers l'avant
		var sk := skirt as MeshInstance3D
		var k_mid := 0.0
		var k_hem := 0.0
		var shift_m := 0.0
		if ws > 0.0:  # à l'arrêt la jupe au repos contient déjà les jambes
			var ss: Vector3 = g["skirt_scale"]
			var hem: float = g["skirt_hem"]
			var ra: float = g["skirt_ra"]
			var ra0: float = g["skirt_ra0"]
			var rb: float = g["skirt_rb"]
			var rb0: float = g["skirt_rb0"]
			var rr: Vector2 = g["skirt_r"]
			var xs := PackedFloat32Array([0.0, 0.0])
			for i in 2:
				xs[i] = hem * tan(th_a[i]) * cos(th_y[i])
			var shift_w := (maxf(xs[0], xs[1]) + minf(xs[0], xs[1])) * 0.5 / hem
			var need := PackedFloat32Array([0.0, 0.0, 0.0, 0.0, 0.0, 0.0])
			for k in 6:
				var frac := float(k + 1) / 6.0
				var dpt := hem * frac
				var ra_d := lerpf(ra0, ra, frac)
				var cx := shift_w * frac * hem
				var rb_d := lerpf(rb0, rb, frac)
				for i in 2:
					var ca := maxf(cos(th_a[i]), 0.5)
					var r := lerpf(rr.x, rr.y, frac) + 0.012
					var xc := dpt * tan(th_a[i]) * cos(th_y[i])
					var zc := (-hh if i == 0 else hh) - dpt * tan(th_a[i]) * sin(th_y[i])
					# section horizontale de la cuisse ≈ ellipse (r / cos θ le long de son axe, r en travers)
					for j in 8:
						var ang := TAU * float(j) / 8.0
						var px := xc + cos(ang) * r / ca
						var qz := zc + sin(ang) * r
						var q := clampf(absf(qz) / rb_d, 0.0, 0.93)
						need[k] = maxf(need[k], absf(px - cx) / sqrt(1.0 - q * q) / ra_d - 1.0)
			# profil : k(t) = k_mid·2t (t ≤ ½), puis linéaire jusqu'à k_hem (t = 1)
			k_mid = maxf(maxf(need[0] * 3.0, need[1] * 1.5), maxf(need[2], 0.0))
			k_hem = maxf(maxf(need[5], 0.0), maxf(3.0 * need[3] - 2.0 * k_mid, 1.5 * need[4] - 0.5 * k_mid))
			shift_m = shift_w * ss.y / ss.x
		var last: Vector3 = st.get("skirt", Vector3(-1, -1, -1))
		var cur := Vector3(k_mid, k_hem, shift_m)
		if not cur.is_equal_approx(last):
			st["skirt"] = cur
			sk.set_instance_shader_parameter("k_mid", k_mid)
			sk.set_instance_shader_parameter("k_hem", k_hem)
			sk.set_instance_shader_parameter("shift", shift_m)
