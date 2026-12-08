package main

import (
	"bytes"
	"compress/gzip"
	"encoding/base64"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"testing"
	"time"
)

func TestCloudSaveHistoryMigrationIsIdempotent(t *testing.T) {
	path := filepath.Join(t.TempDir(), "legacy.db")
	db, err := openDB(path)
	if err != nil {
		t.Fatal(err)
	}
	var name string
	if err := db.QueryRow(`SELECT name FROM sqlite_master
		WHERE type='table' AND name='cloud_save_history'`).Scan(&name); err != nil {
		t.Fatalf("history table missing: %v", err)
	}
	if err := db.QueryRow(`SELECT name FROM sqlite_master
		WHERE type='index' AND name='idx_cloud_save_history_user'`).Scan(&name); err != nil {
		t.Fatalf("history index missing: %v", err)
	}
	_ = db.Close()
	db, err = openDB(path)
	if err != nil {
		t.Fatalf("reopen migrated db: %v", err)
	}
	defer db.Close()
	if err := db.QueryRow(`SELECT name FROM sqlite_master
		WHERE type='table' AND name='cloud_save_history'`).Scan(&name); err != nil {
		t.Fatalf("history table missing after reopen: %v", err)
	}
}

func uploadForHistory(t *testing.T, app *App, baseRev int64, force bool,
	playSeconds int64, realmID string, tower int, stones float64) *httptest.ResponseRecorder {
	t.Helper()
	payload := gzipSavePayload(t, map[string]any{
		"saved_at": float64(time.Now().Unix()),
		"state": map[string]any{
			"realm_id":            realmID,
			"cultivation_xp":      12345.0,
			"tower_highest_floor": tower,
			"inventory":           map[string]any{"item_spirit_stone": stones},
			"stats":               map[string]any{"play_seconds": float64(playSeconds)},
			"alliance_points":     7,
		},
	})
	req := authCtx(http.MethodPost, "/api/save/upload", 7)
	req.Header.Set("Content-Type", "application/json")
	req.Body = newJSONReader(map[string]any{
		"base_rev":         baseRev,
		"force":            force,
		"realm_name":       realmNameForOrder(realmOrderForID(realmID)),
		"spirit_stones":    "1",
		"play_seconds":     playSeconds,
		"realm_order":      realmOrderForID(realmID),
		"cultivation_xp":   1,
		"tower_floor":      1,
		"payload_gzip_b64": base64.StdEncoding.EncodeToString(payload),
	})
	rec := httptest.NewRecorder()
	app.handleSaveUpload(rec, req)
	return rec
}

func saveRevFor(t *testing.T, app *App, uid int64) int64 {
	t.Helper()
	var rev int64
	if err := app.db.QueryRow(`SELECT save_rev FROM cloud_saves WHERE user_id=?`, uid).
		Scan(&rev); err != nil {
		t.Fatal(err)
	}
	return rev
}

func decodeAPIEnvelope(t *testing.T, rec *httptest.ResponseRecorder) map[string]any {
	t.Helper()
	var envelope map[string]any
	if err := json.Unmarshal(rec.Body.Bytes(), &envelope); err != nil {
		t.Fatalf("decode envelope: %v body=%s", err, rec.Body.String())
	}
	return envelope
}

func TestSaveUploadRejectsProgressRegression(t *testing.T) {
	app := newAntiCheatApp(t)
	first := uploadForHistory(t, app, 0, true, 1200, "great_late", 42, 10000)
	if first.Code != http.StatusOK {
		t.Fatalf("seed status=%d body=%s", first.Code, first.Body.String())
	}
	rev := saveRevFor(t, app, 7)

	// 境界倒退
	rec := uploadForHistory(t, app, rev, false, 1200, "qi_1", 42, 10000)
	if rec.Code != http.StatusConflict {
		t.Fatalf("realm regression status=%d body=%s", rec.Code, rec.Body.String())
	}
	env := decodeAPIEnvelope(t, rec)
	if int(env["code"].(float64)) != 4093 {
		t.Fatalf("realm regression code=%v", env["code"])
	}
	data, _ := env["data"].(map[string]any)
	if int(data["realm_order"].(float64)) != 29 {
		t.Fatalf("409 missing latest realm_order: %v", data)
	}
	if got := saveRevFor(t, app, 7); got != rev {
		t.Fatalf("rejected upload changed rev=%d want=%d", got, rev)
	}
	var historyCount int
	if err := app.db.QueryRow(`SELECT COUNT(*) FROM cloud_save_history WHERE user_id=7`).
		Scan(&historyCount); err != nil {
		t.Fatal(err)
	}
	if historyCount != 0 {
		t.Fatalf("rejected upload wrote history=%d", historyCount)
	}

	// 修行时长倒退 5 分钟以上
	rec = uploadForHistory(t, app, rev, false, 600, "great_late", 42, 10000)
	if rec.Code != http.StatusConflict {
		t.Fatalf("play regression status=%d body=%s", rec.Code, rec.Body.String())
	}
}

