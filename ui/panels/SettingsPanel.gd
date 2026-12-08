class_name SettingsPanel
extends Control
## 设置与仙籍：画面音效、自动托管、仙籍云篆、散功重修、游戏内检查更新。

## 字号三档：按钮只显示纯中文描述，缩放倍率仍为 0.95 / 1.05 / 1.20
const FONT_SCALE_OPTIONS: Array = [
	{"value": 0.95, "label": "偏小"},
	{"value": 1.05, "label": "标准"},
	{"value": 1.20, "label": "偏大"},
]
## 帧率三档：0 = 30 / 1 = 60 / 2 = 高刷（对齐设备屏幕最高刷新率）
## 震动强度四档：0 关闭 / 1 轻柔 / 2 适中 / 3 强劲
const VIBRATION_OPTIONS: Array = [
	{"value": 0, "label": "关闭"},
	{"value": 1, "label": "轻柔"},
	{"value": 2, "label": "适中"},
	{"value": 3, "label": "强劲"},
]
## 按钮只显示纯中文描述，具体帧率由 GameState.get_target_fps() 落地
const FPS_MODES: Array = [
	{"value": 0, "label": "省电"},
	{"value": 1, "label": "流畅"},
	{"value": 2, "label": "高刷"},
]
## 雅乐编排：0 随境而变（日常/战斗自动切曲）/ 1 轮流雅奏（两曲首尾轮转）
const BGM_MODE_OPTIONS: Array = [
	{"value": 0, "label": "随境而变"},
	{"value": 1, "label": "轮流雅奏"},
]
## 游戏内检查更新：手动 15 秒防连点，静默检测由 MainShell 每 15 分钟统一发起
const UPDATE_CHECK_COOLDOWN_MS: int = 15000
const BOOT_SCENE_PATH: String = "res://ui/BootScene.tscn"
const BootSceneScript: Script = preload("res://ui/BootScene.gd")
const PatchNotesBridgeScript: Script = preload("res://ui/components/PatchNotesBridge.gd")
const ApkUpdateBridgeScript: Script = preload("res://ui/components/ApkUpdateBridge.gd")

var _about_card: PanelContainer
var _version_label: Label
var _stat_value_labels: Dictionary = {}
var _scroll: ScrollContainer
## 原生 versionName 读成功后缓存，避免每次切页都做一次 JNI 往返
var _audio_slider: HSlider
var _audio_volume_label: Label
var _music_slider: HSlider
var _music_volume_label: Label
var _width_margin: MarginContainer
var _scale_buttons: Dictionary = {}
var _fps_buttons: Dictionary = {}
var _vibration_buttons: Dictionary = {}
var _bgm_mode_buttons: Dictionary = {}
var _reset_button: Button
var _cloud_status_label: Label
var _cloud_sync_button: Button
var _cloud_login_button: Button
var _logout_button: Button
var _patch_version_label: Label
## 更新日志入口：44px 热区，随时回看本地保存的各卷更新说明
var _update_log_button: Button
## 检查更新入口 + 新卷徽标
var _check_update_button: Button
var _update_badge: Label
var _pending_update_patch: Dictionary = {}
var _check_update_busy: bool = false
var _last_update_check_ms: int = -UPDATE_CHECK_COOLDOWN_MS
var _force_update_check: bool = false
var _feedback_button: Button
var _feedback_busy: bool = false
var _feedback_category: String = "bug"


func _ready() -> void:
	_build()
	EventBus.game_loaded.connect(_on_game_loaded)
	EventBus.layout_changed.connect(_on_layout_changed)
	EventBus.stats_changed.connect(_on_stats_changed)
	visibility_changed.connect(_on_visibility_changed)
	_apply_width(EventBus.workspace_width)
	_refresh_font_scale_buttons()
	_refresh_fps_buttons()
	_refresh_vibration_buttons()
	_refresh_bgm_mode_buttons()
	_refresh_audio_volume_label()
	_refresh_music_volume_label()
	_refresh_stats()


func _exit_tree() -> void:
	if EventBus.patch_update_available.is_connected(_on_patch_update_available):
		EventBus.patch_update_available.disconnect(_on_patch_update_available)


