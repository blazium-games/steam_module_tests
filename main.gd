extends Node

const STEP_DELAY_SEC := 2.0

var _http: HTTPRequest
var _last_http_body := ""
var _auth_jwt := ""
var _achievement_id := ""
var _remote_achievement_id := ""
var _local_stats: PackedStringArray = PackedStringArray()
var _remote_stat_name := ""
var _local_item_def_id := 0
var _remote_item_def_id := 0
var _promo_item_def_id := 0
var _inventory_property_name := "level"
var _auth_url := ""
var _api_base := ""
var _app_id := 480


func _ready() -> void:
	_load_env()
	_http = HTTPRequest.new()
	add_child(_http)

	if not Steam.is_available():
		push_error("Steam is not available — copy steam_api64.dll next to the executable.")
		get_tree().quit(1)
		return

	if Steam.initialize(_app_id) != OK:
		push_error("Steam.initialize(%d) failed." % _app_id)
		get_tree().quit(1)
		return

	Steam.set_debug_logging(true)
	Steam.poll_callbacks()

	await _run_e2e()
	get_tree().quit(0)


func _load_env() -> void:
	var env_path := ProjectSettings.globalize_path("res://.env")
	if not FileAccess.file_exists(env_path):
		push_error("Missing .env at %s" % env_path)
		get_tree().quit(1)
		return

	var file := FileAccess.open(env_path, FileAccess.READ)
	while not file.eof_reached():
		var line := file.get_line().strip_edges()
		if line.is_empty() or line.begins_with("#"):
			continue
		var eq := line.find("=")
		if eq <= 0:
			continue
		var key := line.substr(0, eq).strip_edges()
		var value := line.substr(eq + 1).strip_edges()
		match key:
			"ACHIEVEMENT_ID":
				_achievement_id = value
			"REMOTE_ACHIEVEMENT_ID":
				_remote_achievement_id = value
			"GAME_STATS_NAMES":
				_local_stats = _parse_csv_names(value)
			"REMOTE_STAT_NAME":
				_remote_stat_name = value
			"LOCAL_ITEM_DEF_ID":
				_local_item_def_id = int(value)
			"REMOTE_ITEM_DEF_ID":
				_remote_item_def_id = int(value)
			"PROMO_ITEM_DEF_ID":
				_promo_item_def_id = int(value)
			"INVENTORY_PROPERTY_NAME":
				_inventory_property_name = value
			"STEAM_AUTH_URL":
				_auth_url = value
			"GAME_STEAM_ID":
				_app_id = int(value)
	file.close()

	if _achievement_id.is_empty():
		push_error("ACHIEVEMENT_ID not set in .env")
		get_tree().quit(1)
		return
	if _remote_achievement_id.is_empty():
		push_error("REMOTE_ACHIEVEMENT_ID not set in .env")
		get_tree().quit(1)
		return
	if _remote_stat_name.is_empty():
		push_error("REMOTE_STAT_NAME not set in .env")
		get_tree().quit(1)
		return
	if _local_stats.is_empty():
		push_error("GAME_STATS_NAMES not set in .env")
		get_tree().quit(1)
		return
	if _auth_url.is_empty():
		push_error("STEAM_AUTH_URL not set in .env")
		get_tree().quit(1)
		return

	_api_base = _auth_url
	if _api_base.ends_with("/v1/auth/steam"):
		_api_base = _api_base.trim_suffix("/v1/auth/steam")

	print("[e2e] app_id=%d client achievement=%s remote achievement=%s remote stat=%s local stats=%s api_base=%s" % [
		_app_id, _achievement_id, _remote_achievement_id, _remote_stat_name, _local_stats, _api_base
	])


func _parse_csv_names(value: String) -> PackedStringArray:
	var names := PackedStringArray()
	for part in value.split(","):
		var name := part.strip_edges()
		if not name.is_empty():
			names.append(name)
	return names


func _local_stat_names() -> PackedStringArray:
	var names := PackedStringArray()
	for stat_name in _local_stats:
		if stat_name != _remote_stat_name:
			names.append(stat_name)
	return names


