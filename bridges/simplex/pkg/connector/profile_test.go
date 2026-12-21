package connector

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"image"
	"image/color"
	"image/jpeg"
	"image/png"
	"math/rand/v2"
	"strings"
	"testing"

	"maunium.net/go/mautrix/bridgev2"
	"maunium.net/go/mautrix/id"

	"github.com/bostrot/sennit/bridges/simplex/pkg/simplex"
)

// noisyPNG is a picture that compresses badly, so the encoder has to work to
// fit it: a red left third, then noise.
func noisyPNG(t *testing.T, w, h int) []byte {
	t.Helper()
	img := image.NewRGBA(image.Rect(0, 0, w, h))
	r := rand.New(rand.NewPCG(1, 2))
	for y := 0; y < h; y++ {
		for x := 0; x < w; x++ {
			if x < w/3 {
				img.Set(x, y, color.RGBA{R: 255, A: 255})
				continue
			}
			img.Set(x, y, color.RGBA{R: uint8(r.IntN(256)), G: uint8(r.IntN(256)), B: uint8(r.IntN(256)), A: 255})
		}
	}
	var buf bytes.Buffer
	if err := png.Encode(&buf, img); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

func decodeDataURI(t *testing.T, uri string) image.Image {
	t.Helper()
	data, ok := strings.CutPrefix(uri, "data:image/jpg;base64,")
	if !ok {
		t.Fatalf("not a JPEG data URI: %.40q", uri)
	}
	raw, err := base64.StdEncoding.DecodeString(data)
	if err != nil {
		t.Fatal(err)
	}
	img, err := jpeg.Decode(bytes.NewReader(raw))
	if err != nil {
		t.Fatal(err)
	}
	return img
}

func TestProfileImageFitsSimplexLimit(t *testing.T) {
	uri, err := profileImageDataURI(noisyPNG(t, 1600, 1200))
	if err != nil {
		t.Fatal(err)
	}
	if len(uri) > maxProfileImageSize {
		t.Fatalf("data URI is %d bytes, limit %d", len(uri), maxProfileImageSize)
	}
	b := decodeDataURI(t, uri).Bounds()
	if b.Dx() != b.Dy() || b.Dx() > 192 {
		t.Fatalf("picture is %dx%d, want a square of at most 192", b.Dx(), b.Dy())
	}
}

// A landscape picture loses its sides, not its middle: of 1500×500 with a
// red left third, the centre square is all noise.
func TestProfileImageCropsTheCentre(t *testing.T) {
	uri, err := profileImageDataURI(noisyPNG(t, 1500, 500))
	if err != nil {
		t.Fatal(err)
	}
	img := decodeDataURI(t, uri)
	b := img.Bounds()
	reds := 0
	for y := b.Min.Y; y < b.Max.Y; y++ {
		r, g, bl, _ := img.At(b.Min.X+1, y).RGBA()
		if r > 0xd000 && g < 0x3000 && bl < 0x3000 {
			reds++
		}
	}
	if reds > b.Dy()/4 {
		t.Fatalf("left edge is red in %d of %d rows: not cropped from the centre", reds, b.Dy())
	}
}

func TestProfileImageKeepsSmallPictures(t *testing.T) {
	uri, err := profileImageDataURI(noisyPNG(t, 40, 60))
	if err != nil {
		t.Fatal(err)
	}
	if b := decodeDataURI(t, uri).Bounds(); b.Dx() != 40 || b.Dy() != 40 {
		t.Fatalf("picture is %dx%d, want 40x40", b.Dx(), b.Dy())
	}
}

func TestProfileImageRefusesNonImages(t *testing.T) {
	if _, err := profileImageDataURI([]byte("not a picture")); err == nil {
		t.Fatal("encoded garbage")
	}
}

func TestProfileChangesAvatar(t *testing.T) {
	pic := noisyPNG(t, 300, 300)
	var asked id.ContentURIString
	download := func(_ context.Context, uri id.ContentURIString) ([]byte, error) {
		asked = uri
		return pic, nil
	}
	avatar := id.ContentURIString("mxc://example.org/abc")
	set, remove, err := profileChanges(context.Background(),
		&bridgev2.ProfileUpdateParams{Avatar: &avatar}, simplex.LocalProfile{}, download)
	if err != nil {
		t.Fatal(err)
	}
	if asked != avatar {
		t.Errorf("downloaded %q", asked)
	}
	img, _ := set["image"].(string)
	if !strings.HasPrefix(img, "data:image/jpg;base64,") || len(remove) != 0 || len(set) != 1 {
		t.Fatalf("set = %.60v, remove = %v", set, remove)
	}
}

func TestProfileChangesRemoveAvatar(t *testing.T) {
	empty := id.ContentURIString("")
	set, remove, err := profileChanges(context.Background(),
		&bridgev2.ProfileUpdateParams{Avatar: &empty}, simplex.LocalProfile{},
		func(context.Context, id.ContentURIString) ([]byte, error) {
			t.Fatal("downloaded for a removal")
			return nil, nil
		})
	if err != nil {
		t.Fatal(err)
	}
	if len(set) != 0 || len(remove) != 1 || remove[0] != "image" {
		t.Fatalf("set = %v, remove = %v", set, remove)
	}
}

func TestProfileChangesPassDownloadErrors(t *testing.T) {
	avatar := id.ContentURIString("mxc://example.org/gone")
	boom := errors.New("gone")
	_, _, err := profileChanges(context.Background(),
		&bridgev2.ProfileUpdateParams{Avatar: &avatar}, simplex.LocalProfile{},
		func(context.Context, id.ContentURIString) ([]byte, error) { return nil, boom })
	if !errors.Is(err, boom) {
		t.Fatalf("err = %v", err)
	}
}

func TestProfileChangesName(t *testing.T) {
	name := "  Ada  "
	params := &bridgev2.ProfileUpdateParams{Name: &name}
	// A full name that only repeated the old name goes, or it would keep
	// showing instead of the new one.
	set, _, err := profileChanges(context.Background(), params,
		simplex.LocalProfile{DisplayName: "old", FullName: "old"}, nil)
	if err != nil {
		t.Fatal(err)
	}
	if set["displayName"] != "Ada" || set["fullName"] != "" {
		t.Fatalf("set = %v", set)
	}
	// A full name of its own stays.
	set, _, _ = profileChanges(context.Background(), params,
		simplex.LocalProfile{DisplayName: "old", FullName: "Ada Lovelace"}, nil)
	if _, ok := set["fullName"]; ok {
		t.Fatalf("full name changed: %v", set)
	}
	blank := " "
	if _, _, err := profileChanges(context.Background(),
		&bridgev2.ProfileUpdateParams{Name: &blank}, simplex.LocalProfile{}, nil); err == nil {
		t.Fatal("accepted an empty name")
	}
}

func TestInvalidNameErrorSuggestsAValidOne(t *testing.T) {
	err := &simplex.CmdError{Command: "/_profile 1 {}", Raw: json.RawMessage(
		`{"type":"error","errorType":{"type":"invalidDisplayName","displayName":"@ada","validName":"ada"}}`)}
	if msg := cmdErrorMessage(err); !strings.Contains(msg, `"ada"`) {
		t.Fatalf("message = %q", msg)
	}
}

func TestCapabilitiesAdvertiseProfileUpdate(t *testing.T) {
	if !(&Connector{}).GetCapabilities().Provisioning.ProfileUpdate {
		t.Fatal("profile_update is not advertised")
	}
}
