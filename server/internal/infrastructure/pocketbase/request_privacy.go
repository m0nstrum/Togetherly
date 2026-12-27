package pocketbase

import (
	"net/http"
	"strings"

	"github.com/pocketbase/pocketbase/apis"
	"github.com/pocketbase/pocketbase/core"
	"github.com/pocketbase/pocketbase/tools/hook"
)

// PocketBase пишет RequestURI и Referer после возврата из Next, в том числе
// при ошибках. В query бывают токены файлов и фильтры с кодом приглашения.
// Маршрутизация, правила доступа и обработчики получают исходный запрос.
func privateActivity() *hook.Handler[*core.RequestEvent] {
	return &hook.Handler[*core.RequestEvent]{
		Id:       "tetheredPrivateActivity",
		Priority: apis.DefaultActivityLoggerMiddlewarePriority + 1,
		Func: func(e *core.RequestEvent) error {
			err := e.Next()
			e.Request = activityRequest(e.Request)
			return err
		},
	}
}

func activityRequest(r *http.Request) *http.Request {
	invite := strings.HasPrefix(r.URL.Path, "/invite/")
	if !invite && r.URL.RawQuery == "" && r.Referer() == "" {
		return r
	}
	// Меняем только копию для журнала, не запрос вызывающего кода.
	safe := r.WithContext(r.Context())
	u := *r.URL
	u.RawQuery, u.ForceQuery = "", false
	if invite {
		u.Path, u.RawPath = "/invite/[code]", ""
	}
	safe.URL = &u
	safe.RequestURI = u.RequestURI()
	if r.Referer() != "" {
		safe.Header = r.Header.Clone()
		safe.Header.Del("Referer")
	}
	return safe
}
