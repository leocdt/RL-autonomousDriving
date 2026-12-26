extends Node
## Lien avec la simulation Python (`python -m autodrive.live`) : lance le processus, lui envoie les
## scénarios et reçoit les images, une ligne JSON par message, sur une connexion locale.

signal ready_to_run
signal message(msg: Dictionary)
signal failed(why: String)

const BUDGET_MS := 5                     # temps de décodage maximal par image affichée

var server := TCPServer.new()
var peer: StreamPeerTCP
var pid := -1
var buf := PackedByteArray()
var pos := 0                             # début du message en cours de lecture dans buf
var scan := 0                            # jusqu'où la fin de ligne a déjà été cherchée
var is_ready := false
var broken := false
var waited := 0.0


func start() -> void:
	var root := ProjectSettings.globalize_path("res://").path_join("..").simplify_path()
	var py := root.path_join(".venv/bin/python")
	if OS.get_name() == "Windows":
		py = root.path_join(".venv/Scripts/python.exe")
	if not FileAccess.file_exists(py):
		_fail(tr("Environnement Python introuvable : %s\nVoir « Installation » dans README.md.") % py)
		return
	if server.listen(0, "127.0.0.1") != OK:
		_fail("Impossible d'ouvrir une connexion locale.")
		return
	pid = OS.create_process(py, ["-m", "autodrive.live", "--connect", str(server.get_local_port())])
	if pid <= 0:
		_fail("Impossible de lancer la simulation Python.")


func send(msg: Dictionary) -> void:
	if peer:
		peer.put_data((JSON.stringify(msg) + "\n").to_utf8_buffer())


func _fail(why: String) -> void:
	if not broken:
		broken = true
		failed.emit(why)


func _process(delta: float) -> void:
	if broken or pid <= 0:
		return
	if peer == null:
		waited += delta
		if server.is_connection_available():
			peer = server.take_connection()
			peer.set_no_delay(true)
			server.stop()
		elif not OS.is_process_running(pid) or waited > 60.0:
			_fail("La simulation Python ne démarre pas (voir la console).")
		return
	peer.poll()
	var n := peer.get_available_bytes()
	if n > 0:
		var got := peer.get_data(mini(n, 4_000_000))
		if got[0] == OK:
			buf.append_array(got[1])
	elif peer.get_status() != StreamPeerTCP.STATUS_CONNECTED:
		_fail("La simulation Python s'est arrêtée (voir la console).")
		return
	var t0 := Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < BUDGET_MS:
		var end := buf.find(10, maxi(scan, pos))
		if end < 0:
			scan = buf.size()
			break
		var msg: Variant = JSON.parse_string(buf.slice(pos, end).get_string_from_utf8())
		pos = end + 1
		scan = pos
		if msg is Dictionary:
			if msg["type"] == "ready":
				is_ready = true
				ready_to_run.emit()
			else:
				message.emit(msg)
	if pos > 0 and (pos == buf.size() or pos > 2_000_000):
		buf = buf.slice(pos)
		scan -= pos
		pos = 0


func _exit_tree() -> void:
	if peer:
		peer.disconnect_from_host()      # le processus Python s'arrête quand la connexion se ferme
	server.stop()