func _build() -> void:
	var root := ThemeBuilder.vbox(10)
	add_child(root)
	root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	root.add_theme_constant_override("separation", 10)

	var header := ThemeBuilder.card_panel()
	root.add_child(header)
	var head_box := ThemeBuilder.vbox(4)
	header.add_child(head_box)
	var title_row := ThemeBuilder.hbox(8)
	head_box.add_child(title_row)
	title_row.add_child(ThemeBuilder.title_label("设置与仙籍", 20))
	title_row.add_child(ThemeBuilder.chip("定时存档 20s", ThemeBuilder.COLOR_JADE))
	var help := ThemeBuilder.create_help_button(_show_help)
	help.custom_minimum_size = Vector2(44, 44)
	help.tooltip_text = "查看设置与仙籍说明"
	title_row.add_child(help)

	_scroll = ThemeBuilder.scroll_container()
	_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	# 12px 死区：轻点卡片时手指/鼠标的 1~2px 抖动不再被判定为触摸拖拽，
	# 避免松手后惯性把页面慢慢带偏（此前「关于」版本行一点就缓慢滑动的原因）
	_scroll.scroll_deadzone = 12
	root.add_child(_scroll)
	var body := ThemeBuilder.vbox(10)
	body.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_width_margin = MarginContainer.new()
	_width_margin.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_scroll.add_child(_width_margin)
	_width_margin.add_child(body)

	# ================================================================ 仙籍与云篆（置顶）
	_build_cloud_section(body)

	# ================================================================ 修行自动托管
	var auto_box := _section(body, "修行自动托管")
	var auto_grid := _make_two_column_grid(auto_box)
	_add_grid_toggle(auto_grid, _make_toggle("灵木助燃", "wood_fuel", true))
	_add_grid_toggle(auto_grid, _make_toggle("吐纳自动吞丹", "auto_pill", true))
	_add_grid_toggle(auto_grid, _make_toggle("战斗自动回春散", "auto_heal", true))
	_add_grid_toggle(auto_grid, _make_toggle("自动护身符", "auto_talisman", true))
	_add_grid_toggle(auto_grid, _make_toggle("自动引雷符", "auto_thunder_talisman", true))

	# ================================================================ 画面与音效
	var display_box := _section(body, "画面与音效")

	# 第一行：三档字号分段按钮
	var scale_row := ThemeBuilder.hbox(6)
	display_box.add_child(scale_row)
	for entry in FONT_SCALE_OPTIONS:
		var option: Dictionary = entry
		var value := float(option["value"])
		var scale_button := ThemeBuilder.small_button(String(option["label"]))
		scale_button.toggle_mode = true
		scale_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		scale_button.custom_minimum_size = Vector2(0, ThemeBuilder.TOUCH_MIN)
		scale_button.pressed.connect(_on_font_scale_pressed.bind(value))
		scale_row.add_child(scale_button)
		_scale_buttons[value] = scale_button

	# 第二行：帧率三档（省电 / 流畅 / 高刷）
	var fps_row := ThemeBuilder.hbox(6)
	display_box.add_child(fps_row)
	for entry in FPS_MODES:
		var option: Dictionary = entry
		var mode := int(option["value"])
		var fps_button := ThemeBuilder.small_button(String(option["label"]))
		fps_button.toggle_mode = true
		fps_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		fps_button.custom_minimum_size = Vector2(0, ThemeBuilder.TOUCH_MIN)
		fps_button.pressed.connect(_on_fps_mode_pressed.bind(mode))
		fps_row.add_child(fps_button)
		_fps_buttons[mode] = fps_button

	# 第三行：震动强度四档（切换即试震）
	display_box.add_child(ThemeBuilder.dim_label("震动强度", ThemeBuilder.FONT_CAPTION))
	var vibration_row := ThemeBuilder.hbox(6)
	display_box.add_child(vibration_row)
	for entry in VIBRATION_OPTIONS:
		var option: Dictionary = entry
		var level := int(option["value"])
		var vibration_button := ThemeBuilder.small_button(String(option["label"]))
		vibration_button.toggle_mode = true
		vibration_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		vibration_button.custom_minimum_size = Vector2(0, ThemeBuilder.TOUCH_MIN)
		vibration_button.pressed.connect(_on_vibration_level_pressed.bind(level))
		vibration_row.add_child(vibration_button)
		_vibration_buttons[level] = vibration_button

	# 第四行：音效 + 音量
	var audio_row := ThemeBuilder.hbox(8)
	display_box.add_child(audio_row)
	audio_row.add_child(_make_toggle("音效", "audio", true))
	_audio_volume_label = ThemeBuilder.dim_label("", ThemeBuilder.FONT_CAPTION)
	_audio_volume_label.custom_minimum_size = Vector2(64, 0)
	audio_row.add_child(_audio_volume_label)
	_audio_slider = HSlider.new()
	_audio_slider.min_value = 0.0
	_audio_slider.max_value = 100.0
	_audio_slider.step = 5.0
	_audio_slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_audio_slider.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_audio_slider.custom_minimum_size = Vector2(0, 30)
	_audio_slider.value = clampf(float(GameState.flags.get("audio_volume", 0.25)) * 100.0, 0.0, 100.0)
	_audio_slider.value_changed.connect(_on_audio_volume_changed)
	audio_row.add_child(_audio_slider)

	# 音乐 + 音量（与音效独立）
	var music_row := ThemeBuilder.hbox(8)
	display_box.add_child(music_row)
	music_row.add_child(_make_toggle("音乐", "bgm_enabled", true))
	_music_volume_label = ThemeBuilder.dim_label("", ThemeBuilder.FONT_CAPTION)
	_music_volume_label.custom_minimum_size = Vector2(64, 0)
	music_row.add_child(_music_volume_label)
	_music_slider = HSlider.new()
	_music_slider.min_value = 0.0
	_music_slider.max_value = 100.0
	_music_slider.step = 5.0
	_music_slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_music_slider.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_music_slider.custom_minimum_size = Vector2(0, 30)
	_music_slider.value = clampf(float(GameState.flags.get("bgm_volume", 0.10)) * 100.0, 0.0, 100.0)
	_music_slider.value_changed.connect(_on_music_volume_changed)
	music_row.add_child(_music_slider)

	# 雅乐编排：随境而变（日常/战斗自动交叉淡入淡出）/ 轮流雅奏（两曲轮转）
	display_box.add_child(ThemeBuilder.dim_label("雅乐编排", ThemeBuilder.FONT_CAPTION))
	var bgm_mode_row := ThemeBuilder.hbox(6)
	display_box.add_child(bgm_mode_row)
	for entry in BGM_MODE_OPTIONS:
		var option: Dictionary = entry
		var mode_value := int(option["value"])
		var mode_button := ThemeBuilder.small_button(String(option["label"]))
		mode_button.toggle_mode = true
		mode_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		mode_button.custom_minimum_size = Vector2(0, ThemeBuilder.TOUCH_MIN)
		mode_button.pressed.connect(_on_bgm_mode_pressed.bind(mode_value))
		bgm_mode_row.add_child(mode_button)
		_bgm_mode_buttons[mode_value] = mode_button

	# 离屏静音：默认开启，切后台/失焦时静音主总线
	var background_mute_toggle := _make_toggle("离屏静音", "background_mute", true)
	background_mute_toggle.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	background_mute_toggle.custom_minimum_size = Vector2(0, ThemeBuilder.TOUCH_MIN)
	background_mute_toggle.tooltip_text = "切出游戏或窗口失焦时静默，归来后恢复"
	display_box.add_child(background_mute_toggle)

	# 第五行：锁定竖屏
	var orient_row := ThemeBuilder.hbox(8)
	display_box.add_child(orient_row)
	var orient_button := ThemeBuilder.small_button("锁定竖屏")
	orient_button.toggle_mode = true
	orient_button.button_pressed = GameState.lock_portrait
	ThemeBuilder.apply_toggle_button(orient_button, GameState.lock_portrait)
	orient_button.toggled.connect(func(pressed: bool) -> void:
		ThemeBuilder.apply_toggle_button(orient_button, pressed)
		_on_lock_portrait_toggled(pressed)
	)
	orient_row.add_child(orient_button)
	orient_row.add_child(ThemeBuilder.wrap_label("仅移动端生效", 11))

	# ================================================================ 道途统计
	var stats_box := _section(body, "道途统计")
	var stats_grid := _make_two_column_grid(stats_box)
	_add_stat_cell(stats_grid, "总出手", "actions")
	_add_stat_cell(stats_grid, "击杀", "kills")
	_add_stat_cell(stats_grid, "渡劫尝试", "tribulation")
	_add_stat_cell(stats_grid, "累计修行", "playtime")
	var codex_button := ThemeBuilder.small_button("修行典籍 · 术语与机制总览")
	codex_button.alignment = HORIZONTAL_ALIGNMENT_LEFT
	codex_button.custom_minimum_size = Vector2(0, ThemeBuilder.TOUCH_MIN)
	codex_button.pressed.connect(func() -> void: EventBus.codex_scripture_requested.emit())
	stats_box.add_child(codex_button)

	# ================================================================ 散功重修（沉底）
	var danger_box := _section(body, "散功重修", "清空本地进度（谨慎）")
	_reset_button = ThemeBuilder.button("散功重修")
	_reset_button.custom_minimum_size = Vector2(0, 46)
	_reset_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	ThemeBuilder.clip_button_text(_reset_button, "散功重修")
	_reset_button.pressed.connect(_on_reset_pressed)
	danger_box.add_child(_reset_button)
	_apply_reset_idle_style()

	# ================================================================ 关于（玩家向信息）
	_build_about_card(body)
	if not EventBus.patch_update_available.is_connected(_on_patch_update_available):
		EventBus.patch_update_available.connect(_on_patch_update_available)

	ThemeBuilder.prepare_touch(root)


