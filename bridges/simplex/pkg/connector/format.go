package connector

import (
	"context"
	"encoding/json"
	"fmt"
	"html"
	"strings"

	"maunium.net/go/mautrix/event"
	"maunium.net/go/mautrix/format"

	"github.com/bostrot/sennit/bridges/simplex/pkg/simplex"
)

type spanFormat struct {
	Type       string `json:"type"`
	ShowText   string `json:"showText"`
	LinkURI    string `json:"linkUri"`
	SimplexURI string `json:"simplexUri"`
}

// formattedToHTML renders SimpleX's parsed markdown as Matrix HTML. It
// returns "" when the text has no formatting worth sending as HTML.
func formattedToHTML(spans []simplex.FormattedText) string {
	if len(spans) == 0 {
		return ""
	}
	var b strings.Builder
	formatted := false
	for _, span := range spans {
		text := html.EscapeString(span.Text)
		if len(span.Format) == 0 || string(span.Format) == "null" {
			b.WriteString(text)
			continue
		}
		var f spanFormat
		if json.Unmarshal(span.Format, &f) != nil {
			b.WriteString(text)
			continue
		}
		formatted = true
		switch f.Type {
		case "bold":
			b.WriteString("<strong>" + text + "</strong>")
		case "italic":
			b.WriteString("<em>" + text + "</em>")
		case "strikeThrough":
			b.WriteString("<del>" + text + "</del>")
		case "snippet":
			b.WriteString("<code>" + text + "</code>")
		case "secret":
			b.WriteString("<span data-mx-spoiler>" + text + "</span>")
		case "uri":
			b.WriteString(`<a href="` + html.EscapeString(withScheme(span.Text)) + `">` + text + "</a>")
		case "hyperLink":
			label := f.ShowText
			if label == "" {
				label = f.LinkURI
			}
			b.WriteString(`<a href="` + html.EscapeString(f.LinkURI) + `">` + html.EscapeString(label) + "</a>")
		case "simplexLink":
			label := f.ShowText
			if label == "" {
				label = span.Text
			}
			b.WriteString(`<a href="` + html.EscapeString(span.Text) + `">` + html.EscapeString(label) + "</a>")
		default:
			// Colours, small text, mentions, phone numbers: the text is enough.
			b.WriteString(text)
		}
	}
	if !formatted {
		return ""
	}
	return strings.ReplaceAll(b.String(), "\n", "<br>")
}

func withScheme(uri string) string {
	if strings.Contains(uri, "://") {
		return uri
	}
	return "https://" + uri
}

// textContent is a SimpleX text message as a Matrix text message.
func textContent(text string, spans []simplex.FormattedText) *event.MessageEventContent {
	content := &event.MessageEventContent{MsgType: event.MsgText, Body: text}
	if h := formattedToHTML(spans); h != "" {
		content.Format = event.FormatHTML
		content.FormattedBody = h
	}
	return content
}

// matrixToSimplex is the parser that turns Matrix HTML into SimpleX's
// markdown: *bold*, _italic_, ~strike~, `code`, [text](url).
var matrixToSimplex = &format.HTMLParser{
	TabsToSpaces: 4,
	Newline:      "\n",
	BoldConverter: func(s string, _ format.Context) string {
		return wrapMarkdown("*", s)
	},
	ItalicConverter: func(s string, _ format.Context) string {
		return wrapMarkdown("_", s)
	},
	StrikethroughConverter: func(s string, _ format.Context) string {
		return wrapMarkdown("~", s)
	},
	MonospaceConverter: func(s string, _ format.Context) string {
		return wrapMarkdown("`", s)
	},
	MonospaceBlockConverter: func(code, _ string, _ format.Context) string {
		return wrapMarkdown("`", strings.TrimRight(code, "\n"))
	},
	SpoilerConverter: func(text, _ string, _ format.Context) string {
		return wrapMarkdown("#", text)
	},
	LinkConverter: func(text, href string, _ format.Context) string {
		if text == href || href == "" {
			return text
		}
		return "[" + text + "](" + href + ")"
	},
	PillConverter: func(displayname, mxid, eventID string, _ format.Context) string {
		if displayname != "" {
			return displayname
		}
		return mxid
	},
}

// wrapMarkdown puts markers around s, outside any surrounding spaces:
// SimpleX does not treat "* bold *" as bold.
func wrapMarkdown(marker, s string) string {
	trimmed := strings.TrimSpace(s)
	if trimmed == "" {
		return s
	}
	start := strings.Index(s, trimmed)
	return s[:start] + marker + trimmed + marker + s[start+len(trimmed):]
}

// simplexText is the text of a Matrix message as SimpleX should get it.
func simplexText(ctx context.Context, content *event.MessageEventContent) string {
	text := content.Body
	if content.Format == event.FormatHTML && content.FormattedBody != "" {
		text = matrixToSimplex.Parse(content.FormattedBody, format.NewContext(ctx))
	}
	if content.MsgType == event.MsgEmote {
		text = "* " + text
	}
	return text
}

// fallbackNotice is a message part saying something could not be bridged.
func fallbackNotice(format string, args ...any) *event.MessageEventContent {
	return &event.MessageEventContent{MsgType: event.MsgNotice, Body: fmt.Sprintf(format, args...)}
}