func TestSaveOverwriteKeepsFifteenHistorySnapshots(t *testing.T) {
	app := newAntiCheatApp(t)
	rec := uploadForHistory(t, app, 0, true, 1000, "great_late", 42, 10000)
	if rec.Code != http.StatusOK {
		t.Fatalf("seed status=%d body=%s", rec.Code, rec.Body.String())
	}
	for i := 0; i < 16; i++ {
		rev := saveRevFor(t, app, 7)
		rec = uploadForHistory(t, app, rev, false, int64(2000+i), "great_late", 42,
			float64(20000+i))
		if rec.Code != http.StatusOK {
			t.Fatalf("overwrite %d status=%d body=%s", i, rec.Code, rec.Body.String())
		}
	}
	var count int
	if err := app.db.QueryRow(`SELECT COUNT(*) FROM cloud_save_history WHERE user_id=7`).
		Scan(&count); err != nil {
		t.Fatal(err)
	}
	if count != cloudSaveHistoryLimit {
		t.Fatalf("history count=%d want=%d", count, cloudSaveHistoryLimit)
	}
	var reason string
	var payload []byte
	if err := app.db.QueryRow(`SELECT backup_reason, payload FROM cloud_save_history
		WHERE user_id=7 ORDER BY id DESC LIMIT 1`).Scan(&reason, &payload); err != nil {
		t.Fatal(err)
	}
	if reason != "overwrite" {
		t.Fatalf("history reason=%s", reason)
	}
	zr, err := gzip.NewReader(bytes.NewReader(payload))
	if err != nil {
		t.Fatal(err)
	}
	raw, err := io.ReadAll(zr)
	_ = zr.Close()
	if err != nil || !json.Valid(raw) {
		t.Fatalf("history payload invalid err=%v", err)
	}
}

func TestForceOverwriteSnapshotsEvenOnRegression(t *testing.T) {
	app := newAntiCheatApp(t)
	if rec := uploadForHistory(t, app, 0, true, 2000, "great_late", 40, 10000); rec.Code != http.StatusOK {
		t.Fatalf("seed status=%d body=%s", rec.Code, rec.Body.String())
	}
	rec := uploadForHistory(t, app, saveRevFor(t, app, 7), true, 10, "qi_1", 0, 1)
	if rec.Code != http.StatusOK {
		t.Fatalf("force overwrite status=%d body=%s", rec.Code, rec.Body.String())
	}
	var reason string
	if err := app.db.QueryRow(`SELECT backup_reason FROM cloud_save_history
		WHERE user_id=7 ORDER BY id DESC LIMIT 1`).Scan(&reason); err != nil {
		t.Fatal(err)
	}
	if reason != "force_overwrite" {
		t.Fatalf("force backup reason=%s", reason)
	}
}