func _patch_version_text() -> String:
	return BootSceneScript.patch_rev_label(BootSceneScript.local_installed_rev())


func _build_cloud_section(parent: VBoxContainer) -> void:
	var box := _section(parent, "仙籍与云篆", "云篆同步需灵脉通畅")
	_cloud_status_label = ThemeBuilder.wrap_label("检测仙籍中…",
		ThemeBuilder.FONT_BODY_SUB, ThemeBuilder.COLOR_TEXT_DIM)
	box.add_child(_cloud_status_label)

	var row := ThemeBuilder.hbox(8)
	box.add_child(row)
	_cloud_sync_button = ThemeBuilder.small_button("立即上传")
	_cloud_sync_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_cloud_sync_button.custom_minimum_size = Vector2(0, 44)
	ThemeBuilder.clip_button_text(_cloud_sync_button, "立即上传")
	_cloud_sync_button.pressed.connect(_on_cloud_sync_pressed)
	row.add_child(_cloud_sync_button)

	_cloud_login_button = ThemeBuilder.small_button("拉取云端")
	_cloud_login_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_cloud_login_button.custom_minimum_size = Vector2(0, 44)
	ThemeBuilder.clip_button_text(_cloud_login_button, "拉取云端")
	_cloud_login_button.pressed.connect(_on_cloud_login_pressed)
	row.add_child(_cloud_login_button)

	_logout_button = ThemeBuilder.small_button("退出仙籍")
	_logout_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_logout_button.custom_minimum_size = Vector2(0, 44)
	ThemeBuilder.clip_button_text(_logout_button, "退出仙籍")
	_logout_button.pressed.connect(_on_logout_pressed)
	_logout_button.visible = false
	box.add_child(_logout_button)

	if not CloudSaveManager.cloud_synced.is_connected(_on_cloud_synced):
		CloudSaveManager.cloud_synced.connect(_on_cloud_synced)
	_refresh_cloud_status()


func _refresh_cloud_status() -> void:
	if _cloud_status_label == null:
		return
	if CloudSaveManager.is_offline_mode:
		_cloud_status_label.text = "当前为离线单机模式（云篆已暂停）"
		_cloud_status_label.add_theme_color_override("font_color",
			ThemeBuilder.COLOR_TEXT_DANGER)
		_cloud_sync_button.visible = false
		_cloud_login_button.visible = true
		_cloud_login_button.disabled = false
		_cloud_login_button.text = "前往登录仙籍"
		if _logout_button != null:
			_logout_button.visible = false
		return
	if not CloudSaveManager.has_token():
		_cloud_status_label.text = "尚未登录仙籍 · 云篆未启"
		_cloud_status_label.add_theme_color_override("font_color",
			ThemeBuilder.COLOR_TEXT_MUTED)
		_cloud_sync_button.visible = false
		_cloud_login_button.visible = true
		_cloud_login_button.disabled = false
		_cloud_login_button.text = "前往登录仙籍"
		if _logout_button != null:
			_logout_button.visible = false
		return
	var username := String(CloudSaveManager.auth.get("username", ""))
	var uid := int(CloudSaveManager.auth.get("uid", 0))
	var rev := int(CloudSaveManager.auth.get("local_save_rev", 0))
	var conflict := CloudSaveManager.is_conflict_paused()
	var state := "云端冲突待处理" if conflict else \
		("已同步 · 第 %d 版" % rev if rev > 0 else "尚未同步")
	_cloud_status_label.text = "仙籍：%s · UID %d\n%s" % [
		username if username != "" else "未登录", uid, state]
	_cloud_status_label.add_theme_color_override("font_color",
		ThemeBuilder.COLOR_TEXT_DANGER if conflict else ThemeBuilder.COLOR_TEXT_JADE)
	_cloud_sync_button.visible = true
	_cloud_sync_button.disabled = false
	_cloud_sync_button.text = "立即上传"
	_cloud_login_button.visible = true
	_cloud_login_button.disabled = false
	_cloud_login_button.text = "拉取云端"
	if _logout_button != null:
		_logout_button.visible = true


func _on_cloud_synced(_save_rev: int, _uploaded: bool) -> void:
	_refresh_cloud_status()


func _on_cloud_sync_pressed() -> void:
	if CloudSaveManager.is_offline_mode:
		return
	_cloud_sync_button.disabled = true
	_cloud_sync_button.text = "上传中…"
	var result := await CloudSaveManager.upload_save(false)
	_cloud_sync_button.disabled = false
	_cloud_sync_button.text = "立即上传"
	_refresh_cloud_status()
	if bool(result.get("ok", false)):
		EventBus.toast.emit("玉简已入云篆")
	elif int(result.get("http", 0)) == 409:
		EventBus.toast.emit("云端玉简较新，请二选一")
	else:
		EventBus.toast.emit(String(result.get("message", "云篆上传失败")))


func _on_cloud_login_pressed() -> void:
	if CloudSaveManager.has_token() and not CloudSaveManager.is_offline_mode:
		_cloud_login_button.disabled = true
		_cloud_login_button.text = "读取中…"
		var result := await CloudSaveManager.request_pull_confirm()
		if not is_inside_tree():
			return
		_cloud_login_button.disabled = false
		_cloud_login_button.text = "拉取云端"
		_refresh_cloud_status()
		if not bool(result.get("ok", false)):
			EventBus.toast.emit(String(result.get("message", "读取云端失败")))
		elif not bool(result.get("exists", false)):
			EventBus.toast.emit("云端暂无玉简")
		return
	SaveManager.save_game(false)
	if CloudSaveManager.get("skip_boot_overlay") != null:
		CloudSaveManager.set("skip_boot_overlay", true)
	SceneTransition.transition_to_scene("res://ui/LoginScene.tscn", "收摄心神，重返山门……")


func _show_help() -> void:
	BottomSheet.show_help("设置与仙籍 · 说明", [
		{"text": "本地存盘", "desc": "进度由系统自动刻入玉简：每 20 秒定时存盘，境界突破与退出/切页前亦会落盘；无需手动操作。"},
		{"text": "仙籍与云篆", "desc": "在线可立即上传 / 拉取云端；散功重修与退出仙籍均需二次确认，云端玉简不会被误覆盖。"},
		{"text": "画面与护道托管", "desc": "字号、帧率、音效、雅乐与竖屏锁定即时生效；自动托管开关会持久保存。"},
		{"text": "雅乐编排", "desc": "「随境而变」：日常静修奏平静曲，踏入秘境或镇魔塔转战斗曲，曲声于一息之间柔缓交替；「轮流雅奏」：两曲首尾相衔轮转，不受战斗影响。二者皆受音乐开关与音量节制。"},
	])


