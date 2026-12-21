package connector

import (
	"context"
	"errors"
	"os"
	"sync"
	"time"

	"github.com/rs/zerolog"
	"maunium.net/go/mautrix/bridgev2"
	"maunium.net/go/mautrix/bridgev2/networkid"
	"maunium.net/go/mautrix/bridgev2/status"

	"github.com/bostrot/sennit/bridges/simplex/pkg/simplex"
)

// Client is one signed-in SimpleX profile: a supervised simplex-chat process
// and the WebSocket connection to it.
type Client struct {
	connector *Connector
	login     *bridgev2.UserLogin
	log       zerolog.Logger

	mu sync.RWMutex
	// profileMu keeps profile updates from interleaving their
	// read-merge-write of the SimpleX profile.
	profileMu sync.Mutex
	cli       *simplex.Client
	user      *simplex.User
	contacts  map[int64]simplex.Contact
	members   map[int64]simplex.GroupMember
	groups    map[int64]simplex.GroupInfo

	// pendingFiles are messages waiting for their file before they are
	// bridged, by SimpleX file id.
	pendingFiles map[int64]simplex.AChatItem
	// sentFiles are local copies of files sent from Matrix, deleted once
	// simplex-chat has uploaded them.
	sentFiles map[int64]string

	events  chan *simplex.Response
	stop    chan struct{}
	stopped chan struct{}
	runOnce sync.Once
}

var (
	_ bridgev2.NetworkAPI                    = (*Client)(nil)
	_ bridgev2.EditHandlingNetworkAPI        = (*Client)(nil)
	_ bridgev2.ReactionHandlingNetworkAPI    = (*Client)(nil)
	_ bridgev2.RedactionHandlingNetworkAPI   = (*Client)(nil)
	_ bridgev2.ReadReceiptHandlingNetworkAPI = (*Client)(nil)
	_ bridgev2.IdentifierResolvingNetworkAPI = (*Client)(nil)
	_ bridgev2.NetworkAPIWithUserID          = (*Client)(nil)
)

func newClient(sc *Connector, login *bridgev2.UserLogin) *Client {
	return &Client{
		connector:    sc,
		login:        login,
		log:          login.Log.With().Str("component", "simplex").Logger(),
		contacts:     make(map[int64]simplex.Contact),
		members:      make(map[int64]simplex.GroupMember),
		groups:       make(map[int64]simplex.GroupInfo),
		pendingFiles: make(map[int64]simplex.AChatItem),
		sentFiles:    make(map[int64]string),
		events:       make(chan *simplex.Response, 1024),
		stop:         make(chan struct{}),
		stopped:      make(chan struct{}),
	}
}

func (c *Client) meta() *LoginMetadata { return c.login.Metadata.(*LoginMetadata) }

func (c *Client) api() (*simplex.Client, error) {
	c.mu.RLock()
	defer c.mu.RUnlock()
	if c.cli == nil {
		return nil, errors.New("simplex-chat is not running")
	}
	return c.cli, nil
}

// Connect starts the supervised process. It returns at once; the bridge
// state reports how it goes.
func (c *Client) Connect(ctx context.Context) {
	c.runOnce.Do(func() {
		go c.supervise()
		go c.handleEvents()
	})
}

func (c *Client) Disconnect() {
	select {
	case <-c.stop:
	default:
		close(c.stop)
	}
	select {
	case <-c.stopped:
	case <-time.After(20 * time.Second):
	}
}

func (c *Client) IsLoggedIn() bool { return true }

// LogoutRemote deletes the profile: its databases are encrypted with a key
// only this login holds, and that key goes with the login.
func (c *Client) LogoutRemote(ctx context.Context) {
	c.Disconnect()
	if err := os.RemoveAll(c.connector.profileDir(string(c.login.ID))); err != nil {
		c.log.Err(err).Msg("Could not delete the SimpleX profile folder")
	}
}

func (c *Client) IsThisUser(ctx context.Context, userID networkid.UserID) bool {
	return userID == selfUserID(c.login.ID)
}

func (c *Client) GetUserID() networkid.UserID { return selfUserID(c.login.ID) }

// supervise keeps simplex-chat running, restarting it with backoff.
func (c *Client) supervise() {
	defer close(c.stopped)
	backoff := 2 * time.Second
	for {
		started := time.Now()
		err := c.runProcess()
		select {
		case <-c.stop:
			return
		default:
		}
		if time.Since(started) > 5*time.Minute {
			backoff = 2 * time.Second
		}
		c.log.Warn().Err(err).Dur("retry_in", backoff).Msg("simplex-chat stopped; restarting")
		c.login.BridgeState.Send(status.BridgeState{
			StateEvent: status.StateTransientDisconnect,
			Error:      "simplex-disconnected",
			Message:    "SimpleX is restarting",
		})
		select {
		case <-c.stop:
			return
		case <-time.After(backoff):
		}
		backoff = min(backoff*2, 5*time.Minute)
	}
}

