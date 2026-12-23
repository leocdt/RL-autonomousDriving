#!/bin/sh
# Launcher 3D : choisir une épreuve et regarder le modèle conduire.
#   ./lancer.sh                                             menu
#   ./lancer.sh --lancer=enchaine,city,1,1,creneau,12       course directe (mode,décor,circulation,foule,manœuvre,n°)
cd "$(dirname "$0")" || exit 1
GODOT=tools/godot
[ -x "$GODOT" ] || GODOT=$(command -v godot) || { echo "Godot 4.8 introuvable : voir « Installation » dans README.md" >&2; exit 1; }
[ -x .venv/bin/python ] || { echo "Environnement Python absent (.venv) : voir « Installation » dans README.md" >&2; exit 1; }
exec "$GODOT" --path viewer -- "$@"
