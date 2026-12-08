class_name MailPanel
extends Control
## 仙盟传书：服务端下发灵石/物资的列表与领取；未登录时只显示宣纸提示卡。

const PatchNotesBridgeScript: Script = preload("res://ui/components/PatchNotesBridge.gd")
const OFFLINE_TITLE: String = "闭关独修中 · 暂未收取传书"
const EMPTY_TITLE: String = "暂无新的仙盟传书"
const LOADING_TEXT: String = "正在感应仙盟传书……"
const HELP_TEXT: String = "可在此收取掌教与仙盟下发的灵石及物资传书。领取后物资即刻入囊，并将刻入本地玉简。"

var _header: PanelContainer
var _refresh_button: Button
var _notice_box: PanelContainer
var _notice_title: Label
var _notice_body: Label
var _scroll: ScrollContainer
var _list_box: VBoxContainer
var _mails: Array = []
var _loading: bool = false
var _claim_busy_id: int = -1
var _claim_buttons: Dictionary = {}
var _delete_buttons: Dictionary = {}
var _clear_claimed_button: Button
var _delete_busy: bool = false
var _skip_delete_confirm: bool = false
var _detail_mail_id: int = -1


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_PASS
	_build_ui()
	ThemeBuilder.prepare_touch(self)
	if not CloudSaveManager.mail_list_loaded.is_connected(_on_mail_list_loaded):
		CloudSaveManager.mail_list_loaded.connect(_on_mail_list_loaded)
	if not CloudSaveManager.mail_claimed.is_connected(_on_mail_claimed):
		CloudSaveManager.mail_claimed.connect(_on_mail_claimed)
	if not CloudSaveManager.auth_changed.is_connected(_apply_session_view):
		CloudSaveManager.auth_changed.connect(_apply_session_view)
	_apply_session_view()


func _exit_tree() -> void:
	if CloudSaveManager.mail_list_loaded.is_connected(_on_mail_list_loaded):
		CloudSaveManager.mail_list_loaded.disconnect(_on_mail_list_loaded)
	if CloudSaveManager.mail_claimed.is_connected(_on_mail_claimed):
		CloudSaveManager.mail_claimed.disconnect(_on_mail_claimed)
	if CloudSaveManager.auth_changed.is_connected(_apply_session_view):
		CloudSaveManager.auth_changed.disconnect(_apply_session_view)


func _is_logged_in() -> bool:
	return CloudSaveManager.has_token() and not CloudSaveManager.is_offline_mode


## MainShell 打开本页时调用：仅此处与手动刷新触发网络请求。
func on_panel_opened() -> void:
	_apply_session_view()
	if _is_logged_in():
		fetch_mail_list()


func _build_ui() -> void:
	var root := ThemeBuilder.vbox(10)
	root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	root.offset_left = 10.0
	root.offset_right = -10.0
	root.offset_top = 10.0
	root.offset_bottom = -10.0
	root.mouse_filter = Control.MOUSE_FILTER_PASS
	add_child(root)
	_header = _build_header()
	root.add_child(_header)
	_scroll = ThemeBuilder.scroll_container()
	_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	root.add_child(_scroll)
	_list_box = ThemeBuilder.vbox(8)
	_list_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_list_box.mouse_filter = Control.MOUSE_FILTER_PASS
	_scroll.add_child(_list_box)
	_notice_box = _build_notice_card()
	root.add_child(_notice_box)
	_scroll.visible = false


func _build_header() -> PanelContainer:
	var card := ThemeBuilder.card_panel(ThemeBuilder.COLOR_CARD, ThemeBuilder.COLOR_BORDER, 10, 10)
	var row := ThemeBuilder.hbox(8)
	row.alignment = BoxContainer.ALIGNMENT_CENTER
	card.add_child(row)
	var title := ThemeBuilder.card_title_label("仙盟传书", ThemeBuilder.FONT_CARD_TITLE,
		ThemeBuilder.COLOR_TEXT_TITLE_GOLD)
	ThemeBuilder.apply_brush_kai(title)
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title.custom_minimum_size.x = 0.0
	title.autowrap_mode = TextServer.AUTOWRAP_OFF
	title.clip_text = true
	ThemeBuilder.apply_font_size(title, ThemeBuilder.FONT_CARD_TITLE)
	row.add_child(title)
	_refresh_button = ThemeBuilder.small_button("刷新")
	_refresh_button.custom_minimum_size = Vector2(48, ThemeBuilder.TOUCH_MIN)
	_refresh_button.size_flags_horizontal = Control.SIZE_SHRINK_END
	ThemeBuilder.apply_font_size(_refresh_button, ThemeBuilder.FONT_CAPTION)
	_refresh_button.pressed.connect(_on_refresh_pressed)
	row.add_child(_refresh_button)
	_clear_claimed_button = ThemeBuilder.small_button("清已领")
	_clear_claimed_button.custom_minimum_size = Vector2(56, ThemeBuilder.TOUCH_MIN)
	ThemeBuilder.apply_font_size(_clear_claimed_button, ThemeBuilder.FONT_CAPTION)
	_clear_claimed_button.disabled = true
	_clear_claimed_button.pressed.connect(_on_clear_claimed_pressed)
	row.add_child(_clear_claimed_button)
	var help := ThemeBuilder.create_help_button(_show_help)
	help.custom_minimum_size = Vector2(40, 40)
	ThemeBuilder.apply_font_size(help, ThemeBuilder.FONT_CAPTION)
	row.add_child(help)
	return card


