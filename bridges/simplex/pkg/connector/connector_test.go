package connector

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"image"
	"image/color"
	"image/png"
	"regexp"
	"strings"
	"testing"

	"maunium.net/go/mautrix/bridgev2/networkid"
	"maunium.net/go/mautrix/event"

	"github.com/bostrot/sennit/bridges/simplex/pkg/simplex"
)

func TestIDsRoundTrip(t *testing.T) {
	login := networkid.UserLoginID("sx0a1b2c3d4e")
	for _, ref := range []simplex.ChatRef{
		{Type: simplex.ChatTypeDirect, ID: 3},
		{Type: simplex.ChatTypeGroup, ID: 42},
	} {
		gotLogin, gotRef, ok := parsePortalID(portalID(login, ref))
		if !ok || gotLogin != login || gotRef != ref {
			t.Errorf("portal %v came back as %v %v %v", ref, gotLogin, gotRef, ok)
		}
	}
	for _, id := range []networkid.UserID{contactUserID(login, 3), memberUserID(login, 9), selfUserID(login)} {
		ref, ok := parseUserID(id)
		if !ok || ref.Login != login {
			t.Errorf("user %s did not parse: %+v", id, ref)
		}
	}
	if ref, _ := parseUserID(memberUserID(login, 9)); !ref.IsMember || ref.Member != 9 {
		t.Errorf("member ref = %+v", ref)
	}
	if n, ok := parseMessageID(messageID(login, 1234)); !ok || n != 1234 {
		t.Errorf("message id = %d %v", n, ok)
	}
	if _, _, ok := parsePortalID("nonsense"); ok {
		t.Error("parsed a portal id that is not one")
	}
}

// Every id must survive as a Matrix localpart (lowercase, digits, . _ = - /),
// since the bridge's username template puts it there unescaped.
func TestIDsAreValidLocalparts(t *testing.T) {
	login := networkid.UserLoginID("sx" + randomHex(5))
	valid := regexp.MustCompile(`^[a-z0-9._=\-/]+$`)
	for _, id := range []networkid.UserID{contactUserID(login, 3), memberUserID(login, 12), selfUserID(login)} {
		if !valid.MatchString(string(id)) {
			t.Errorf("%q is not a valid localpart", id)
		}
	}
}

func TestGroupMembersWhoAreContactsShareTheContactGhost(t *testing.T) {
	login := networkid.UserLoginID("sxabc")
	contactID := int64(5)
	withContact := simplex.GroupMember{GroupMemberID: 9, MemberContactID: &contactID}
	if got := memberSenderID(login, withContact); got != contactUserID(login, 5) {
		t.Errorf("member with contact -> %s", got)
	}
	stranger := simplex.GroupMember{GroupMemberID: 9}
	if got := memberSenderID(login, stranger); got != memberUserID(login, 9) {
		t.Errorf("stranger -> %s", got)
	}
}

func TestFormattedTextToHTML(t *testing.T) {
	var spans []simplex.FormattedText
	// As simplex-chat 7.1.5 parses "a _it_ ~st~ `code` https://example.com [x](https://e.org) *b*".
	raw := `[{"text": "a "}, {"format": {"type": "italic"}, "text": "it"}, {"text": " "}, {"format": {"type": "strikeThrough"}, "text": "st"}, {"text": " "}, {"format": {"type": "snippet"}, "text": "code"}, {"text": " "}, {"format": {"type": "uri"}, "text": "https://example.com"}, {"text": " "}, {"format": {"type": "hyperLink", "showText": "x", "linkUri": "https://e.org"}, "text": "[x](https://e.org)"}, {"text": " "}, {"format": {"type": "bold", "singleStar": true}, "text": "b<"}]`
	if err := json.Unmarshal([]byte(raw), &spans); err != nil {
		t.Fatal(err)
	}
	got := formattedToHTML(spans)
	want := `a <em>it</em> <del>st</del> <code>code</code> <a href="https://example.com">https://example.com</a> <a href="https://e.org">x</a> <strong>b&lt;</strong>`
	if got != want {
		t.Errorf("html =\n%s\nwant\n%s", got, want)
	}
	if formattedToHTML([]simplex.FormattedText{{Text: "plain"}}) != "" {
		t.Error("plain text produced HTML")
	}
}

func TestMatrixHTMLToSimplexMarkdown(t *testing.T) {
	content := &event.MessageEventContent{
		MsgType:       event.MsgText,
		Body:          "fallback",
		Format:        event.FormatHTML,
		FormattedBody: `<strong>bold</strong> and <em>it</em>, <del>gone</del>, <code>x()</code> <a href="https://e.org">site</a>`,
	}
	got := simplexText(context.Background(), content)
	want := "*bold* and _it_, ~gone~, `x()` [site](https://e.org)"
	if got != want {
		t.Errorf("text = %q, want %q", got, want)
	}
	emote := &event.MessageEventContent{MsgType: event.MsgEmote, Body: "waves"}
	if got := simplexText(context.Background(), emote); got != "* waves" {
		t.Errorf("emote = %q", got)
	}
}

