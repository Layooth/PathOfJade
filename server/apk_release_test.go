package main

import (
	"bytes"
	"encoding/json"
	"mime/multipart"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func newAPKApp(t *testing.T) *App {
	t.Helper()
	base := t.TempDir()
	releases := filepath.Join(base, "releases")
	if err := os.MkdirAll(releases, 0o755); err != nil {
		t.Fatal(err)
	}
	return &App{adminKey: "test-admin", dataDir: base, releasesDir: releases}
}

func publishAPKRequest(t *testing.T, app *App, version, notes string, force bool, content []byte) *httptest.ResponseRecorder {
	t.Helper()
	var body bytes.Buffer
	w := multipart.NewWriter(&body)
	part, err := w.CreateFormFile("file", "test-release.apk")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := part.Write(content); err != nil {
		t.Fatal(err)
	}
	_ = w.WriteField("version", version)
	_ = w.WriteField("notes", notes)
	_ = w.WriteField("force", boolString(force))
	if err := w.Close(); err != nil {
		t.Fatal(err)
	}
	req := httptest.NewRequest(http.MethodPost, "/api/admin/publish_apk", &body)
	req.Header.Set("Content-Type", w.FormDataContentType())
	req.Header.Set("X-Admin-Key", app.adminKey)
	rec := httptest.NewRecorder()
	app.handlePublishAPK(rec, req)
	return rec
}

func boolString(v bool) string {
	if v {
		return "true"
	}
	return "false"
}

func versionEnvelope(t *testing.T, app *App) struct {
	Code int `json:"code"`
	Data struct {
		LatestPatchRev int          `json:"latest_patch_rev"`
		Patches        []PatchEntry `json:"patches"`
		LatestAPK      *ApkRelease  `json:"latest_apk"`
	} `json:"data"`
} {
	t.Helper()
	rec := httptest.NewRecorder()
	app.handleVersion(rec, httptest.NewRequest(http.MethodGet, "/api/version?patch_rev=0", nil))
	if rec.Code != http.StatusOK {
		t.Fatalf("version status=%d body=%s", rec.Code, rec.Body.String())
	}
	var env struct {
		Code int `json:"code"`
		Data struct {
			LatestPatchRev int          `json:"latest_patch_rev"`
			Patches        []PatchEntry `json:"patches"`
			LatestAPK      *ApkRelease  `json:"latest_apk"`
		} `json:"data"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &env); err != nil {
		t.Fatal(err)
	}
	return env
}

func TestAPKPublishVersionDownloadAndDelete(t *testing.T) {
	app := newAPKApp(t)
	apkBytes := []byte("fake-apk-content-for-release-test")
	notes := "1. 新增整包检测\n2. 覆盖安装保留进度"
	rec := publishAPKRequest(t, app, "1.0.3", notes, true, apkBytes)
	if rec.Code != http.StatusOK {
		t.Fatalf("publish status=%d body=%s", rec.Code, rec.Body.String())
	}
	var published ApkRelease
	if err := json.Unmarshal(rec.Body.Bytes(), &struct {
		Data *ApkRelease `json:"data"`
	}{Data: &published}); err != nil {
		t.Fatal(err)
	}

	env := versionEnvelope(t, app)
	if env.Code != 0 || env.Data.LatestPatchRev != 0 || env.Data.Patches == nil {
		t.Fatalf("version envelope lost original fields: %+v", env.Data)
	}
	if env.Data.LatestAPK == nil {
		t.Fatal("latest_apk missing")
	}
	if env.Data.LatestAPK.Version != "1.0.3" || env.Data.LatestAPK.Filename != "PathOfJade_v1.0.3.apk" {
		t.Fatalf("unexpected release: %+v", *env.Data.LatestAPK)
	}
	if env.Data.LatestAPK.Notes != notes {
		t.Fatalf("notes newline lost: %q", env.Data.LatestAPK.Notes)
	}
	if !env.Data.LatestAPK.Force || env.Data.LatestAPK.Size != int64(len(apkBytes)) || env.Data.LatestAPK.SHA256 == "" {
		t.Fatalf("unexpected release meta: %+v", *env.Data.LatestAPK)
	}

	dl := httptest.NewRecorder()
	app.handleReleaseFile(dl, httptest.NewRequest(http.MethodGet, "/releases/PathOfJade_v1.0.3.apk", nil))
	if dl.Code != http.StatusOK {
		t.Fatalf("download status=%d", dl.Code)
	}
	if dl.Header().Get("Content-Type") != "application/vnd.android.package-archive" {
		t.Fatalf("content-type=%s", dl.Header().Get("Content-Type"))
	}
	if !strings.Contains(dl.Header().Get("Content-Disposition"), "PathOfJade_v1.0.3.apk") {
		t.Fatalf("content-disposition=%s", dl.Header().Get("Content-Disposition"))
	}
	if !bytes.Equal(dl.Body.Bytes(), apkBytes) {
		t.Fatalf("download body mismatch")
	}

	rangeRec := httptest.NewRecorder()
	rangeReq := httptest.NewRequest(http.MethodGet, "/releases/PathOfJade_v1.0.3.apk", nil)
	rangeReq.Header.Set("Range", "bytes=0-3")
	app.handleReleaseFile(rangeRec, rangeReq)
	if rangeRec.Code != http.StatusPartialContent {
		t.Fatalf("range status=%d", rangeRec.Code)
	}

	del := httptest.NewRecorder()
	delReq := httptest.NewRequest(http.MethodPost, "/api/admin/apk/delete", nil)
	delReq.Header.Set("X-Admin-Key", app.adminKey)
	app.handleAdminAPKDelete(del, delReq)
	if del.Code != http.StatusOK {
		t.Fatalf("delete status=%d body=%s", del.Code, del.Body.String())
	}
	if _, err := os.Stat(filepath.Join(app.releasesDir, "PathOfJade_v1.0.3.apk")); !os.IsNotExist(err) {
		t.Fatalf("apk file not removed: %v", err)
	}
	if env := versionEnvelope(t, app); env.Data.LatestAPK != nil {
		t.Fatalf("latest_apk should be null after delete: %+v", *env.Data.LatestAPK)
	}
}

func TestAPKReleasePathTraversalRejected(t *testing.T) {
	app := newAPKApp(t)
	for _, path := range []string{
		"/releases/../apk_release.json",
		"/releases/sub/PathOfJade_v1.0.3.apk",
		"/releases/PathOfJade_v1.0.3.apk/../x.apk",
	} {
		req := httptest.NewRequest(http.MethodGet, "/releases/", nil)
		req.URL.Path = path
		rec := httptest.NewRecorder()
		app.handleReleaseFile(rec, req)
		if rec.Code != http.StatusNotFound {
			t.Fatalf("path=%s status=%d", path, rec.Code)
		}
	}
}