func _section(parent: VBoxContainer, title_text: String, subtitle: String = "") -> VBoxContainer:
	var panel := ThemeBuilder.card_panel(ThemeBuilder.COLOR_CARD, ThemeBuilder.COLOR_BORDER, 12, 12)
	parent.add_child(panel)
	var box := ThemeBuilder.vbox(8)
	panel.add_child(box)
	var row := ThemeBuilder.hbox(8)
	box.add_child(row)
	row.add_child(ThemeBuilder.card_title_label(title_text, ThemeBuilder.FONT_CARD_TITLE,
		ThemeBuilder.COLOR_AMBER))
	row.add_child(ThemeBuilder.expander())
	if subtitle != "":
		row.add_child(ThemeBuilder.dim_label(subtitle, 11))
	return box


func _make_two_column_grid(parent: VBoxContainer) -> GridContainer:
	var grid := GridContainer.new()
	grid.columns = 2
	grid.add_theme_constant_override("h_separation", 8)
	grid.add_theme_constant_override("v_separation", 8)
	grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	parent.add_child(grid)
	return grid


## 开关统一样式：等宽撑满单元格 + 44px 最小高度
func _add_grid_toggle(grid: GridContainer, button: Button) -> void:
	button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	button.custom_minimum_size = Vector2(0, ThemeBuilder.TOUCH_MIN)
	grid.add_child(button)


# ---------------------------------------------------------------- 道途统计四宫格

## 轻量数值格：浅底小卡 + 说明 + 数值；数值用 autowrap，450 宽 + 1.20 大字也不会撑破两列
func _add_stat_cell(grid: GridContainer, caption: String, stat_key: String) -> void:
	var cell := PanelContainer.new()
	cell.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	cell.add_theme_stylebox_override("panel",
		ThemeBuilder.panel_box(ThemeBuilder.COLOR_SUBTLE, ThemeBuilder.COLOR_BORDER, 8, 1, 8))
	grid.add_child(cell)
	var col := ThemeBuilder.vbox(2)
	cell.add_child(col)
	col.add_child(ThemeBuilder.label(caption, ThemeBuilder.FONT_CAPTION, ThemeBuilder.COLOR_TEXT_DIM))
	var value := ThemeBuilder.wrap_label("—", ThemeBuilder.FONT_BODY_SUB, ThemeBuilder.COLOR_TEXT)
	col.add_child(value)
	_stat_value_labels[stat_key] = value


func _refresh_stats() -> void:
	if _stat_value_labels.is_empty():
		return
	_set_stat_value("actions",
		GameFormulas.format_num(float(GameState.stats.get("actions_completed", 0))))
	_set_stat_value("kills",
		GameFormulas.format_num(float(GameState.stats.get("kills", 0))))
	_set_stat_value("tribulation", str(int(GameState.stats.get("tribulation_attempts", 0))))
	_set_stat_value("playtime",
		GameFormulas.format_duration(float(GameState.stats.get("play_seconds", 0.0))))


func _set_stat_value(stat_key: String, text_value: String) -> void:
	var value_label: Label = _stat_value_labels.get(stat_key, null)
	if value_label != null and value_label.text != text_value:
		value_label.text = text_value


## stats_changed 在挂机时很频繁：仅在设置页可见时刷新，避免不可见面板反复文本重排
func _on_stats_changed() -> void:
	if is_visible_in_tree():
		_refresh_stats()


func _make_toggle(text_value: String, flag_key: String, default_value: bool) -> Button:
	var button := ThemeBuilder.small_button(text_value)
	button.toggle_mode = true
	button.button_pressed = GameState.is_flag(flag_key, default_value)
	ThemeBuilder.apply_toggle_button(button, button.button_pressed)
	button.toggled.connect(func(pressed: bool) -> void:
		GameState.set_flag(flag_key, pressed)
		ThemeBuilder.apply_toggle_button(button, pressed)
		if flag_key == "audio" or flag_key == "background_mute":
			if AudioManager != null:
				AudioManager.sync_bus_mute()
		elif flag_key == "bgm_enabled":
			if AudioManager != null:
				AudioManager.apply_bgm_state()
	)
	return button


# ---------------------------------------------------------------- 震动强度四档

func _current_vibration_level() -> int:
	return clampi(int(GameState.flags.get("vibration_level", 2)), 0, 3)


func _on_vibration_level_pressed(level: int) -> void:
	if level == _current_vibration_level():
		_refresh_vibration_buttons()
		return
	GameState.flags["vibration_level"] = level
	EventBus.stats_changed.emit()
	SaveManager.save_game(false)
	_refresh_vibration_buttons()
	# 立即试震：轻柔/适中/强劲的振幅与时长阶梯不同，方便当场盲调
	if level > 0 and AudioManager != null:
		AudioManager.play_vibrate_medium()


func _refresh_vibration_buttons() -> void:
	var current := _current_vibration_level()
	for level_value in _vibration_buttons.keys():
		var button: Button = _vibration_buttons[level_value]
		var selected := int(level_value) == current
		button.button_pressed = selected
		_style_segment_button(button, selected)


# ---------------------------------------------------------------- 关于 / 检查更新

