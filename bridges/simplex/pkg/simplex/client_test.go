package simplex

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/coder/websocket"
	"github.com/rs/zerolog"
)

// fakeCLI is a stand-in for simplex-chat's WebSocket API: it answers each
// command with reply(cmd) and can push events.
type fakeCLI struct {
	t      *testing.T
	reply  func(cmd string) string
	mu     sync.Mutex
	conn   *websocket.Conn
	ready  chan struct{}
	gotCmd chan string
}

func newFakeCLI(t *testing.T, reply func(cmd string) string) (*fakeCLI, string) {
	f := &fakeCLI{t: t, reply: reply, ready: make(chan struct{}), gotCmd: make(chan string, 16)}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		conn, err := websocket.Accept(w, r, nil)
		if err != nil {
			t.Error(err)
			return
		}
		f.mu.Lock()
		f.conn = conn
		f.mu.Unlock()
		close(f.ready)
		for {
			_, data, err := conn.Read(context.Background())
			if err != nil {
				return
			}
			var req wireRequest
			if err := json.Unmarshal(data, &req); err != nil {
				t.Error(err)
				return
			}
			f.gotCmd <- req.Cmd
			resp := f.reply(req.Cmd)
			if resp == "" {
				continue
			}
			_ = conn.Write(context.Background(), websocket.MessageText,
				[]byte(`{"corrId":"`+req.CorrID+`","resp":`+resp+`}`))
		}
	}))
	t.Cleanup(srv.Close)
	return f, "ws" + strings.TrimPrefix(srv.URL, "http")
}

func (f *fakeCLI) push(t *testing.T, resp string) {
	<-f.ready
	f.mu.Lock()
	defer f.mu.Unlock()
	if err := f.conn.Write(context.Background(), websocket.MessageText, []byte(`{"resp":`+resp+`}`)); err != nil {
		t.Fatal(err)
	}
}

func fixture(t *testing.T, name string) string {
	t.Helper()
	data, err := os.ReadFile("testdata/" + name + ".json")
	if err != nil {
		t.Fatal(err)
	}
	var wrapped struct {
		Resp json.RawMessage `json:"resp"`
	}
	if err := json.Unmarshal(data, &wrapped); err != nil {
		t.Fatal(err)
	}
	return string(wrapped.Resp)
}

func TestCmdMatchesResponsesByCorrelationID(t *testing.T) {
	_, url := newFakeCLI(t, func(cmd string) string {
		if cmd == "/u" {
			return `{"type":"activeUser","user":{"userId":7,"userContactId":1,"localDisplayName":"bridge","profile":{"profileId":1,"displayName":"bridge","fullName":"","localAlias":""}}}`
		}
		return `{"type":"chatCmdError","chatError":{"type":"error","errorType":{"type":"commandError","message":"unknown"}}}`
	})
	ctx := context.Background()
	c, err := Dial(ctx, url, zerolog.Nop(), nil)
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()

	user, err := c.ActiveUser(ctx)
	if err != nil {
		t.Fatal(err)
	}
	if user.UserID != 7 || user.Profile.DisplayName != "bridge" {
		t.Fatalf("user = %+v", user)
	}

	_, err = c.Cmd(ctx, "/nonsense")
	var cmdErr *CmdError
	if !errors.As(err, &cmdErr) {
		t.Fatalf("err = %v, want a CmdError", err)
	}
	if cmdErr.Detail() != "unknown" {
		t.Fatalf("detail = %q", cmdErr.Detail())
	}
}

