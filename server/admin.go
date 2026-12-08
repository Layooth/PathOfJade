package main

import (
	"bytes"
	"compress/gzip"
	"crypto/subtle"
	"database/sql"
	_ "embed"
	"encoding/json"
	"errors"
	"net/http"
	"strconv"
	"strings"
	"time"

	"golang.org/x/crypto/bcrypt"
)

//go:embed admin.html
var adminHTML []byte

type adminUserRow struct {
	UID               int64   `json:"uid"`
	Username          string  `json:"username"`
	CreatedAt         int64   `json:"created_at"`
	IsGuest           bool    `json:"is_guest"`
	HasSave           bool    `json:"has_save"`
	SaveRev           int64   `json:"save_rev"`
	RealmName         string  `json:"realm_name"`
	RealmOrder        int64   `json:"realm_order"`
	CultivationXP     float64 `json:"cultivation_xp"`
	TowerFloor        int64   `json:"tower_floor"`
	SpiritStones      string  `json:"spirit_stones"`
	PlaySeconds       int64   `json:"play_seconds"`
	SaveUpdatedAt     int64   `json:"save_updated_at"`
	LastSeenAt        int64   `json:"last_seen_at"`
	LeaderboardBanned bool    `json:"leaderboard_banned"`
	SuspiciousReason  string  `json:"suspicious_reason"`
	SuspiciousAt      string  `json:"suspicious_at"`
	IsOnline          bool    `json:"is_online"`
}

const adminSaveRequestLimit = 4 << 20

type adminSaveHistoryRow struct {
	ID            int64  `json:"id"`
	SaveRev       int64  `json:"save_rev"`
	RealmName     string `json:"realm_name"`
	RealmOrder    int64  `json:"realm_order"`
	CultivationXP int64  `json:"cultivation_xp"`
	TowerFloor    int64  `json:"tower_floor"`
	SpiritStones  string `json:"spirit_stones"`
	PlaySeconds   int64  `json:"play_seconds"`
	SavedAt       int64  `json:"saved_at"`
	BackupReason  string `json:"backup_reason"`
}

type adminSaveQuickUpdate struct {
	RealmOrder     *int     `json:"realm_order"`
	CultivationXP  *float64 `json:"cultivation_xp"`
	SpiritStones   *string  `json:"spirit_stones"`
	AlliancePoints *int64   `json:"alliance_points"`
	TowerFloor     *int     `json:"tower_floor"`
	PlaySeconds    *int64   `json:"play_seconds"`
}

type adminSaveUpdateRequest struct {
	SaveJSON json.RawMessage       `json:"save_json"`
	Quick    *adminSaveQuickUpdate `json:"quick"`
}

// adminOverview 支撑「宗门概览」统计栏与天道补丁历史列表。
type adminOverview struct {
	TotalUsers        int          `json:"total_users"`
	UsersWithSave     int          `json:"users_with_save"`
	Active24h         int          `json:"active_24h"`
	OnlineCount       int          `json:"online_count"`
	LatestPatchRev    int          `json:"latest_patch_rev"`
	OpenFeedbackCount int          `json:"open_feedback_count"`
	Patches           []PatchEntry `json:"patches"`
	LatestAPK         *ApkRelease  `json:"latest_apk"`
}

// handleAdminOverview 返回宗门概览 4 项统计 + 已发布补丁历史（复用版本清单）。
func (a *App) handleAdminOverview(w http.ResponseWriter, r *http.Request) {
	if !a.requireAdmin(w, r) {
		return
	}
	if r.Method != http.MethodGet {
		writeFail(w, http.StatusMethodNotAllowed, 4050, "仅支持 GET")
		return
	}
	var ov adminOverview
	_ = a.db.QueryRow(`SELECT COUNT(*) FROM users`).Scan(&ov.TotalUsers)
	_ = a.db.QueryRow(`SELECT COUNT(*) FROM cloud_saves`).Scan(&ov.UsersWithSave)
	now := time.Now().Unix()
	_ = a.db.QueryRow(`SELECT COUNT(*) FROM cloud_saves WHERE updated_at >= ?`, now-86400).
		Scan(&ov.Active24h)
	ov.OnlineCount = a.onlineCount(now)
	_ = a.db.QueryRow(`SELECT COUNT(*) FROM feedbacks WHERE status = 'open'`).
		Scan(&ov.OpenFeedbackCount)
	if m, err := a.loadManifest(); err == nil {
		ov.LatestPatchRev = m.LatestPatchRev
		ov.Patches = m.Patches
	}
	if apk, err := a.loadAPKRelease(); err == nil {
		ov.LatestAPK = apk
	}
	if ov.Patches == nil {
		ov.Patches = []PatchEntry{}
	}
	writeOK(w, ov)
}