## 关于卡片仅承载玩家向信息与更新入口，不绑定任何隐藏手势。
func _build_about_card(parent: VBoxContainer) -> void:
	_about_card = ThemeBuilder.card_panel(ThemeBuilder.COLOR_CARD, ThemeBuilder.COLOR_BORDER, 12, 12)
	parent.add_child(_about_card)
	var box := ThemeBuilder.vbox(8)
	_about_card.add_child(box)
	var head := ThemeBuilder.hbox(8)
	box.add_child(head)
	head.add_child(ThemeBuilder.card_title_label("关于",
		ThemeBuilder.FONT_CARD_TITLE, ThemeBuilder.COLOR_AMBER))
	head.add_child(ThemeBuilder.expander())
	box.add_child(ThemeBuilder.wrap_label("玉简问道 · PathOfJade",
		ThemeBuilder.FONT_BODY_SUB, ThemeBuilder.COLOR_TEXT))
	_version_label = ThemeBuilder.label("版本 v%s" % get_app_version(),
		ThemeBuilder.FONT_CAPTION, ThemeBuilder.COLOR_TEXT_DIM)
	box.add_child(_version_label)
	# 版次行 + 双操作行：检查更新 / 更新日志均为 44px 热区
	var patch_row := ThemeBuilder.hbox(8)
	box.add_child(patch_row)
	_patch_version_label = ThemeBuilder.label(_patch_version_text(),
		ThemeBuilder.FONT_CAPTION, ThemeBuilder.COLOR_TEXT_SECONDARY)
	_patch_version_label.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	patch_row.add_child(_patch_version_label)

	var action_row := ThemeBuilder.hbox(8)
	box.add_child(action_row)
	_check_update_button = ThemeBuilder.small_button("检查更新")
	_check_update_button.custom_minimum_size = Vector2(104, ThemeBuilder.TOUCH_MIN)
	_check_update_button.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	ThemeBuilder.apply_font_size(_check_update_button, ThemeBuilder.FONT_BODY)
	_check_update_button.pressed.connect(_on_check_update_pressed)
	action_row.add_child(_check_update_button)
	_update_badge = ThemeBuilder.label("有新版", ThemeBuilder.FONT_CAPTION,
		ThemeBuilder.COLOR_TEXT_DANGER)
	ThemeBuilder.apply_font_size(_update_badge, ThemeBuilder.FONT_CAPTION)
	_update_badge.custom_minimum_size = Vector2(0, ThemeBuilder.TOUCH_MIN)
	_update_badge.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_update_badge.visible = false
	action_row.add_child(_update_badge)
	_feedback_button = ThemeBuilder.small_button("问题反馈")
	_feedback_button.custom_minimum_size = Vector2(96, ThemeBuilder.TOUCH_MIN)
	_feedback_button.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	ThemeBuilder.apply_font_size(_feedback_button, ThemeBuilder.FONT_BODY)
	_feedback_button.pressed.connect(_show_feedback_sheet)
	action_row.add_child(_feedback_button)
	action_row.add_child(ThemeBuilder.expander())
	_update_log_button = ThemeBuilder.small_button("更新日志")
	_update_log_button.custom_minimum_size = Vector2(96, ThemeBuilder.TOUCH_MIN)
	_update_log_button.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	ThemeBuilder.apply_font_size(_update_log_button, ThemeBuilder.FONT_BODY)
	_update_log_button.pressed.connect(_show_update_log)
	action_row.add_child(_update_log_button)


## 更新日志：底包版本 + 当前热更卷 + 本地保存的近几卷说明（倒序）
func _show_update_log() -> void:
	if AudioManager != null:
		AudioManager.play_tap()
	var current_rev: int = BootSceneScript.local_installed_rev()
	if PatchNotesBridgeScript.need_refresh(current_rev):
		await PatchNotesBridgeScript.refresh_from_server()
	var notes: Array = PatchNotesBridgeScript.read_notes()
	var rows: Array = []
	var head := ThemeBuilder.vbox(4)
	var head_text := ThemeBuilder.wrap_label(
		"当前版本 v%s · 当前热更：%s" % [get_app_version(),
			BootSceneScript.patch_rev_label(current_rev)],
		ThemeBuilder.FONT_CAPTION, ThemeBuilder.COLOR_TEXT_SECONDARY)
	ThemeBuilder.apply_font_size(head_text, ThemeBuilder.FONT_CAPTION)
	head.add_child(head_text)
	rows.append({"custom": head})
	if notes.is_empty():
		var empty := ThemeBuilder.wrap_label("尚无更新说明，待下一卷天道演化。",
			ThemeBuilder.FONT_CAPTION, ThemeBuilder.COLOR_TEXT_DIM)
		ThemeBuilder.apply_font_size(empty, ThemeBuilder.FONT_CAPTION)
		rows.append({"custom": empty})
	else:
		for note_value in notes:
			var note: Dictionary = note_value
			var card := ThemeBuilder.card_panel(ThemeBuilder.COLOR_CARD_DEEP,
				ThemeBuilder.COLOR_BORDER, 8, 10)
			card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			var col := ThemeBuilder.vbox(4)
			card.add_child(col)
			var stamp_text: String = PatchNotesBridgeScript.format_local_server_time(
				str(note.get("created_at", "")), true)
			if stamp_text == "":
				stamp_text = "未记时辰"
			var title := ThemeBuilder.label(
				"天道第 %d 卷 · %s" % [int(note.get("rev", 0)), stamp_text],
				ThemeBuilder.FONT_BODY_SUB, ThemeBuilder.COLOR_TEXT_TITLE_GOLD)
			ThemeBuilder.apply_font_size(title, ThemeBuilder.FONT_BODY_SUB)
			col.add_child(title)
			var note_text: String = PatchNotesBridgeScript.note_text(note)
			var body := ThemeBuilder.wrap_label(note_text,
				ThemeBuilder.FONT_CAPTION, ThemeBuilder.COLOR_TEXT)
			ThemeBuilder.apply_font_size(body, ThemeBuilder.FONT_CAPTION)
			col.add_child(body)
			rows.append({"custom": card})
	rows.append({"text": "已知晓", "color": ThemeBuilder.COLOR_TEXT_JADE,
		"callback": func() -> void: pass})
	BottomSheet.show_text("更新日志", rows, ThemeBuilder.COLOR_TEXT_TITLE_GOLD)


## 打开设置页时重读一次：版本号来自 .pck 内 ThemeBuilder，热更后立即生效。
func _refresh_version() -> void:
	if _version_label == null:
		return
	var text_value := "版本 v%s" % get_app_version()
	if _version_label.text != text_value:
		_version_label.text = text_value


## 客户端展示版本出口：热更常量与真实底包取语义化较高者。
func get_app_version() -> String:
	return ThemeBuilder.get_display_version()


# ---------------------------------------------------------------- 检查更新

func _is_editor_debug() -> bool:
	# _force_update_check 仅供 headless 探针绕开编辑器特性字，正式 UI 无任何入口
	return not _force_update_check and OS.has_feature("editor")


func _on_check_update_pressed() -> void:
	await check_for_update(true)


func _silent_save_for_apk() -> void:
	if CloudSaveManager == null or not CloudSaveManager.has_token() \
			or CloudSaveManager.is_offline_mode:
		return
	CloudSaveManager.call("upload_save", false)