func _build_notice_card() -> PanelContainer:
	var card := ThemeBuilder.card_panel(ThemeBuilder.COLOR_CARD_DEEP,
		ThemeBuilder.COLOR_BORDER, 10, 16)
	card.size_flags_vertical = Control.SIZE_EXPAND_FILL
	var box := ThemeBuilder.vbox(10)
	box.alignment = BoxContainer.ALIGNMENT_CENTER
	box.custom_minimum_size = Vector2(0, 180)
	card.add_child(box)
	_notice_title = ThemeBuilder.label(OFFLINE_TITLE, ThemeBuilder.FONT_CARD_TITLE,
		ThemeBuilder.COLOR_TEXT_TITLE_GOLD)
	ThemeBuilder.apply_font_size(_notice_title, ThemeBuilder.FONT_CARD_TITLE)
	_notice_title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_notice_title.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_notice_title.clip_text = true
	box.add_child(_notice_title)
	_notice_body = ThemeBuilder.wrap_label(CloudSaveManager.MAIL_OFFLINE_TEXT,
		ThemeBuilder.FONT_BODY_SUB, ThemeBuilder.COLOR_TEXT_SECONDARY)
	ThemeBuilder.apply_font_size(_notice_body, ThemeBuilder.FONT_BODY_SUB)
	_notice_body.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_notice_body.custom_minimum_size = Vector2(0, 60)
	box.add_child(_notice_body)
	return card


func _show_notice(title_text: String, body_text: String) -> void:
	_notice_box.visible = true
	_scroll.visible = false
	_notice_title.text = title_text
	_notice_body.text = body_text


func _show_list() -> void:
	_notice_box.visible = false
	_scroll.visible = true
	_refresh_clear_claimed_button()


func _apply_session_view() -> void:
	_claim_buttons.clear()
	_delete_buttons.clear()
	_claim_busy_id = -1
	_delete_busy = false
	_detail_mail_id = -1
	_mails.clear()
	_clear_list()
	if not _is_logged_in():
		_refresh_button.disabled = false
		if _clear_claimed_button != null:
			_clear_claimed_button.visible = false
		_show_notice(OFFLINE_TITLE, CloudSaveManager.MAIL_OFFLINE_TEXT)
		return
	_refresh_button.disabled = false
	if _clear_claimed_button != null:
		_clear_claimed_button.visible = true
	_show_notice(EMPTY_TITLE, "轻触右上「刷新」收取掌教与仙盟下发的物资传书。")


func fetch_mail_list() -> void:
	if not _is_logged_in():
		_show_notice(OFFLINE_TITLE, CloudSaveManager.MAIL_OFFLINE_TEXT)
		return
	if _loading:
		return
	_loading = true
	_refresh_button.disabled = true
	_show_notice("收取中", LOADING_TEXT)
	CloudSaveManager.fetch_mail_list()


func _on_refresh_pressed() -> void:
	if AudioManager != null:
		AudioManager.play_tap()
	fetch_mail_list()


func _show_help() -> void:
	BottomSheet.show_help("仙盟传书 · 说明", [
		{"text": "收取传书", "desc": HELP_TEXT},
	])


func _on_mail_list_loaded(ok: bool, mails: Array, message: String) -> void:
	_loading = false
	_refresh_button.disabled = false
	if not ok:
		_show_notice("传书暂不可读", message if message != "" else "请稍后再试。")
		return
	_mails = mails.duplicate(true)
	_claim_buttons.clear()
	_delete_buttons.clear()
	_claim_busy_id = -1
	_delete_busy = false
	_detail_mail_id = -1
	_clear_list()
	if _mails.is_empty():
		_show_notice(EMPTY_TITLE, "待掌教或仙盟下发传书后，此处会列出可领取的物资。")
		return
	_show_list()
	_refresh_clear_claimed_button()
	for value in _mails:
		if typeof(value) == TYPE_DICTIONARY:
			_list_box.add_child(_build_mail_card(value as Dictionary))


