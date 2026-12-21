extends RefCounted
## Géométrie analytique d'une carrosserie (profils lissés, largeur en plan, sections) utilisée par
## car_factory.gd pour générer le maillage et placer optiques, joints et rétroviseurs.

var sp: Dictionary
var top: Array
var bot: Array
var roof: Array
var L: float
var W: float
var wheels: Array      # x des essieux

func _init(s: Dictionary) -> void:
	sp = s
	L = s["L"]
	W = s["W"]
	top = _chaikin(s["top"])
	bot = s["bot"]
	var r: Array = s["roof"]
	# profil de pavillon : base du pare-brise (hauteur de ceinture), haut du pare-brise, pavillon, lunette
	var pts: Array = []
	for i in r.size():
		var x: float = r[i][0]
		var y: float = r[i][1]
		if y <= 0.0:
			y = _prof(top, x)
		pts.append([x, y])
	roof = _chaikin(pts, 3)
	wheels = [s["wb"] / 2.0, -s["wb"] / 2.0]

func half_width(x: float) -> float:
	var u := x / (L / 2.0)
	var p: float = sp["pf"] if u > 0.0 else sp["pr"]
	var a := clampf(absf(u), 0.0, 1.0)
	return W / 2.0 * pow(maxf(1.0 - pow(a, p), 0.0), 1.0 / p)

func y_top(x: float) -> float:
	return _prof(top, x)

func y_bot(x: float) -> float:
	var y := _prof(bot, x)
	var R: float = sp["R"]
	var ra := R + 0.07
	for xw in wheels:
		var d: float = absf(x - xw)
		if d < ra:
			y = maxf(y, R + sqrt(ra * ra - d * d) * 0.98)
	return y

## Section de la caisse basse : points (z, y) du côté gauche (z < 0), du bas vers le centre du capot.
func ring_left(x: float) -> Array:
	var hw := half_width(x)
	var yb := y_bot(x)
	var yt := y_top(x)
	var H := maxf(yt - yb, 0.02)
	var crown := 0.025 * hw / (W / 2.0)
	return [
		Vector2(-0.93 * hw, yb),
		Vector2(-0.985 * hw, yb + minf(0.05, 0.15 * H)),
		Vector2(-1.0 * hw, yb + minf(0.14, 0.3 * H)),
		Vector2(-1.0 * hw, yb + 0.55 * H),
		Vector2(-0.985 * hw, yt - minf(0.12, 0.3 * H)),
		Vector2(-0.95 * hw, yt - minf(0.045, 0.12 * H)),
		Vector2(-0.87 * hw, yt - 0.004),
		Vector2(-0.6 * hw, yt + crown * 0.7),
		Vector2(-0.25 * hw, yt + crown),
	]

## Demi-largeur de la caisse basse à la hauteur y (côté extérieur).
func z_at(x: float, y: float) -> float:
	var r := ring_left(x)
	for i in 5:
		var a: Vector2 = r[i]
		var b: Vector2 = r[i + 1]
		if y >= a.y and y <= b.y and b.y > a.y:
			return -lerpf(a.x, b.x, (y - a.y) / (b.y - a.y))
	return -r[3].x

## x de la surface avant (front = true) ou arrière à la position latérale z et hauteur y :
## premier point intérieur à la caisse en partant de l'extrémité (balayage puis dichotomie).
func x_surface(z: float, y: float, front: bool) -> float:
	var sgn := 1.0 if front else -1.0
	var outside := sgn * L / 2.0
	var d := 0.0
	while d < 1.2:
		var x := sgn * (L / 2.0 - d)
		if _inside(x, z, y):
			var a := x
			var b := outside
			for _k in 12:
				var m := (a + b) / 2.0
				if _inside(m, z, y):
					a = m
				else:
					b = m
			return a
		outside = x
		d += 0.02
	return sgn * (L / 2.0 - 1.2)


func _inside(x: float, z: float, y: float) -> bool:
	return z_at(x, y) >= absf(z) and y <= y_top(x) + 0.01 and y >= y_bot(x) - 0.01


func belt(x: float) -> float:
	return y_top(x)

func roof_y(x: float) -> float:
	return _prof(roof, x)


## Lissage de Chaikin d'une polyligne de profil (extrémités conservées).
static func _chaikin(pts: Array, iters := 2) -> Array:
	var p := pts
	for _k in iters:
		var q: Array = [p[0]]
		for i in p.size() - 1:
			var a := Vector2(p[i][0], p[i][1])
			var b := Vector2(p[i + 1][0], p[i + 1][1])
			var u := a.lerp(b, 0.25)
			var v := a.lerp(b, 0.75)
			q.append([u.x, u.y])
			q.append([v.x, v.y])
		q.append(p[p.size() - 1])
		p = q
	return p


## Valeur d'un profil [[x, y], ...] (x décroissant) en x, par interpolation linéaire.
static func _prof(pts: Array, x: float) -> float:
	if x >= pts[0][0]:
		return pts[0][1]
	for i in pts.size() - 1:
		var a: Array = pts[i]
		var b: Array = pts[i + 1]
		if x <= a[0] and x >= b[0]:
			var den: float = b[0] - a[0]
			var t: float = (x - float(a[0])) / den if absf(den) > 1e-6 else 0.0
			return lerpf(a[1], b[1], t)
	return pts[pts.size() - 1][1]
