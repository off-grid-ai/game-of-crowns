extends SceneTree
## Headless check that a greyed order on a chronicle card says why, in words, right under the buttons (Mac 2026-12-04,
## colour-blind: on "Raiders fall on Rosegarden" the levy, the banners and the host were all greyed with no reason and
## read as broken). The real gate (ui.gd act_gate) and the real card line (chronicle_panel.gd _gate_line). Asserts:
##   - the treasury short: the levy's reason names its price and what the treasury holds;
##   - no seal left: the reason says so, on an order with no price too (send the nearest host);
##   - both at once: both reasons;
##   - a card's line under its buttons says each reason once, and goes when every answer is open again.
## Exit 1 on a fail.
##   godot --headless --path realm -s res://tools/gate_reason_probe.gd

const UI := preload("res://scripts/ui.gd")
const Chronicle := preload("res://scripts/chronicle_panel.gd")

var fails: Array[String] = []


func _init() -> void:
	preload("res://tools/watchdog.gd").arm(self)
	_run.call_deferred()


func _check(ok: bool, what: String) -> void:
	print("CHECK %s %s" % ["ok  " if ok else "FAIL", what])
	if not ok:
		fails.append(what)


func _run() -> void:
	var ui: Node = UI.new()
	var levy := {"label": "Raise the royal levy", "action": "levy", "cost": 350}
	var host := {"label": "Send your nearest host", "ui": "defend", "city": 3}
	# The treasury empty, a seal in hand.
	ui.purse = 0
	ui.seals = 1
	var g: Dictionary = ui.act_gate(levy)
	_check(not bool(g["enabled"]), "the levy is greyed with the treasury empty")
	_check(String(g["why"]).contains(UI.crowns(350)) and String(g["why"]).contains(UI.crowns(0)), "its reason names the price and the treasury: '%s'" % g["why"])
	_check(bool(ui.act_gate(host)["enabled"]), "sending a host (no price) is open with a seal in hand")
	# No seal left, the treasury full.
	ui.purse = 1000
	ui.seals = 0
	g = ui.act_gate(host)
	_check(not bool(g["enabled"]) and String(g["why"]).to_lower().contains("seal"), "sending a host with no seal says the seal: '%s'" % g["why"])
	# Both.
	ui.purse = 0
	g = ui.act_gate(levy)
	_check(String(g["why"]).split("\n", false).size() == 2, "the levy with neither says both: '%s'" % g["why"])

	# The card: its buttons as chronicle_panel.gd _actions makes them, and the line under them.
	var card := PanelContainer.new()
	var body := VBoxContainer.new()
	card.add_child(body)
	var flow := HFlowContainer.new()
	body.add_child(flow)
	var gate := Label.new()
	gate.name = "Gate"
	body.add_child(gate)
	for act in [{"label": "Go there"}, host, levy]:
		var b := Button.new()
		var gg: Dictionary = ui.act_gate(act) if act.has("action") or act.has("ui") else {"enabled": true, "why": ""}
		b.disabled = not bool(gg["enabled"])
		b.set_meta("why", String(gg["why"]))
		flow.add_child(b)
	var panel = Chronicle.new(ui)
	panel._gate_line(card)
	var said := gate.text.split("\n", false)
	_check(gate.visible and said.size() == 2, "the card says two reasons under its buttons, each once: '%s'" % gate.text.replace("\n", " | "))
	_check(gate.text.contains(UI.crowns(350)), "the card's line names the levy's price")
	# Everything open again: the line goes.
	for b in flow.get_children():
		(b as Button).disabled = false
	panel._gate_line(card)
	_check(not gate.visible, "with every answer open the line goes")
	card.free()
	ui.free()
	print("GATE REASON %s" % ("PASS" if fails.is_empty() else "FAIL (%d)" % fails.size()))
	quit(1 if not fails.is_empty() else 0)