func TestReactionsMapOntoSimplexSet(t *testing.T) {
	for in, want := range map[string]string{
		"👍":  "👍",
		"❤️": "❤",
		"❤":  "❤",
		"✅":  "✅",
		"🦄":  "",
		"":   "",
	} {
		if got := NormalizeReaction(in); got != want {
			t.Errorf("NormalizeReaction(%q) = %q, want %q", in, got, want)
		}
	}
	if reactionForMatrix("❤") != "❤️" {
		t.Error("heart not shown with emoji presentation")
	}
	for _, r := range capabilities.AllowedReactions {
		if NormalizeReaction(r) == "" {
			t.Errorf("advertised reaction %q is refused", r)
		}
	}
}

func TestThumbnailIsSmallJPEG(t *testing.T) {
	img := image.NewRGBA(image.Rect(0, 0, 3000, 2000))
	for x := 0; x < 3000; x += 7 {
		for y := 0; y < 2000; y += 5 {
			img.Set(x, y, color.RGBA{uint8(x), uint8(y), uint8(x ^ y), 255})
		}
	}
	var buf bytes.Buffer
	if err := png.Encode(&buf, img); err != nil {
		t.Fatal(err)
	}
	uri, ok := thumbnailDataURI(buf.Bytes())
	if !ok || !strings.HasPrefix(uri, "data:image/jpg;base64,") {
		t.Fatalf("thumbnail = %.40s %v", uri, ok)
	}
	data, err := base64.StdEncoding.DecodeString(strings.TrimPrefix(uri, "data:image/jpg;base64,"))
	if err != nil {
		t.Fatal(err)
	}
	cfg, format, err := image.DecodeConfig(bytes.NewReader(data))
	if err != nil || format != "jpeg" || cfg.Width != 1024 || cfg.Height != 682 {
		t.Fatalf("thumbnail %s %dx%d %v", format, cfg.Width, cfg.Height, err)
	}
	if _, ok := thumbnailDataURI([]byte("not an image")); ok {
		t.Error("thumbnail from garbage")
	}
}

func TestOutgoingNamesStayInTheFolder(t *testing.T) {
	for in, want := range map[string]string{
		"../../etc/passwd": "passwd",
		"holiday.jpg":      "holiday.jpg",
		"":                 "image.png",
		"a\x00b.txt":       "a_b.txt",
	} {
		if got := outgoingName(in, "image/png"); got != want {
			t.Errorf("outgoingName(%q) = %q, want %q", in, got, want)
		}
	}
}

func TestDisplayNames(t *testing.T) {
	for in, ok := range map[string]bool{
		"  Ada  ":               true,
		"":                      false,
		"   ":                   false,
		"@admin":                false,
		"#group":                false,
		"line\nbreak":           false,
		strings.Repeat("x", 65): false,
	} {
		got, err := cleanDisplayName(in)
		if (err == nil) != ok {
			t.Errorf("cleanDisplayName(%q) = %q, %v", in, got, err)
		}
	}
	if got, _ := cleanDisplayName("  Ada  "); got != "Ada" {
		t.Errorf("not trimmed: %q", got)
	}
}

func TestMediaContentKinds(t *testing.T) {
	var buf bytes.Buffer
	_ = png.Encode(&buf, image.NewRGBA(image.Rect(0, 0, 4, 3)))
	img := mediaContent(&simplex.MsgContent{Type: "image"}, "p.png", buf.Bytes())
	if img.MsgType != event.MsgImage || img.Info.Width != 4 || img.Info.Height != 3 || img.Info.MimeType != "image/png" {
		t.Errorf("image = %+v %+v", img, img.Info)
	}
	voice := mediaContent(&simplex.MsgContent{Type: "voice", Duration: 7}, "v.m4a", []byte("x"))
	if voice.MsgType != event.MsgAudio || voice.MSC3245Voice == nil || voice.Info.Duration != 7000 {
		t.Errorf("voice = %+v", voice)
	}
	file := mediaContent(&simplex.MsgContent{Type: "file"}, "doc.pdf", []byte("%PDF-1.4"))
	if file.MsgType != event.MsgFile || file.FileName != "doc.pdf" {
		t.Errorf("file = %+v", file)
	}
}

func TestExampleConfigIsComplete(t *testing.T) {
	for _, key := range []string{"simplex_chat_path", "data_dir", "smp_servers", "xftp_servers",
		"extra_args", "auto_accept_contacts", "auto_join_groups", "profile_note", "max_file_size"} {
		if !strings.Contains(ExampleConfig, key+":") {
			t.Errorf("example config lacks %s", key)
		}
	}
}

func TestBridgeInfoNamesTheNetwork(t *testing.T) {
	var content event.BridgeEventContent
	(&Connector{}).FillPortalBridgeInfo(nil, &content)
	if !strings.HasSuffix(content.Protocol.ID, "/simplex") {
		t.Errorf("protocol id = %q; Sennit reads the network from its last segment", content.Protocol.ID)
	}
}