// requireAdmin 统一管理员鉴权：未配置密钥 503，密钥不匹配 401。
func (a *App) requireAdmin(w http.ResponseWriter, r *http.Request) bool {
	if a.adminKey == "" {
		writeFail(w, http.StatusServiceUnavailable, 5030,
			"管理接口未启用（未配置 JADE_ADMIN_KEY）")
		return false
	}
	provided := r.Header.Get("X-Admin-Key")
	if subtle.ConstantTimeCompare([]byte(provided), []byte(a.adminKey)) != 1 {
		writeFail(w, http.StatusUnauthorized, 4014, "管理员密钥不正确")
		return false
	}
	return true
}

// handleAdminPage 返回内嵌单页管理后台（无外部 CDN）。
func (a *App) handleAdminPage(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet && r.Method != http.MethodHead {
		writeFail(w, http.StatusMethodNotAllowed, 4050, "仅支持 GET")
		return
	}
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	_, _ = w.Write(adminHTML)
}

// handleAdminUsers 支持 GET 列表与 POST 创建。
func (a *App) handleAdminUsers(w http.ResponseWriter, r *http.Request) {
	if !a.requireAdmin(w, r) {
		return
	}
	switch r.Method {
	case http.MethodGet:
		a.adminListUsers(w)
	case http.MethodPost:
		a.adminCreateUser(w, r)
	default:
		writeFail(w, http.StatusMethodNotAllowed, 4050, "仅支持 GET/POST")
	}
}

func (a *App) adminListUsers(w http.ResponseWriter) {
	rows, err := a.db.Query(`
SELECT u.id, u.username, u.created_at, u.is_guest, u.last_seen_at,
       CASE WHEN s.user_id IS NULL THEN 0 ELSE 1 END AS has_save,
       COALESCE(s.save_rev, 0), COALESCE(s.realm_name, ''),
       COALESCE(s.realm_order, 0), COALESCE(s.cultivation_xp, 0),
       COALESCE(s.tower_floor, 0),
       COALESCE(s.spirit_stones, ''), COALESCE(s.play_seconds, 0),
       COALESCE(s.updated_at, 0),
       COALESCE(u.leaderboard_banned, 0), COALESCE(u.suspicious_reason, ''),
       COALESCE(u.suspicious_at, '')
FROM users u
LEFT JOIN cloud_saves s ON s.user_id = u.id
ORDER BY u.id ASC`)
	if err != nil {
		writeFail(w, http.StatusInternalServerError, 5007, "读取仙籍名录失败")
		return
	}
	defer rows.Close()
	users := make([]adminUserRow, 0, 32)
	now := time.Now().Unix()
	for rows.Next() {
		var item adminUserRow
		var isGuest, hasSave int
		var banned int
		var suspiciousReason, suspiciousAt string
		if err := rows.Scan(&item.UID, &item.Username, &item.CreatedAt, &isGuest,
			&item.LastSeenAt, &hasSave, &item.SaveRev, &item.RealmName, &item.RealmOrder,
			&item.CultivationXP, &item.TowerFloor, &item.SpiritStones,
			&item.PlaySeconds, &item.SaveUpdatedAt, &banned,
			&suspiciousReason, &suspiciousAt); err != nil {
			writeFail(w, http.StatusInternalServerError, 5007, "读取仙籍名录失败")
			return
		}
		item.IsGuest = isGuest == 1
		item.HasSave = hasSave == 1
		item.LeaderboardBanned = banned == 1
		item.SuspiciousReason = suspiciousReason
		item.SuspiciousAt = suspiciousAt
		item.IsOnline = item.LastSeenAt >= onlineCutoff(now)
		users = append(users, item)
	}
	if err := rows.Err(); err != nil {
		writeFail(w, http.StatusInternalServerError, 5007, "读取仙籍名录失败")
		return
	}
	writeOK(w, map[string]any{"users": users})
}

