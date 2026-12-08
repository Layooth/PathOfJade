extends RefCounted
## 整包版本检测 / 下载引导桥接：非 AutoLoad，老 APK 仅打 .pck 热更即可获得能力。
## 底包版本只认 ProjectSettings.application/config/version，绝不用热更后的展示版本误判。

const SERVER_BASE_URL: String = "https://allplayer.cn:28474"
const APK_UPDATE_URL: String = SERVER_BASE_URL + "/api/version?patch_rev=0"

static var pending_apk: Dictionary = {}
static var shown_version: String = ""
static var shown_force_version: String = ""
static var active_force: bool = false
## 仅供真实窗口探针绕过编辑器特性，正式 UI 无入口。
static var force_runtime: bool = false
## 真实窗口验收注入：为空时永远走真实 CloudSaveManager 请求。
static var test_version_data: Dictionary = {}
static var last_shell_url: String = ""
static var suppress_shell_open: bool = false


## 语义化版本比较：1.0.2 < 1.0.3 < 1.0.10；返回 -1 / 0 / 1。
static func compare_versions(left_value: String, right_value: String) -> int:
	var left := _clean_version(left_value)
	var right := _clean_version(right_value)
	var a := left.split(".")
	var b := right.split(".")
	var count := maxi(a.size(), b.size())
	for i in range(count):
		var av := int(a[i]) if i < a.size() and String(a[i]).is_valid_int() else 0
		var bv := int(b[i]) if i < b.size() and String(b[i]).is_valid_int() else 0
		if av < bv:
			return -1
		if av > bv:
			return 1
	return 0


static func base_version() -> String:
	return _clean_version(str(ProjectSettings.get_setting(
		"application/config/version", "0.0.0")))


static func normalize_release(value: Variant) -> Dictionary:
	if typeof(value) != TYPE_DICTIONARY:
		return {}
	var src: Dictionary = value
	var version := _clean_version(str(src.get("version", "")))
	if version == "" or not _version_valid(version):
		return {}
	var filename := str(src.get("filename", "")).strip_edges()
	if filename == "" or filename.contains("/") or filename.contains("\\") \
			or not filename.to_lower().ends_with(".apk"):
		return {}
	var url_path := str(src.get("url", "")).strip_edges()
	if url_path == "":
		url_path = "/releases/" + filename
	return {
		"version": version,
		"filename": filename,
		"url": url_path,
		"size": maxi(0, int(src.get("size", 0))),
		"sha256": str(src.get("sha256", "")).strip_edges(),
		"notes": str(src.get("notes", "")).strip_edges(),
		"force": bool(src.get("force", false)),
		"created_at": int(src.get("created_at", 0)),
	}


static func is_newer(release: Dictionary) -> bool:
	return not release.is_empty() and compare_versions(
		str(release.get("version", "")), base_version()) > 0


static func observe_version_data(data: Dictionary) -> void:
	var release := normalize_release(data.get("latest_apk", null))
	if is_newer(release):
		pending_apk = release


static func consume_pending() -> Dictionary:
	var release := pending_apk.duplicate(true)
	pending_apk = {}
	return release


static func should_prompt(release: Dictionary) -> bool:
	if release.is_empty() or not is_newer(release):
		return false
	if not force_runtime and OS.has_feature("editor"):
		return false
	var version := str(release.get("version", ""))
	if shown_version != version:
		return true
	# 同版本先弹过可选更新，服务端后改成强制：仍需强制升级。
	return bool(release.get("force", false)) and shown_force_version != version


static func mark_shown(release: Dictionary) -> void:
	var version := str(release.get("version", ""))
	shown_version = version
	if bool(release.get("force", false)):
		shown_force_version = version


static func reset_prompt() -> void:
	shown_version = ""
	shown_force_version = ""
	active_force = false


static func set_runtime_forced(value: bool) -> void:
	force_runtime = value


static func set_test_version_data(data: Dictionary) -> void:
	test_version_data = data.duplicate(true)


static func clear_test_version_data() -> void:
	test_version_data = {}


static func set_shell_open_suppressed(value: bool) -> void:
	suppress_shell_open = value


static func get_last_shell_url() -> String:
	return last_shell_url


