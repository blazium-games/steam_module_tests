extends AutoworkTest

func _steam() -> Object:
	if not ClassDB.class_exists("Steam"):
		return null
	return Engine.get_singleton("Steam")

func test_steam_class_registered() -> void:
	if not ClassDB.class_exists("Steam"):
		pending("Steam module not compiled into this engine binary (module_steam_enabled=yes)")
		return
	assert_true(ClassDB.class_exists("Steam"))

func test_steam_availability() -> void:
	var steam := _steam()
	if steam == null:
		pending("Steam module not compiled into this engine binary")
		return
	if not steam.call("is_available"):
		pending("Steam client or steam_api64.dll not available — copy steam_api64.dll next to the Blazium binary")
		return
	assert_true(steam.call("is_available"))

func test_steam_initialize_without_live_e2e() -> void:
	var steam := _steam()
	if steam == null:
		pending("Steam module not compiled into this engine binary")
		return
	if not steam.call("is_available"):
		pending("Steam runtime unavailable")
		return
	if OS.get_environment("STEAM_LIVE_TESTS") != "1":
		pending("Set STEAM_LIVE_TESTS=1 to run live Steam initialization (main.gd e2e covers full flow)")
		return
	var app_id := 480
	if not OS.get_environment("GAME_STEAM_ID").is_empty():
		app_id = int(OS.get_environment("GAME_STEAM_ID"))
	assert_eq(steam.call("initialize", app_id), OK)
