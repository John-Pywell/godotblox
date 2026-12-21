# @rpc annotations become the class's RPC table.
class_name Rpcs
extends Node

const CHANNEL := 3


@rpc
func plain() -> void:
	pass


@rpc("any_peer", "call_local")
func ask(_x: int) -> void:
	pass


@rpc("authority", "call_remote", "unreliable_ordered", CHANNEL)
func stream() -> void:
	pass


@rpc("any_peer","reliable")
func tell() -> void:
	pass


func not_remote() -> void:
	pass