func TestEventsGoToTheHandler(t *testing.T) {
	f, url := newFakeCLI(t, func(string) string { return "" })
	got := make(chan *Response, 1)
	c, err := Dial(context.Background(), url, zerolog.Nop(), func(r *Response) { got <- r })
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()

	f.push(t, fixture(t, "newChatItems_text"))
	select {
	case evt := <-got:
		if evt.Type != "newChatItems" || len(evt.ChatItems) != 1 {
			t.Fatalf("event = %s with %d items", evt.Type, len(evt.ChatItems))
		}
		item := evt.ChatItems[0]
		if item.ChatItem.Content.MsgContent.Text != "hello *bold*" {
			t.Fatalf("text = %q", item.ChatItem.Content.MsgContent.Text)
		}
		ref, ok := item.ChatInfo.Ref()
		if !ok || ref.String() != "@3" {
			t.Fatalf("ref = %v %v", ref, ok)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("no event")
	}
}

func TestPendingCommandsFailWhenTheConnectionDrops(t *testing.T) {
	f, url := newFakeCLI(t, func(string) string { return "" })
	c, err := Dial(context.Background(), url, zerolog.Nop(), nil)
	if err != nil {
		t.Fatal(err)
	}
	errs := make(chan error, 1)
	go func() {
		_, err := c.Cmd(context.Background(), "/u")
		errs <- err
	}()
	<-f.gotCmd
	f.mu.Lock()
	_ = f.conn.Close(websocket.StatusGoingAway, "bye")
	f.mu.Unlock()
	select {
	case err := <-errs:
		if !errors.Is(err, ErrClosed) {
			t.Fatalf("err = %v, want ErrClosed", err)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("command did not fail")
	}
	<-c.Done()
	if _, err := c.Cmd(context.Background(), "/u"); !errors.Is(err, ErrClosed) {
		t.Fatalf("after close: %v", err)
	}
}

func TestCommandsAreWrittenAsTheAPIDocumentsThem(t *testing.T) {
	f, url := newFakeCLI(t, func(cmd string) string {
		switch {
		case strings.HasPrefix(cmd, "/_send"):
			return fixture(t, "newChatItems_text")
		case strings.HasPrefix(cmd, "/_reaction"):
			return fixture(t, "chatItemReaction")
		case strings.HasPrefix(cmd, "/_update"):
			return fixture(t, "chatItemUpdated")
		case strings.HasPrefix(cmd, "/_delete item"):
			return fixture(t, "chatItemsDeleted")
		case strings.HasPrefix(cmd, "/freceive"):
			return fixture(t, "rcvFileAccepted")
		}
		return `{"type":"chatCmdError","chatError":{}}`
	})
	ctx := context.Background()
	c, err := Dial(ctx, url, zerolog.Nop(), nil)
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()

	quoted := int64(8)
	if _, err := c.Send(ctx, ChatRef{ChatTypeGroup, 2}, ComposedMessage{
		QuotedItemID: &quoted,
		MsgContent:   MsgContent{Type: "text", Text: "hi"},
	}); err != nil {
		t.Fatal(err)
	}
	if got := <-f.gotCmd; got != `/_send #2 json [{"quotedItemId":8,"msgContent":{"type":"text","text":"hi"},"mentions":{}}]` {
		t.Fatalf("send = %s", got)
	}

	if err := c.React(ctx, ChatRef{ChatTypeDirect, 3}, 8, true, "👍"); err != nil {
		t.Fatal(err)
	}
	if got := <-f.gotCmd; got != `/_reaction @3 8 on {"type":"emoji","emoji":"👍"}` {
		t.Fatalf("reaction = %s", got)
	}

	if _, err := c.Update(ctx, ChatRef{ChatTypeDirect, 3}, 9, MsgContent{Type: "text", Text: "new"}); err != nil {
		t.Fatal(err)
	}
	if got := <-f.gotCmd; got != `/_update item @3 9 json {"mentions":{},"msgContent":{"type":"text","text":"new"}}` {
		t.Fatalf("update = %s", got)
	}

	if err := c.Delete(ctx, ChatRef{ChatTypeDirect, 3}, DeleteBroadcast, 9, 10); err != nil {
		t.Fatal(err)
	}
	if got := <-f.gotCmd; got != `/_delete item @3 9,10 broadcast` {
		t.Fatalf("delete = %s", got)
	}

	if err := c.ReceiveFile(ctx, 1, "/data/files/in-1.png"); err != nil {
		t.Fatal(err)
	}
	if got := <-f.gotCmd; got != `/freceive 1 encrypt=off /data/files/in-1.png` {
		t.Fatalf("receive = %s", got)
	}
}

func TestFixturesDecode(t *testing.T) {
	for _, tc := range []struct {
		name  string
		check func(*Response) bool
	}{
		{"chatItemReaction", func(r *Response) bool {
			return r.Added && r.Reaction.ChatReaction.Reaction.Emoji == "👍" &&
				r.Reaction.ChatReaction.ChatItem.Meta.ItemID == 8
		}},
		{"chatItemUpdated", func(r *Response) bool {
			return r.ChatItem.ChatItem.Meta.ItemEdited && r.ChatItem.ChatItem.Content.MsgContent.Text == "reply edited"
		}},
		{"chatItemsDeleted", func(r *Response) bool {
			return len(r.ChatItemDeletions) == 1 && r.ChatItemDeletions[0].DeletedChatItem.ChatItem.Meta.ItemID > 0
		}},
		{"chatItemsStatusesUpdated", func(r *Response) bool {
			return r.ChatItems[0].ChatItem.Meta.ItemStatus.Delivered() && r.ChatItems[0].ChatItem.ChatDir.Sent()
		}},
		{"newChatItems_image", func(r *Response) bool {
			ci := r.ChatItems[0].ChatItem
			return ci.File != nil && ci.File.FileID == 1 && ci.File.FileStatus.Type == "rcvInvitation" &&
				ci.Content.MsgContent.Type == "image" && strings.HasPrefix(ci.Content.MsgContent.Image, "data:image/png")
		}},
		{"newChatItems_group", func(r *Response) bool {
			ref, ok := r.ChatItems[0].ChatInfo.Ref()
			dir := r.ChatItems[0].ChatItem.ChatDir
			return ok && ref.Type == ChatTypeGroup && dir.GroupMember != nil && dir.GroupMember.MemberProfile.DisplayName != ""
		}},
		{"contactConnected", func(r *Response) bool {
			return r.Contact != nil && r.Contact.ContactID == 3 && r.Contact.Profile.DisplayName == "userb"
		}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			resp, err := decodeResponse(json.RawMessage(fixture(t, tc.name)))
			if err != nil {
				t.Fatal(err)
			}
			if resp.Type != tc.name && !strings.HasPrefix(tc.name, resp.Type) {
				t.Fatalf("type = %s", resp.Type)
			}
			if !tc.check(resp) {
				t.Fatalf("unexpected content: %s", resp.Raw[:200])
			}
		})
	}
}

func TestErrorsNeverContainMessageBodies(t *testing.T) {
	err := &CmdError{Command: `/_send @3 json [{"msgContent":{"type":"text","text":"secret words"}}]`,
		Raw: json.RawMessage(`{"type":"error","errorType":{"type":"noConnection"}}`)}
	if strings.Contains(err.Error(), "secret") {
		t.Fatalf("error leaks the message: %s", err)
	}
}

// "/_profile" replaces the whole profile, so a patch must carry every field
// it does not change, including ones the bridge has no type for.
func TestPatchProfileKeepsTheRestOfTheProfile(t *testing.T) {
	const active = `{"type":"activeUser","user":{"userId":7,"userContactId":1,"localDisplayName":"bridge",` +
		`"profile":{"profileId":1,"displayName":"bridge","fullName":"","shortDescr":"note","image":"data:image/jpg;base64,b2xk",` +
		`"preferences":{"voice":{"allow":"no"}},"peerType":"human","localAlias":"me"}}}`
	sent := make(chan string, 1)
	_, url := newFakeCLI(t, func(cmd string) string {
		switch {
		case cmd == "/u":
			return active
		case strings.HasPrefix(cmd, "/_profile "):
			sent <- cmd
			return `{"type":"userProfileUpdated","user":{"userId":7,"userContactId":1,"localDisplayName":"neu",` +
				`"profile":{"profileId":1,"displayName":"neu","fullName":"","localAlias":""}},` +
				`"fromProfile":{"displayName":"bridge","fullName":""},"toProfile":{"displayName":"neu","fullName":""}}`
		}
		return `{"type":"chatCmdError","chatError":{"type":"error","errorType":{"type":"commandError","message":"unknown"}}}`
	})
	ctx := context.Background()
	c, err := Dial(ctx, url, zerolog.Nop(), nil)
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()

	user, err := c.PatchProfile(ctx, map[string]any{"displayName": "neu"}, "image")
	if err != nil {
		t.Fatal(err)
	}
	if user.Profile.DisplayName != "neu" {
		t.Fatalf("user = %+v", user)
	}
	cmd := <-sent
	if !strings.HasPrefix(cmd, "/_profile 7 {") {
		t.Fatalf("command = %q", cmd)
	}
	var profile map[string]any
	if err := json.Unmarshal([]byte(strings.TrimPrefix(cmd, "/_profile 7 ")), &profile); err != nil {
		t.Fatal(err)
	}
	if profile["displayName"] != "neu" || profile["shortDescr"] != "note" || profile["peerType"] != "human" {
		t.Errorf("profile = %v", profile)
	}
	if prefs, _ := profile["preferences"].(map[string]any); prefs["voice"] == nil {
		t.Errorf("preferences lost: %v", profile["preferences"])
	}
	for _, key := range []string{"image", "profileId", "localAlias"} {
		if _, ok := profile[key]; ok {
			t.Errorf("%s still sent: %v", key, profile[key])
		}
	}
}

func TestPatchProfileAcceptsNoChange(t *testing.T) {
	const user = `{"userId":7,"userContactId":1,"localDisplayName":"bridge","profile":{"profileId":1,"displayName":"bridge","fullName":"","localAlias":""}}`
	_, url := newFakeCLI(t, func(cmd string) string {
		if cmd == "/u" {
			return `{"type":"activeUser","user":` + user + `}`
		}
		return `{"type":"userProfileNoChange","user":` + user + `}`
	})
	c, err := Dial(context.Background(), url, zerolog.Nop(), nil)
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	if _, err := c.PatchProfile(context.Background(), map[string]any{"displayName": "bridge"}); err != nil {
		t.Fatal(err)
	}
}