func _apply_font_to_tree(node: Node, size: int) -> void:
	if node is Label:
		ThemeBuilder.apply_font_size(node as Label, size)
	for child in node.get_children():
		_apply_font_to_tree(child, size)


func _clear_list() -> void:
	for child in _list_box.get_children():
		_list_box.remove_child(child)
		child.queue_free()


func _build_mail_card(mail: Dictionary) -> PanelContainer:
	var card := ThemeBuilder.card_panel(ThemeBuilder.COLOR_CARD, ThemeBuilder.COLOR_BORDER, 10, 10)
	card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	ThemeBuilder.make_card_tappable(card, Callable(self, "_show_mail_detail").bind(mail))
	var box := ThemeBuilder.vbox(7)
	box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	card.add_child(box)
	box.add_child(_build_head_row(mail))

	var body := ThemeBuilder.wrap_label(String(mail.get("body", "")),
		ThemeBuilder.FONT_CAPTION, ThemeBuilder.COLOR_TEXT_PRIMARY)
	ThemeBuilder.apply_font_size(body, ThemeBuilder.FONT_CAPTION)
	body.mouse_filter = Control.MOUSE_FILTER_IGNORE
	box.add_child(body)

	box.add_child(_build_card_reward_summary(mail))

	var action_row := ThemeBuilder.hbox(6)
	var view_button := ThemeBuilder.small_button("查看")
	view_button.custom_minimum_size = Vector2(72, ThemeBuilder.TOUCH_MIN)
	ThemeBuilder.apply_font_size(view_button, ThemeBuilder.FONT_CAPTION)
	view_button.pressed.connect(_show_mail_detail.bind(mail))
	action_row.add_child(view_button)
	action_row.add_child(ThemeBuilder.expander())
	var mail_id := int(mail.get("id", 0))
	var claimed := bool(mail.get("claimed", false))
	if not claimed:
		var button: Button = ThemeBuilder.button("领取物资", true)
		button.custom_minimum_size = Vector2(112, ThemeBuilder.TOUCH_MIN)
		button.size_flags_horizontal = Control.SIZE_SHRINK_END
		ThemeBuilder.apply_font_size(button, ThemeBuilder.FONT_BODY_SUB)
		button.pressed.connect(_on_claim_pressed.bind(mail_id))
		_claim_buttons[mail_id] = button
		action_row.add_child(button)
	if _can_delete_mail(mail):
		var delete_button := ThemeBuilder.small_button("删除")
		delete_button.custom_minimum_size = Vector2(72, ThemeBuilder.TOUCH_MIN)
		delete_button.size_flags_horizontal = Control.SIZE_SHRINK_END
		ThemeBuilder.apply_secondary_button(delete_button, true)
		ThemeBuilder.apply_font_size(delete_button, ThemeBuilder.FONT_BODY)
		delete_button.add_theme_color_override("font_color", ThemeBuilder.COLOR_TEXT_DANGER)
		delete_button.pressed.connect(_on_delete_pressed.bind(mail, delete_button))
		_delete_buttons[mail_id] = delete_button
		action_row.add_child(delete_button)
	box.add_child(action_row)
	return card


func _build_head_row(mail: Dictionary) -> Control:
	var box := ThemeBuilder.vbox(4)
	box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var title_row := ThemeBuilder.hbox(6)
	title_row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var title := ThemeBuilder.label(String(mail.get("title", "仙盟传书")),
		ThemeBuilder.FONT_CARD_TITLE, ThemeBuilder.COLOR_TEXT_PRIMARY)
	ThemeBuilder.apply_font_size(title, ThemeBuilder.FONT_CARD_TITLE)
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title.custom_minimum_size.x = 0.0
	title.clip_text = false
	title.text_overrun_behavior = TextServer.OVERRUN_NO_TRIMMING
	title.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	title.tooltip_text = title.text
	title_row.add_child(title)
	var status := ThemeBuilder.create_seal_badge(
		"已领取" if bool(mail.get("claimed", false)) else "待领取",
		"jade" if bool(mail.get("claimed", false)) else "cinnabar")
	_apply_font_to_tree(status, ThemeBuilder.FONT_CAPTION)
	status.size_flags_horizontal = Control.SIZE_SHRINK_END
	title_row.add_child(status)
	box.add_child(title_row)

	var meta_row := ThemeBuilder.hbox(6)
	meta_row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var is_global := int(mail.get("target_uid", 0)) == 0
	var tag := ThemeBuilder.create_seal_badge(
		"全服传书" if is_global else "专属传书", "jade" if is_global else "gold")
	_apply_font_to_tree(tag, ThemeBuilder.FONT_CAPTION)
	meta_row.add_child(tag)
	var time_label := ThemeBuilder.wrap_label(
		"发出 %s · 到期 %s" % [_format_time(int(mail.get("created_at", 0))),
			_format_time(int(mail.get("expires_at", 0)))],
		ThemeBuilder.FONT_CAPTION, ThemeBuilder.COLOR_TEXT_DIM)
	ThemeBuilder.apply_font_size(time_label, ThemeBuilder.FONT_CAPTION)
	time_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	meta_row.add_child(time_label)
	box.add_child(meta_row)
	return box


