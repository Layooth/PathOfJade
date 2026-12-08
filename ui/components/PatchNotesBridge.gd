extends RefCounted
## 热更志兼容桥：老 APK 的 CloudSaveManager 是 AutoLoad，PCK 不能替换其脚本。
## 因此更新日志 / 更新志的补全逻辑放在非 AutoLoad 脚本中，仅依赖已存在的公开 HTTP 包装。

const PATCH_STATE_PATH: String = "user://patch_state.json"
const NOTES_LIMIT: int = 10
const DEFAULT_NOTE: String = "玉简微调优化，灵脉运转更顺畅"


static func read_notes() -> Array:
	var state := _read_state()
	var raw: Variant = state.get("notes", [])
	var out: Array = []
	if typeof(raw) != TYPE_ARRAY:
		return out
	for value in raw:
		if typeof(value) != TYPE_DICTIONARY:
			continue
		var note: Dictionary = value
		var rev := int(note.get("rev", 0))
		if rev <= 0:
			continue
		out.append({
			"rev": rev,
			"notes": str(note.get("notes", "")).strip_edges(),
			"created_at": _format_time(note.get("created_at", "")),
		})
	out.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return int(a["rev"]) > int(b["rev"]))
	if out.size() > NOTES_LIMIT:
		out.resize(NOTES_LIMIT)
	return out


static func need_refresh(current_rev: int = -1) -> bool:
	var notes := read_notes()
	if notes.is_empty():
		return true
	for value in notes:
		var note: Dictionary = value
		var rev := int(note.get("rev", 0))
		if current_rev >= 0 and (rev <= 0 or rev > current_rev):
			continue
		if str(note.get("notes", "")).strip_edges() == "" \
				or str(note.get("created_at", "")).strip_edges() == "":
			return true
	return false


## 主动拉 /api/version?patch_rev=0 全量清单，把真实 notes 与发布时间写回本地。
static func refresh_from_server() -> Array:
	var result: Dictionary = await CloudSaveManager.fetch_version_info(0)
	if not bool(result.get("ok", false)):
		return read_notes()
	var data: Variant = result.get("data", {})
	if typeof(data) != TYPE_DICTIONARY:
		return read_notes()
	var patches_value: Variant = (data as Dictionary).get("patches", [])
	if typeof(patches_value) != TYPE_ARRAY:
		return read_notes()
	var state := _read_state()
	var by_rev: Dictionary = {}
	for value in read_notes():
		var old_note: Dictionary = value
		by_rev[int(old_note["rev"])] = old_note
	for patch_value in patches_value:
		if typeof(patch_value) != TYPE_DICTIONARY:
			continue
		var patch: Dictionary = patch_value
		var rev := int(patch.get("rev", 0))
		if rev <= 0:
			continue
		by_rev[rev] = {
			"rev": rev,
			"notes": str(patch.get("notes", "")).strip_edges(),
			"created_at": _format_time(patch.get("created_at", "")),
		}
	var merged: Array = []
	for rev in by_rev.keys():
		merged.append(by_rev[rev])
	merged.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return int(a["rev"]) > int(b["rev"]))
	if merged.size() > NOTES_LIMIT:
		merged.resize(NOTES_LIMIT)
	state["notes"] = merged
	_write_state(state)
	return read_notes()


static func note_text(note: Dictionary) -> String:
	var text_value := str(note.get("notes", "")).strip_edges()
	return DEFAULT_NOTE if text_value == "" else text_value


static func _read_state() -> Dictionary:
	var defaults := {
		"current_patch_rev": 0,
		"installed_patches": [],
		"notes": [],
		"last_seen_notes_rev": 0,
	}
	if not FileAccess.file_exists(PATCH_STATE_PATH):
		return defaults
	var file := FileAccess.open(PATCH_STATE_PATH, FileAccess.READ)
	if file == null:
		return defaults
	var parsed: Variant = JSON.parse_string(file.get_as_text())
	file.close()
	if typeof(parsed) != TYPE_DICTIONARY:
		return defaults
	var state: Dictionary = (parsed as Dictionary).duplicate(true)
	for key in defaults.keys():
		if not state.has(key):
			state[key] = defaults[key]
	return state