func _run_e2e() -> void:
	print("[e2e] === auth + user info ===")
	await _step_auth_and_user_info()

	print("[e2e] === client achievement (%s) ===" % _achievement_id)
	await _step_client_unlock(_achievement_id)
	await _step_delay()
	await _step_client_verify(_achievement_id, true)
	await _step_client_clear(_achievement_id)
	await _step_delay()
	await _step_client_verify(_achievement_id, false)

	print("[e2e] === remote achievement API ping-pong (%s) ===" % _remote_achievement_id)
	await _step_api_remove(_remote_achievement_id)
	await _step_delay()
	await _step_client_verify(_remote_achievement_id, false)

	await _step_api_unlock(_remote_achievement_id)
	await _step_delay()
	await _step_client_verify(_remote_achievement_id, true)

	await _step_api_remove(_remote_achievement_id)
	await _step_delay()
	await _step_client_verify(_remote_achievement_id, false)

	await _step_api_status(_remote_achievement_id, false)

	print("[e2e] === local stats (increment-only, +1 per step) ===")
	for stat_name in _local_stat_names():
		print("[e2e] --- local stat %s ---" % stat_name)
		Steam.poll_callbacks()
		Steam.request_current_stats()
		Steam.poll_callbacks()
		var baseline := Steam.get_stat_int(stat_name)
		if baseline < 0:
			push_error("get_stat_int(%s) failed before local stat test" % stat_name)
			get_tree().quit(1)
			return
		print("[e2e] local stat %s baseline=%d" % [stat_name, baseline])
		await _step_client_stat_increment_times(stat_name, 5)
		await _step_delay()
		await _step_client_stat_verify(stat_name, baseline + 5)
		await _step_client_stat_increment_times(stat_name, 3)
		await _step_delay()
		await _step_client_stat_verify(stat_name, baseline + 8)
		print("[e2e] local stat %s increment-only; skipping client clear" % stat_name)

	print("[e2e] === remote stat API ping-pong (%s) ===" % _remote_stat_name)
	var remote_baseline: int = await _fetch_api_stat_value(_remote_stat_name)
	print("[e2e] remote stat %s API baseline=%d" % [_remote_stat_name, remote_baseline])
	await _step_api_stat_remove(_remote_stat_name)
	await _step_delay()
	var after_remove: int = await _fetch_api_stat_value(_remote_stat_name)
	if after_remove == 0:
		remote_baseline = 0
		await _step_client_stat_verify(_remote_stat_name, 0, true)
	else:
		print("[e2e] remote stat %s remove skipped (increment-only at %d)" % [_remote_stat_name, after_remove])
		remote_baseline = after_remove

	await _step_api_stat_increment_times(_remote_stat_name, 10)
	remote_baseline += 10
	await _step_delay()
	await _step_api_stat_status(_remote_stat_name, remote_baseline)
	await _step_client_stat_verify(_remote_stat_name, remote_baseline, true)

	await _step_api_stat_increment_times(_remote_stat_name, 5)
	remote_baseline += 5
	await _step_delay()
	await _step_api_stat_status(_remote_stat_name, remote_baseline)
	await _step_client_stat_verify(_remote_stat_name, remote_baseline, true)

	print("[e2e] remote stat %s final value=%d (increment-only; no reset)" % [_remote_stat_name, remote_baseline])

	if _local_item_def_id > 0 and _remote_item_def_id > 0:
		print("[e2e] === inventory definitions + read (local def %d) ===" % _local_item_def_id)
		await _step_inventory_definitions_and_read()

		if _promo_item_def_id > 0:
			print("[e2e] === local promo item (%d) ===" % _promo_item_def_id)
			await _step_local_promo_item(_promo_item_def_id)

		print("[e2e] === local inventory property update ===")
		await _step_local_inventory_property_update(_local_item_def_id)

		print("[e2e] === remote inventory API ping-pong (def %d) ===" % _remote_item_def_id)
		await _step_remote_inventory_ping_pong(_remote_item_def_id)
	else:
		print("[e2e] inventory tests skipped (set LOCAL_ITEM_DEF_ID and REMOTE_ITEM_DEF_ID in .env)")

	print("[e2e] all steps passed")