## 传书卡片摘要：仙盟贡献单独配令牌图标 + 鎏金数字，其余灵石 / 物品跟随。
func _build_card_reward_summary(mail: Dictionary) -> Control:
	var row := ThemeBuilder.hbox(6)
	row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var points := maxi(0, int(mail.get("alliance_points", 0)))
	if points > 0:
		var icon := TextureRect.new()
		icon.texture = IconLibrary.get_ui_icon("bounty")
		icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		icon.custom_minimum_size = Vector2(20, 20)
		icon.mouse_filter = Control.MOUSE_FILTER_IGNORE
		row.add_child(icon)
		var points_label := ThemeBuilder.label("仙盟贡献 ×%d" % points,
			ThemeBuilder.FONT_CAPTION, ThemeBuilder.COLOR_TEXT_GOLD)
		ThemeBuilder.apply_font_size(points_label, ThemeBuilder.FONT_CAPTION)
		points_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
		row.add_child(points_label)
	var parts := _attachment_parts(mail)
	if not parts.is_empty():
		var summary := ThemeBuilder.wrap_label("附赠：" + " · ".join(parts),
			ThemeBuilder.FONT_CAPTION, ThemeBuilder.COLOR_TEXT_SECONDARY)
		ThemeBuilder.apply_font_size(summary, ThemeBuilder.FONT_CAPTION)
		summary.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		summary.mouse_filter = Control.MOUSE_FILTER_IGNORE
		row.add_child(summary)
	elif points <= 0:
		var empty := ThemeBuilder.label("附赠：无", ThemeBuilder.FONT_CAPTION,
			ThemeBuilder.COLOR_TEXT_DIM)
		ThemeBuilder.apply_font_size(empty, ThemeBuilder.FONT_CAPTION)
		empty.mouse_filter = Control.MOUSE_FILTER_IGNORE
		row.add_child(empty)
	return row


func _attachment_parts(mail: Dictionary) -> Array[String]:
	var parts: Array[String] = []
	var stones := maxi(0, int(mail.get("spirit_stones", 0)))
	if stones > 0:
		parts.append("灵石 ×%d" % stones)
	for item in _mail_items(mail):
		var entry: Dictionary = item
		var item_id := String(entry.get("id", ""))
		var count := maxi(0, int(entry.get("count", 0)))
		if item_id == "" or count <= 0:
			continue
		parts.append("%s ×%d" % [DataRegistry.get_item_name(item_id), count])
	return parts


func _attachment_summary(mail: Dictionary) -> String:
	var parts := _attachment_parts(mail)
	var points := maxi(0, int(mail.get("alliance_points", 0)))
	if points > 0:
		parts.insert(0, "仙盟贡献 ×%d" % points)
	return " · ".join(parts) if not parts.is_empty() else "无"


func _mail_items(mail: Dictionary) -> Array:
	var result: Array = []
	var items: Variant = mail.get("items", [])
	if typeof(items) == TYPE_ARRAY:
		for value in items:
			if typeof(value) == TYPE_DICTIONARY:
				result.append(value)
	if result.is_empty():
		var raw := String(mail.get("items_json", "")).strip_edges()
		if raw != "":
			var parsed: Variant = JSON.parse_string(raw)
			if typeof(parsed) == TYPE_ARRAY:
				for value in parsed:
					if typeof(value) == TYPE_DICTIONARY:
						result.append(value)
	return result


func _can_delete_mail(mail: Dictionary) -> bool:
	if bool(mail.get("claimed", false)):
		return true
	return not _has_attachment(mail)


func _has_attachment(mail: Dictionary) -> bool:
	if maxi(0, int(mail.get("spirit_stones", 0))) > 0:
		return true
	if maxi(0, int(mail.get("alliance_points", 0))) > 0:
		return true
	for value in _mail_items(mail):
		if typeof(value) == TYPE_DICTIONARY \
				and maxi(0, int((value as Dictionary).get("count", 0))) > 0:
			return true
	return false