func (a *App) adminCreateUser(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Username string `json:"username"`
		Password string `json:"password"`
	}
	if err := decodeJSON(w, r, requestJSONLimit, &req); err != nil {
		writeFail(w, http.StatusBadRequest, 4000, "请求体格式不正确")
		return
	}
	username := strings.TrimSpace(req.Username)
	if msg := validateUsername(username); msg != "" {
		writeFail(w, http.StatusBadRequest, 4002, msg)
		return
	}
	if len(req.Password) < passwordMinBytes || len(req.Password) > passwordMaxBytes {
		writeFail(w, http.StatusBadRequest, 4003, "密令长度需为 6~72 字节")
		return
	}

	var existing int64
	switch err := a.db.QueryRow(`SELECT id FROM users WHERE username = ?`, username).
		Scan(&existing); {
	case err == nil:
		writeFail(w, http.StatusConflict, 4092, "道号已被占用")
		return
	case !errors.Is(err, sql.ErrNoRows):
		writeFail(w, http.StatusInternalServerError, 5001, "查询道号失败")
		return
	}

	hash, err := bcrypt.GenerateFromPassword([]byte(req.Password), bcrypt.DefaultCost)
	if err != nil {
		writeFail(w, http.StatusInternalServerError, 5004, "密令加密失败")
		return
	}
	now := time.Now().Unix()
	for attempt := 0; attempt < 8; attempt++ {
		// 后台建号没有真实设备号：填唯一占位值，避开 device_id UNIQUE 约束
		deviceID := "manual_" + randomHex(16)
		res, insertErr := a.db.Exec(
			`INSERT INTO users(device_id, username, password_hash, is_guest, created_at)
			 VALUES(?, ?, ?, 0, ?)`, deviceID, username, string(hash), now)
		if insertErr == nil {
			uid, _ := res.LastInsertId()
			writeOK(w, map[string]any{"uid": uid, "username": username})
			return
		}
		if !isUniqueConstraint(insertErr) {
			writeFail(w, http.StatusInternalServerError, 5002, "创建仙籍失败")
			return
		}
		var taken int64
		if e := a.db.QueryRow(`SELECT id FROM users WHERE username = ?`, username).
			Scan(&taken); e == nil {
			writeFail(w, http.StatusConflict, 4092, "道号已被占用")
			return
		}
	}
	writeFail(w, http.StatusInternalServerError, 5003, "生成仙籍失败，请重试")
}

// handleAdminLeaderboardBan 切换天道榜禁榜；clear_suspicious 一并清理审计提示。
func (a *App) handleAdminLeaderboardBan(w http.ResponseWriter, r *http.Request) {
	if !a.requireAdmin(w, r) {
		return
	}
	if r.Method != http.MethodPost {
		writeFail(w, http.StatusMethodNotAllowed, 4050, "仅支持 POST")
		return
	}
	var req struct {
		UID             int64 `json:"uid"`
		Banned          bool  `json:"banned"`
		ClearSuspicious bool  `json:"clear_suspicious"`
	}
	if err := decodeJSON(w, r, requestJSONLimit, &req); err != nil {
		writeFail(w, http.StatusBadRequest, 4000, "请求体格式不正确")
		return
	}
	if req.UID <= 0 {
		writeFail(w, http.StatusBadRequest, 4005, "uid 不正确")
		return
	}
	banned := 0
	if req.Banned {
		banned = 1
	}
	var reason, at string
	if !req.ClearSuspicious {
		_ = a.db.QueryRow(`SELECT suspicious_reason, suspicious_at
			FROM users WHERE id = ?`, req.UID).Scan(&reason, &at)
	}
	res, err := a.db.Exec(`UPDATE users SET leaderboard_banned = ?,
		suspicious_reason = CASE WHEN ? THEN '' ELSE suspicious_reason END,
		suspicious_at = CASE WHEN ? THEN '' ELSE suspicious_at END
		WHERE id = ?`, banned, req.ClearSuspicious, req.ClearSuspicious, req.UID)
	if err != nil {
		writeFail(w, http.StatusInternalServerError, 5014, "更新禁榜状态失败")
		return
	}
	if affected, _ := res.RowsAffected(); affected == 0 {
		writeFail(w, http.StatusNotFound, 4041, "仙籍不存在")
		return
	}
	a.invalidateLeaderboardCache()
	writeOK(w, map[string]any{"uid": req.UID, "banned": req.Banned,
		"reason": reason, "at": at})
}

