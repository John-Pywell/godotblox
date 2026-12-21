# What waits for a signal goes on only while its object lives, and signals of objects that no
# class describes.
extends Node

signal go

var log: Array[String] = []
var platform: Object


func wait(from: Node, to_log: Array) -> void:
	await from.go
	to_log.append("wait")


func wait_in_lambda(from: Node, to_log: Array) -> void:
	var waits := func():
		await from.go
		to_log.append("lambda")
	waits.call()


func wait_for(other: Node, from: Node, to_log: Array) -> void:
	await other.wait(from, to_log)
	to_log.append("the one who waited for it")


static func static_wait(from: Node, to_log: Array) -> void:
	await from.go
	to_log.append("static")


func listen(to_log: Array) -> void:
	platform.unheard_of.connect(func(word): to_log.append(word))
	platform.unheard_of.emit("connected")


func say() -> void:
	go.emit()
