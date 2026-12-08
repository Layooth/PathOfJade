package main

import (
	"bytes"
	"compress/gzip"
	"context"
	"encoding/base64"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func newJSONReader(value any) io.ReadCloser {
	raw, _ := json.Marshal(value)
	return io.NopCloser(bytes.NewReader(raw))
}

func gzipSavePayload(t *testing.T, payload map[string]any) []byte {
	t.Helper()
	raw, err := json.Marshal(payload)
	if err != nil {
		t.Fatal(err)
	}
	var out bytes.Buffer
	zw := gzip.NewWriter(&out)
	if _, err := zw.Write(raw); err != nil {
		t.Fatal(err)
	}
	if err := zw.Close(); err != nil {
		t.Fatal(err)
	}
	return out.Bytes()
}

func newAntiCheatApp(t *testing.T) *App {
	t.Helper()
	db, err := openDB(filepath.Join(t.TempDir(), "test.db"))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = db.Close() })
	now := time.Now().Unix()
	_, err = db.Exec(`INSERT INTO users(id, username, password_hash, is_guest, created_at, last_seen_at)
		VALUES(7,'测试道友','hash',0,?,?)`, now, now)
	if err != nil {
		t.Fatal(err)
	}
	return &App{db: db, adminKey: "test-admin", dataDir: t.TempDir(), patchesDir: t.TempDir()}
}

func authCtx(method, path string, uid int64) *http.Request {
	req := httptest.NewRequest(method, path, nil)
	return req.WithContext(context.WithValue(req.Context(), ctxUIDKey, uid))
}

func TestSaveUploadUsesPayloadTruth(t *testing.T) {
	app := newAntiCheatApp(t)
	payload := gzipSavePayload(t, map[string]any{
		"exp_curve_version": 4,
		"saved_at":          float64(time.Now().Unix()),
		"state": map[string]any{
			"realm_id":            "great_late",
			"cultivation_xp":      123456.0,
			"tower_highest_floor": 42,
			"inventory":           map[string]any{"item_spirit_stone": 15998400.0},
			"equip_temper_levels": map[string]any{"weapon": 10},
			"skill_xp":            map[string]any{"herbalism": 100000.0},
		},
	})
	req := authCtx(http.MethodPost, "/api/save/upload", 7)
	req.Header.Set("Content-Type", "application/json")
	req.Body = newJSONReader(map[string]any{
		"base_rev":         0,
		"force":            true,
		"realm_name":       "大乘后期",
		"spirit_stones":    "1",
		"play_seconds":     100,
		"realm_order":      0,
		"cultivation_xp":   1,
		"tower_floor":      999,
		"payload_gzip_b64": base64.StdEncoding.EncodeToString(payload),
	})
	rec := httptest.NewRecorder()
	app.handleSaveUpload(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("upload status=%d body=%s", rec.Code, rec.Body.String())
	}
	var order, tower int64
	var stones string
	if err := app.db.QueryRow(`SELECT realm_order, tower_floor, spirit_stones
		FROM cloud_saves WHERE user_id=7`).Scan(&order, &tower, &stones); err != nil {
		t.Fatal(err)
	}
	if order != 29 || tower != 42 || stones != "1599.84万" {
		t.Fatalf("payload truth order=%d tower=%d stones=%s", order, tower, stones)
	}
}

func TestHardAuditBansAndUnbanRestoresLeaderboard(t *testing.T) {
	app := newAntiCheatApp(t)
	payload := gzipSavePayload(t, map[string]any{
		"exp_curve_version": 4,
		"state": map[string]any{
			"realm_id":            "qi_1",
			"tower_highest_floor": 166,
			"inventory":           map[string]any{"item_spirit_stone": 1000000000000001.0},
			"equip_temper_levels": map[string]any{"weapon": 51},
			"skill_xp":            map[string]any{"herbalism": 1000000000000000.0},
		},
	})
	req := authCtx(http.MethodPost, "/api/save/upload", 7)
	req.Header.Set("Content-Type", "application/json")
	req.Body = newJSONReader(map[string]any{
		"base_rev":         0,
		"force":            true,
		"realm_name":       "炼气一层",
		"spirit_stones":    "1",
		"play_seconds":     1,
		"realm_order":      1,
		"cultivation_xp":   1,
		"tower_floor":      1,
		"payload_gzip_b64": base64.StdEncoding.EncodeToString(payload),
	})
	rec := httptest.NewRecorder()
	app.handleSaveUpload(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("audit should not reject upload: status=%d body=%s", rec.Code, rec.Body.String())
	}
	var banned int
	var reason, at string
	if err := app.db.QueryRow(`SELECT leaderboard_banned, suspicious_reason, suspicious_at
		FROM users WHERE id=7`).Scan(&banned, &reason, &at); err != nil {
		t.Fatal(err)
	}
	if banned != 1 || !strings.Contains(reason, "tower_floor=166") ||
		!strings.Contains(reason, "temper=51") || !strings.Contains(reason, "skill=150") ||
		!strings.Contains(reason, "stones=") {
		t.Fatalf("hard audit banned=%d reason=%s at=%s", banned, reason, at)
	}
	entries := app.queryLeaderboard("realm", 10)
	if len(entries) != 0 {
		t.Fatalf("banned player still on leaderboard")
	}

	banReq := httptest.NewRequest(http.MethodPost, "/api/admin/users/leaderboard_ban",
		newJSONReader(map[string]any{"uid": 7, "banned": false, "clear_suspicious": true}))
	banReq.Header.Set("X-Admin-Key", "test-admin")
	banRec := httptest.NewRecorder()
	app.handleAdminLeaderboardBan(banRec, banReq)
	if banRec.Code != http.StatusOK {
		t.Fatalf("unban status=%d body=%s", banRec.Code, banRec.Body.String())
	}
	if err := app.db.QueryRow(`SELECT leaderboard_banned, suspicious_reason
		FROM users WHERE id=7`).Scan(&banned, &reason); err != nil || banned != 0 || reason != "" {
		t.Fatalf("unban failed banned=%d reason=%s err=%v", banned, reason, err)
	}
	entries = app.queryLeaderboard("realm", 10)
	if len(entries) != 1 || entries[0].UID != 7 || entries[0].Rank != 1 {
		t.Fatalf("unbanned player missing from leaderboard entries=%+v", entries)
	}
}

func TestServerTimeReturned(t *testing.T) {
	app := newAntiCheatApp(t)
	now := time.Now().Unix()

	ping := httptest.NewRecorder()
	app.handlePing(ping, authCtx(http.MethodPost, "/api/ping", 7))
	if ping.Code != http.StatusOK {
		t.Fatalf("ping status=%d", ping.Code)
	}
	var pingData map[string]any
	_ = json.Unmarshal(ping.Body.Bytes(), &pingData)
	data, _ := pingData["data"].(map[string]any)
	serverTime := int64(data["server_time"].(float64))
	if serverTime < now-5 || serverTime > now+5 {
		t.Fatalf("ping server_time=%d now=%d", serverTime, now)
	}

	meta := httptest.NewRecorder()
	app.handleSaveMeta(meta, authCtx(http.MethodGet, "/api/save/meta", 7))
	var metaData map[string]any
	_ = json.Unmarshal(meta.Body.Bytes(), &metaData)
	data, _ = metaData["data"].(map[string]any)
	metaTime := int64(data["server_time"].(float64))
	if metaTime < now-5 || metaTime > now+5 {
		t.Fatalf("meta server_time=%d now=%d", metaTime, now)
	}
}