func (c *Client) runProcess() error {
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	go func() {
		select {
		case <-c.stop:
			cancel()
		case <-ctx.Done():
		}
	}()
	c.login.BridgeState.Send(status.BridgeState{StateEvent: status.StateConnecting})
	pc := c.connector.processConfig(string(c.login.ID), c.meta().DBKey)
	proc, err := simplex.StartProcess(ctx, pc, c.log.With().Str("component", "simplex-chat").Logger())
	if err != nil {
		c.login.BridgeState.Send(status.BridgeState{
			StateEvent: status.StateUnknownError,
			Error:      "simplex-start-failed",
			Message:    err.Error(),
		})
		return err
	}
	defer proc.Stop()
	cli, err := simplex.Dial(ctx, proc.URL(), c.log, c.enqueue)
	if err != nil {
		return err
	}
	defer cli.Close()

	user, err := cli.ActiveUser(ctx)
	if err != nil {
		return err
	}
	c.mu.Lock()
	c.cli = cli
	c.user = user
	c.mu.Unlock()
	defer func() {
		c.mu.Lock()
		c.cli = nil
		c.mu.Unlock()
	}()

	if err := cli.SetAutoAccept(ctx, user.UserID, c.connector.Config.AutoAcceptContacts); err != nil {
		c.log.Warn().Err(err).Msg("Could not set auto-accept on the address")
	}
	if address, err := cli.Address(ctx, user.UserID); err == nil {
		c.meta().Address = address.Best()
	}
	// The app shows the address from here ("username"): SimpleX has no
	// other handle.
	if c.login.RemoteProfile.Name != user.Profile.DisplayName ||
		c.login.RemoteProfile.Username != c.meta().Address {
		c.login.RemoteName = user.Profile.DisplayName
		c.login.RemoteProfile.Name = user.Profile.DisplayName
		c.login.RemoteProfile.Username = c.meta().Address
		if err := c.login.Save(ctx); err != nil {
			c.log.Err(err).Msg("Could not save the profile")
		}
	}
	c.login.BridgeState.Send(status.BridgeState{StateEvent: status.StateConnected})

	go c.syncChats(ctx, cli, user.UserID)

	select {
	case <-ctx.Done():
		return nil
	case <-cli.Done():
		return cli.Err()
	case <-proc.Done():
		return proc.Err()
	}
}

// enqueue runs on the WebSocket read loop: it only hands events over.
func (c *Client) enqueue(evt *simplex.Response) {
	select {
	case c.events <- evt:
	default:
		c.log.Error().Str("event_type", evt.Type).Msg("Event queue full; dropping a SimpleX event")
	}
}

// syncChats creates portals for every contact and group the profile has,
// and fills the caches the info lookups read.
func (c *Client) syncChats(ctx context.Context, cli *simplex.Client, userID int64) {
	contacts, err := cli.Contacts(ctx, userID)
	if err != nil {
		c.log.Err(err).Msg("Could not list SimpleX contacts")
	}
	for _, contact := range contacts {
		c.rememberContact(contact)
		if contact.ChatDeleted || contact.ContactStatus == "deleted" {
			continue
		}
		c.resyncChat(simplex.ChatRef{Type: simplex.ChatTypeDirect, ID: contact.ContactID}, true)
	}
	groups, err := cli.Groups(ctx, userID)
	if err != nil {
		c.log.Err(err).Msg("Could not list SimpleX groups")
	}
	for _, group := range groups {
		c.rememberGroup(group)
		if !group.Membership.Active() {
			continue
		}
		c.resyncChat(simplex.ChatRef{Type: simplex.ChatTypeGroup, ID: group.GroupID}, true)
	}
}

func (c *Client) rememberContact(contact simplex.Contact) {
	c.mu.Lock()
	c.contacts[contact.ContactID] = contact
	c.mu.Unlock()
}

func (c *Client) rememberGroup(group simplex.GroupInfo) {
	c.mu.Lock()
	c.groups[group.GroupID] = group
	c.mu.Unlock()
}

func (c *Client) rememberMember(member simplex.GroupMember) {
	c.mu.Lock()
	c.members[member.GroupMemberID] = member
	c.mu.Unlock()
}

func (c *Client) contact(ctx context.Context, id int64) (simplex.Contact, bool) {
	c.mu.RLock()
	contact, ok := c.contacts[id]
	c.mu.RUnlock()
	if ok {
		return contact, true
	}
	cli, err := c.api()
	if err != nil {
		return simplex.Contact{}, false
	}
	c.mu.RLock()
	user := c.user
	c.mu.RUnlock()
	contacts, err := cli.Contacts(ctx, user.UserID)
	if err != nil {
		return simplex.Contact{}, false
	}
	for _, ct := range contacts {
		c.rememberContact(ct)
		if ct.ContactID == id {
			contact, ok = ct, true
		}
	}
	return contact, ok
}
