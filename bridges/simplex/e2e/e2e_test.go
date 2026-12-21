//go:build e2e

// End-to-end test: a Matrix user signs in to the SimpleX bridge, and a second
// simplex-chat (the peer) talks to the profile the bridge created. Runs in
// the stack of compose.yaml (see run.sh); every server in it is local.
package e2e

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"image"
	"image/color"
	"image/png"
	"io"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/rs/zerolog"
	"maunium.net/go/mautrix"
	"maunium.net/go/mautrix/event"
	"maunium.net/go/mautrix/id"

	"github.com/bostrot/sennit/bridges/simplex/pkg/simplex"
)

var (
	homeserver = os.Getenv("SX_E2E_HOMESERVER")
	bridgeURL  = os.Getenv("SX_E2E_BRIDGE")
	peerURL    = os.Getenv("SX_E2E_PEER")
	shared     = os.Getenv("SX_E2E_SHARED")
	regToken   = os.Getenv("SX_E2E_REGISTRATION_TOKEN")
)

const wait = 90 * time.Second

// --- Matrix side -----------------------------------------------------------

type matrixUser struct {
	*mautrix.Client
	mu     sync.Mutex
	events []*event.Event
	notify chan struct{}
}

func register(t *testing.T, ctx context.Context, name string) *matrixUser {
	t.Helper()
	cli, err := mautrix.NewClient(homeserver, "", "")
	if err != nil {
		t.Fatal(err)
	}
	req := &mautrix.ReqRegister[any]{Username: name, Password: "e2e-password-" + name, InhibitLogin: false}
	resp, uia, err := cli.Register(ctx, req)
	if resp == nil && uia != nil {
		req.Auth = map[string]any{"type": "m.login.registration_token", "token": regToken, "session": uia.Session}
		resp, _, err = cli.Register(ctx, req)
	}
	if err != nil || resp == nil {
		t.Fatalf("register %s: %v", name, err)
	}
	cli.SetCredentials(resp.UserID, resp.AccessToken)
	u := &matrixUser{Client: cli, notify: make(chan struct{}, 1)}
	syncer := cli.Syncer.(*mautrix.DefaultSyncer)
	syncer.OnEvent(func(ctx context.Context, evt *event.Event) {
		if evt.Type == event.StateMember && evt.GetStateKey() == cli.UserID.String() &&
			evt.Content.AsMember().Membership == event.MembershipInvite {
			go cli.JoinRoomByID(context.Background(), evt.RoomID)
		}
		u.mu.Lock()
		u.events = append(u.events, evt)
		u.mu.Unlock()
		select {
		case u.notify <- struct{}{}:
		default:
		}
	})
	go func() {
		for ctx.Err() == nil {
			_ = cli.SyncWithContext(ctx)
			time.Sleep(time.Second)
		}
	}()
	return u
}

// await returns the first event (seen so far or later) that match accepts.
func (u *matrixUser) await(t *testing.T, what string, match func(*event.Event) bool) *event.Event {
	t.Helper()
	deadline := time.After(wait)
	for {
		u.mu.Lock()
		for _, evt := range u.events {
			if match(evt) {
				u.mu.Unlock()
				return evt
			}
		}
		u.mu.Unlock()
		select {
		case <-u.notify:
		case <-time.After(time.Second):
		case <-deadline:
			t.Fatalf("Matrix: timed out waiting for %s", what)
		}
	}
}

func message(evt *event.Event) *event.MessageEventContent {
	if evt.Type != event.EventMessage {
		return nil
	}
	_ = evt.Content.ParseRaw(evt.Type)
	return evt.Content.AsMessage()
}

// --- bridge provisioning -----------------------------------------------------

