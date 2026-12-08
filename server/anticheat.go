package main

import (
	"bytes"
	"compress/gzip"
	"encoding/json"
	"fmt"
	"io"
	"math"
	"strconv"
	"strings"
	"time"
)

// 存档内部可信 realm_id 顺序；31 个境界（下标 0~30）。
var trustedRealmIDs = []string{
	"qi_1", "qi_2", "qi_3", "qi_4", "qi_5", "qi_6", "qi_7", "qi_8", "qi_9",
	"foundation_early", "foundation_mid", "foundation_late",
	"core_early", "core_mid", "core_late",
	"nascent_early", "nascent_mid", "nascent_late",
	"spirit_early", "spirit_mid", "spirit_late",
	"void_early", "void_mid", "void_late",
	"unity_early", "unity_mid", "unity_late",
	"great_early", "great_mid", "great_late",
	"magnificent",
}

// trustedRealmNames 与 trustedRealmIDs 同下标，供管理后台快捷修正与摘要校准使用。
var trustedRealmNames = []string{
	"炼气一层", "炼气二层", "炼气三层", "炼气四层", "炼气五层",
	"炼气六层", "炼气七层", "炼气八层", "炼气九层",
	"筑基初期", "筑基中期", "筑基后期",
	"金丹初期", "金丹中期", "金丹后期",
	"元婴初期", "元婴中期", "元婴后期",
	"化神初期", "化神中期", "化神后期",
	"炼虚初期", "炼虚中期", "炼虚后期",
	"合体初期", "合体中期", "合体后期",
	"大乘初期", "大乘中期", "大乘后期",
	"真仙圆满",
}

func realmNameForOrder(order int) string {
	if order < 0 || order >= len(trustedRealmNames) {
		return trustedRealmNames[0]
	}
	return trustedRealmNames[order]
}

type saveAuditData struct {
	RealmOrder    int
	RealmID       string
	CultivationXP float64
	TowerFloor    int
	SpiritStones  float64
	SavedAt       float64
	ExpCurve      int
	SkillLevel    int
	TemperLevel   int
	HardReasons   []string
	RateReasons   []string
}

// gunzipSavePayload 解压并限制 uncompressed 2MB，避免 gzip 炸弹拖垮单连接 SQLite 服务。
func gunzipSavePayload(raw []byte) ([]byte, error) {
	zr, err := gzip.NewReader(bytes.NewReader(raw))
	if err != nil {
		return nil, err
	}
	defer zr.Close()
	return io.ReadAll(io.LimitReader(zr, 2<<20))
}

func mapFloat(source map[string]any, key string) float64 {
	if source == nil {
		return 0
	}
	return asGoFloat(source[key])
}

func asGoFloat(value any) float64 {
	switch v := value.(type) {
	case float64:
		return v
	case float32:
		return float64(v)
	case int:
		return float64(v)
	case int64:
		return float64(v)
	case string:
		if n, err := strconv.ParseFloat(strings.TrimSpace(v), 64); err == nil {
			return n
		}
		return 0
	default:
		return 0
	}
}

func asGoInt(value any) int {
	return int(asGoFloat(value))
}

func asGoString(value any) string {
	if s, ok := value.(string); ok {
		return s
	}
	return ""
}

// skillLevelForXP 只按客户端 v4 曲线复核累计经验；150 级封顶。
func skillLevelForXP(xp float64, expCurve int) int {
	if expCurve < 4 {
		// 旧曲线最高档等价保守复核；只用于越界审计，不参与排名数据写入。
		xp = xp * 2.2
	}
	level := 1
	for level < 150 {
		next := skillExpToNext(level)
		if xp < float64(next) {
			return level
		}
		xp -= float64(next)
		level++
	}
	return 150
}

func skillExpToNext(level int) int64 {
	lv := float64(maxInt(level, 1))
	base := 0.25 * (lv + 300.0*math.Pow(2.0, lv/9.2))
	value := int64(base * 2.8)
	if value < 100 {
		return 100
	}
	return value
}

// formatTrustedStones 将存档内真实灵石数量折算成客户端同风格的紧凑文本。
func formatTrustedStones(value float64) string {
	if value < 10000 {
		return strconv.FormatInt(int64(value), 10)
	}
	unit := "万"
	div := 10000.0
	if value >= 100000000 {
		unit = "亿"
		div = 100000000
	}
	text := strconv.FormatFloat(value/div, 'f', 2, 64)
	text = strings.TrimRight(text, "0")
	text = strings.TrimRight(text, ".")
	return text + unit
}