## 返回 status：editor / cooldown / busy / error / latest / update
func check_for_update(manual: bool) -> Dictionary:
	if _check_update_busy:
		return {"status": "busy"}
	var now := Time.get_ticks_msec()
	if manual and now - _last_update_check_ms < UPDATE_CHECK_COOLDOWN_MS:
		EventBus.toast.emit("天机尚在推演，稍后再试")
		return {"status": "cooldown"}
	if _is_editor_debug():
		if manual:
			EventBus.toast.emit("当前为本地调试模式")
		return {"status": "editor"}
	_last_update_check_ms = now
	_check_update_busy = true
	if _check_update_button != null:
		_check_update_button.disabled = true
	var current_rev: int = BootSceneScript.current_effective_rev()
	var result: Dictionary = await ApkUpdateBridgeScript.fetch_version_info(current_rev)
	_check_update_busy = false
	if _check_update_button != null:
		_check_update_button.disabled = false
	if not bool(result.get("ok", false)):
		if manual:
			EventBus.toast.emit("灵脉暂阻，稍后再问天道")
		return {"status": "error", "message": String(result.get("message", ""))}
	var data: Dictionary = result.get("data", {})
	# 整包优先：只要底包落后，就先点亮「有新版」并弹出整包引导，不进入热更分支。
	var apk: Dictionary = ApkUpdateBridgeScript.normalize_release(
		data.get("latest_apk", null))
	if ApkUpdateBridgeScript.is_newer(apk):
		if _update_badge != null:
			_update_badge.text = "有新版"
			_update_badge.visible = true
		EventBus.patch_update_available.emit(true)
		await ApkUpdateBridgeScript.prompt_when_clear(apk,
			Callable(self, "_silent_save_for_apk"), get_tree())
		return {"status": "apk_update", "apk": apk}
	var latest := int(data.get("latest_patch_rev", 0))
	if latest <= current_rev:
		set_pending_update({})
		EventBus.patch_update_available.emit(false)
		if manual:
			EventBus.toast.emit("玉简已是最新（%s）"
				% BootSceneScript.patch_rev_label(BootSceneScript.local_installed_rev()))
		return {"status": "latest", "rev": current_rev}
	var patch := _pick_newest_patch(data.get("patches", []), latest)
	set_pending_update(patch)
	EventBus.patch_update_available.emit(true)
	if manual:
		_show_update_sheet(patch)
	return {"status": "update", "rev": latest, "patch": patch}


func _pick_newest_patch(patches_value: Variant, latest: int) -> Dictionary:
	var patches: Array = patches_value if typeof(patches_value) == TYPE_ARRAY else []
	var best := Dictionary()
	var best_rev := 0
	for value in patches:
		if typeof(value) != TYPE_DICTIONARY:
			continue
		var patch: Dictionary = value
		var rev := int(patch.get("rev", 0))
		if rev > best_rev:
			best_rev = rev
			best = patch.duplicate(true)
	if best.is_empty() or best_rev != latest:
		best = {"rev": latest, "notes": "新卷已现，稍后即可摹录。", "size": 0}
	return best


func set_pending_update(patch: Dictionary) -> void:
	_pending_update_patch = patch.duplicate(true)
	if _update_badge != null:
		_update_badge.text = "有新卷"
		_update_badge.visible = not _pending_update_patch.is_empty()


func _on_patch_update_available(has_update: bool) -> void:
	if not has_update and _pending_update_patch.is_empty():
		if _update_badge != null:
			_update_badge.visible = false


func _show_update_sheet(patch: Dictionary) -> void:
	var rev := int(patch.get("rev", 0))
	var size_mb := float(patch.get("size", 0)) / 1048576.0
	var notes := String(patch.get("notes", ""))
	if notes == "":
		notes = "新卷已现，尚未附言。"
	BottomSheet.show_text("发现新卷 · 天道第 %d 卷" % rev, [
		{"text": "新卷", "desc": "天道第 %d 卷" % rev},
		{"text": "补丁大小", "desc": "%.2f MB" % size_mb},
		{"text": "更新说明", "desc": notes},
		{"text": "立即更新", "primary": true,
			"callback": Callable(self, "_apply_update_now")},
		{"text": "稍后再说", "callback": func() -> void: pass},
	], ThemeBuilder.COLOR_TEXT_TITLE_GOLD)


func _apply_update_now() -> void:
	if BottomSheet.instance != null and is_instance_valid(BottomSheet.instance):
		BottomSheet.instance.hide_sheet()
	SaveManager.save_game(false)
	if CloudSaveManager.has_token() and not CloudSaveManager.is_offline_mode:
		CloudSaveManager.upload_save(false)
	SceneTransition.transition_to_scene(BOOT_SCENE_PATH, "正在迎接天道新卷...")


# ---------------------------------------------------------------- 字号档位

func _current_font_scale() -> float:
	# 旧档 0.90/1.00/1.15 也会被归一到新三档，按钮高亮不会落空
	return ThemeBuilder.normalize_font_scale(
		float(GameState.flags.get("font_scale", ThemeBuilder.FONT_SCALE_STANDARD)))


func _on_font_scale_pressed(value: float) -> void:
	if is_equal_approx(_current_font_scale(), value):
		_refresh_font_scale_buttons()
		return
	GameState.flags["font_scale"] = value
	EventBus.font_scale_changed.emit(value)
	SaveManager.save_game(false)
	_refresh_font_scale_buttons()


func _refresh_font_scale_buttons() -> void:
	if _scale_buttons.is_empty():
		return
	var current := _current_font_scale()
	for entry in FONT_SCALE_OPTIONS:
		var option: Dictionary = entry
		var value := float(option["value"])
		var button: Button = _scale_buttons.get(value, null)
		if button == null:
			continue
		var selected := is_equal_approx(value, current)
		button.button_pressed = selected
		_style_segment_button(button, selected)


func _style_segment_button(button: Button, selected: bool) -> void:
	var bg := ThemeBuilder.COLOR_JADE_SOFT if selected else ThemeBuilder.COLOR_SUBTLE
	var border := ThemeBuilder.COLOR_JADE if selected else ThemeBuilder.COLOR_BORDER
	var fg := ThemeBuilder.COLOR_JADE if selected else ThemeBuilder.COLOR_TEXT_DIM
	button.add_theme_stylebox_override("normal", ThemeBuilder.panel_box(bg, border, 8, 1, 10))
	button.add_theme_stylebox_override("hover",
		ThemeBuilder.panel_box(bg.lightened(0.06), border, 8, 1, 10))
	button.add_theme_stylebox_override("pressed",
		ThemeBuilder.panel_box(bg.darkened(0.08), border, 8, 1, 10))
	button.add_theme_color_override("font_color", fg)
	button.add_theme_color_override("font_hover_color", fg)
	button.add_theme_color_override("font_pressed_color", fg)


# ---------------------------------------------------------------- 帧率档位

func _current_fps_mode() -> int:
	return clampi(int(GameState.flags.get("fps_mode", 0)), 0, 2)


func _on_fps_mode_pressed(mode: int) -> void:
	if mode == _current_fps_mode():
		_refresh_fps_buttons()
		return
	GameState.flags["fps_mode"] = mode
	_apply_fps_mode(mode)
	SaveManager.save_game(false)
	_refresh_fps_buttons()


func _refresh_fps_buttons() -> void:
	if _fps_buttons.is_empty():
		return
	var current := _current_fps_mode()
	for entry in FPS_MODES:
		var option: Dictionary = entry
		var mode := int(option["value"])
		var button: Button = _fps_buttons.get(mode, null)
		if button == null:
			continue
		var selected := mode == current
		button.button_pressed = selected
		_style_segment_button(button, selected)


func _apply_fps_mode(mode: int) -> void:
	# 与外壳启动共用同一入口：档位 2 取设备屏幕最高刷新率，不再是无限制（0）
	GameState.apply_fps_mode(mode)