func provision(t *testing.T, ctx context.Context, u *matrixUser, method, path string, body any, out any) int {
	t.Helper()
	var r io.Reader
	if body != nil {
		data, _ := json.Marshal(body)
		r = bytes.NewReader(data)
	}
	sep := "?"
	if strings.Contains(path, "?") {
		sep = "&"
	}
	full := bridgeURL + "/_matrix/provision" + path + sep + "user_id=" + url.QueryEscape(u.UserID.String())
	req, _ := http.NewRequestWithContext(ctx, method, full, r)
	req.Header.Set("Authorization", "Bearer "+u.AccessToken)
	req.Header.Set("Content-Type", "application/json")
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		return 0
	}
	defer resp.Body.Close()
	data, _ := io.ReadAll(resp.Body)
	if out != nil && resp.StatusCode < 300 {
		if err := json.Unmarshal(data, out); err != nil {
			t.Fatalf("%s %s: %v: %s", method, path, err, data)
		}
	}
	if resp.StatusCode >= 300 {
		t.Logf("%s %s -> %d %s", method, path, resp.StatusCode, data)
	}
	return resp.StatusCode
}

type loginStep struct {
	LoginID      string `json:"login_id"`
	Type         string `json:"type"`
	StepID       string `json:"step_id"`
	Instructions string `json:"instructions"`
}

type whoami struct {
	Logins []struct {
		ID      string `json:"id"`
		Profile struct {
			Name     string `json:"name"`
			Username string `json:"username"`
		} `json:"profile"`
		State struct {
			StateEvent string `json:"state_event"`
		} `json:"state"`
	} `json:"logins"`
}

// --- SimpleX peer -------------------------------------------------------------

type peer struct {
	*simplex.Client
	user   *simplex.User
	mu     sync.Mutex
	events []*simplex.Response
	notify chan struct{}
}

func connectPeer(t *testing.T, ctx context.Context) *peer {
	t.Helper()
	p := &peer{notify: make(chan struct{}, 1)}
	var err error
	deadline := time.Now().Add(wait)
	for {
		p.Client, err = simplex.Dial(ctx, peerURL, zerolog.Nop(), func(r *simplex.Response) {
			p.mu.Lock()
			p.events = append(p.events, r)
			p.mu.Unlock()
			select {
			case p.notify <- struct{}{}:
			default:
			}
		})
		if err == nil || time.Now().After(deadline) {
			break
		}
		time.Sleep(time.Second)
	}
	if err != nil {
		t.Fatalf("peer: %v", err)
	}
	if p.user, err = p.ActiveUser(ctx); err != nil {
		t.Fatal(err)
	}
	return p
}

func (p *peer) await(t *testing.T, what string, match func(*simplex.Response) bool) *simplex.Response {
	t.Helper()
	deadline := time.After(wait)
	for {
		p.mu.Lock()
		for _, evt := range p.events {
			if match(evt) {
				p.mu.Unlock()
				return evt
			}
		}
		p.mu.Unlock()
		select {
		case <-p.notify:
		case <-time.After(time.Second):
		case <-deadline:
			p.mu.Lock()
			var seen []string
			for _, evt := range p.events[max(0, len(p.events)-20):] {
				if evt.Type == "chatError" {
					seen = append(seen, string(evt.Raw))
				} else {
					seen = append(seen, evt.Type)
				}
			}
			p.mu.Unlock()
			t.Fatalf("SimpleX peer: timed out waiting for %s; last events: %v", what, seen)
		}
	}
}

func receivedText(r *simplex.Response, text string) *simplex.AChatItem {
	if r.Type != "newChatItems" {
		return nil
	}
	for i, item := range r.ChatItems {
		mc := item.ChatItem.Content.MsgContent
		if !item.ChatItem.ChatDir.Sent() && mc != nil && mc.Text == text {
			return &r.ChatItems[i]
		}
	}
	return nil
}

