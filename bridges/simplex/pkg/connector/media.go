package connector

import (
	"bytes"
	"encoding/base64"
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
