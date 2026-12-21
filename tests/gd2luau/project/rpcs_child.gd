# Inherits the RPC methods of its base script and adds one.
extends Rpcs


@rpc("unreliable")
func ping() -> void:
	pass


@rpc("any_peer", "call_local", "reliable")
func tell() -> void:
	pass