func _step_delay() -> void:
	print("[e2e] waiting %.1fs for Steam sync..." % STEP_DELAY_SEC)
	var elapsed := 0.0
	while elapsed < STEP_DELAY_SEC:
		await get_tree().create_timer(0.1).timeout
		Steam.poll_callbacks()
		elapsed += 0.1


func _step_auth_and_user_info() -> void:
	Steam.request_web_api_ticket("blazium")
	if Steam.get_ticket_state() != Steam.TICKET_STATE_READY:
		push_error("Web API ticket failed: %s" % Steam.get_pending_ticket_error())
		get_tree().quit(1)
		return

	var ticket := Steam.get_pending_hex_ticket()
	var auth := Steam.authenticate_with_server(_auth_url, ticket, _app_id)
	if auth == null or not auth.is_success():
		var err := "null result"
		if auth != null:
			err = auth.get_error_message()
		push_error("authenticate_with_server failed: %s" % err)
		get_tree().quit(1)
		return

	_auth_jwt = auth.get_jwt()
	if _auth_jwt.is_empty():
		push_error("auth result missing jwt")
		get_tree().quit(1)
		return

	print("[e2e] auth OK persona=%s steam_id=%s" % [auth.get_persona(), auth.get_steam_id()])

	var persona := Steam.get_persona_name()
	print("[e2e] persona name: %s" % persona)

	var avatar := Steam.get_avatar_image(0, Steam.AVATAR_SIZE_MEDIUM)
	if avatar == null:
		push_error("get_avatar_image returned null")
		get_tree().quit(1)
		return
	print("[e2e] avatar %dx%d" % [avatar.get_width(), avatar.get_height()])

	var info := Steam.get_achievement_info(_achievement_id)
	if info == null:
		push_error("get_achievement_info(%s) returned null" % _achievement_id)
		get_tree().quit(1)
		return
	print("[e2e] achievement info: %s — %s" % [info.get_display_name(), info.get_description()])
	var icon = info.get_icon()
	if icon != null:
		print("[e2e] achievement icon %dx%d" % [icon.get_width(), icon.get_height()])


func _step_client_unlock(achievement_id: String) -> void:
	if not Steam.set_achievement(achievement_id):
		push_error("set_achievement(%s) failed" % achievement_id)
		get_tree().quit(1)
		return
	if not Steam.store_stats():
		push_error("store_stats after unlock failed")
		get_tree().quit(1)
		return
	print("[e2e] client unlock %s OK" % achievement_id)


func _step_client_clear(achievement_id: String) -> void:
	if not Steam.clear_achievement(achievement_id):
		push_error("clear_achievement(%s) failed" % achievement_id)
		get_tree().quit(1)
		return
	if not Steam.store_stats():
		push_error("store_stats after clear failed")
		get_tree().quit(1)
		return
	print("[e2e] client clear %s OK" % achievement_id)


func _step_client_verify(achievement_id: String, want: bool) -> void:
	Steam.poll_callbacks()
	var achieved := Steam.get_achievement(achievement_id)
	if achieved != want:
		push_error("client verify %s: want achieved=%s got %s" % [achievement_id, want, achieved])
		get_tree().quit(1)
		return
	print("[e2e] client verify %s achieved=%s OK" % [achievement_id, achieved])


func _step_api_unlock(achievement_id: String) -> void:
	var url := "%s/v1/achievements/unlock" % _api_base
	var body := JSON.stringify({"achievement_id": achievement_id})
	var code: int = await _http_post_json(url, body, _auth_jwt)
	if code != 200:
		push_error("API unlock %s failed HTTP %d: %s" % [achievement_id, code, _last_http_body])
		get_tree().quit(1)
		return
	print("[e2e] API unlock %s OK" % achievement_id)


func _step_api_remove(achievement_id: String) -> void:
	var url := "%s/v1/achievements/remove" % _api_base
	var body := JSON.stringify({"achievement_id": achievement_id})
	var code: int = await _http_post_json(url, body, _auth_jwt)
	if code != 200:
		var body_text: String = _last_http_body
		if code == 502 and "failedvalidation" in body_text.to_lower():
			print("[e2e] API remove %s skipped (already cleared)" % achievement_id)
			return
		push_error("API remove %s failed HTTP %d: %s" % [achievement_id, code, body_text])
		get_tree().quit(1)
		return
	print("[e2e] API remove %s OK" % achievement_id)


