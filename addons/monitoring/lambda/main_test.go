package main

import (
	"context"
	"database/sql"
	"database/sql/driver"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"testing"
	"time"

	"github.com/aws/aws-sdk-go-v2/aws"
	"github.com/aws/aws-sdk-go-v2/service/sns"
)

// fakeDB is a database/sql connector that answers every query with the same rows or error.
type fakeDB struct {
	cols []string
	rows [][]driver.Value
	err  error
}

func (d *fakeDB) Connect(context.Context) (driver.Conn, error) { return &fakeConn{d}, nil }
func (d *fakeDB) Driver() driver.Driver                        { return nil }

type fakeConn struct{ db *fakeDB }

func (c *fakeConn) Prepare(string) (driver.Stmt, error) { return nil, errors.New("not implemented") }
func (c *fakeConn) Begin() (driver.Tx, error)           { return nil, errors.New("not implemented") }
func (c *fakeConn) Close() error                        { return nil }
func (c *fakeConn) QueryContext(context.Context, string, []driver.NamedValue) (driver.Rows, error) {
	if c.db.err != nil {
		return nil, c.db.err
	}
	return &fakeRows{cols: c.db.cols, rows: c.db.rows}, nil
}

type fakeRows struct {
	cols []string
	rows [][]driver.Value
}

func (r *fakeRows) Columns() []string { return r.cols }
func (r *fakeRows) Close() error      { return nil }
func (r *fakeRows) Next(dest []driver.Value) error {
	if len(r.rows) == 0 {
		return io.EOF
	}
	copy(dest, r.rows[0])
	r.rows = r.rows[1:]
	return nil
}

// newFakeSNS returns a client for a local SNS endpoint that rejects failTopic, and the messages it accepted.
func newFakeSNS(t *testing.T, failTopic string) (*sns.Client, *[]string) {
	t.Helper()
	messages := &[]string{}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		body, _ := io.ReadAll(r.Body)
		form, _ := url.ParseQuery(string(body))
		if failTopic != "" && form.Get("TopicArn") == failTopic {
			w.WriteHeader(http.StatusForbidden)
			io.WriteString(w, `<ErrorResponse><Error><Type>Sender</Type><Code>AuthorizationError</Code><Message>not authorized</Message></Error></ErrorResponse>`)
			return
		}
		*messages = append(*messages, form.Get("Message"))
		io.WriteString(w, `<PublishResponse><PublishResult><MessageId>test-id</MessageId></PublishResult></PublishResponse>`)
	}))
	t.Cleanup(srv.Close)

	client := sns.New(sns.Options{
		Region:       "us-east-1",
		BaseEndpoint: aws.String(srv.URL),
		Credentials: aws.CredentialsProviderFunc(func(context.Context) (aws.Credentials, error) {
			return aws.Credentials{AccessKeyID: "test", SecretAccessKey: "test"}, nil
		}),
	})
	return client, messages
}

func TestCheckCronsReportsLastUpdate(t *testing.T) {
	options.CronMonitorInterval = "1 hour"
	snsTopics["cronJobFailure"] = "arn:failures"
	updatedAt := time.Date(2026, 1, 2, 3, 4, 5, 0, time.UTC)

	for name, runs := range map[string]int64{"single run": 1, "several runs": 3} {
		t.Run(name, func(t *testing.T) {
			client, messages := newFakeSNS(t, "")
			db := sql.OpenDB(&fakeDB{
				cols: []string{"name", "runs", "errors", "last_updated_at", "most_recent_error"},
				rows: [][]driver.Value{{"vulnerabilities", runs, int64(1), updatedAt, "boom"}},
			})
			defer db.Close()

			if err := checkCrons(db, client); err != nil {
				t.Fatal(err)
			}
			if len(*messages) != 1 {
				t.Fatalf("got %d alerts, want 1", len(*messages))
			}
			if want := "(last updated 2026-01-02 03:04:05 +0000 UTC)"; !strings.Contains((*messages)[0], want) {
				t.Errorf("alert does not contain %q:\n%s", want, (*messages)[0])
			}
		})
	}
}

func TestSendSNSMessageContinuesAfterPublishError(t *testing.T) {
	client, messages := newFakeSNS(t, "arn:bad")
	snsTopics["cronSystem"] = "arn:bad,arn:good"

	sendSNSMessage("test", "cronSystem", client)

	if len(*messages) != 1 {
		t.Fatalf("got %d alerts, want 1", len(*messages))
	}
}

func TestCheckDBReturnsQueryError(t *testing.T) {
	client, messages := newFakeSNS(t, "")
	snsTopics["cronSystem"] = "arn:system"
	queryErr := errors.New("SELECT command denied")
	db := sql.OpenDB(&fakeDB{err: queryErr})
	defer db.Close()

	if err := checkDB(db, client); !errors.Is(err, queryErr) {
		t.Errorf("got error %v, want %v", err, queryErr)
	}
	if len(*messages) != 1 {
		t.Errorf("got %d alerts, want 1", len(*messages))
	}
}
