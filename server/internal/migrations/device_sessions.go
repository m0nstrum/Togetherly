package migrations

import (
	"github.com/pocketbase/pocketbase/core"
	m "github.com/pocketbase/pocketbase/migrations"
)

// Внутренняя таблица без API коллекций. Удаление пользователя и смена
// tokenKey (включая сброс пароля) отзывают входы на всех устройствах.
func init() {
	m.Register(func(app core.App) error {
		_, err := app.DB().NewQuery(`
   CREATE TABLE device_sessions (
    digest TEXT PRIMARY KEY NOT NULL,
    uid TEXT NOT NULL
   );
   CREATE INDEX device_sessions_uid ON device_sessions(uid);
   CREATE TRIGGER forget_deleted_user AFTER DELETE ON users BEGIN
    DELETE FROM device_sessions WHERE uid = OLD.id;
   END;
   CREATE TRIGGER forget_changed_key AFTER UPDATE OF tokenKey ON users
   WHEN OLD.tokenKey != NEW.tokenKey BEGIN
    DELETE FROM device_sessions WHERE uid = OLD.id;
   END;
  `).Execute()
		return err
	}, nil, "1760000033_device_sessions.go")
}