// handleAdminResetPassword 重置指定仙籍的密令。
func (a *App) handleAdminResetPassword(w http.ResponseWriter, r *http.Request) {
	if !a.requireAdmin(w, r) {
		return
	}
	if r.Method != http.MethodPost {
		writeFail(w, http.StatusMethodNotAllowed, 4050, "仅支持 POST")
		return
	}
	var req struct {
		UID         int64  `json:"uid"`
		NewPassword string `json:"new_password"`
	}
	if err := decodeJSON(w, r, requestJSONLimit, &req); err != nil {
		writeFail(w, http.StatusBadRequest, 4000, "请求体格式不正确")
		return
	}
	if req.UID <= 0 {
		writeFail(w, http.StatusBadRequest, 4005, "uid 不正确")
		return
	}
	if len(req.NewPassword) < passwordMinBytes || len(req.NewPassword) > passwordMaxBytes {
		writeFail(w, http.StatusBadRequest, 4003, "密令长度需为 6~72 字节")
		return
	}
	hash, err := bcrypt.GenerateFromPassword([]byte(req.NewPassword), bcrypt.DefaultCost)
	if err != nil {
		writeFail(w, http.StatusInternalServerError, 5004, "密令加密失败")
		return
	}
	res, err := a.db.Exec(`UPDATE users SET password_hash = ? WHERE id = ?`,
		string(hash), req.UID)
	if err != nil {
		writeFail(w, http.StatusInternalServerError, 5005, "重置密令失败")
		return
	}
	if affected, _ := res.RowsAffected(); affected == 0 {
		writeFail(w, http.StatusNotFound, 4040, "仙籍不存在")
		return
	}
	writeOK(w, map[string]any{"uid": req.UID})
}

// handleAdminDeleteUser 支持 POST /api/admin/users/delete 与 DELETE /api/admin/users/{uid}。
func (a *App) handleAdminDeleteUser(w http.ResponseWriter, r *http.Request) {
	if !a.requireAdmin(w, r) {
		return
	}
	if r.Method != http.MethodPost {
		writeFail(w, http.StatusMethodNotAllowed, 4050, "仅支持 POST")
		return
	}
	var req struct {
		UID int64 `json:"uid"`
	}
	if err := decodeJSON(w, r, requestJSONLimit, &req); err != nil {
		writeFail(w, http.StatusBadRequest, 4000, "请求体格式不正确")
		return
	}
	a.adminDeleteByUID(w, req.UID)
}

func (a *App) handleAdminUserByPath(w http.ResponseWriter, r *http.Request) {
	if !a.requireAdmin(w, r) {
		return
	}
	raw := strings.TrimPrefix(r.URL.Path, "/api/admin/users/")
	parts := strings.Split(strings.Trim(raw, "/"), "/")
	if len(parts) < 1 || parts[0] == "" {
		writeFail(w, http.StatusBadRequest, 4005, "uid 不正确")
		return
	}
	uid, err := strconv.ParseInt(parts[0], 10, 64)
	if err != nil || uid <= 0 {
		writeFail(w, http.StatusBadRequest, 4005, "uid 不正确")
		return
	}
	if len(parts) == 2 && parts[1] == "save" {
		a.handleAdminUserSave(w, r, uid)
		return
	}
	if len(parts) == 3 && parts[1] == "save" && parts[2] == "rollback" {
		a.handleAdminUserSaveRollback(w, r, uid)
		return
	}
	if len(parts) != 1 {
		writeFail(w, http.StatusNotFound, 4041, "接口不存在")
		return
	}
	if r.Method != http.MethodDelete {
		writeFail(w, http.StatusMethodNotAllowed, 4050, "仅支持 DELETE")
		return
	}
	a.adminDeleteByUID(w, uid)
}