# ---------------------------------------------------------------- 雅乐编排

func _current_bgm_mode() -> int:
	return clampi(int(GameState.flags.get("bgm_mode", 0)), 0, 1)


func _on_bgm_mode_pressed(mode: int) -> void:
	if mode == _current_bgm_mode():
		_refresh_bgm_mode_buttons()
		return
	GameState.flags["bgm_mode"] = mode
	# 立即按新编排换曲：随境而变按战斗状态归位，轮流雅奏从下一首起轮转
	if AudioManager != null:
		AudioManager.apply_bgm_state()
	SaveManager.save_game(false)
	_refresh_bgm_mode_buttons()


func _refresh_bgm_mode_buttons() -> void:
	if _bgm_mode_buttons.is_empty():
		return
	var current := _current_bgm_mode()
	for entry in BGM_MODE_OPTIONS:
		var option: Dictionary = entry
		var mode_value := int(option["value"])
		var button: Button = _bgm_mode_buttons.get(mode_value, null)
		if button == null:
			continue
		var selected := mode_value == current
		button.button_pressed = selected
		_style_segment_button(button, selected)


# ---------------------------------------------------------------- 竖屏锁 / 音量

func _on_lock_portrait_toggled(pressed: bool) -> void:
	GameState.lock_portrait = pressed
	SaveManager.save_game(false)
	if not (OS.has_feature("android") or OS.has_feature("ios")):
		EventBus.toast.emit("已记录设置（仅移动端生效）")
		return
	if pressed:
		DisplayServer.screen_set_orientation(DisplayServer.SCREEN_PORTRAIT)
	else:
		DisplayServer.screen_set_orientation(DisplayServer.SCREEN_SENSOR)


func _on_layout_changed(_mode: int, _vp_size: Vector2, workspace_width: float) -> void:
	_apply_width(workspace_width)


func _apply_width(workspace_width: float) -> void:
	if _width_margin == null:
		return
	var extra := int(round(maxf(0.0, (workspace_width - 760.0) * 0.5)))
	_width_margin.add_theme_constant_override("margin_left", extra)
	_width_margin.add_theme_constant_override("margin_right", extra)


func _on_audio_volume_changed(value: float) -> void:
	GameState.flags["audio_volume"] = clampf(value / 100.0, 0.0, 1.0)
	_refresh_audio_volume_label()
	EventBus.stats_changed.emit()


func _on_music_volume_changed(value: float) -> void:
	GameState.flags["bgm_volume"] = clampf(value / 100.0, 0.0, 1.0)
	_refresh_music_volume_label()
	if AudioManager != null:
		AudioManager.set_bgm_volume(float(GameState.flags["bgm_volume"]))
		AudioManager.apply_bgm_state()
	EventBus.stats_changed.emit()


func _refresh_audio_volume_label() -> void:
	if _audio_volume_label == null:
		return
	var volume := clampf(float(GameState.flags.get("audio_volume", 0.25)), 0.0, 1.0)
	_audio_volume_label.text = "音量 %d%%" % int(round(volume * 100.0))


func _refresh_music_volume_label() -> void:
	if _music_volume_label == null:
		return
	var volume := clampf(float(GameState.flags.get("bgm_volume", 0.10)), 0.0, 1.0)
	_music_volume_label.text = "音量 %d%%" % int(round(volume * 100.0))


# ---------------------------------------------------------------- 问题反馈

func _on_feedback_pressed() -> void:
	_show_feedback_sheet()


func _ensure_feedback_input_visible(control: Control) -> void:
	await get_tree().process_frame
	if BottomSheet.instance != null and is_instance_valid(BottomSheet.instance):
		BottomSheet.instance.ensure_control_visible(control)


func _show_feedback_sheet() -> void:
	if not CloudSaveManager.has_token() or CloudSaveManager.is_offline_mode:
		EventBus.toast.emit("请先登录仙籍再提交反馈")
		return
	_feedback_category = "bug"
	var box := ThemeBuilder.vbox(10)
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL

	var type_row := ThemeBuilder.hbox(6)
	type_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var type_defs := [
		{"key": "bug", "text": "异常反馈"},
		{"key": "suggestion", "text": "玩法建议"},
		{"key": "other", "text": "其他"},
	]
	var type_buttons: Dictionary = {}
	for def_value in type_defs:
		var def: Dictionary = def_value
		var key := String(def["key"])
		var button := ThemeBuilder.small_button(String(def["text"]))
		button.custom_minimum_size = Vector2(0, ThemeBuilder.TOUCH_MIN)
		button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		ThemeBuilder.apply_font_size(button, ThemeBuilder.FONT_BODY)
		button.pressed.connect(func() -> void: _select_feedback_category(key, type_buttons))
		type_row.add_child(button)
		type_buttons[key] = button
	box.add_child(type_row)
	_apply_feedback_type_styles(type_buttons, _feedback_category)

	var edit := TextEdit.new()
	edit.placeholder_text = "请简述遇到的问题或建议（5 至 500 字）"
	edit.custom_minimum_size = Vector2(0, 120)
	edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	ThemeBuilder.apply_font_size(edit, ThemeBuilder.FONT_BODY_SUB)
	edit.focus_entered.connect(_ensure_feedback_input_visible.bind(edit))
	box.add_child(edit)

	var count_label := ThemeBuilder.label("0 / 500 字", ThemeBuilder.FONT_CAPTION,
		ThemeBuilder.COLOR_TEXT_SECONDARY)
	ThemeBuilder.apply_font_size(count_label, ThemeBuilder.FONT_CAPTION)
	edit.text_changed.connect(func() -> void:
		count_label.text = "%d / 500 字" % edit.text.strip_edges().length())
	box.add_child(count_label)

	var hint := ThemeBuilder.wrap_label(
		"提交时将自动附带当前版本、卷数与设备类型，便于排查。",
		ThemeBuilder.FONT_CAPTION, ThemeBuilder.COLOR_TEXT_DIM)
	ThemeBuilder.apply_font_size(hint, ThemeBuilder.FONT_CAPTION)
	box.add_child(hint)

	var submit_button := ThemeBuilder.button("呈报仙盟", true)
	submit_button.custom_minimum_size = Vector2(0, ThemeBuilder.TOUCH_MIN)
	ThemeBuilder.apply_font_size(submit_button, ThemeBuilder.FONT_BODY)
	submit_button.pressed.connect(_submit_feedback.bind(edit, submit_button))
	box.add_child(submit_button)
	ThemeBuilder.prepare_touch(box)
	BottomSheet.show_text("玉简呈报 · 问题反馈", [{"custom": box}])


func _select_feedback_category(key: String, buttons: Dictionary) -> void:
	_feedback_category = key
	_apply_feedback_type_styles(buttons, key)


func _apply_feedback_type_styles(buttons: Dictionary, selected: String) -> void:
	for key in buttons.keys():
		var button: Button = buttons[key]
		ThemeBuilder.apply_toggle_button(button, String(key) == selected)