func _step_api_status(achievement_id: String, want: bool) -> void:
	var url := "%s/v1/achievements/status?achievement_id=%s" % [_api_base, achievement_id.uri_encode()]
	var code: int = await _http_get(url, _auth_jwt)
	if code != 200:
		push_error("API status %s failed HTTP %d: %s" % [achievement_id, code, _last_http_body])
		get_tree().quit(1)
		return

	var parsed: Variant = JSON.parse_string(_last_http_body)
	if typeof(parsed) != TYPE_DICTIONARY:
		push_error("API status response is not JSON object")
		get_tree().quit(1)
		return

	var achieved: bool = parsed.get("achieved", not want)
	if achieved != want:
		push_error("API status %s: want achieved=%s got %s" % [achievement_id, want, achieved])
		get_tree().quit(1)
		return
	print("[e2e] API status %s achieved=%s OK" % [achievement_id, achieved])


func _step_client_stat_set(stat_name: String, value: int) -> void:
	if not Steam.set_stat_int(stat_name, value):
		push_error("set_stat_int(%s, %d) failed" % [stat_name, value])
		get_tree().quit(1)
		return
	if not Steam.store_stats():
		push_error("store_stats after set_stat_int(%s) failed" % stat_name)
		get_tree().quit(1)
		return
	print("[e2e] client stat set %s=%d OK" % [stat_name, value])


func _step_client_stat_increment(stat_name: String, delta: int = 1) -> void:
	if delta != 1:
		push_error("increment_stat_int(%s, %d) invalid: delta must be 1" % [stat_name, delta])
		get_tree().quit(1)
		return
	if not Steam.increment_stat_int(stat_name, 1):
		push_error("increment_stat_int(%s, 1) failed" % stat_name)
		get_tree().quit(1)
		return
	if not Steam.store_stats():
		push_error("store_stats after increment_stat_int(%s) failed" % stat_name)
		get_tree().quit(1)
		return
	print("[e2e] client stat increment %s+1 OK" % stat_name)


func _step_client_stat_increment_times(stat_name: String, count: int) -> void:
	for i in count:
		await _step_client_stat_increment(stat_name, 1)
		if i < count - 1:
			await _step_delay()
	print("[e2e] client stat increment %s x%d complete" % [stat_name, count])


func _step_client_stat_clear(stat_name: String) -> void:
	if not Steam.clear_stat(stat_name):
		push_error("clear_stat(%s) failed" % stat_name)
		get_tree().quit(1)
		return
	if not Steam.store_stats():
		push_error("store_stats after clear_stat(%s) failed" % stat_name)
		get_tree().quit(1)
		return
	print("[e2e] client stat clear %s OK" % stat_name)


func _step_client_stat_verify(stat_name: String, want: int, refresh: bool = false) -> void:
	var elapsed := 0.0
	const timeout_sec := 45.0
	while elapsed < timeout_sec:
		Steam.poll_callbacks()
		if refresh:
			Steam.request_current_stats()
			Steam.poll_callbacks()
		var got := Steam.get_stat_int(stat_name)
		if got == want:
			print("[e2e] client stat verify %s=%d OK" % [stat_name, got])
			return
		await get_tree().create_timer(0.5).timeout
		elapsed += 0.5
	push_error("client stat verify %s: want %d timed out after %.0fs" % [stat_name, want, timeout_sec])
	get_tree().quit(1)


func _step_api_stat_set(stat_name: String, value: int) -> void:
	var url := "%s/v1/stats/set" % _api_base
	var body := JSON.stringify({"stat_name": stat_name, "value": value})
	var code: int = await _http_post_json(url, body, _auth_jwt)
	if code != 200:
		push_error("API stat set %s failed HTTP %d: %s" % [stat_name, code, _last_http_body])
		get_tree().quit(1)
		return
	print("[e2e] API stat set %s=%d OK" % [stat_name, value])