func _refresh_clear_claimed_button() -> void:
	if _clear_claimed_button == null:
		return
	var has_claimed := false
	for value in _mails:
		if typeof(value) == TYPE_DICTIONARY and bool((value as Dictionary).get("claimed", false)):
			has_claimed = true
			break
	_clear_claimed_button.disabled = not has_claimed or _delete_busy


func _show_mail_detail(mail: Dictionary) -> void:
	if AudioManager != null:
		AudioManager.play_tap()
	var mail_id := int(mail.get("id", 0))
	_detail_mail_id = mail_id
	var claimed := bool(mail.get("claimed", false))
	var is_global := int(mail.get("target_uid", 0)) == 0
	var actions: Array = [{
		"text": "领取物资" if not claimed else "已领取",
		"primary": not claimed,
		"accent": not claimed,
		"full_width": true,
		"disabled": claimed,
		"callback": Callable(self, "_on_detail_claim_pressed").bind(mail_id),
	}]
	if _can_delete_mail(mail):
		actions.append({
			"text": "删除",
			"full_width": true,
			"callback": Callable(self, "_on_detail_delete_pressed").bind(mail),
		})
	var detail := {
		"title": String(mail.get("title", "仙盟传书")),
		"title_color": ThemeBuilder.COLOR_TEXT_TITLE_GOLD,
		"icon": IconLibrary.get_icon("ui_mail_seal", "#38312A", "#9A6822"),
		"icon_accent": ThemeBuilder.COLOR_CINNABAR,
		"tags": [
			{"text": "待领取" if not claimed else "已领取",
				"color": ThemeBuilder.COLOR_CINNABAR if not claimed else ThemeBuilder.COLOR_JADE},
			{"text": "全服同道" if is_global else "专属传书",
				"color": ThemeBuilder.COLOR_TEXT_SECONDARY},
		],
		"rows": [
			{"label": "发出", "value": _format_full_time(int(mail.get("created_at", 0)))},
			{"label": "到期", "value": _format_full_time(int(mail.get("expires_at", 0)))},
			{"custom": _build_detail_body_node(mail)},
			{"custom": _build_detail_rewards_node(mail)},
		],
		"actions": actions,
	}
	BottomSheet.show_detail(detail)


func _build_detail_body_node(mail: Dictionary) -> Control:
	var box := ThemeBuilder.vbox(6)
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.add_child(_detail_heading("传书正文"))
	var body := ThemeBuilder.wrap_label(String(mail.get("body", "")),
		ThemeBuilder.FONT_BODY_SUB, ThemeBuilder.COLOR_TEXT_PRIMARY)
	ThemeBuilder.apply_font_size(body, ThemeBuilder.FONT_BODY_SUB)
	body.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	body.clip_text = false
	body.text_overrun_behavior = TextServer.OVERRUN_NO_TRIMMING
	body.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.add_child(body)
	return box


func _build_detail_rewards_node(mail: Dictionary) -> Control:
	var box := ThemeBuilder.vbox(6)
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.add_child(_detail_heading("附赠物资"))
	var stones := maxi(0, int(mail.get("spirit_stones", 0)))
	if stones > 0:
		box.add_child(_build_reward_row(
			DataRegistry.SPIRIT_STONE, "灵石", "×%d" % stones,
			ThemeBuilder.COLOR_TEXT_GOLD))
	var points := maxi(0, int(mail.get("alliance_points", 0)))
	if points > 0:
		box.add_child(_build_contribution_row(points))
	for item_value in _mail_items(mail):
		var entry: Dictionary = item_value
		var item_id := String(entry.get("id", ""))
		var count := maxi(0, int(entry.get("count", 0)))
		if item_id == "" or count <= 0:
			continue
		var item := DataRegistry.get_item(item_id)
		var display := item.display_name if item != null else DataRegistry.get_item_name(item_id)
		box.add_child(_build_reward_row(item_id, display, "×%d" % count,
			_item_name_color(item)))
	if stones <= 0 and points <= 0 and _mail_items(mail).is_empty():
		var empty_label := ThemeBuilder.label("此函无附赠物资", ThemeBuilder.FONT_CAPTION,
			ThemeBuilder.COLOR_TEXT_DIM)
		ThemeBuilder.apply_font_size(empty_label, ThemeBuilder.FONT_CAPTION)
		box.add_child(empty_label)
	return box


func _detail_heading(text_value: String) -> Label:
	var label := ThemeBuilder.label(text_value, ThemeBuilder.FONT_BODY,
		ThemeBuilder.COLOR_TEXT_TITLE_GOLD)
	ThemeBuilder.apply_font_size(label, ThemeBuilder.FONT_BODY)
	return label


