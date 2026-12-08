package main

import (
	"net/http"
	"strings"
	"time"
	"unicode/utf8"
)

// feedbackSubmitCooldown 同一道友 60 息内只可呈报一条，避免刷屏。
const feedbackSubmitCooldown = 60 * time.Second

type feedbackRow struct {
	ID         int64  `json:"id"`
	UID        int64  `json:"uid"`
	Username   string `json:"username"`
	Category   string `json:"category"`
	Content    string `json:"content"`
	AppVersion string `json:"app_version"`
	PatchRev   int    `json:"patch_rev"`
	Platform   string `json:"platform"`
	RealmName  string `json:"realm_name"`
	Status     string `json:"status"`
	CreatedAt  string `json:"created_at"`
}

// handleSubmitFeedback 玩家呈报：需 JWT；内容 5~500 字，单 UID 60 秒限流。
func (a *App) handleSubmitFeedback(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeFail(w, http.StatusMethodNotAllowed, 4050, "仅支持 POST")
		return
	}
	uid := uidFrom(r.Context())
	if uid <= 0 {
		writeFail(w, http.StatusUnauthorized, 4010, "请先登录仙籍再呈报")
		return
	}
	var req struct {
		Category   string `json:"category"`
		Content    string `json:"content"`
		AppVersion string `json:"app_version"`
		PatchRev   int    `json:"patch_rev"`
		Platform   string `json:"platform"`
		RealmName  string `json:"realm_name"`
	}
	if err := decodeJSON(w, r, requestJSONLimit, &req); err != nil {
		writeFail(w, http.StatusBadRequest, 4000, "呈报格式不正确")
		return
	}
	switch strings.TrimSpace(req.Category) {
	case "bug", "suggestion", "other":
		req.Category = strings.TrimSpace(req.Category)
	default:
		writeFail(w, http.StatusBadRequest, 4020, "呈报类型不正确")
		return
	}
	content := strings.TrimSpace(req.Content)
	runes := utf8.RuneCountInString(content)
	if runes < 5 || runes > 500 {
		writeFail(w, http.StatusBadRequest, 4021, "呈报内容需为 5 至 500 字")
		return
	}
	req.AppVersion = trimFeedbackField(req.AppVersion, 40)
	req.Platform = trimFeedbackField(req.Platform, 40)
	req.RealmName = trimFeedbackField(req.RealmName, 40)

	now := time.Now().UTC()
	var lastRaw string
	if err := a.db.QueryRow(
		`SELECT created_at FROM feedbacks WHERE uid = ? ORDER BY id DESC LIMIT 1`, uid,
	).Scan(&lastRaw); err == nil && lastRaw != "" {
		if last, err := time.Parse(time.RFC3339, lastRaw); err == nil &&
			now.Sub(last) < feedbackSubmitCooldown {
			writeFail(w, http.StatusTooManyRequests, 4290,
				"道友刚呈报过，请先歇息一息（60 秒）再提新函")
			return
		}
	}
	username := ""
	_ = a.db.QueryRow(`SELECT username FROM users WHERE id = ?`, uid).Scan(&username)
	createdAt := now.Format(time.RFC3339)
	res, err := a.db.Exec(`INSERT INTO feedbacks
		(uid, username, category, content, app_version, patch_rev, platform, realm_name, status, created_at)
		VALUES (?, ?, ?, ?, ?, ?, ?, ?, 'open', ?)`,
		uid, username, req.Category, content, req.AppVersion, req.PatchRev,
		req.Platform, req.RealmName, createdAt)
	if err != nil {
		writeFail(w, http.StatusInternalServerError, 5021, "呈报未能送达，请稍后再试")
		return
	}
	id, _ := res.LastInsertId()
	writeOK(w, map[string]any{"id": id, "created_at": createdAt})
}

func trimFeedbackField(value string, maxRunes int) string {
	value = strings.TrimSpace(value)
	if utf8.RuneCountInString(value) <= maxRunes {
		return value
	}
	runes := []rune(value)
	return string(runes[:maxRunes])
}