// auditSavePayload 解析 gzip 内部 JSON，用真实字段覆盖请求外层并执行审计。
func (a *App) auditSavePayload(uid int64, raw []byte, req *saveUploadRequest) (*saveAuditData, error) {
	decoded, err := gunzipSavePayload(raw)
	if err != nil {
		return nil, fmt.Errorf("存档内部 gzip 异常")
	}
	var payload struct {
		ExpCurveVersion int            `json:"exp_curve_version"`
		SavedAt         float64        `json:"saved_at"`
		State           map[string]any `json:"state"`
	}
	if err := json.Unmarshal(decoded, &payload); err != nil {
		return nil, fmt.Errorf("存档内部 JSON 异常")
	}
	state := payload.State
	if state == nil {
		return nil, fmt.Errorf("存档缺少 state")
	}

	out := &saveAuditData{
		ExpCurve: maxInt(1, asGoInt(payload.ExpCurveVersion)),
		SavedAt:  payload.SavedAt,
	}
	out.RealmID = fmt.Sprintf("%v", state["realm_id"])
	out.RealmOrder = realmOrderForID(out.RealmID)
	out.CultivationXP = asGoFloat(state["cultivation_xp"])
	out.TowerFloor = maxInt(0, asGoInt(state["tower_highest_floor"]))

	inv, _ := state["inventory"].(map[string]any)
	out.SpiritStones = maxFloat(0, mapFloat(inv, "item_spirit_stone"))

	tempers, _ := state["equip_temper_levels"].(map[string]any)
	out.TemperLevel = 0
	for _, value := range tempers {
		out.TemperLevel = maxInt(out.TemperLevel, asGoInt(value))
	}

	skills, _ := state["skill_xp"].(map[string]any)
	out.SkillLevel = 1
	for _, value := range skills {
		out.SkillLevel = maxInt(out.SkillLevel,
			skillLevelForXP(asGoFloat(value), out.ExpCurve))
	}

	// 硬越界：直接禁榜，但保存不拒绝，避免误删/误杀。
	if out.RealmOrder < 0 || out.RealmOrder > 30 {
		out.HardReasons = append(out.HardReasons,
			fmt.Sprintf("realm_order=%d", out.RealmOrder))
	}
	if out.TowerFloor < 0 || out.TowerFloor > 165 {
		out.HardReasons = append(out.HardReasons,
			fmt.Sprintf("tower_floor=%d", out.TowerFloor))
	}
	if out.TemperLevel > 50 {
		out.HardReasons = append(out.HardReasons,
			fmt.Sprintf("temper=%d", out.TemperLevel))
	}
	if out.SkillLevel >= 150 {
		out.HardReasons = append(out.HardReasons,
			fmt.Sprintf("skill=%d", out.SkillLevel))
	}
	if out.SpiritStones < 0 || out.SpiritStones > 1000000000000000 {
		out.HardReasons = append(out.HardReasons,
			fmt.Sprintf("stones=%s", strconv.FormatFloat(out.SpiritStones, 'f', 0, 64)))
	}

	// 外层字段统一由内部真实值覆盖，防抓包改明文冲榜。
	req.RealmOrder = out.RealmOrder
	req.TowerFloor = out.TowerFloor
	req.CultivationXP = out.CultivationXP
	req.SpiritStones = formatTrustedStones(out.SpiritStones)
	// 修行时长同样优先采用 payload 内真值；旧档缺失时保留外层值以兼容。
	if stats, ok := state["stats"].(map[string]any); ok {
		if _, exists := stats["play_seconds"]; exists {
			req.PlaySeconds = int64(maxInt(0, asGoInt(stats["play_seconds"])))
		}
	}

	// 短时增量审计：只有存在上一版云档且距上次同步 <= 120 秒才检查。
	var prevRealm, prevTower, prevUpdated int64
	err = a.db.QueryRow(`SELECT realm_order, tower_floor, updated_at
		FROM cloud_saves WHERE user_id = ?`, uid).
		Scan(&prevRealm, &prevTower, &prevUpdated)
	if err == nil {
		delta := time.Now().Unix() - prevUpdated
		if delta >= 0 && delta <= 120 {
			realmJump := out.RealmOrder - int(prevRealm)
			towerJump := out.TowerFloor - int(prevTower)
			if realmJump >= 4 {
				out.RateReasons = append(out.RateReasons,
					fmt.Sprintf("realm_jump=%d/120s", realmJump))
			}
			if towerJump >= 25 {
				out.RateReasons = append(out.RateReasons,
					fmt.Sprintf("tower_jump=%d/120s", towerJump))
			}
		}
	}
	return out, nil
}

func realmOrderForID(id string) int {
	for i, realmID := range trustedRealmIDs {
		if realmID == id {
			return i
		}
	}
	return 0
}

// markSuspicious 写审计标记；hard=true 时自动禁榜。
func (a *App) markSuspicious(uid int64, reason string, hard bool) {
	if strings.TrimSpace(reason) == "" {
		return
	}
	now := time.Now().UTC().Format(time.RFC3339)
	banned := 0
	if hard {
		banned = 1
	}
	_, err := a.db.Exec(`UPDATE users SET suspicious_reason = ?, suspicious_at = ?,
		leaderboard_banned = CASE WHEN ? = 1 THEN 1 ELSE leaderboard_banned END
		WHERE id = ?`, reason, now, banned, uid)
	if err != nil {
		return
	}
	if hard {
		a.invalidateLeaderboardCache()
	}
}

func maxInt(a, b int) int {
	if a > b {
		return a
	}
	return b
}

func maxFloat(a, b float64) float64 {
	if a > b {
		return a
	}
	return b
}