func (a *App) handleAdminUserSave(w http.ResponseWriter, r *http.Request, uid int64) {
	switch r.Method {
	case http.MethodGet:
		a.adminGetUserSave(w, uid)
	case http.MethodPost:
		a.adminUpdateUserSave(w, r, uid)
	default:
		writeFail(w, http.StatusMethodNotAllowed, 4050, "仅支持 GET/POST")
	}
}

func (a *App) adminGetUserSave(w http.ResponseWriter, uid int64) {
	record, err := readCloudSaveRecord(a.db, uid)
	if errors.Is(err, sql.ErrNoRows) {
		writeFail(w, http.StatusNotFound, 4041, "云端暂无存档")
		return
	}
	if err != nil {
		writeFail(w, http.StatusInternalServerError, 5008, "读取云端存档失败")
		return
	}
	raw, err := gunzipSavePayload(record.Payload)
	if err != nil {
		writeFail(w, http.StatusInternalServerError, 5013, "云端存档解压失败")
		return
	}
	history, err := loadAdminSaveHistory(a.db, uid)
	if err != nil {
		writeFail(w, http.StatusInternalServerError, 5013, "读取云档历史失败")
		return
	}
	record.ServerTime = time.Now().Unix()
	writeOK(w, map[string]any{
		"uid":           uid,
		"summary":       record.saveMeta,
		"save_json":     string(raw),
		"history":       history,
		"realm_options": adminRealmOptions(),
	})
}

func (a *App) adminUpdateUserSave(w http.ResponseWriter, r *http.Request, uid int64) {
	var req adminSaveUpdateRequest
	if err := decodeJSON(w, r, adminSaveRequestLimit, &req); err != nil {
		writeFail(w, http.StatusBadRequest, 4000, "请求体格式不正确或超过 4MB")
		return
	}
	var rawJSON []byte
	var summary saveMeta
	var err error
	if len(req.SaveJSON) > 0 {
		rawJSON, err = decodeAdminSaveJSON(req.SaveJSON)
		if err != nil {
			writeFail(w, http.StatusBadRequest, 4000, err.Error())
			return
		}
	} else if req.Quick != nil {
		var old cloudSaveRecord
		old, err = readCloudSaveRecord(a.db, uid)
		if errors.Is(err, sql.ErrNoRows) {
			writeFail(w, http.StatusNotFound, 4041, "云端暂无存档")
			return
		}
		if err != nil {
			writeFail(w, http.StatusInternalServerError, 5008, "读取云端存档失败")
			return
		}
		rawJSON, err = gunzipSavePayload(old.Payload)
		if err != nil {
			writeFail(w, http.StatusInternalServerError, 5013, "云端存档解压失败")
			return
		}
		rawJSON, err = applyAdminQuickUpdate(rawJSON, *req.Quick)
		if err != nil {
			writeFail(w, http.StatusBadRequest, 4000, err.Error())
			return
		}
	} else {
		writeFail(w, http.StatusBadRequest, 4000, "需提供 save_json 或 quick")
		return
	}
	if len(rawJSON) == 0 || len(rawJSON) > 2<<20 {
		writeFail(w, http.StatusRequestEntityTooLarge, 4130, "存档 JSON 需为 1 字节~2MB")
		return
	}
	summary, err = summarizeAdminSave(rawJSON)
	if err != nil {
		writeFail(w, http.StatusBadRequest, 4000, err.Error())
		return
	}
	compressed, err := gzipJSON(rawJSON)
	if err != nil {
		writeFail(w, http.StatusInternalServerError, 5013, "压缩存档失败")
		return
	}
	if len(compressed) > maxSavePayloadBytes {
		writeFail(w, http.StatusRequestEntityTooLarge, 4130, "压缩后存档超过 512KB")
		return
	}

	now := time.Now().Unix()
	tx, err := a.db.Begin()
	if err != nil {
		writeFail(w, http.StatusInternalServerError, 5009, "开启事务失败")
		return
	}
	defer tx.Rollback()
	old, err := readCloudSaveRecord(tx, uid)
	if errors.Is(err, sql.ErrNoRows) {
		writeFail(w, http.StatusNotFound, 4041, "云端暂无存档")
		return
	}
	if err != nil {
		writeFail(w, http.StatusInternalServerError, 5008, "读取云端存档失败")
		return
	}
	if err := backupCloudSaveTx(tx, uid, old, "admin_update", now); err != nil {
		writeFail(w, http.StatusInternalServerError, 5012, "备份旧云档失败")
		return
	}
	newRev := old.SaveRev + 1
	if _, err := tx.Exec(`
UPDATE cloud_saves
SET save_rev = ?, realm_name = ?, spirit_stones = ?, play_seconds = ?,
    realm_order = ?, cultivation_xp = ?, tower_floor = ?, payload = ?, updated_at = ?
WHERE user_id = ?`,
		newRev, summary.RealmName, summary.SpiritStones, summary.PlaySeconds,
		summary.RealmOrder, summary.CultivationXP, summary.TowerFloor, compressed,
		now, uid); err != nil {
		writeFail(w, http.StatusInternalServerError, 5010, "写入云端存档失败")
		return
	}
	if err := tx.Commit(); err != nil {
		writeFail(w, http.StatusInternalServerError, 5011, "提交存档事务失败")
		return
	}
	a.invalidateLeaderboardCache()
	summary.Exists = true
	summary.SaveRev = newRev
	summary.UpdatedAt = now
	summary.ServerTime = now
	writeOK(w, map[string]any{
		"save_rev":   newRev,
		"updated_at": now,
		"summary":    summary,
	})
}