func _build_reward_row(item_id: String, display: String, count_text: String,
		color: Color) -> PanelContainer:
	var card := ThemeBuilder.card_panel(ThemeBuilder.COLOR_CARD_DEEP,
		ThemeBuilder.COLOR_BORDER, 8, 7)
	card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var row := ThemeBuilder.hbox(8)
	card.add_child(row)
	var icon := TextureRect.new()
	var source := IconLibrary.get_item_icon(item_id)
	var tex := IconLibrary.get_normalized_icon(item_id, source, 48, 4)
	icon.texture = tex if tex != null else source
	icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	icon.custom_minimum_size = Vector2(48, 48)
	icon.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.add_child(icon)
	var name_label := ThemeBuilder.label(display, ThemeBuilder.FONT_BODY_SUB, color)
	ThemeBuilder.apply_font_size(name_label, ThemeBuilder.FONT_BODY_SUB)
	name_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(name_label)
	var count_label := ThemeBuilder.label(count_text, ThemeBuilder.FONT_BODY_SUB,
		ThemeBuilder.COLOR_TEXT_JADE)
	ThemeBuilder.apply_font_size(count_label, ThemeBuilder.FONT_BODY_SUB)
	count_label.size_flags_horizontal = Control.SIZE_SHRINK_END
	row.add_child(count_label)
	return card


## 仙盟贡献行：令牌图标 + 鎏金「仙盟贡献 ×N」。
func _build_contribution_row(points: int) -> PanelContainer:
	var card := ThemeBuilder.card_panel(ThemeBuilder.COLOR_CARD_DEEP,
		ThemeBuilder.COLOR_BORDER, 8, 7)
	card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var row := ThemeBuilder.hbox(8)
	card.add_child(row)
	var icon := TextureRect.new()
	icon.texture = IconLibrary.get_ui_icon("bounty")
	icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	icon.custom_minimum_size = Vector2(48, 48)
	icon.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.add_child(icon)
	var name_label := ThemeBuilder.label("仙盟贡献", ThemeBuilder.FONT_BODY_SUB,
		ThemeBuilder.COLOR_TEXT_GOLD)
	ThemeBuilder.apply_font_size(name_label, ThemeBuilder.FONT_BODY_SUB)
	name_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(name_label)
	var count_label := ThemeBuilder.label("×%d" % points, ThemeBuilder.FONT_BODY_SUB,
		ThemeBuilder.COLOR_TEXT_GOLD)
	ThemeBuilder.apply_font_size(count_label, ThemeBuilder.FONT_BODY_SUB)
	count_label.size_flags_horizontal = Control.SIZE_SHRINK_END
	row.add_child(count_label)
	return card


func _item_name_color(item: ItemData) -> Color:
	if item == null:
		return ThemeBuilder.COLOR_TEXT_PRIMARY
	match item.category:
		ItemData.Category.EQUIPMENT:
			return ThemeBuilder.COLOR_TEXT_JADE
		ItemData.Category.CONSUMABLE:
			return ThemeBuilder.COLOR_TEXT_GOLD
		ItemData.Category.CURRENCY:
			return ThemeBuilder.COLOR_TEXT_GOLD
		_:
			return ThemeBuilder.COLOR_TEXT_PRIMARY


func _on_detail_claim_pressed(mail_id: int) -> void:
	_on_claim_pressed(mail_id)


func _noop() -> void:
	pass


func _on_delete_pressed(mail: Dictionary, button: Button) -> void:
	_request_delete_mails([int(mail.get("id", 0))], button, false)


func _on_detail_delete_pressed(mail: Dictionary) -> void:
	_request_delete_mails([int(mail.get("id", 0))], null, false)


func _on_clear_claimed_pressed() -> void:
	var ids: Array = []
	for value in _mails:
		if typeof(value) == TYPE_DICTIONARY and bool((value as Dictionary).get("claimed", false)):
			ids.append(int((value as Dictionary).get("id", 0)))
	if ids.is_empty():
		return
	_request_delete_mails(ids, null, true)


