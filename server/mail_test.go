package main

import (
	"database/sql"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"testing"
	"time"
)

func newMailTestApp(t *testing.T) *App {
	t.Helper()
	db, err := openDB(filepath.Join(t.TempDir(), "mail.db"))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = db.Close() })
	now := time.Now().Unix()
	if _, err := db.Exec(`INSERT INTO users(id, username, password_hash, is_guest, created_at, last_seen_at)
		VALUES(7, '传书道友', 'hash', 0, ?, ?)`, now, now); err != nil {
		t.Fatal(err)
	}
	return &App{db: db, adminKey: "test-admin", dataDir: t.TempDir(), patchesDir: t.TempDir()}
}

func TestMailAlliancePointsListAndClaim(t *testing.T) {
	app := newMailTestApp(t)
	now := time.Now().Unix()
	res, err := app.db.Exec(`INSERT INTO mails(target_uid, title, body, spirit_stones,
		alliance_points, items_json, created_at, expires_at)
		VALUES(0, '贡献传书', '正文', 12, 35, '[]', ?, 0)`, now)
	if err != nil {
		t.Fatal(err)
	}
	mailID, _ := res.LastInsertId()

	listRec := httptest.NewRecorder()
	app.handleMailList(listRec, authCtx(http.MethodGet, "/api/mail/list", 7))
	if listRec.Code != http.StatusOK {
		t.Fatalf("list status=%d body=%s", listRec.Code, listRec.Body.String())
	}
	var listBody map[string]any
	if err := json.Unmarshal(listRec.Body.Bytes(), &listBody); err != nil {
		t.Fatal(err)
	}
	data, _ := listBody["data"].(map[string]any)
	mails, _ := data["mails"].([]any)
	if len(mails) != 1 {
		t.Fatalf("mails=%v", mails)
	}
	first, _ := mails[0].(map[string]any)
	if int64(first["alliance_points"].(float64)) != 35 ||
		int64(first["spirit_stones"].(float64)) != 12 {
		t.Fatalf("mail payload=%v", first)
	}

	claimReq := authCtx(http.MethodPost, "/api/mail/claim", 7)
	claimReq.Header.Set("Content-Type", "application/json")
	claimReq.Body = newJSONReader(map[string]any{"mail_id": mailID})
	claimRec := httptest.NewRecorder()
	app.handleMailClaim(claimRec, claimReq)
	if claimRec.Code != http.StatusOK {
		t.Fatalf("claim status=%d body=%s", claimRec.Code, claimRec.Body.String())
	}
	var claimBody map[string]any
	if err := json.Unmarshal(claimRec.Body.Bytes(), &claimBody); err != nil {
		t.Fatal(err)
	}
	claimData, _ := claimBody["data"].(map[string]any)
	if int64(claimData["alliance_points"].(float64)) != 35 {
		t.Fatalf("claim alliance_points=%v", claimData)
	}

	againReq := authCtx(http.MethodPost, "/api/mail/claim", 7)
	againReq.Header.Set("Content-Type", "application/json")
	againReq.Body = newJSONReader(map[string]any{"mail_id": mailID})
	againRec := httptest.NewRecorder()
	app.handleMailClaim(againRec, againReq)
	if againRec.Code == http.StatusOK {
		t.Fatalf("duplicate claim should fail: %s", againRec.Body.String())
	}
	var claims int
	if err := app.db.QueryRow(`SELECT COUNT(*) FROM mail_claims WHERE mail_id=? AND uid=7`,
		mailID).Scan(&claims); err != nil || claims != 1 {
		t.Fatalf("claims=%d err=%v", claims, err)
	}
}

func TestAdminMailAlliancePointsCreateAndList(t *testing.T) {
	app := newMailTestApp(t)
	req := httptest.NewRequest(http.MethodPost, "/api/admin/mails",
		newJSONReader(map[string]any{
			"target_uid":      0,
			"title":           "仙盟贡献赏",
			"body":            "贡献与灵石同发",
			"spirit_stones":   8,
			"alliance_points": 42,
			"items":           []map[string]any{{"id": "item_qingye", "count": 3}},
			"expire_days":     1,
		}))
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("X-Admin-Key", "test-admin")
	rec := httptest.NewRecorder()
	app.handleAdminMails(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("create status=%d body=%s", rec.Code, rec.Body.String())
	}

	var points int64
	if err := app.db.QueryRow(`SELECT alliance_points FROM mails ORDER BY id DESC LIMIT 1`).
		Scan(&points); err != nil || points != 42 {
		t.Fatalf("stored points=%d err=%v", points, err)
	}

	listReq := httptest.NewRequest(http.MethodGet, "/api/admin/mails", nil)
	listReq.Header.Set("X-Admin-Key", "test-admin")
	listRec := httptest.NewRecorder()
	app.handleAdminMails(listRec, listReq)
	if listRec.Code != http.StatusOK {
		t.Fatalf("admin list status=%d body=%s", listRec.Code, listRec.Body.String())
	}
	if !json.Valid(listRec.Body.Bytes()) {
		t.Fatalf("admin list invalid json: %s", listRec.Body.String())
	}
	var listBody map[string]any
	_ = json.Unmarshal(listRec.Body.Bytes(), &listBody)
	data, _ := listBody["data"].(map[string]any)
	mails, _ := data["mails"].([]any)
	if len(mails) != 1 {
		t.Fatalf("admin mails=%v", mails)
	}
	first, _ := mails[0].(map[string]any)
	if int64(first["alliance_points"].(float64)) != 42 {
		t.Fatalf("admin mail payload=%v", first)
	}
}

func TestMailAlliancePointsMigrationFromLegacyTable(t *testing.T) {
	path := filepath.Join(t.TempDir(), "legacy-mail.db")
	legacy, err := sql.Open("sqlite", path)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := legacy.Exec(`CREATE TABLE mails (
		id INTEGER PRIMARY KEY AUTOINCREMENT,
		target_uid INTEGER NOT NULL DEFAULT 0,
		title TEXT NOT NULL,
		body TEXT NOT NULL DEFAULT '',
		spirit_stones INTEGER NOT NULL DEFAULT 0,
		items_json TEXT NOT NULL DEFAULT '[]',
		created_at INTEGER NOT NULL,
		expires_at INTEGER NOT NULL DEFAULT 0
	)`); err != nil {
		t.Fatal(err)
	}
	_ = legacy.Close()

	db, err := openDB(path)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	rows, err := db.Query(`PRAGMA table_info(mails)`)
	if err != nil {
		t.Fatal(err)
	}
	found := false
	for rows.Next() {
		var cid int
		var name, ctype string
		var notnull, pk int
		var dflt any
		if err := rows.Scan(&cid, &name, &ctype, &notnull, &dflt, &pk); err != nil {
			t.Fatal(err)
		}
		if name == "alliance_points" {
			found = true
		}
	}
	rows.Close()
	if !found {
		t.Fatal("alliance_points column missing after migration")
	}
	if _, err := db.Exec(`INSERT INTO mails(target_uid, title, created_at)
		VALUES(0, '旧库传书', ?)`, time.Now().Unix()); err != nil {
		t.Fatal(err)
	}
	var points int64
	if err := db.QueryRow(`SELECT alliance_points FROM mails LIMIT 1`).Scan(&points); err != nil {
		t.Fatal(err)
	}
	if points != 0 {
		t.Fatalf("legacy default points=%d", points)
	}
}