func (a *App) handleAdminUserSaveRollback(w http.ResponseWriter, r *http.Request, uid int64) {
	if r.Method != http.MethodPost {
		writeFail(w, http.StatusMethodNotAllowed, 4050, "仅支持 POST")
		return
	}
	var req struct {
		HistoryID int64 `json:"history_id"`
	}
	if err := decodeJSON(w, r, requestJSONLimit, &req); err != nil {
		writeFail(w, http.StatusBadRequest, 4000, "请求体格式不正确")
		return
	}
	if req.HistoryID <= 0 {
		writeFail(w, http.StatusBadRequest, 4005, "history_id 不正确")
		return
	}

	tx, err := a.db.Begin()
	if err != nil {
		writeFail(w, http.StatusInternalServerError, 5009, "开启事务失败")
		return
	}
	defer tx.Rollback()
	current, err := readCloudSaveRecord(tx, uid)
	if errors.Is(err, sql.ErrNoRows) {
		writeFail(w, http.StatusNotFound, 4041, "云端暂无存档")
		return
	}
	if err != nil {
		writeFail(w, http.StatusInternalServerError, 5008, "读取云端存档失败")
		return
	}

	var target adminSaveHistoryRow
	var payload []byte
	err = tx.QueryRow(`
SELECT id, save_rev, realm_name, realm_order, cultivation_xp, tower_floor,
       spirit_stones, play_seconds, saved_at, backup_reason, payload
FROM cloud_save_history WHERE id = ? AND user_id = ?`, req.HistoryID, uid).
		Scan(&target.ID, &target.SaveRev, &target.RealmName, &target.RealmOrder,
			&target.CultivationXP, &target.TowerFloor, &target.SpiritStones,
			&target.PlaySeconds, &target.SavedAt, &target.BackupReason, &payload)
	if errors.Is(err, sql.ErrNoRows) {
		writeFail(w, http.StatusNotFound, 4041, "历史快照不存在")
		return
	}
	if err != nil {
		writeFail(w, http.StatusInternalServerError, 5013, "读取历史快照失败")
		return
	}
	if err := validateGzip(payload); err != nil {
		writeFail(w, http.StatusInternalServerError, 5013, "历史快照已损坏")
		return
	}

	now := time.Now().Unix()
	if err := backupCloudSaveTx(tx, uid, current, "before_rollback", now); err != nil {
		writeFail(w, http.StatusInternalServerError, 5012, "备份当前云档失败")
		return
	}
	newRev := current.SaveRev + 1
	if _, err := tx.Exec(`
UPDATE cloud_saves
SET save_rev = ?, realm_name = ?, spirit_stones = ?, play_seconds = ?,
    realm_order = ?, cultivation_xp = ?, tower_floor = ?, payload = ?, updated_at = ?
WHERE user_id = ?`,
		newRev, target.RealmName, target.SpiritStones, target.PlaySeconds,
		target.RealmOrder, float64(target.CultivationXP), target.TowerFloor,
		payload, now, uid); err != nil {
		writeFail(w, http.StatusInternalServerError, 5010, "回滚云端存档失败")
		return
	}
	if err := tx.Commit(); err != nil {
		writeFail(w, http.StatusInternalServerError, 5011, "提交回滚事务失败")
		return
	}
	a.invalidateLeaderboardCache()
	writeOK(w, map[string]any{
		"save_rev":   newRev,
		"updated_at": now,
		"history_id": target.ID,
	})
}