func _request_delete_mails(ids: Array, button: Button, batch: bool = false) -> void:
	if ids.is_empty() or _delete_busy:
		return
	if _skip_delete_confirm:
		_delete_mails(ids, button)
		return
	var box := ThemeBuilder.vbox(8)
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var note_text := "确认焚毁此封传书？焚毁后无法恢复。"
	if batch:
		note_text = "确认清空全部 %d 封已领取传书？清空后无法恢复。" % ids.size()
	box.add_child(ThemeBuilder.wrap_label(note_text,
		ThemeBuilder.FONT_BODY, ThemeBuilder.COLOR_TEXT_PRIMARY))
	var row := ThemeBuilder.hbox(8)
	var confirm_button := ThemeBuilder.button("确认焚毁")
	confirm_button.custom_minimum_size = Vector2(0, ThemeBuilder.TOUCH_MIN)
	confirm_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	ThemeBuilder.apply_secondary_button(confirm_button, true)
	ThemeBuilder.apply_font_size(confirm_button, ThemeBuilder.FONT_BODY)
	confirm_button.add_theme_color_override("font_color", ThemeBuilder.COLOR_TEXT_DANGER)
	confirm_button.add_theme_color_override("font_hover_color", ThemeBuilder.COLOR_TEXT_DANGER)
	confirm_button.add_theme_color_override("font_pressed_color", ThemeBuilder.COLOR_TEXT_DANGER)
	confirm_button.pressed.connect(func() -> void:
		if BottomSheet.instance != null:
			BottomSheet.instance.hide_sheet()
		_delete_mails(ids, button))
	row.add_child(confirm_button)
	var cancel_button := ThemeBuilder.button("暂不焚毁")
	cancel_button.custom_minimum_size = Vector2(0, ThemeBuilder.TOUCH_MIN)
	cancel_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	ThemeBuilder.apply_secondary_button(cancel_button, false)
	ThemeBuilder.apply_font_size(cancel_button, ThemeBuilder.FONT_BODY)
	cancel_button.pressed.connect(func() -> void:
		if BottomSheet.instance != null:
			BottomSheet.instance.hide_sheet())
	row.add_child(cancel_button)
	box.add_child(row)
	ThemeBuilder.prepare_touch(box)
	BottomSheet.show_text("焚毁传书", [{"custom": box}])


func _delete_mails(ids: Array, button: Button) -> void:
	if _delete_busy or ids.is_empty():
		return
	_delete_busy = true
	if button != null:
		button.disabled = true
	if _clear_claimed_button != null:
		_clear_claimed_button.disabled = true
	var removed: Array = []
	var failed_message := ""
	for value in ids:
		var mail_id := int(value)
		var result: Dictionary = await CloudSaveManager.delete_mail(mail_id)
		if bool(result.get("ok", false)):
			removed.append(mail_id)
		else:
			failed_message = String(result.get("message", ""))
			break
	if removed.is_empty():
		EventBus.toast.emit(failed_message if failed_message != "" else "焚毁失败，请稍后再试")
	else:
		var unread_drop := 0
		var kept: Array = []
		for value in _mails:
			if typeof(value) != TYPE_DICTIONARY:
				continue
			var mail: Dictionary = value
			var mail_id := int(mail.get("id", 0))
			if removed.has(mail_id):
				if not bool(mail.get("claimed", false)):
					unread_drop += 1
			else:
				kept.append(mail)
		_mails = kept
		if unread_drop > 0:
			CloudSaveManager.set_unread_mail_count(
				maxi(0, CloudSaveManager.unread_mail_count - unread_drop))
		if removed.has(_detail_mail_id) and BottomSheet.instance != null \
				and is_instance_valid(BottomSheet.instance):
			BottomSheet.instance.hide_sheet()
		_detail_mail_id = -1
		_clear_list()
		if _mails.is_empty():
			_show_notice(EMPTY_TITLE, "待掌教或仙盟下发传书后，此处会列出可领取的物资。")
		else:
			_show_list()
			for value in _mails:
				if typeof(value) == TYPE_DICTIONARY:
					_list_box.add_child(_build_mail_card(value as Dictionary))
		EventBus.toast.emit("传书已焚毁")
	_delete_busy = false
	_refresh_clear_claimed_button()


func _find_mail(mail_id: int) -> Dictionary:
	for value in _mails:
		if typeof(value) == TYPE_DICTIONARY and int((value as Dictionary).get("id", 0)) == mail_id:
			return value as Dictionary
	return {}


func _on_claim_pressed(mail_id: int) -> void:
	if _claim_busy_id >= 0:
		return
	_claim_busy_id = mail_id
	var button: Button = _claim_buttons.get(mail_id, null)
	if button != null:
		button.disabled = true
		button.text = "领取中"
	CloudSaveManager.claim_mail(mail_id)


