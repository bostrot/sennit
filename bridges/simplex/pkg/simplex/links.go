package simplex

import (
	"net/url"
	"regexp"
	"strings"
)

// linkPattern finds SimpleX links in text: the app scheme (simplex:/…), the
// web form on simplex.chat, and short links on any SMP server
// (https://<server>/a#…, /c#, /g#, /i#).
var linkPattern = regexp.MustCompile(`(?i)(?:simplex:/[^\s]+|https://(?:www\.)?simplex\.chat/(?:contact|invitation)#[^\s]+|https://[a-z0-9.-]+(?::\d+)?/[acgi]#[^\s]+)`)

// FindLink returns the first SimpleX link in s, or "".
func FindLink(s string) string {
	return strings.TrimRight(linkPattern.FindString(s), ".,;:!?)>\"'")
}

// IsLink reports whether s, trimmed, is exactly one SimpleX link.
func IsLink(s string) bool {
	s = strings.TrimSpace(s)
	if s == "" || strings.ContainsAny(s, " \t\n") {
		return false
	}
	if FindLink(s) != s {
		return false
	}
	if strings.HasPrefix(strings.ToLower(s), "simplex:/") {
		return true
	}
	_, err := url.Parse(s)
	return err == nil
}