func _step_api_stat_increment(stat_name: String, delta: int = 1) -> void:
	if delta != 1:
		push_error("API stat increment %s invalid delta %d: must be 1" % [stat_name, delta])
		get_tree().quit(1)
		return
	var url := "%s/v1/stats/increment" % _api_base
	var body := JSON.stringify({"stat_name": stat_name, "delta": 1})
	var code: int = await _http_post_json(url, body, _auth_jwt)
	if code != 200:
		push_error("API stat increment %s failed HTTP %d: %s" % [stat_name, code, _last_http_body])
		get_tree().quit(1)
		return
	print("[e2e] API stat increment %s+1 OK" % stat_name)


func _step_api_stat_increment_times(stat_name: String, count: int) -> void:
	for i in count:
		await _step_api_stat_increment(stat_name, 1)
		if i < count - 1:
			await _step_delay()


func _fetch_api_stat_value(stat_name: String) -> int:
	var url := "%s/v1/stats/status?stat_name=%s" % [_api_base, stat_name.uri_encode()]
	var code: int = await _http_get(url, _auth_jwt)
	if code != 200:
		push_error("API stat status %s failed HTTP %d: %s" % [stat_name, code, _last_http_body])
		get_tree().quit(1)
		return -1

	var parsed: Variant = JSON.parse_string(_last_http_body)
	if typeof(parsed) != TYPE_DICTIONARY:
		push_error("API stat status response is not JSON object")
		get_tree().quit(1)
		return -1

	return int(parsed.get("value", -1))


func _step_api_stat_remove(stat_name: String) -> void:
	var url := "%s/v1/stats/remove" % _api_base
	var body := JSON.stringify({"stat_name": stat_name})
	var code: int = await _http_post_json(url, body, _auth_jwt)
	if code != 200:
		var body_text: String = _last_http_body
		if code == 502 and "failedvalidation" in body_text.to_lower():
			print("[e2e] API stat remove %s rejected (increment-only or unset)" % stat_name)
			return
		push_error("API stat remove %s failed HTTP %d: %s" % [stat_name, code, body_text])
		get_tree().quit(1)
		return
	print("[e2e] API stat remove %s OK" % stat_name)


func _step_api_stat_status(stat_name: String, want: int) -> void:
	var elapsed := 0.0
	const timeout_sec := 45.0
	while elapsed < timeout_sec:
		var value: int = await _fetch_api_stat_value(stat_name)
		if value == want:
			print("[e2e] API stat status %s=%d OK" % [stat_name, value])
			return
		await get_tree().create_timer(0.5).timeout
		elapsed += 0.5
	push_error("API stat status %s: want value=%d timed out after %.0fs" % [stat_name, want, timeout_sec])
	get_tree().quit(1)


func _http_post_json(url: String, body: String, bearer: String) -> int:
	var headers := PackedStringArray(["Content-Type: application/json"])
	if not bearer.is_empty():
		headers.append("Authorization: Bearer %s" % bearer)

	_http.request(url, headers, HTTPClient.METHOD_POST, body)
	var result = await _http.request_completed
	_last_http_body = result[3].get_string_from_utf8()
	return result[1]


func _http_get(url: String, bearer: String) -> int:
	var headers := PackedStringArray()
	if not bearer.is_empty():
		headers.append("Authorization: Bearer %s" % bearer)

	_http.request(url, headers, HTTPClient.METHOD_GET)
	var result = await _http.request_completed
	_last_http_body = result[3].get_string_from_utf8()
	return result[1]


func _client_inventory_quantity(def_id: int) -> int:
	var total := 0
	var items: Array = Steam.find_items_by_def_id(def_id)
	for item in items:
		if item != null:
			total += item.get_quantity()
	return total


func _step_inventory_definitions_and_read() -> void:
	if not Steam.request_item_definitions(30.0):
		push_error("request_item_definitions failed")
		get_tree().quit(1)
		return

	var def := Steam.get_item_definition(_local_item_def_id)
	if def == null:
		push_error("get_item_definition(%d) returned null" % _local_item_def_id)
		get_tree().quit(1)
		return
	print("[e2e] item definition: %s — %s" % [def.get_name(), def.get_description()])

	var icon := Steam.get_item_definition_icon(_local_item_def_id)
	if icon == null:
		print("[e2e] item icon unavailable (icon_url may be empty)")
	else:
		print("[e2e] item icon %dx%d" % [icon.get_width(), icon.get_height()])

	var items: Array = Steam.get_all_items()
	print("[e2e] inventory item count=%d" % items.size())