static func _write_state(state: Dictionary) -> void:
	var file := FileAccess.open(PATCH_STATE_PATH, FileAccess.WRITE)
	if file == null:
		return
	file.store_string(JSON.stringify(state))
	file.close()


# ---------------------------------------------------------------- 本地时区时间
## 本脚本只被 MainShell / SettingsPanel 在 PCK 挂载后 preload，属于「热更后新加载」的
## 非 AutoLoad 脚本；因此本地时区格式化放在这里，旧自装包 + 纯 .pck 也能拿到新实现，
## 不依赖 GameFormulas 中可能仍处于旧缓存的新静态方法。

## 设备当前时区相对 UTC 的偏移（秒）。bias 单位为分钟，东八区为 480。
static func local_timezone_offset_seconds() -> int:
	var zone := Time.get_time_zone_from_system()
	return int(zone.get("bias", 0)) * 60


## Unix 秒 → 设备本地时区的「YYYY-MM-DD HH:MM」；with_year=false 时输出「MM-DD HH:MM」。
static func format_local_unix(unix_time: int, with_year: bool = true) -> String:
	if unix_time <= 0:
		return ""
	var dt := Time.get_datetime_dict_from_unix_time(
		unix_time + local_timezone_offset_seconds())
	if with_year:
		return "%04d-%02d-%02d %02d:%02d" % [int(dt.get("year", 0)),
			int(dt.get("month", 0)), int(dt.get("day", 0)),
			int(dt.get("hour", 0)), int(dt.get("minute", 0))]
	return "%02d-%02d %02d:%02d" % [int(dt.get("month", 0)),
		int(dt.get("day", 0)), int(dt.get("hour", 0)), int(dt.get("minute", 0))]


## 服务端时间统一解析：Unix 秒（数字/数字字符串）或 RFC3339 UTC/带偏移字符串 → Unix 秒。
## 无法解析时返回 -1，调用方保留旧文本，避免把历史自定义时间改坏。
static func parse_server_unix(value: Variant) -> int:
	if typeof(value) == TYPE_INT:
		return int(value)
	if typeof(value) == TYPE_FLOAT:
		return int(value)
	var raw := str(value).strip_edges()
	if raw == "":
		return -1
	if raw.is_valid_int() and raw.length() >= 9:
		return int(raw)
	# JSON 数字可能被 parse 成 float，再被 str() 成「1765000000.0」；按数字字符串兼容
	if raw.is_valid_float() and raw.length() >= 9:
		return int(float(raw))
	var t_pos := raw.find("T")
	if t_pos <= 0:
		return -1
	var date_part := raw.substr(0, t_pos)
	var time_part := raw.substr(t_pos + 1)
	var offset_seconds := 0
	if time_part.ends_with("Z") or time_part.ends_with("z"):
		time_part = time_part.substr(0, time_part.length() - 1)
	else:
		var sign_pos := time_part.find("+")
		if sign_pos < 0:
			sign_pos = time_part.find("-", 1)
		if sign_pos >= 0:
			var offset_text := time_part.substr(sign_pos + 1)
			var off_h := int(offset_text.substr(0, 2)) if offset_text.length() >= 2 else 0
			var off_m := int(offset_text.substr(3, 2)) if offset_text.length() >= 5 else 0
			offset_seconds = off_h * 3600 + off_m * 60
			if time_part[sign_pos] == "-":
				offset_seconds = -offset_seconds
			time_part = time_part.substr(0, sign_pos)
	if time_part.length() < 5:
		return -1
	var stamp := Time.get_unix_time_from_datetime_string(
		date_part + "T" + time_part.substr(0, 5) + ":00")
	if stamp <= 0:
		return -1
	return stamp - offset_seconds


## 服务端时间 → 设备本地时区字符串；解析失败时原样返回，空值返回空串。
static func format_local_server_time(value: Variant, with_year: bool = true) -> String:
	var raw := str(value).strip_edges()
	var stamp := parse_server_unix(value)
	if stamp <= 0:
		return raw
	var formatted := format_local_unix(stamp, with_year)
	return formatted if formatted != "" else raw


## 服务端 Unix 秒 / RFC3339 统一换算为设备本地时区；历史自定义文本原样保留。
static func _format_time(value: Variant) -> String:
	var raw := str(value).strip_edges()
	if raw == "":
		return ""
	return format_local_server_time(value, true)