func TestAdminSaveGetQuickUpdateAndDownload(t *testing.T) {
	app := newAntiCheatApp(t)
	rec := uploadForHistory(t, app, 0, true, 1000, "qi_2", 3, 1000)
	if rec.Code != http.StatusOK {
		t.Fatalf("seed status=%d body=%s", rec.Code, rec.Body.String())
	}
	before := saveRevFor(t, app, 7)

	getReq := httptest.NewRequest(http.MethodGet, "/api/admin/users/7/save", nil)
	getReq.Header.Set("X-Admin-Key", "test-admin")
	getRec := httptest.NewRecorder()
	app.handleAdminUserByPath(getRec, getReq)
	if getRec.Code != http.StatusOK {
		t.Fatalf("admin get status=%d body=%s", getRec.Code, getRec.Body.String())
	}
	env := decodeAPIEnvelope(t, getRec)
	data, _ := env["data"].(map[string]any)
	if _, ok := data["save_json"].(string); !ok {
		t.Fatalf("admin get missing save_json: %v", data)
	}
	if len(data["realm_options"].([]any)) != 31 {
		t.Fatalf("admin get realm options=%v", data["realm_options"])
	}

	quickReq := httptest.NewRequest(http.MethodPost, "/api/admin/users/7/save",
		newJSONReader(map[string]any{"quick": map[string]any{
			"realm_order":     9,
			"cultivation_xp":  2222,
			"spirit_stones":   "2.5万",
			"alliance_points": 88,
			"tower_floor":     12,
			"play_seconds":    3456,
		}}))
	quickReq.Header.Set("X-Admin-Key", "test-admin")
	quickRec := httptest.NewRecorder()
	app.handleAdminUserByPath(quickRec, quickReq)
	if quickRec.Code != http.StatusOK {
		t.Fatalf("admin quick status=%d body=%s", quickRec.Code, quickRec.Body.String())
	}
	after := saveRevFor(t, app, 7)
	if after != before+1 {
		t.Fatalf("admin quick rev=%d want=%d", after, before+1)
	}
	var realmName, stones string
	var play int64
	var tower int
	if err := app.db.QueryRow(`SELECT realm_name, spirit_stones, play_seconds, tower_floor
		FROM cloud_saves WHERE user_id=7`).Scan(&realmName, &stones, &play, &tower); err != nil {
		t.Fatal(err)
	}
	if realmName != "筑基初期" || stones != "2.5万" || play != 3456 || tower != 12 {
		t.Fatalf("admin quick summary realm=%s stones=%s play=%d tower=%d",
			realmName, stones, play, tower)
	}
	var historyCount int
	if err := app.db.QueryRow(`SELECT COUNT(*) FROM cloud_save_history
		WHERE user_id=7 AND backup_reason='admin_update'`).Scan(&historyCount); err != nil {
		t.Fatal(err)
	}
	if historyCount != 1 {
		t.Fatalf("admin update history=%d", historyCount)
	}

	dlReq := authCtx(http.MethodGet, "/api/save/download", 7)
	dlRec := httptest.NewRecorder()
	app.handleSaveDownload(dlRec, dlReq)
	if dlRec.Code != http.StatusOK {
		t.Fatalf("download status=%d body=%s", dlRec.Code, dlRec.Body.String())
	}
	dlEnv := decodeAPIEnvelope(t, dlRec)
	dlData, _ := dlEnv["data"].(map[string]any)
	rawGzip, err := base64.StdEncoding.DecodeString(dlData["payload_gzip_b64"].(string))
	if err != nil {
		t.Fatal(err)
	}
	zr, err := gzip.NewReader(bytes.NewReader(rawGzip))
	if err != nil {
		t.Fatal(err)
	}
	raw, err := io.ReadAll(zr)
	_ = zr.Close()
	if err != nil {
		t.Fatal(err)
	}
	var save map[string]any
	if err := json.Unmarshal(raw, &save); err != nil {
		t.Fatal(err)
	}
	state, _ := save["state"].(map[string]any)
	if state["realm_id"] != "foundation_early" {
		t.Fatalf("downloaded realm_id=%v", state["realm_id"])
	}
	inventory, _ := state["inventory"].(map[string]any)
	if inventory["item_spirit_stone"].(float64) != 25000 {
		t.Fatalf("downloaded stones=%v", inventory["item_spirit_stone"])
	}
}