func _submit_feedback(edit: TextEdit, submit_button: Button) -> void:
	if _feedback_busy:
		return
	var content := edit.text.strip_edges()
	if content.length() < 5 or content.length() > 500:
		EventBus.toast.emit("呈报内容需为 5 至 500 字")
		return
	_feedback_busy = true
	submit_button.disabled = true
	if _feedback_button != null:
		_feedback_button.disabled = true
	var realm := GameState.get_realm()
	var meta := {
		"app_version": get_app_version(),
		"patch_rev": BootSceneScript.current_effective_rev(),
		"platform": OS.get_name(),
		"realm_name": realm.display_name if realm != null else "",
	}
	var result: Dictionary = await CloudSaveManager.submit_feedback(
		_feedback_category, content, meta)
	_feedback_busy = false
	submit_button.disabled = false
	if _feedback_button != null:
		_feedback_button.disabled = false
	if not bool(result.get("ok", false)):
		var message := String(result.get("message", ""))
		EventBus.toast.emit(message if message != "" else "呈报未能送达，请稍后再试")
		return
	if BottomSheet.instance != null and is_instance_valid(BottomSheet.instance):
		BottomSheet.instance.hide_sheet()
	EventBus.toast.emit("反馈已呈报仙盟，多谢道友指点")


# ---------------------------------------------------------------- 散功重修 / 退出仙籍

func _show_confirm_sheet(title_text: String, note_text: String,
		options: Array) -> void:
	var box := ThemeBuilder.vbox(8)
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var note_card := ThemeBuilder.card_panel(ThemeBuilder.COLOR_JADE_PAPER,
		ThemeBuilder.COLOR_JADE_SOFT, 8, 10)
	note_card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var note := ThemeBuilder.wrap_label(note_text, ThemeBuilder.FONT_BODY_SUB,
		ThemeBuilder.COLOR_TEXT_PRIMARY)
	ThemeBuilder.apply_font_size(note, ThemeBuilder.FONT_BODY_SUB)
	note_card.add_child(note)
	box.add_child(note_card)
	for value in options:
		var option: Dictionary = value
		var button := ThemeBuilder.small_button(String(option.get("text", "")),
			bool(option.get("primary", false)))
		button.custom_minimum_size = Vector2(0, ThemeBuilder.TOUCH_MIN)
		button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		ThemeBuilder.apply_font_size(button, ThemeBuilder.FONT_CAPTION)
		ThemeBuilder.clip_button_text(button, String(option.get("text", "")))
		var callback_value: Variant = option.get("callback", null)
		var callback: Callable = callback_value if callback_value is Callable else Callable()
		button.pressed.connect(func() -> void:
			if BottomSheet.instance != null and is_instance_valid(BottomSheet.instance):
				BottomSheet.instance.hide_sheet()
			if callback.is_valid():
				callback.call())
		box.add_child(button)
	ThemeBuilder.prepare_touch(box)
	BottomSheet.show_text(title_text, [{"custom": box}])


func _on_reset_pressed() -> void:
	if CloudSaveManager.has_token() and not CloudSaveManager.is_offline_mode:
		var username := String(CloudSaveManager.auth.get("username", "无名"))
		_show_confirm_sheet("散功重修",
			"当前已登录仙籍（道号：%s），散功重修将同时清空本地与云端玉简进度，一切从头再来，是否确认？" % username,
			[
				{"text": "确认散功重修", "primary": true, "callback": _perform_reset_online},
				{"text": "暂不散功", "callback": _cancel_reset},
			])
		return
	_show_confirm_sheet("散功重修",
		"确定要散功重修吗？当前本地修行进度将全部清零。",
		[
			{"text": "确认散功重修", "primary": true, "callback": _perform_reset_local},
			{"text": "暂不散功", "callback": _cancel_reset},
		])


func _cancel_reset() -> void:
	pass


func _perform_reset_local() -> void:
	SaveManager.reset_save()
	_refresh_stats()
	_refresh_cloud_status()


## 在线散功重修：先归零本地，再立即强制覆写云端，避免旧云档残留或后续冲突
func _perform_reset_online() -> void:
	SaveManager.reset_save()
	var result := await CloudSaveManager.upload_save(true)
	if not is_inside_tree():
		return
	if bool(result.get("ok", false)):
		EventBus.toast.emit("已散功重修，本地与云端玉简皆归零")
	else:
		EventBus.toast.emit("本地已归零，云端覆写失败：" + String(result.get("message", "")))
	_refresh_stats()
	_refresh_cloud_status()


func _on_logout_pressed() -> void:
	_show_confirm_sheet("退出仙籍",
		"退出仙籍后云端玉简仍会妥善保留。是否同时清空本机残留进度？",
		[
			{"text": "退出并清本机", "primary": true, "callback": _confirm_logout_clear_local},
			{"text": "仅退出登录", "callback": _confirm_logout_keep_local},
		])


func _confirm_logout_clear_local() -> void:
	CloudSaveManager.logout_and_clear_local(true)


func _confirm_logout_keep_local() -> void:
	CloudSaveManager.logout_and_clear_local(false)


func _apply_reset_idle_style() -> void:
	if _reset_button == null:
		return
	ThemeBuilder.apply_secondary_button(_reset_button, true)
	# 文字统一朱砂红，与常规按钮明确区分
	_reset_button.add_theme_color_override("font_color", ThemeBuilder.COLOR_TEXT_DANGER)
	_reset_button.add_theme_color_override("font_hover_color",
		ThemeBuilder.COLOR_TEXT_DANGER.lightened(0.18))
	_reset_button.add_theme_color_override("font_pressed_color",
		ThemeBuilder.COLOR_TEXT_DANGER.darkened(0.12))


func _on_visibility_changed() -> void:
	if not visible:
		return
	# 每次切入设置页实时刷新道途统计、云篆状态与版本号（热更后立即生效）
	_refresh_stats()
	_refresh_cloud_status()
	if _patch_version_label != null:
		_patch_version_label.text = _patch_version_text()
	_refresh_version()


func _on_game_loaded() -> void:
	_refresh_font_scale_buttons()
	_apply_fps_mode(_current_fps_mode())
	_refresh_fps_buttons()
	_refresh_vibration_buttons()
	_refresh_bgm_mode_buttons()
	_refresh_audio_volume_label()
	_refresh_music_volume_label()
	_refresh_stats()
	if _audio_slider != null:
		var volume := clampf(float(GameState.flags.get("audio_volume", 0.25)), 0.0, 1.0)
		_audio_slider.set_value_no_signal(volume * 100.0)
	if _music_slider != null:
		var music_volume := clampf(float(GameState.flags.get("bgm_volume", 0.10)), 0.0, 1.0)
		_music_slider.set_value_no_signal(music_volume * 100.0)









