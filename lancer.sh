#!/bin/sh
# Launcher 3D : choisir une épreuve et regarder le modèle conduire.
#   ./lancer.sh                                             menu
#   ./lancer.sh --lancer=enchaine,city,1,1,creneau,12       course directe (mode,décor,circulation,foule,manœuvre,n°)
cd "$(dirname "$0")" || exit 1
exec tools/godot --path viewer -- "$@"