func loadAdminSaveHistory(db *sql.DB, uid int64) ([]adminSaveHistoryRow, error) {
	rows, err := db.Query(`
SELECT id, save_rev, realm_name, realm_order, cultivation_xp, tower_floor,
       spirit_stones, play_seconds, saved_at, backup_reason
FROM cloud_save_history WHERE user_id = ? ORDER BY id DESC LIMIT ?`,
		uid, cloudSaveHistoryLimit)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := make([]adminSaveHistoryRow, 0, cloudSaveHistoryLimit)
	for rows.Next() {
		var item adminSaveHistoryRow
		if err := rows.Scan(&item.ID, &item.SaveRev, &item.RealmName,
			&item.RealmOrder, &item.CultivationXP, &item.TowerFloor,
			&item.SpiritStones, &item.PlaySeconds, &item.SavedAt,
			&item.BackupReason); err != nil {
			return nil, err
		}
		out = append(out, item)
	}
	return out, rows.Err()
}

func adminRealmOptions() []map[string]any {
	out := make([]map[string]any, 0, len(trustedRealmNames))
	for i, name := range trustedRealmNames {
		out = append(out, map[string]any{"order": i, "name": name})
	}
	return out
}

func decodeAdminSaveJSON(raw json.RawMessage) ([]byte, error) {
	if len(raw) == 0 {
		return nil, errors.New("save_json 不能为空")
	}
	var text string
	if err := json.Unmarshal(raw, &text); err == nil {
		text = strings.TrimSpace(text)
		if text == "" {
			return nil, errors.New("save_json 不能为空")
		}
		return []byte(text), nil
	}
	if json.Valid(raw) {
		return raw, nil
	}
	return nil, errors.New("save_json 不是合法 JSON")
}

func summarizeAdminSave(raw []byte) (saveMeta, error) {
	var envelope struct {
		State map[string]any `json:"state"`
	}
	if err := json.Unmarshal(raw, &envelope); err != nil {
		return saveMeta{}, errors.New("存档 JSON 无法解析")
	}
	if envelope.State == nil {
		return saveMeta{}, errors.New("存档 JSON 缺少 state")
	}
	state := envelope.State
	realmID := strings.TrimSpace(asGoString(state["realm_id"]))
	order := realmOrderForID(realmID)
	if realmID == "" || (order == 0 && realmID != trustedRealmIDs[0]) {
		return saveMeta{}, errors.New("state.realm_id 不在 31 档境界内")
	}
	inventory, _ := state["inventory"].(map[string]any)
	stats, _ := state["stats"].(map[string]any)
	stones := mapFloat(inventory, "item_spirit_stone")
	return saveMeta{
		Exists:        true,
		RealmName:     realmNameForOrder(order),
		RealmOrder:    int64(order),
		CultivationXP: asGoFloat(state["cultivation_xp"]),
		TowerFloor:    int64(asGoInt(state["tower_highest_floor"])),
		SpiritStones:  formatTrustedStones(stones),
		PlaySeconds:   int64(asGoInt(stats["play_seconds"])),
	}, nil
}

