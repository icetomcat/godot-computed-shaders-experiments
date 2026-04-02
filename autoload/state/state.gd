extends Node

var _crypto: Crypto = null
var _uid: int = 0

var score: int = 0:
	set (value):
		score = value
		EventBus.score_changed.emit(score)

func uid():
	_uid += 1
	return _uid

func nanoid(size: int = 8) -> String:
	if !_crypto: _crypto = Crypto.new()

	return _crypto.generate_random_bytes(size).hex_encode()
