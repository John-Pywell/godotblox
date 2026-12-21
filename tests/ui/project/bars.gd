extends "res://case.gd"
## Where a ScrollContainer puts the scroll bars it does not show, which a popup menu counts in its size.

var bar: VScrollBar
var across: HScrollBar

func tell(what: String) -> void:
	say("%s: down %s %s anchors %.2f %.2f, across %s %s" % [what, v(bar.position), v(bar.size), bar.anchor_left, bar.anchor_right,
		v(across.position), v(across.size)])

func follow(scroll: ScrollContainer) -> void:
	bar = scroll.get_v_scroll_bar()
	across = scroll.get_h_scroll_bar()
	bar.resized.connect(func(): say("  down resized %s anchors %.2f %.2f" % [v(bar.size), bar.anchor_left, bar.anchor_right]))
	scroll.sort_children.connect(func(): say("  sort_children, size %s" % v(scroll.size)))

func run() -> void:
	for shown: bool in [true, false]:
		say("- container shown %s" % shown)
		var scroll := ScrollContainer.new()
		scroll.size = Vector2(200, 100)
		scroll.visible = shown
		var content := Control.new()
		content.custom_minimum_size = Vector2(50, 50)
		scroll.add_child(content)
		follow(scroll)
		tell("new")
		add_child(scroll)
		tell("added")
		for i in 3:
			await frames(1)
			tell("frame %d" % i)
		scroll.show()
		await frames(2)
		tell("shown")
		scroll.size = Vector2(150, 40)
		await frames(2)
		tell("smaller")
		scroll.queue_free()

	for kind: String in ["PopupMenu", "OptionButton"]:
		say("- %s" % kind)
		var node: Node = ClassDB.instantiate(kind)
		var menu: PopupMenu = node if node is PopupMenu else node.get_popup()
		var scroll: ScrollContainer = menu.find_children("*", "ScrollContainer", true, false)[0]
		follow(scroll)
		tell("new")
		node.add_item("One")
		node.add_item("Two")
		tell("items")
		add_child(node)
		tell("added")
		for i in 3:
			await frames(1)
			tell("frame %d" % i)
		node.add_item("Three")
		await frames(1)
		tell("another item")
		say("least %s" % v(menu.get_contents_minimum_size()))
		menu.popup()
		tell("popped up")
		await frames(2)
		tell("later")
		say("size %s" % v(menu.size))
		node.queue_free()
		await frames(1)