func applyAdminQuickUpdate(raw []byte, quick adminSaveQuickUpdate) ([]byte, error) {
	var envelope map[string]any
	if err := json.Unmarshal(raw, &envelope); err != nil {
		return nil, errors.New("存档 JSON 无法解析")
	}
	state, _ := envelope["state"].(map[string]any)
	if state == nil {
		return nil, errors.New("存档 JSON 缺少 state")
	}
	if quick.RealmOrder != nil {
		if *quick.RealmOrder < 0 || *quick.RealmOrder >= len(trustedRealmIDs) {
			return nil, errors.New("境界需为 0~30")
		}
		state["realm_id"] = trustedRealmIDs[*quick.RealmOrder]
	}
	if quick.CultivationXP != nil {
		if *quick.CultivationXP < 0 {
			return nil, errors.New("当前修为不能为负")
		}
		state["cultivation_xp"] = *quick.CultivationXP
	}
	if quick.SpiritStones != nil {
		value, err := parseAdminStones(*quick.SpiritStones)
		if err != nil {
			return nil, err
		}
		inventory, _ := state["inventory"].(map[string]any)
		if inventory == nil {
			inventory = map[string]any{}
			state["inventory"] = inventory
		}
		inventory["item_spirit_stone"] = value
	}
	if quick.AlliancePoints != nil {
		if *quick.AlliancePoints < 0 {
			return nil, errors.New("仙盟贡献不能为负")
		}
		state["alliance_points"] = *quick.AlliancePoints
	}
	if quick.TowerFloor != nil {
		if *quick.TowerFloor < 0 {
			return nil, errors.New("镇魔塔层数不能为负")
		}
		state["tower_highest_floor"] = *quick.TowerFloor
	}
	if quick.PlaySeconds != nil {
		if *quick.PlaySeconds < 0 {
			return nil, errors.New("累计修行秒数不能为负")
		}
		stats, _ := state["stats"].(map[string]any)
		if stats == nil {
			stats = map[string]any{}
			state["stats"] = stats
		}
		stats["play_seconds"] = float64(*quick.PlaySeconds)
	}
	encoded, err := json.Marshal(envelope)
	if err != nil {
		return nil, errors.New("存档 JSON 序列化失败")
	}
	return encoded, nil
}

func parseAdminStones(s string) (float64, error) {
	t := strings.TrimSpace(s)
	if t == "" {
		return 0, errors.New("灵石不能为空")
	}
	mult := 1.0
	if strings.HasSuffix(t, "亿") {
		mult = 100000000
		t = strings.TrimSuffix(t, "亿")
	} else if strings.HasSuffix(t, "万") {
		mult = 10000
		t = strings.TrimSuffix(t, "万")
	}
	v, err := strconv.ParseFloat(strings.TrimSpace(t), 64)
	if err != nil || v < 0 {
		return 0, errors.New("灵石需为非负数字，可带万/亿")
	}
	return v * mult, nil
}

func gzipJSON(raw []byte) ([]byte, error) {
	var buf bytes.Buffer
	zw := gzip.NewWriter(&buf)
	if _, err := zw.Write(raw); err != nil {
		return nil, err
	}
	if err := zw.Close(); err != nil {
		return nil, err
	}
	return buf.Bytes(), nil
}

func (a *App) adminDeleteByUID(w http.ResponseWriter, uid int64) {
	if uid <= 0 {
		writeFail(w, http.StatusBadRequest, 4005, "uid 不正确")
		return
	}
	tx, err := a.db.Begin()
	if err != nil {
		writeFail(w, http.StatusInternalServerError, 5006, "删除仙籍失败")
		return
	}
	defer func() { _ = tx.Rollback() }()
	if _, err := tx.Exec(`DELETE FROM cloud_save_history WHERE user_id = ?`, uid); err != nil {
		writeFail(w, http.StatusInternalServerError, 5006, "删除云篆历史失败")
		return
	}
	if _, err := tx.Exec(`DELETE FROM cloud_saves WHERE user_id = ?`, uid); err != nil {
		writeFail(w, http.StatusInternalServerError, 5006, "删除云篆失败")
		return
	}
	res, err := tx.Exec(`DELETE FROM users WHERE id = ?`, uid)
	if err != nil {
		writeFail(w, http.StatusInternalServerError, 5006, "删除仙籍失败")
		return
	}
	if affected, _ := res.RowsAffected(); affected == 0 {
		writeFail(w, http.StatusNotFound, 4040, "仙籍不存在")
		return
	}
	if err := tx.Commit(); err != nil {
		writeFail(w, http.StatusInternalServerError, 5006, "删除仙籍失败")
		return
	}
	writeOK(w, map[string]any{"uid": uid})
}
