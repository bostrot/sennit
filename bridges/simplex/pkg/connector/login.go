package connector

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"fmt"
	"os"
	"strings"
	"time"
	"unicode"

	"maunium.net/go/mautrix/bridgev2"
	"maunium.net/go/mautrix/bridgev2/database"
	"maunium.net/go/mautrix/bridgev2/networkid"
	"maunium.net/go/mautrix/bridgev2/status"

	"github.com/bostrot/sennit/bridges/simplex/pkg/simplex"
)

// FlowNewProfile creates a new SimpleX profile on the server. It is the only
// flow: there is no way to bring an existing profile from a phone (SimpleX
// has no multi-device), and the bridge never asks for a server address or a
// path, so nobody can point it at someone else's database or at an internal
// URL.
const FlowNewProfile = "new-profile"

const (
	stepProfile  = "com.bostrot.sennit.simplex.profile"
	stepComplete = "com.bostrot.sennit.simplex.complete"
)

func (sc *Connector) GetLoginFlows() []bridgev2.LoginFlow {
	return []bridgev2.LoginFlow{{
		Name:        "New SimpleX profile",
		Description: "Create a SimpleX profile on this server. Contacts reach it through its address; existing contacts from your phone must be added again.",
		ID:          FlowNewProfile,
	}}
}

func (sc *Connector) CreateLogin(ctx context.Context, user *bridgev2.User, flowID string) (bridgev2.LoginProcess, error) {
	if flowID != FlowNewProfile {
		return nil, fmt.Errorf("unknown login flow %q", flowID)
	}
	return &profileLogin{connector: sc, user: user}, nil
}

type profileLogin struct {
	connector *Connector
	user      *bridgev2.User
}

var _ bridgev2.LoginProcessUserInput = (*profileLogin)(nil)

func (pl *profileLogin) Start(ctx context.Context) (*bridgev2.LoginStep, error) {
	return &bridgev2.LoginStep{
		Type:   bridgev2.LoginStepTypeUserInput,
		StepID: stepProfile,
		Instructions: "Choose the name your SimpleX contacts will see. " +
			"Messages are decrypted on this server, not on your phone.",
		UserInputParams: &bridgev2.LoginUserInputParams{
			Fields: []bridgev2.LoginInputDataField{{
				Type:        bridgev2.LoginInputFieldTypeUsername,
				ID:          "display_name",
				Name:        "Display name",
				Description: "Shown to your SimpleX contacts. No spaces at the start or end.",
				MaxLength:   64,
				Validate:    cleanDisplayName,
			}},
		},
	}, nil
}

// cleanDisplayName trims and checks a display name the way simplex-chat
// would refuse it, so the error comes before a process is started.
func cleanDisplayName(name string) (string, error) {
	name = strings.TrimSpace(name)
	if name == "" {
		return "", fmt.Errorf("the display name is empty")
	}
	if len([]rune(name)) > 64 {
		return "", fmt.Errorf("the display name is longer than 64 characters")
	}
	first := []rune(name)[0]
	if first == '@' || first == '#' || first == '\'' {
		return "", fmt.Errorf("the display name cannot start with %q", first)
	}
	for _, r := range name {
		if unicode.IsControl(r) {
			return "", fmt.Errorf("the display name contains a control character")
		}
	}
	return name, nil
}

func randomHex(bytes int) string {
	b := make([]byte, bytes)
	if _, err := rand.Read(b); err != nil {
		panic(err)
	}
	return hex.EncodeToString(b)
}

func (pl *profileLogin) SubmitUserInput(ctx context.Context, input map[string]string) (*bridgev2.LoginStep, error) {
	name, err := cleanDisplayName(input["display_name"])
	if err != nil {
		return nil, bridgev2.RespError{ErrCode: "FI.MAU.BAD_INPUT", Err: err.Error(), StatusCode: 400}
	}
	sc := pl.connector
	loginID := networkid.UserLoginID("sx" + randomHex(5))
	meta := &LoginMetadata{DBKey: randomHex(32)}
	pc := sc.processConfig(string(loginID), meta.DBKey)
	pc.DisplayName = name
	log := pl.user.Log.With().Str("login_id", string(loginID)).Logger()

	created := false
	defer func() {
		if !created {
			_ = os.RemoveAll(pc.Dir)
		}
	}()
	startCtx, cancel := context.WithTimeout(ctx, 3*time.Minute)
	defer cancel()
	proc, err := simplex.StartProcess(startCtx, pc, log)
	if err != nil {
		return nil, fmt.Errorf("start simplex-chat: %w", err)
	}
	defer proc.Stop()
	cli, err := simplex.Dial(startCtx, proc.URL(), log, nil)
	if err != nil {
		return nil, fmt.Errorf("connect to simplex-chat: %w", err)
	}
	defer cli.Close()

	user, err := cli.ActiveUser(startCtx)
	if err != nil {
		return nil, fmt.Errorf("read the new profile: %w", err)
	}
	if note := strings.TrimSpace(sc.Config.ProfileNote); note != "" {
		err = cli.UpdateProfile(startCtx, user.UserID, simplex.Profile{
			DisplayName: user.Profile.DisplayName,
			FullName:    user.Profile.FullName,
			ShortDescr:  note,
		})
		if err != nil {
			log.Warn().Err(err).Msg("Could not set the bridge note in the profile")
		}
	}
	address, err := cli.Address(startCtx, user.UserID)
	if err != nil {
		return nil, fmt.Errorf("create the profile's address: %w", err)
	}
	if err := cli.SetAutoAccept(startCtx, user.UserID, sc.Config.AutoAcceptContacts); err != nil {
		log.Warn().Err(err).Msg("Could not change auto-accept for the address")
	}
	meta.UserID = user.UserID
	meta.Address = address.Best()
	// One process per database: this one stops before Connect starts the
	// long-running one.
	cli.Close()
	proc.Stop()

	ul, err := pl.user.NewLogin(ctx, &database.UserLogin{
		ID:         loginID,
		RemoteName: name,
		RemoteProfile: status.RemoteProfile{
			Name:     name,
			Username: meta.Address,
		},
		Metadata: meta,
	}, &bridgev2.NewLoginParams{DeleteOnConflict: true})
	if err != nil {
		return nil, fmt.Errorf("save the login: %w", err)
	}
	created = true
	ul.Client.Connect(ul.Log.WithContext(context.Background()))

	return &bridgev2.LoginStep{
		Type:         bridgev2.LoginStepTypeComplete,
		StepID:       stepComplete,
		Instructions: "Your SimpleX address: " + meta.Address,
		CompleteParams: &bridgev2.LoginCompleteParams{
			UserLoginID: ul.ID,
			UserLogin:   ul,
		},
	}, nil
}

func (pl *profileLogin) Cancel() {}

func (sc *Connector) processConfig(loginID, key string) simplex.ProcessConfig {
	return simplex.ProcessConfig{
		Binary:      sc.Config.SimplexChatPath,
		Dir:         sc.profileDir(loginID),
		Key:         key,
		SMPServers:  sc.Config.SMPServers,
		XFTPServers: sc.Config.XFTPServers,
		ExtraArgs:   sc.Config.ExtraArgs,
	}
}