func testPNG(t *testing.T) []byte {
	img := image.NewRGBA(image.Rect(0, 0, 64, 48))
	for x := 0; x < 64; x++ {
		for y := 0; y < 48; y++ {
			img.Set(x, y, color.RGBA{uint8(x * 4), uint8(y * 5), 120, 255})
		}
	}
	var buf bytes.Buffer
	if err := png.Encode(&buf, img); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

// --- the test ---------------------------------------------------------------

func TestSimplexBridge(t *testing.T) {
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()

	alice := register(t, ctx, "alice")

	// The bridge answers once it has registered with the homeserver.
	deadline := time.Now().Add(2 * time.Minute)
	for provision(t, ctx, alice, "GET", "/v3/whoami", nil, nil) != http.StatusOK {
		if time.Now().After(deadline) {
			t.Fatal("bridge provisioning API never answered")
		}
		time.Sleep(2 * time.Second)
	}

	// Sign in: the only flow creates a new profile from a display name.
	var flows struct {
		Flows []struct {
			ID string `json:"id"`
		} `json:"flows"`
	}
	provision(t, ctx, alice, "GET", "/v3/login/flows", nil, &flows)
	if len(flows.Flows) != 1 || flows.Flows[0].ID != "new-profile" {
		t.Fatalf("flows = %+v", flows)
	}
	var step loginStep
	provision(t, ctx, alice, "POST", "/v3/login/start/new-profile", map[string]any{}, &step)
	if step.Type != "user_input" {
		t.Fatalf("first step = %+v", step)
	}
	var done loginStep
	if code := provision(t, ctx, alice, "POST",
		fmt.Sprintf("/v3/login/step/%s/%s/user_input", step.LoginID, step.StepID),
		map[string]string{"display_name": "Alice via Sennit"}, &done); code != http.StatusOK || done.Type != "complete" {
		t.Fatalf("login step -> %d %+v", code, done)
	}
	var who whoami
	provision(t, ctx, alice, "GET", "/v3/whoami", nil, &who)
	if len(who.Logins) != 1 || !simplex.IsLink(who.Logins[0].Profile.Username) || who.Logins[0].Profile.Name != "Alice via Sennit" {
		t.Fatalf("whoami = %+v", who)
	}
	address := who.Logins[0].Profile.Username
	t.Logf("bridged profile address: %s", address)

	// The peer connects through the address; auto-accept lets it in.
	p := connectPeer(t, ctx)
	plan, err := p.Plan(ctx, p.user.UserID, address)
	if err != nil {
		t.Fatal(err)
	}
	if plan.ConnectionPlan.ContactAddressPlan == nil || plan.ConnectionPlan.ContactAddressPlan.ContactSLinkData == nil {
		t.Fatalf("plan = %s", plan.Raw)
	}
	if _, err := p.Connect(ctx, address); err != nil {
		t.Fatal(err)
	}
	connected := p.await(t, "contact connected", func(r *simplex.Response) bool { return r.Type == "contactConnected" })
	bridgeContact := simplex.ChatRef{Type: simplex.ChatTypeDirect, ID: connected.Contact.ContactID}
	if connected.Contact.Profile.DisplayName != "Alice via Sennit" {
		t.Errorf("peer sees the profile as %q", connected.Contact.Profile.DisplayName)
	}

	sent, err := p.Send(ctx, bridgeContact, simplex.ComposedMessage{MsgContent: simplex.MsgContent{Type: "text", Text: "hello from *SimpleX*"}})
	if err != nil {
		t.Fatal(err)
	}
	peerItem := sent[0].ChatItem.Meta.ItemID
	first := alice.await(t, "the peer's first message", func(evt *event.Event) bool {
		m := message(evt)
		return m != nil && m.Body == "hello from *SimpleX*" || m != nil && m.Body == "hello from SimpleX"
	})
	room := first.RoomID
	if m := message(first); !strings.Contains(m.FormattedBody, "<strong>SimpleX</strong>") {
		t.Errorf("formatting lost: %+v", m)
	}

	// Matrix to SimpleX, with formatting.
	resp, err := alice.SendMessageEvent(ctx, room, event.EventMessage, &event.MessageEventContent{
		MsgType: event.MsgText, Body: "hi from Matrix", Format: event.FormatHTML,
		FormattedBody: "hi from <strong>Matrix</strong>",
	})
	if err != nil {
		t.Fatal(err)
	}
	aliceEvent := resp.EventID
	got := p.await(t, "Alice's message", func(r *simplex.Response) bool { return receivedText(r, "hi from *Matrix*") != nil })
	aliceItem := receivedText(got, "hi from *Matrix*").ChatItem.Meta.ItemID

	// Edit from Matrix.
	edit := &event.MessageEventContent{MsgType: event.MsgText, Body: "* hi again"}
	edit.SetEdit(aliceEvent)
	edit.NewContent = &event.MessageEventContent{MsgType: event.MsgText, Body: "hi again"}
	if _, err := alice.SendMessageEvent(ctx, room, event.EventMessage, edit); err != nil {
		t.Fatal(err)
	}
	p.await(t, "the edit", func(r *simplex.Response) bool {
		return r.Type == "chatItemUpdated" && r.ChatItem.ChatItem.Meta.ItemID == aliceItem &&
			r.ChatItem.ChatItem.Content.MsgContent.Text == "hi again"
	})

	// Reaction from Matrix, with the heart's variation selector.
	if _, err := alice.SendReaction(ctx, room, first.ID, "❤️"); err != nil {
		t.Fatal(err)
	}
	p.await(t, "the reaction", func(r *simplex.Response) bool {
		return r.Type == "chatItemReaction" && r.Added && r.Reaction.ChatReaction.Reaction.Emoji == "❤" &&
			r.Reaction.ChatReaction.ChatItem.Meta.ItemID == peerItem
	})

	// SimpleX to Matrix: edit, reaction, delete.
	if _, err := p.Update(ctx, bridgeContact, peerItem, simplex.MsgContent{Type: "text", Text: "hello, edited"}); err != nil {
		t.Fatal(err)
	}
	alice.await(t, "the peer's edit", func(evt *event.Event) bool {
		m := message(evt)
		return m != nil && m.RelatesTo != nil && m.RelatesTo.Type == event.RelReplace &&
			m.RelatesTo.EventID == first.ID && m.NewContent != nil && m.NewContent.Body == "hello, edited"
	})
	if err := p.React(ctx, bridgeContact, aliceItem, true, "👍"); err != nil {
		t.Fatal(err)
	}
	alice.await(t, "the peer's reaction", func(evt *event.Event) bool {
		if evt.Type != event.EventReaction {
			return false
		}
		_ = evt.Content.ParseRaw(evt.Type)
		rel := evt.Content.AsReaction().RelatesTo
		return rel.EventID == aliceEvent && strings.TrimSuffix(rel.Key, "\ufe0f") == "👍"
	})
	if err := p.Delete(ctx, bridgeContact, simplex.DeleteBroadcast, peerItem); err != nil {
		t.Fatal(err)
	}
	alice.await(t, "the peer's deletion", func(evt *event.Event) bool {
		return evt.Type == event.EventRedaction && evt.Redacts == first.ID
	})

	// Deletion from Matrix.
	if _, err := alice.RedactEvent(ctx, room, aliceEvent); err != nil {
		t.Fatal(err)
	}
	p.await(t, "Alice's deletion", func(r *simplex.Response) bool {
		if r.Type != "chatItemsDeleted" {
			return false
		}
		for _, d := range r.ChatItemDeletions {
			if d.DeletedChatItem.ChatItem.Meta.ItemID == aliceItem {
				return true
			}
		}
		return false
	})

	// An image from SimpleX arrives as a Matrix image with the same bytes.
	pic := testPNG(t)
	picPath := filepath.Join(shared, "peer-out.png")
	if err := os.WriteFile(picPath, pic, 0o644); err != nil {
		t.Fatal(err)
	}
	if _, err := p.Send(ctx, bridgeContact, simplex.ComposedMessage{
		FileSource: &simplex.CryptoFile{FilePath: picPath},
		MsgContent: simplex.MsgContent{Type: "image", Text: "a picture",
			Image: "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="},
	}); err != nil {
		t.Fatal(err)
	}
	imgEvt := alice.await(t, "the image", func(evt *event.Event) bool {
		m := message(evt)
		return m != nil && m.MsgType == event.MsgImage
	})
	img := message(imgEvt)
	if img.Body != "a picture" || img.Info == nil || img.Info.Width != 64 {
		t.Errorf("image event = %+v %+v", img, img.Info)
	}
	mxc, err := img.URL.Parse()
	if err != nil {
		t.Fatal(err)
	}
	data, err := alice.DownloadBytes(ctx, mxc)
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(data, pic) {
		t.Errorf("image bytes differ (%d vs %d)", len(data), len(pic))
	}

	// A file from Matrix reaches the peer intact.
	doc := []byte("%PDF-1.4\n% a small test document\n")
	upload, err := alice.UploadBytes(ctx, doc, "application/pdf")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := alice.SendMessageEvent(ctx, room, event.EventMessage, &event.MessageEventContent{
		MsgType: event.MsgFile, Body: "notes.pdf", FileName: "notes.pdf", URL: upload.ContentURI.CUString(),
		Info: &event.FileInfo{MimeType: "application/pdf", Size: len(doc)},
	}); err != nil {
		t.Fatal(err)
	}
	fileEvt := p.await(t, "the file", func(r *simplex.Response) bool {
		return r.Type == "newChatItems" && len(r.ChatItems) > 0 && r.ChatItems[0].ChatItem.File != nil &&
			!r.ChatItems[0].ChatItem.ChatDir.Sent() && r.ChatItems[0].ChatItem.File.FileName == "notes.pdf"
	})
	fileID := fileEvt.ChatItems[0].ChatItem.File.FileID
	gotPath := filepath.Join(shared, "peer-got.pdf")
	if err := p.ReceiveFile(ctx, fileID, gotPath); err != nil {
		t.Fatal(err)
	}
	p.await(t, "the file download", func(r *simplex.Response) bool {
		return r.Type == "rcvFileComplete" && r.ChatItem.ChatItem.File.FileID == fileID
	})
	if received, err := os.ReadFile(gotPath); err != nil || !bytes.Equal(received, doc) {
		t.Errorf("file differs: %q %v", received, err)
	}

	// Groups: the peer invites the bridged profile, which joins by itself.
	group, err := p.Cmd(ctx, fmt.Sprintf(`/_group %d {"displayName":"E2E group","fullName":""}`, p.user.UserID))
	if err != nil {
		t.Fatal(err)
	}
	groupRef := simplex.ChatRef{Type: simplex.ChatTypeGroup, ID: group.GroupInfo.GroupID}
	if _, err := p.Cmd(ctx, fmt.Sprintf("/_add #%d %d member", groupRef.ID, bridgeContact.ID)); err != nil {
		t.Fatal(err)
	}
	p.await(t, "the bridge joining the group", func(r *simplex.Response) bool {
		return r.Type == "joinedGroupMember" || r.Type == "connectedToGroupMember"
	})
	if _, err := p.Send(ctx, groupRef, simplex.ComposedMessage{MsgContent: simplex.MsgContent{Type: "text", Text: "hello group"}}); err != nil {
		t.Fatal(err)
	}
	groupMsg := alice.await(t, "the group message", func(evt *event.Event) bool {
		m := message(evt)
		return m != nil && m.Body == "hello group"
	})
	if groupMsg.RoomID == room {
		t.Error("group message landed in the direct chat")
	}
	if _, err := alice.SendText(ctx, groupMsg.RoomID, "hello back, group"); err != nil {
		t.Fatal(err)
	}
	p.await(t, "Alice in the group", func(r *simplex.Response) bool {
		item := receivedText(r, "hello back, group")
		return item != nil && item.ChatInfo.Type == "group"
	})

	// Starting a chat from Matrix with a one-time invitation link.
	inv, err := p.Cmd(ctx, fmt.Sprintf("/_connect %d", p.user.UserID))
	if err != nil {
		t.Fatal(err)
	}
	var invitation struct {
		ConnLinkInvitation simplex.CreatedConnLink `json:"connLinkInvitation"`
	}
	_ = json.Unmarshal(inv.Raw, &invitation)
	link := invitation.ConnLinkInvitation.Best()
	var created struct {
		RoomID id.RoomID `json:"dm_room_mxid"`
	}
	if code := provision(t, ctx, alice, "POST", "/v3/create_dm/"+url.PathEscape(link), map[string]any{}, &created); code != http.StatusOK && code != http.StatusCreated {
		t.Fatalf("create_dm -> %d", code)
	}
	second := p.await(t, "the second contact", func(r *simplex.Response) bool {
		return r.Type == "contactConnected" && r.Contact.ContactID != bridgeContact.ID
	})
	if _, err := p.Send(ctx, simplex.ChatRef{Type: simplex.ChatTypeDirect, ID: second.Contact.ContactID},
		simplex.ComposedMessage{MsgContent: simplex.MsgContent{Type: "text", Text: "via invitation"}}); err != nil {
		t.Fatal(err)
	}
	viaInvite := alice.await(t, "the message in the started chat", func(evt *event.Event) bool {
		m := message(evt)
		return m != nil && m.Body == "via invitation"
	})
	if created.RoomID != "" && viaInvite.RoomID != created.RoomID {
		t.Errorf("message in %s, create_dm returned %s", viaInvite.RoomID, created.RoomID)
	}

	// Anything but a link is refused with an explanation.
	if code := provision(t, ctx, alice, "GET", "/v3/resolve_identifier/"+url.PathEscape("+4917012345678"), nil, nil); code != http.StatusBadRequest {
		t.Errorf("phone number -> %d, want 400", code)
	}

	// Own profile: Sennit's profile picture screen sets the picture and the
	// name through POST /v3/profile; the peer sees the new profile.
	var caps struct {
		ProfileUpdate bool `json:"profile_update"`
	}
	provision(t, ctx, alice, "GET", "/v3/capabilities", nil, &caps)
	if !caps.ProfileUpdate {
		t.Fatal("capabilities do not offer profile_update")
	}
	loginID := who.Logins[0].ID
	avatarUpload, err := alice.UploadBytes(ctx, testPNG(t), "image/png")
	if err != nil {
		t.Fatal(err)
	}
	profilePath := "/v3/profile?login_id=" + url.QueryEscape(loginID)
	if code := provision(t, ctx, alice, "POST", profilePath, map[string]any{
		"avatar": avatarUpload.ContentURI.CUString(), "name": "Alice Sennit",
	}, nil); code != http.StatusOK {
		t.Fatalf("profile update -> %d", code)
	}
	updated := p.await(t, "the new profile", func(r *simplex.Response) bool {
		return r.Type == "contactUpdated" && r.ToContact != nil && r.ToContact.ContactID == bridgeContact.ID &&
			r.ToContact.Profile.Image != "" && r.ToContact.Profile.DisplayName == "Alice Sennit"
	})
	if img := updated.ToContact.Profile.Image; !strings.HasPrefix(img, "data:image/jpg;base64,") || len(img) > 12_500 {
		t.Errorf("picture as the peer sees it: %d bytes, %.30q", len(img), img)
	}
	provision(t, ctx, alice, "GET", "/v3/whoami", nil, &who)
	if who.Logins[0].Profile.Name != "Alice Sennit" {
		t.Errorf("whoami name = %q", who.Logins[0].Profile.Name)
	}

	// An empty avatar removes the picture and leaves the name.
	if code := provision(t, ctx, alice, "POST", profilePath, map[string]any{"avatar": ""}, nil); code != http.StatusOK {
		t.Fatalf("profile removal -> %d", code)
	}
	p.await(t, "the profile without a picture", func(r *simplex.Response) bool {
		return r.Type == "contactUpdated" && r.ToContact != nil && r.ToContact.ContactID == bridgeContact.ID &&
			r.ToContact.Profile.Image == "" && r.ToContact.Profile.DisplayName == "Alice Sennit"
	})

	// A name SimpleX cannot take is refused, not silently changed.
	if code := provision(t, ctx, alice, "POST", profilePath, map[string]any{"name": "   "}, nil); code != http.StatusBadRequest {
		t.Errorf("blank name -> %d, want 400", code)
	}
}
