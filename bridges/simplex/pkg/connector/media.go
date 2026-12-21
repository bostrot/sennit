package connector

import (
	"bytes"
	"encoding/base64"
	"errors"
	"fmt"
	"image"
	"image/jpeg"
	"net/http"
	"path/filepath"
	"strings"

	// Decoders for thumbnails of images sent from Matrix.
	_ "image/gif"
	_ "image/png"

	"golang.org/x/image/draw"
	_ "golang.org/x/image/webp"
	"maunium.net/go/mautrix/event"

	"github.com/bostrot/sennit/bridges/simplex/pkg/simplex"
)

// mediaContent describes a received SimpleX file as a Matrix media message.
func mediaContent(mc *simplex.MsgContent, fileName string, data []byte) *event.MessageEventContent {
	mime := http.DetectContentType(data)
	content := &event.MessageEventContent{
		Body:     fileName,
		FileName: fileName,
		Info:     &event.FileInfo{MimeType: mime, Size: len(data)},
	}
	switch {
	case mc != nil && mc.Type == "image":
		content.MsgType = event.MsgImage
		if cfg, _, err := image.DecodeConfig(bytes.NewReader(data)); err == nil {
			content.Info.Width, content.Info.Height = cfg.Width, cfg.Height
		}
	case mc != nil && mc.Type == "video":
		content.MsgType = event.MsgVideo
		content.Info.Duration = mc.Duration * 1000
	case mc != nil && mc.Type == "voice":
		content.MsgType = event.MsgAudio
		content.Info.Duration = mc.Duration * 1000
		content.MSC3245Voice = &event.MSC3245Voice{}
	default:
		content.MsgType = event.MsgFile
	}
	return content
}

// thumbnailDataURI makes the small preview SimpleX shows before an image is
// downloaded: a JPEG data URI of at most 1024 px on the longer side.
func thumbnailDataURI(data []byte) (string, bool) {
	src, _, err := image.Decode(bytes.NewReader(data))
	if err != nil {
		return "", false
	}
	b := src.Bounds()
	w, h := b.Dx(), b.Dy()
	if w <= 0 || h <= 0 {
		return "", false
	}
	const edge = 1024
	if w > edge || h > edge {
		if w > h {
			h, w = h*edge/w, edge
		} else {
			w, h = w*edge/h, edge
		}
	}
	dst := image.NewRGBA(image.Rect(0, 0, max(w, 1), max(h, 1)))
	draw.ApproxBiLinear.Scale(dst, dst.Bounds(), src, b, draw.Over, nil)
	// SimpleX keeps the preview inside the message, so it must stay small.
	for _, quality := range []int{70, 50, 30} {
		var out bytes.Buffer
		if err := jpeg.Encode(&out, dst, &jpeg.Options{Quality: quality}); err != nil {
			return "", false
		}
		if out.Len() < 12_000 || quality == 30 {
			return "data:image/jpg;base64," + base64.StdEncoding.EncodeToString(out.Bytes()), true
		}
	}
	return "", false
}

// outgoingName is a safe file name for a file sent from Matrix.
func outgoingName(name, mime string) string {
	name = filepath.Base(strings.TrimSpace(name))
	name = strings.Map(func(r rune) rune {
		if r == '/' || r == '\\' || r == 0 || r < 32 {
			return '_'
		}
		return r
	}, name)
	if name == "" || name == "." || name == ".." {
		name = "file"
		if strings.HasPrefix(mime, "image/") {
			name = "image." + strings.TrimPrefix(mime, "image/")
		}
	}
	if len(name) > 120 {
		ext := filepath.Ext(name)
		if len(ext) > 10 {
			ext = ""
		}
		name = name[:120-len(ext)] + ext
	}
	return name
}

// maxProfileImageSize is the largest profile picture SimpleX takes: the
// whole data URI, as the SimpleX apps cap it (resizeImageToStrSize with
// maxDataSize 12500). The profile travels inside one SMP message to every
// contact, so it must stay that small.
const maxProfileImageSize = 12_500

// maxProfileSourcePixels refuses images whose decoded size alone would use
// hundreds of megabytes.
const maxProfileSourcePixels = 40_000_000

var errProfileImageTooLarge = errors.New("the picture cannot be made small enough for SimpleX")

// profileImageDataURI turns a picture into a SimpleX profile image: cropped
// to its centre square like the SimpleX apps do, scaled down and encoded as
// a JPEG data URI of at most maxProfileImageSize bytes.
func profileImageDataURI(data []byte) (string, error) {
	cfg, _, err := image.DecodeConfig(bytes.NewReader(data))
	if err != nil {
		return "", fmt.Errorf("not a picture SimpleX can show: %w", err)
	}
	if cfg.Width <= 0 || cfg.Height <= 0 || cfg.Width*cfg.Height > maxProfileSourcePixels {
		return "", fmt.Errorf("picture of %d×%d pixels is too large", cfg.Width, cfg.Height)
	}
	src, _, err := image.Decode(bytes.NewReader(data))
	if err != nil {
		return "", fmt.Errorf("not a picture SimpleX can show: %w", err)
	}
	b := src.Bounds()
	side := min(b.Dx(), b.Dy())
	crop := image.Rect(0, 0, side, side).Add(image.Pt(b.Min.X+(b.Dx()-side)/2, b.Min.Y+(b.Dy()-side)/2))
	const prefix = "data:image/jpg;base64,"
	for _, edge := range []int{192, 128, 96, 64} {
		edge = min(edge, side)
		dst := image.NewRGBA(image.Rect(0, 0, edge, edge))
		// White under transparent pixels: JPEG has no alpha.
		draw.Draw(dst, dst.Bounds(), image.White, image.Point{}, draw.Src)
		draw.ApproxBiLinear.Scale(dst, dst.Bounds(), src, crop, draw.Over, nil)
		for _, quality := range []int{85, 75, 65, 55, 45, 35} {
			var out bytes.Buffer
			if err := jpeg.Encode(&out, dst, &jpeg.Options{Quality: quality}); err != nil {
				return "", err
			}
			if len(prefix)+base64.StdEncoding.EncodedLen(out.Len()) <= maxProfileImageSize {
				return prefix + base64.StdEncoding.EncodeToString(out.Bytes()), nil
			}
		}
	}
	return "", errProfileImageTooLarge
}