func TestAdminSaveAcceptsFullJSON(t *testing.T) {
	app := newAntiCheatApp(t)
	if rec := uploadForHistory(t, app, 0, true, 1000, "qi_2", 3, 1000); rec.Code != http.StatusOK {
		t.Fatalf("seed status=%d body=%s", rec.Code, rec.Body.String())
	}
	getReq := httptest.NewRequest(http.MethodGet, "/api/admin/users/7/save", nil)
	getReq.Header.Set("X-Admin-Key", "test-admin")
	getRec := httptest.NewRecorder()
	app.handleAdminUserByPath(getRec, getReq)
	if getRec.Code != http.StatusOK {
		t.Fatalf("admin get status=%d body=%s", getRec.Code, getRec.Body.String())
	}
	env := decodeAPIEnvelope(t, getRec)
	data, _ := env["data"].(map[string]any)
	var save map[string]any
	if err := json.Unmarshal([]byte(data["save_json"].(string)), &save); err != nil {
		t.Fatal(err)
	}
	state, _ := save["state"].(map[string]any)
	state["realm_id"] = "great_late"
	state["cultivation_xp"] = 777777
	state["tower_highest_floor"] = 33
	inventory, _ := state["inventory"].(map[string]any)
	inventory["item_spirit_stone"] = 250000
	stats, _ := state["stats"].(map[string]any)
	stats["play_seconds"] = 9999
	raw, err := json.Marshal(save)
	if err != nil {
		t.Fatal(err)
	}
	before := saveRevFor(t, app, 7)
	postReq := httptest.NewRequest(http.MethodPost, "/api/admin/users/7/save",
		newJSONReader(map[string]any{"save_json": string(raw)}))
	postReq.Header.Set("X-Admin-Key", "test-admin")
	postRec := httptest.NewRecorder()
	app.handleAdminUserByPath(postRec, postReq)
	if postRec.Code != http.StatusOK {
		t.Fatalf("admin full json status=%d body=%s", postRec.Code, postRec.Body.String())
	}
	if got := saveRevFor(t, app, 7); got != before+1 {
		t.Fatalf("admin full json rev=%d want=%d", got, before+1)
	}
	var realmOrder, tower int
	var stones string
	var play int64
	if err := app.db.QueryRow(`SELECT realm_order, tower_floor, spirit_stones, play_seconds
		FROM cloud_saves WHERE user_id=7`).Scan(&realmOrder, &tower, &stones, &play); err != nil {
		t.Fatal(err)
	}
	if realmOrder != 29 || tower != 33 || stones != "25万" || play != 9999 {
		t.Fatalf("admin full json summary order=%d tower=%d stones=%s play=%d",
			realmOrder, tower, stones, play)
	}
}

func TestAdminSaveRollbackRestoresSnapshot(t *testing.T) {
	app := newAntiCheatApp(t)
	if rec := uploadForHistory(t, app, 0, true, 1000, "qi_2", 3, 1000); rec.Code != http.StatusOK {
		t.Fatalf("seed status=%d body=%s", rec.Code, rec.Body.String())
	}
	rev := saveRevFor(t, app, 7)
	if rec := uploadForHistory(t, app, rev, false, 2000, "foundation_early", 8, 2000); rec.Code != http.StatusOK {
		t.Fatalf("overwrite status=%d body=%s", rec.Code, rec.Body.String())
	}
	var historyID int64
	if err := app.db.QueryRow(`SELECT id FROM cloud_save_history WHERE user_id=7
		ORDER BY id ASC LIMIT 1`).Scan(&historyID); err != nil {
		t.Fatal(err)
	}
	beforeRollback := saveRevFor(t, app, 7)

	req := httptest.NewRequest(http.MethodPost, "/api/admin/users/7/save/rollback",
		newJSONReader(map[string]any{"history_id": historyID}))
	req.Header.Set("X-Admin-Key", "test-admin")
	rec := httptest.NewRecorder()
	app.handleAdminUserByPath(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("rollback status=%d body=%s", rec.Code, rec.Body.String())
	}
	if got := saveRevFor(t, app, 7); got != beforeRollback+1 {
		t.Fatalf("rollback rev=%d want=%d", got, beforeRollback+1)
	}
	var realmName string
	var play int64
	if err := app.db.QueryRow(`SELECT realm_name, play_seconds FROM cloud_saves
		WHERE user_id=7`).Scan(&realmName, &play); err != nil {
		t.Fatal(err)
	}
	if realmName != "炼气二层" || play != 1000 {
		t.Fatalf("rollback summary realm=%s play=%d", realmName, play)
	}
	var beforeRollbackHistory int
	if err := app.db.QueryRow(`SELECT COUNT(*) FROM cloud_save_history
		WHERE user_id=7 AND backup_reason='before_rollback'`).Scan(&beforeRollbackHistory); err != nil {
		t.Fatal(err)
	}
	if beforeRollbackHistory != 1 {
		t.Fatalf("before_rollback history=%d", beforeRollbackHistory)
	}
}