// handleAdminFeedbacks GET：按状态筛选，按 id 倒序返回最近 200 条。
func (a *App) handleAdminFeedbacks(w http.ResponseWriter, r *http.Request) {
	if !a.requireAdmin(w, r) {
		return
	}
	if r.Method != http.MethodGet {
		writeFail(w, http.StatusMethodNotAllowed, 4050, "仅支持 GET")
		return
	}
	status := strings.TrimSpace(r.URL.Query().Get("status"))
	switch status {
	case "", "all":
		status = "all"
	case "open", "resolved":
	default:
		writeFail(w, http.StatusBadRequest, 4022, "状态仅支持 all / open / resolved")
		return
	}
	query := `SELECT id, uid, username, category, content, app_version, patch_rev,
		platform, realm_name, status, created_at FROM feedbacks`
	args := []any{}
	if status != "all" {
		query += ` WHERE status = ?`
		args = append(args, status)
	}
	query += ` ORDER BY id DESC LIMIT 200`
	rows, err := a.db.Query(query, args...)
	if err != nil {
		writeFail(w, http.StatusInternalServerError, 5022, "读取反馈失败")
		return
	}
	defer rows.Close()
	items := make([]feedbackRow, 0, 32)
	for rows.Next() {
		var item feedbackRow
		if err := rows.Scan(&item.ID, &item.UID, &item.Username, &item.Category,
			&item.Content, &item.AppVersion, &item.PatchRev, &item.Platform,
			&item.RealmName, &item.Status, &item.CreatedAt); err != nil {
			writeFail(w, http.StatusInternalServerError, 5023, "反馈数据异常")
			return
		}
		items = append(items, item)
	}
	writeOK(w, map[string]any{"feedbacks": items})
}

// handleAdminFeedbackStatus POST：设置指定反馈为 open / resolved。
func (a *App) handleAdminFeedbackStatus(w http.ResponseWriter, r *http.Request) {
	if !a.requireAdmin(w, r) {
		return
	}
	if r.Method != http.MethodPost {
		writeFail(w, http.StatusMethodNotAllowed, 4050, "仅支持 POST")
		return
	}
	var req struct {
		ID     int64  `json:"id"`
		Status string `json:"status"`
	}
	if err := decodeJSON(w, r, requestJSONLimit, &req); err != nil {
		writeFail(w, http.StatusBadRequest, 4000, "请求体格式不正确")
		return
	}
	if req.ID <= 0 || (req.Status != "open" && req.Status != "resolved") {
		writeFail(w, http.StatusBadRequest, 4023, "反馈编号或状态不正确")
		return
	}
	res, err := a.db.Exec(`UPDATE feedbacks SET status = ? WHERE id = ?`, req.Status, req.ID)
	if err != nil {
		writeFail(w, http.StatusInternalServerError, 5024, "更新反馈状态失败")
		return
	}
	if affected, _ := res.RowsAffected(); affected == 0 {
		writeFail(w, http.StatusNotFound, 4044, "未找到该反馈")
		return
	}
	writeOK(w, map[string]any{"id": req.ID, "status": req.Status})
}

// handleAdminFeedbackDelete POST：删除指定反馈。
func (a *App) handleAdminFeedbackDelete(w http.ResponseWriter, r *http.Request) {
	if !a.requireAdmin(w, r) {
		return
	}
	if r.Method != http.MethodPost {
		writeFail(w, http.StatusMethodNotAllowed, 4050, "仅支持 POST")
		return
	}
	var req struct {
		ID int64 `json:"id"`
	}
	if err := decodeJSON(w, r, requestJSONLimit, &req); err != nil {
		writeFail(w, http.StatusBadRequest, 4000, "请求体格式不正确")
		return
	}
	if req.ID <= 0 {
		writeFail(w, http.StatusBadRequest, 4024, "反馈编号不正确")
		return
	}
	res, err := a.db.Exec(`DELETE FROM feedbacks WHERE id = ?`, req.ID)
	if err != nil {
		writeFail(w, http.StatusInternalServerError, 5025, "删除反馈失败")
		return
	}
	if affected, _ := res.RowsAffected(); affected == 0 {
		writeFail(w, http.StatusNotFound, 4045, "未找到该反馈")
		return
	}
	writeOK(w, map[string]any{"id": req.ID})
}