func _step_local_promo_item(def_id: int) -> void:
	var before := _client_inventory_quantity(def_id)
	if not Steam.add_promo_item(def_id):
		print("[e2e] add_promo_item(%d) skipped (not eligible)" % def_id)
		return
	await _step_delay()
	await _step_client_inventory_verify_quantity(def_id, before + 1)


func _step_local_inventory_property_update(def_id: int) -> void:
	var items: Array = Steam.find_items_by_def_id(def_id)
	if items.is_empty():
		print("[e2e] local property update skipped (no items for def %d)" % def_id)
		return

	var item = items[0]
	var instance_id: int = item.get_item_instance_id()
	var prop_value := "e2e-test"

	if not Steam.start_property_update():
		push_error("start_property_update failed")
		get_tree().quit(1)
		return
	if not Steam.set_property_string(instance_id, _inventory_property_name, prop_value):
		push_error("set_property_string failed")
		get_tree().quit(1)
		return
	if not Steam.submit_property_update():
		push_error("submit_property_update failed")
		get_tree().quit(1)
		return

	await _step_delay()
	await _step_client_inventory_verify_property(instance_id, _inventory_property_name, prop_value)


func _step_remote_inventory_ping_pong(def_id: int) -> void:
	var baseline: int = await _fetch_api_inventory_quantity(def_id)
	print("[e2e] remote inventory def %d API baseline=%d client=%d" % [def_id, baseline, _client_inventory_quantity(def_id)])

	await _step_api_inventory_grant(def_id, 1)
	var want := baseline + 1
	await _step_delay()
	await _step_api_inventory_quantity(def_id, want)
	await _step_client_inventory_verify_quantity(def_id, want)

	var items: Array = Steam.find_items_by_def_id(def_id)
	if items.is_empty():
		push_error("remote grant succeeded but client has no items for def %d" % def_id)
		get_tree().quit(1)
		return
	var instance_id: int = items[0].get_item_instance_id()
	var prop_value := "remote-e2e"

	await _step_api_inventory_modify(instance_id, _inventory_property_name, prop_value)
	await _step_delay()
	await _step_client_inventory_verify_property(instance_id, _inventory_property_name, prop_value)

	await _step_api_inventory_modify_remove(instance_id, _inventory_property_name)
	await _step_delay()
	await _step_client_inventory_verify_property_absent(instance_id, _inventory_property_name)

	if items[0].get_quantity() > 0:
		await _step_api_inventory_consume(instance_id, 1)
		await _step_delay()
		await _step_api_inventory_quantity(def_id, baseline)
		await _step_client_inventory_verify_quantity(def_id, baseline)


func _step_client_inventory_verify_quantity(def_id: int, want: int) -> void:
	var elapsed := 0.0
	const timeout_sec := 45.0
	while elapsed < timeout_sec:
		Steam.poll_callbacks()
		var got := _client_inventory_quantity(def_id)
		if got == want:
			print("[e2e] client inventory def %d quantity=%d OK" % [def_id, got])
			return
		await get_tree().create_timer(0.5).timeout
		elapsed += 0.5
	push_error("client inventory def %d: want quantity=%d timed out after %.0fs" % [def_id, want, timeout_sec])
	get_tree().quit(1)


func _step_client_inventory_verify_property(instance_id: int, property_name: String, want: String) -> void:
	var elapsed := 0.0
	const timeout_sec := 45.0
	while elapsed < timeout_sec:
		Steam.poll_callbacks()
		var items: Array = Steam.get_all_items()
		for item in items:
			if item != null and item.get_item_instance_id() == instance_id:
				var props: Dictionary = item.get_properties()
				if str(props.get(property_name, "")) == want:
					print("[e2e] client inventory property %s=%s OK" % [property_name, want])
					return
		await get_tree().create_timer(0.5).timeout
		elapsed += 0.5
	push_error("client inventory property %s: want %q timed out" % [property_name, want])
	get_tree().quit(1)