func _on_mail_claimed(ok: bool, mail_id: int, reward: Dictionary, message: String) -> void:
	_claim_busy_id = -1
	if ok:
		# 旧 APK 的 CloudSaveManager 是 AutoLoad，PCK 无法替换其 claim 回包构造；
		# 从列表缓存的同一封传书补齐 alliance_points，保证纯 .pck 热更也能到账。
		var granted := reward.duplicate(true)
		var cached_mail := _find_mail(mail_id)
		if not cached_mail.is_empty():
			var cached_points := maxi(0, int(cached_mail.get("alliance_points", 0)))
			if cached_points > 0 and int(granted.get("alliance_points", 0)) <= 0:
				granted["alliance_points"] = cached_points
		_credit_reward(granted)
		_mark_claimed(mail_id)
		if _detail_mail_id == mail_id:
			var updated := _find_mail(mail_id)
			if not updated.is_empty():
				_show_mail_detail(updated)
		if CloudSaveManager.has_method("set_unread_mail_count"):
			var unread_value: Variant = CloudSaveManager.get("unread_mail_count")
			var unread_count := 0 if unread_value == null else int(unread_value)
			CloudSaveManager.set_unread_mail_count(maxi(0, unread_count - 1))
		EventBus.toast.emit("已收下仙盟传书：" + _reward_summary(granted))
		return
	# 服务端判定已领：本地卡片同步为已领取，避免重复点击
	if message.contains("已领取"):
		_mark_claimed(mail_id)
		EventBus.toast.emit("该传书物资已领取")
		return
	var button: Button = _claim_buttons.get(mail_id, null)
	if button != null:
		button.disabled = false
		button.text = "领取物资"
	EventBus.toast.emit(message if message != "" else "领取失败，请稍后再试")


func _credit_reward(reward: Dictionary) -> void:
	var stones := maxi(0, int(reward.get("spirit_stones", 0)))
	var points := maxi(0, int(reward.get("alliance_points", 0)))
	var parts: Array[String] = []
	GameState.begin_batch()
	if stones > 0:
		GameState.add_item(DataRegistry.SPIRIT_STONE, stones)
		parts.append("灵石 ×%d" % stones)
	if points > 0:
		GameState.alliance_points += points
		parts.append("仙盟贡献 ×%d" % points)
	var items: Variant = reward.get("items", [])
	if typeof(items) == TYPE_ARRAY:
		for value in items:
			if typeof(value) != TYPE_DICTIONARY:
				continue
			var entry: Dictionary = value
			var item_id := String(entry.get("id", ""))
			var count := maxi(0, int(entry.get("count", 0)))
			if item_id == "" or count <= 0:
				continue
			if DataRegistry.get_item(item_id) == null:
				push_warning("仙盟传书含未知物品 ID，已跳过：" + item_id)
				continue
			GameState.add_item(item_id, count)
			parts.append("%s ×%d" % [DataRegistry.get_item_name(item_id), count])
	GameState.end_batch()
	# 纯贡献传书可能没有物品入账，end_batch 不会自动发信号；补一次刷新侧栏/顶栏
	if points > 0:
		EventBus.stats_changed.emit()
	SaveManager.save_game(false)
	if parts.is_empty():
		parts.append("无附带物资")


func _reward_summary(reward: Dictionary) -> String:
	var parts: Array[String] = []
	var stones := maxi(0, int(reward.get("spirit_stones", 0)))
	if stones > 0:
		parts.append("灵石 ×%d" % stones)
	var points := maxi(0, int(reward.get("alliance_points", 0)))
	if points > 0:
		parts.append("仙盟贡献 ×%d" % points)
	var items: Variant = reward.get("items", [])
	if typeof(items) == TYPE_ARRAY:
		for value in items:
			if typeof(value) != TYPE_DICTIONARY:
				continue
			var entry: Dictionary = value
			var item_id := String(entry.get("id", ""))
			var count := maxi(0, int(entry.get("count", 0)))
			if item_id != "" and count > 0 and DataRegistry.get_item(item_id) != null:
				parts.append("%s ×%d" % [DataRegistry.get_item_name(item_id), count])
	return " · ".join(parts) if not parts.is_empty() else "无附带物资"


func _mark_claimed(mail_id: int) -> void:
	for value in _mails:
		if typeof(value) != TYPE_DICTIONARY:
			continue
		var mail: Dictionary = value
		if int(mail.get("id", 0)) == mail_id:
			mail["claimed"] = true
	_clear_list()
	for value in _mails:
		if typeof(value) == TYPE_DICTIONARY:
			_list_box.add_child(_build_mail_card(value as Dictionary))
	_show_list()
	_refresh_clear_claimed_button()


## 服务端 Unix 秒统一按设备本地时区展示，避免 UTC 直出造成 8 小时时差。
func _format_time(unix_time: int) -> String:
	if unix_time <= 0:
		return "—"
	var text_value: String = String(
		PatchNotesBridgeScript.format_local_unix(unix_time, false))
	return text_value if text_value != "" else "—"


func _format_full_time(unix_time: int) -> String:
	if unix_time <= 0:
		return "永久有效" if unix_time == 0 else "—"
	var text_value: String = String(
		PatchNotesBridgeScript.format_local_unix(unix_time, true))
	return text_value if text_value != "" else "—"
