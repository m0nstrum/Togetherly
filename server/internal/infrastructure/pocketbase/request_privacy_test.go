package pocketbase

import (
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/pocketbase/pocketbase/apis"
	"github.com/pocketbase/pocketbase/core"
	"github.com/pocketbase/pocketbase/tools/hook"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/m0nstrum/togetherly/server/internal/testutil"
)

func TestPrivateActivity(t *testing.T) {
	app := testutil.NewApp(t)
	var logged *http.Request
	app.OnServe().BindFunc(func(e *core.ServeEvent) error {
		// Observe the request exactly where PocketBase's default logger runs.
		e.Router.Bind(&hook.Handler[*core.RequestEvent]{
			Id:       "testLogger",
			Priority: apis.DefaultActivityLoggerMiddlewarePriority,
			Func: func(req *core.RequestEvent) error {
				err := req.Next()
				logged = req.Request
				return err
			},
		})
		e.Router.Bind(privateActivity())
		e.Router.GET("/invite/{code}", func(req *core.RequestEvent) error {
			assert.Equal(t, "XY23AB", req.Request.PathValue("code"))
			assert.Equal(t, "sample", req.Request.URL.Query().Get("token"))
			assert.NotEmpty(t, req.Request.Referer())
			return req.BadRequestError("rejected", nil)
		})
		e.Router.GET("/testquery", func(req *core.RequestEvent) error {
			assert.Equal(t, "XY23AB", req.Request.URL.Query().Get("filter"))
			return req.NoContent(http.StatusOK)
		})
		return e.Next()
	})
	for path, status := range map[string]int{
		"/invite/XY23AB?token=sample": http.StatusBadRequest,
		"/testquery?filter=XY23AB":    http.StatusOK,
	} {
		req := httptest.NewRequest(http.MethodGet, path, nil)
		req.Header.Set("Referer", "https://sample.invalid/invite/XY23AB")
		rec := httptest.NewRecorder()
		logged = nil
		testutil.Router(t, app).ServeHTTP(rec, req)
		require.Equal(t, status, rec.Code)
		require.NotNil(t, logged)
		assert.Empty(t, logged.Referer())
		assert.Empty(t, logged.URL.RawQuery)
		assert.NotContains(t, logged.URL.RequestURI(), "XY23AB")
		assert.NotContains(t, logged.RequestURI, "XY23AB")
		assert.Equal(t, path, req.URL.RequestURI())
		assert.NotEmpty(t, req.Referer())
	}
}