static func fetch_version_info(patch_rev: int) -> Dictionary:
	if not test_version_data.is_empty():
		return {"ok": true, "data": test_version_data.duplicate(true)}
	return await CloudSaveManager.fetch_version_info(patch_rev)


static func download_url(release: Dictionary) -> String:
	var path := str(release.get("url", ""))
	if path.begins_with("http://") or path.begins_with("https://"):
		return path
	return SERVER_BASE_URL + (path if path.begins_with("/") else "/" + path)


static func size_text(release: Dictionary) -> String:
	return "%.1f MB" % (float(release.get("size", 0)) / 1048576.0)


static func notes_text(release: Dictionary) -> String:
	var notes := str(release.get("notes", "")).strip_edges()
	return notes if notes != "" else "新的底包已备好，尚无可昭示的变更说明。"


static func is_force_required() -> bool:
	return active_force


## 等待当前 BottomSheet 收起后再弹可选更新；强制更新直接抢占并置顶。
static func prompt_when_clear(release: Dictionary, silent_save: Callable,
		tree: SceneTree) -> bool:
	if not should_prompt(release):
		return false
	var forcing := bool(release.get("force", false))
	if forcing:
		active_force = true
		if BottomSheet.instance != null and is_instance_valid(BottomSheet.instance) \
				and BottomSheet.instance.visible:
			BottomSheet.instance.hide_sheet()
			await tree.create_timer(0.22).timeout
		return prompt_update(release, silent_save)
	var guard := 0
	while guard < 900:
		guard += 1
		if BottomSheet.instance == null or not is_instance_valid(BottomSheet.instance) \
				or not BottomSheet.instance.visible:
			break
		await tree.process_frame
	return prompt_update(release, silent_save)


## 弹出整包更新窗。silent_save 可为登录态静默存档回调。
static func prompt_update(release: Dictionary,
		silent_save: Callable = Callable()) -> bool:
	if not should_prompt(release):
		return false
	mark_shown(release)
	var forcing := bool(release.get("force", false))
	if forcing:
		active_force = true
	if BottomSheet.instance != null and is_instance_valid(BottomSheet.instance):
		BottomSheet.instance.z_index = 200 if forcing else 40
	var url := download_url(release)
	var actions: Array = [{
		"text": "前往下载安装",
		"accent": true,
		"primary": true,
		"full_width": true,
		"callback": func() -> void:
			if silent_save.is_valid():
				silent_save.call()
			last_shell_url = url
			if not suppress_shell_open:
				OS.shell_open(url),
	}]
	if not bool(release.get("force", false)):
		actions.append({
			"text": "稍后再说",
			"callback": func() -> void:
				if BottomSheet.instance != null and is_instance_valid(BottomSheet.instance):
					BottomSheet.instance.hide_sheet(),
		})
	BottomSheet.show_detail({
		"title": "发现新版本底包 v%s" % str(release.get("version", "")),
		"title_color": ThemeBuilder.COLOR_TEXT_TITLE_GOLD,
		"tags": [{
			"text": "整包更新", "color": ThemeBuilder.COLOR_JADE,
		}, {
			"text": "强制" if bool(release.get("force", false)) else "可选",
			"color": ThemeBuilder.COLOR_TEXT_DANGER if bool(release.get("force", false))
				else ThemeBuilder.COLOR_TEXT_SECONDARY,
		}],
		"rows": [
			{"label": "新版本", "value": "v%s" % str(release.get("version", ""))},
			{"label": "安装包大小", "value": size_text(release)},
			{"label": "更新说明", "value": notes_text(release)},
			{"label": "温馨提示", "value": "下载后直接覆盖安装即可，本机与云端玉简进度均会自动保留。"},
		],
		"note": "若正在运行旧底包，覆盖安装不会清空本机存档；联网后云端进度亦会照常接续。",
		"actions": actions,
		"modal": bool(release.get("force", false)),
	})
	return true


static func _clean_version(value: String) -> String:
	var text := value.strip_edges()
	if text.begins_with("v") or text.begins_with("V"):
		text = text.substr(1)
	return text


static func _version_valid(value: String) -> bool:
	var parts := value.split(".")
	if parts.size() != 3:
		return false
	for part in parts:
		if not String(part).is_valid_int():
			return false
	return true
