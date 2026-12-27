package handler_test

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/m0nstrum/togetherly/server/internal/handler"
	"github.com/m0nstrum/togetherly/server/internal/testutil"
	"github.com/pocketbase/pocketbase/core"
	"github.com/stretchr/testify/require"
)

func TestDeviceSessions(t *testing.T) {
	app := testutil.NewApp(t)
	handler.RememberDevice(app)
	app.OnServe().BindFunc(func(e *core.ServeEvent) error {
		handler.DeviceSessions(e.Router)
		return e.Next()
	})
	user, access := testutil.User(t, app, "rememberme00001")
	request := func(path, token, body string, status int) map[string]any {
		req := httptest.NewRequest(http.MethodPost, "/api/"+path, strings.NewReader(body))
		req.Header.Set("Content-Type", "application/json")
		req.Header.Set("Authorization", token)
		req.Header.Set("X-Remember-Device", "1")
		w := httptest.NewRecorder()
		testutil.Router(t, app).ServeHTTP(w, req)
		require.Equal(t, status, w.Code, w.Body.String())
		var res map[string]any
		if status != 204 {
			require.NoError(t, json.Unmarshal(w.Body.Bytes(), &res))
		}
		return res
	}
	const refresh = "collections/users/auth-refresh"
	const restore = "auth/device/restore"
	const login = "collections/users/auth-with-password"
	const credentials = `{"identity":"rememberme00001@example.org","password":"password123"}`
	code, body := testutil.Do(t, app, "POST", "/api/"+login, "", credentials)
	require.Equal(t, 200, code)
	require.NotContains(t, body, "deviceKey")
	request(refresh, "", "{}", 401)
	static, err := user.NewStaticAuthToken(time.Hour)
	require.NoError(t, err)
	require.Nil(t, request(refresh, static, "{}", 200)["meta"])
	device := func(res map[string]any) string {
		key := res["meta"].(map[string]any)["deviceKey"].(string)
		require.NotEmpty(t, key)
		return `{"deviceKey":"` + key + `"}`
	}
	first := device(request(login, "", credentials, 200))
	second := device(request(refresh, access, "{}", 200))
	require.NotEqual(t, first, second)
	request(restore, access, `{"deviceKey":"unknown"}`, 401)
	for range 2 {
		res := request(restore, "", first, 200)
		require.Equal(t, user.Id, res["record"].(map[string]any)["id"])
		require.Nil(t, res["meta"])
		_, err := app.FindAuthRecordByToken(res["token"].(string), core.TokenTypeAuth)
		require.NoError(t, err)
	}
	request("auth/device/forget", "", first, 204)
	require.Equal(t, "device_revoked", request(restore, "", first, 401)["code"])
	request(restore, "", second, 200)
	user.SetPassword("new-password123")
	require.NoError(t, app.Save(user))
	request(restore, "", second, 401)
	access, err = user.NewAuthToken()
	require.NoError(t, err)
	third := device(request(refresh, access, "{}", 200))
	require.NoError(t, app.Delete(user))
	request(restore, "", third, 401)
	var count int
	require.NoError(t, app.DB().NewQuery("SELECT count(*) FROM device_sessions").Row(&count))
	require.Zero(t, count)
}
