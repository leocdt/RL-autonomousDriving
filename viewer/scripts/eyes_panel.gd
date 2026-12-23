extends VBoxContainer
## Ce que voit la voiture : les deux petites images que reçoit le modèle caméra, telles quelles, agrandies.

const SCALE := 4.5
const NAMES := ["Grand-angle (110°)", "Longue portée (36°)"]
const DIM := Color(0.72, 0.76, 0.82)

var views: Array = []
var last := ""


func _init() -> void:
	add_theme_constant_override("separation", 3)
	var head := Label.new()
	head.text = "Ce que voit la voiture"
	head.add_theme_font_size_override("font_size", 16)
	add_child(head)
	for k in 2:
		var l := Label.new()
		l.text = NAMES[k]
		l.add_theme_font_size_override("font_size", 13)
		l.add_theme_color_override("font_color", DIM)
		add_child(l)
		var r := TextureRect.new()
		r.custom_minimum_size = Vector2(64, 32) * SCALE
		r.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		r.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
		add_child(r)
		views.append(r)


## png : les deux images l'une sous l'autre, en base 64.
func show_picture(png: String) -> void:
	if png == last or png == "":
		return
	last = png
	var im := Image.new()
	if im.load_png_from_buffer(Marshalls.base64_to_raw(png)) != OK:
		return
	var h := im.get_height() / 2
	for k in 2:
		views[k].texture = ImageTexture.create_from_image(im.get_region(Rect2i(0, k * h, im.get_width(), h)))
