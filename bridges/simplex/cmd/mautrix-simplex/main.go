// mautrix-simplex bridges SimpleX Chat to Matrix for people who run their own
// server. It starts one simplex-chat process per profile and is experimental.
package main

import (
	"maunium.net/go/mautrix/bridgev2/matrix/mxmain"

	"github.com/bostrot/sennit/bridges/simplex/pkg/connector"
)

// Set at build time with -ldflags -X.
var (
	Tag       = "unknown"
	Commit    = "unknown"
	BuildTime = "unknown"
)

func main() {
	m := mxmain.BridgeMain{
		Name:        "mautrix-simplex",
		Description: "An experimental Matrix-SimpleX bridge for self-hosted Sennit servers",
		URL:         "https://github.com/bostrot/sennit/tree/main/bridges/simplex",
		Version:     "0.1.0",
		Connector:   &connector.Connector{},
	}
	m.InitVersion(Tag, Commit, BuildTime)
	m.Run()
}
