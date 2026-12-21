// Package connector is the bridgev2 network connector for SimpleX Chat.
//
// The bridge never speaks the SimpleX protocols itself: every signed-in
// profile gets its own simplex-chat process (pkg/simplex), started and
// stopped by the bridge, which is reached over its local WebSocket API.
// Messages are therefore decrypted on the server that runs the bridge; it is
// meant only for people who run that server themselves.
package connector

import (
	"context"
	"fmt"
	"path/filepath"

	"go.mau.fi/util/configupgrade"
	"maunium.net/go/mautrix/bridgev2"
	"maunium.net/go/mautrix/bridgev2/database"
	"maunium.net/go/mautrix/event"
)

// Connector is the bridgev2 NetworkConnector for SimpleX.
type Connector struct {
	Bridge *bridgev2.Bridge
	Config Config
}

var (
	_ bridgev2.NetworkConnector               = (*Connector)(nil)
	_ bridgev2.ConfigValidatingNetwork        = (*Connector)(nil)
	_ bridgev2.PortalBridgeInfoFillingNetwork = (*Connector)(nil)
)

// BridgeType identifies this bridge in every room's m.bridge event. Sennit
// reads the network from it (the last path segment).
const BridgeType = "github.com/bostrot/sennit/bridges/simplex"

// FillPortalBridgeInfo names the bridge in the m.bridge event of each room.
func (sc *Connector) FillPortalBridgeInfo(portal *bridgev2.Portal, content *event.BridgeEventContent) {
	content.Protocol.ID = BridgeType
}

func (sc *Connector) Init(bridge *bridgev2.Bridge) { sc.Bridge = bridge }

func (sc *Connector) Start(ctx context.Context) error { return nil }

func (sc *Connector) ValidateConfig() error { return sc.Config.Validate() }

func (sc *Connector) GetName() bridgev2.BridgeName {
	return bridgev2.BridgeName{
		DisplayName:          "SimpleX",
		NetworkURL:           "https://simplex.chat",
		NetworkID:            "simplex",
		DefaultPort:          29347,
		DefaultCommandPrefix: "!sx",
	}
}

func (sc *Connector) GetDBMetaTypes() database.MetaTypes {
	return database.MetaTypes{
		UserLogin: func() any { return &LoginMetadata{} },
	}
}

func (sc *Connector) GetCapabilities() *bridgev2.NetworkGeneralCapabilities {
	return &bridgev2.NetworkGeneralCapabilities{
		// The own profile's picture and name, through POST /v3/profile.
		Provisioning: bridgev2.ProvisioningCapabilities{ProfileUpdate: true},
	}
}

func (sc *Connector) GetConfig() (string, any, configupgrade.Upgrader) {
	return ExampleConfig, &sc.Config, configupgrade.SimpleUpgrader(upgradeConfig)
}

func (sc *Connector) GetBridgeInfoVersion() (info, capabilities int) { return 1, 1 }

// LoginMetadata is what the bridge database keeps per SimpleX profile.
type LoginMetadata struct {
	// DBKey encrypts the profile's simplex-chat databases.
	DBKey string `json:"db_key"`
	// UserID is the profile's id in its own database.
	UserID int64 `json:"user_id"`
	// Address is the profile's long-term SimpleX address.
	Address string `json:"address"`
}

func (sc *Connector) LoadUserLogin(ctx context.Context, login *bridgev2.UserLogin) error {
	meta, ok := login.Metadata.(*LoginMetadata)
	if !ok || meta.DBKey == "" {
		return fmt.Errorf("login %s has no SimpleX database key", login.ID)
	}
	login.Client = newClient(sc, login)
	return nil
}

// profileDir is where one login's simplex-chat keeps its data.
func (sc *Connector) profileDir(loginID string) string {
	return filepath.Join(sc.Config.DataDir, loginID)
}