func _step_client_inventory_verify_property_absent(instance_id: int, property_name: String) -> void:
	var elapsed := 0.0
	const timeout_sec := 45.0
	while elapsed < timeout_sec:
		Steam.poll_callbacks()
		var items: Array = Steam.get_all_items()
		for item in items:
			if item != null and item.get_item_instance_id() == instance_id:
				var props: Dictionary = item.get_properties()
				if not props.has(property_name):
					print("[e2e] client inventory property %s absent OK" % property_name)
					return
		await get_tree().create_timer(0.5).timeout
		elapsed += 0.5
	push_error("client inventory property %s still present after remove" % property_name)
	get_tree().quit(1)


func _fetch_api_inventory_quantity(def_id: int) -> int:
	var url := "%s/v1/inventory/quantity?item_def_id=%d" % [_api_base, def_id]
	var code: int = await _http_get(url, _auth_jwt)
	if code != 200:
		push_error("API inventory quantity failed HTTP %d: %s" % [code, _last_http_body])
		get_tree().quit(1)
		return -1
	var parsed: Variant = JSON.parse_string(_last_http_body)
	if typeof(parsed) != TYPE_DICTIONARY:
		push_error("API inventory quantity response is not JSON object")
		get_tree().quit(1)
		return -1
	return int(parsed.get("quantity", -1))


func _step_api_inventory_grant(def_id: int, quantity: int) -> void:
	var url := "%s/v1/inventory/grant" % _api_base
	var body := JSON.stringify({"item_def_id": def_id, "quantity": quantity})
	var code: int = await _http_post_json(url, body, _auth_jwt)
	if code != 200:
		push_error("API inventory grant failed HTTP %d: %s" % [code, _last_http_body])
		get_tree().quit(1)
		return
	print("[e2e] API inventory grant def=%d qty=%d OK" % [def_id, quantity])


func _step_api_inventory_modify(instance_id: int, property_name: String, value: String) -> void:
	var url := "%s/v1/inventory/modify" % _api_base
	var body := JSON.stringify({
		"updates": [{"item_id": instance_id, "property": property_name, "value": value}]
	})
	var code: int = await _http_post_json(url, body, _auth_jwt)
	if code != 200:
		push_error("API inventory modify failed HTTP %d: %s" % [code, _last_http_body])
		get_tree().quit(1)
		return
	print("[e2e] API inventory modify %s=%s OK" % [property_name, value])


func _step_api_inventory_modify_remove(instance_id: int, property_name: String) -> void:
	var url := "%s/v1/inventory/modify" % _api_base
	var body := JSON.stringify({
		"updates": [{"item_id": instance_id, "property": property_name, "value": null}]
	})
	var code: int = await _http_post_json(url, body, _auth_jwt)
	if code != 200:
		push_error("API inventory modify remove failed HTTP %d: %s" % [code, _last_http_body])
		get_tree().quit(1)
		return
	print("[e2e] API inventory modify remove %s OK" % property_name)


func _step_api_inventory_consume(instance_id: int, quantity: int) -> void:
	var url := "%s/v1/inventory/consume" % _api_base
	var body := JSON.stringify({"item_id": instance_id, "quantity": quantity})
	var code: int = await _http_post_json(url, body, _auth_jwt)
	if code != 200:
		push_error("API inventory consume failed HTTP %d: %s" % [code, _last_http_body])
		get_tree().quit(1)
		return
	print("[e2e] API inventory consume item=%d qty=%d OK" % [instance_id, quantity])


func _step_api_inventory_quantity(def_id: int, want: int) -> void:
	var elapsed := 0.0
	const timeout_sec := 45.0
	while elapsed < timeout_sec:
		var value: int = await _fetch_api_inventory_quantity(def_id)
		if value == want:
			print("[e2e] API inventory quantity def %d=%d OK" % [def_id, value])
			return
		await get_tree().create_timer(0.5).timeout
		elapsed += 0.5
	push_error("API inventory quantity def %d: want %d timed out after %.0fs" % [def_id, want, timeout_sec])
	get_tree().quit(1)

