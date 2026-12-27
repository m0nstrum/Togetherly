package handler

import (
	"crypto/rand"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"errors"
	"net/http"

	"github.com/pocketbase/dbx"
	"github.com/pocketbase/pocketbase/apis"
	"github.com/pocketbase/pocketbase/core"
	"github.com/pocketbase/pocketbase/tools/router"
	"github.com/pocketbase/pocketbase/tools/security"
)

// RememberDevice добавляет отдельный ключ устройства к ответу входа.
// Старые клиенты его не запрашивают. Обновление действующей сессии
// позволяет перейти со старой версии без повторного ввода пароля.
func RememberDevice(app core.App) {
	app.OnRecordAuthRequest("users").BindFunc(func(e *core.RecordAuthRequestEvent) error {
		if e.Request.Header.Get("X-Remember-Device") != "1" || e.Meta != nil ||
			(e.AuthMethod != core.MFAMethodPassword && e.Request.URL.Path != "/api/collections/users/auth-refresh") {
			return e.Next()
		}
		// Это уже выданный PocketBase токен. У временных входов
		// (impersonate) нет права на продление.
		claims, err := security.ParseUnverifiedJWT(e.Token)
		if err != nil || claims[core.TokenClaimRefreshable] != true {
			return e.Next()
		}
		key := rand.Text()
		result, err := e.App.DB().NewQuery(`INSERT INTO device_sessions (digest, uid)
            SELECT {:digest}, id FROM users WHERE id = {:uid} AND tokenKey = {:version}`).
			Bind(dbx.Params{"digest": deviceDigest(key, e.Collection), "uid": e.Record.Id, "version": e.Record.TokenKey()}).Execute()
		if err != nil {
			return e.InternalServerError("Could not remember device.", err)
		}
		if n, err := result.RowsAffected(); err != nil || n != 1 {
			return e.UnauthorizedError("Account changed.", err)
		}
		// При незавершённой MFA PocketBase не отправляет meta клиенту.
		e.Meta = map[string]string{"deviceKey": key}
		return e.Next()
	})
}

// Смена секрета всей коллекции также отзывает ключи устройств.
func deviceDigest(key string, users *core.Collection) string {
	sum := sha256.Sum256([]byte(users.AuthToken.Secret + ":" + key))
	return hex.EncodeToString(sum[:])
}

func DeviceSessions(r *router.Router[*core.RequestEvent]) {
	r.POST("/api/auth/device/restore", deviceSession(false))
	r.POST("/api/auth/device/forget", deviceSession(true))
}

func deviceSession(forget bool) func(*core.RequestEvent) error {
	return func(e *core.RequestEvent) error {
		var body struct {
			Key string `json:"deviceKey"`
		}
		if err := e.BindBody(&body); err != nil || body.Key == "" || len(body.Key) > 128 {
			return e.BadRequestError("Missing device key.", nil)
		}
		users, err := e.App.FindCollectionByNameOrId("users")
		if err != nil {
			return e.InternalServerError("", err)
		}
		params := dbx.Params{"digest": deviceDigest(body.Key, users)}
		if forget {
			if _, err := e.App.DB().NewQuery("DELETE FROM device_sessions WHERE digest = {:digest}").Bind(params).Execute(); err != nil {
				return e.InternalServerError("", err)
			}
			return e.NoContent(http.StatusNoContent)
		}
		var user core.Record
		err = e.App.RecordQuery(users).AndWhere(dbx.NewExp("users.id IN (SELECT uid FROM device_sessions WHERE digest = {:digest})", params)).One(&user)
		if errors.Is(err, sql.ErrNoRows) {
			return e.JSON(http.StatusUnauthorized, map[string]string{"code": "device_revoked"})
		}
		if err != nil {
			return e.InternalServerError("", err)
		}
		// Стандартный ответ PocketBase проверяет AuthRule и скрывает
		// служебные поля. Выдаём обычный короткий токен для API.
		return apis.RecordAuthResponse(e, &user, "", nil)
	}
}
