package simplex

import (
	"context"
	"encoding/json"
	"fmt"
	"strings"
)

// Command strings follow bots/api/COMMANDS.md of simplex-chat. Each helper
// builds one command and decodes the part of the response the bridge uses.

func mustJSON(v any) string {
	b, err := json.Marshal(v)
	if err != nil {
		panic(err)
	}
	return string(b)
}

// ActiveUser is the profile this process runs ("/u").
func (c *Client) ActiveUser(ctx context.Context) (*User, error) {
	resp, err := c.Expect(ctx, "/u", "activeUser")
	if err != nil {
		return nil, err
	}
	if resp.User == nil {
		return nil, fmt.Errorf("activeUser without a user")
	}
	return resp.User, nil
}

// localProfileKeys are the fields of a LocalProfile that exist only in this
// database and are not part of the published Profile.
var localProfileKeys = []string{"profileId", "localAlias"}

// PatchProfile changes some fields of the active user's public profile and
// leaves the rest as they are. SimpleX's "/_profile" replaces the whole
// profile, so the current one is read raw ("/u"), keeping fields the bridge
// does not model (preferences, description, badges…), and written back with
// set applied and the keys in remove deleted. It returns the updated user.
func (c *Client) PatchProfile(ctx context.Context, set map[string]any, remove ...string) (*User, error) {
	resp, err := c.Expect(ctx, "/u", "activeUser")
	if err != nil {
		return nil, err
	}
	var raw struct {
		User struct {
			UserID  int64                      `json:"userId"`
			Profile map[string]json.RawMessage `json:"profile"`
		} `json:"user"`
	}
	if err := json.Unmarshal(resp.Raw, &raw); err != nil {
		return nil, fmt.Errorf("read the profile: %w", err)
	}
	if raw.User.Profile == nil {
		return nil, fmt.Errorf("activeUser without a profile")
	}
	profile := raw.User.Profile
	for _, key := range localProfileKeys {
		delete(profile, key)
	}
	for _, key := range remove {
		delete(profile, key)
	}
	for key, value := range set {
		b, err := json.Marshal(value)
		if err != nil {
			return nil, err
		}
		profile[key] = b
	}
	resp, err = c.Expect(ctx, fmt.Sprintf("/_profile %d %s", raw.User.UserID, mustJSON(profile)),
		"userProfileUpdated", "userProfileNoChange")
	if err != nil {
		return nil, err
	}
	if resp.User == nil {
		return nil, fmt.Errorf("%s without a user", resp.Type)
	}
	return resp.User, nil
}

// Address returns the user's long-term address, creating it when there is
// none.
func (c *Client) Address(ctx context.Context, userID int64) (CreatedConnLink, error) {
	resp, err := c.Cmd(ctx, fmt.Sprintf("/_show_address %d", userID))
	if err == nil && resp.ContactLink != nil {
		return resp.ContactLink.ConnLinkContact, nil
	}
	resp, err = c.Expect(ctx, fmt.Sprintf("/_address %d", userID), "userContactLinkCreated")
	if err != nil {
		return CreatedConnLink{}, err
	}
	if resp.ConnLinkContact == nil {
		return CreatedConnLink{}, fmt.Errorf("address created without a link")
	}
	return *resp.ConnLinkContact, nil
}

// SetAutoAccept turns automatic acceptance of contact requests at the
// address on or off.
func (c *Client) SetAutoAccept(ctx context.Context, userID int64, on bool) error {
	settings := map[string]any{"businessAddress": false}
	if on {
		settings["autoAccept"] = map[string]any{"acceptIncognito": false}
	}
	_, err := c.Expect(ctx, fmt.Sprintf("/_address_settings %d %s", userID, mustJSON(settings)),
		"userContactLinkUpdated")
	return err
}

// ComposedMessage is one message to send.
type ComposedMessage struct {
	FileSource   *CryptoFile      `json:"fileSource,omitempty"`
	QuotedItemID *int64           `json:"quotedItemId,omitempty"`
	MsgContent   MsgContent       `json:"msgContent"`
	Mentions     map[string]int64 `json:"mentions"`
}

// Send sends messages to a chat and returns the items created for them.
func (c *Client) Send(ctx context.Context, to ChatRef, msgs ...ComposedMessage) ([]AChatItem, error) {
	for i := range msgs {
		if msgs[i].Mentions == nil {
			msgs[i].Mentions = map[string]int64{}
		}
	}
	resp, err := c.Expect(ctx, fmt.Sprintf("/_send %s json %s", to, mustJSON(msgs)), "newChatItems")
	if err != nil {
		return nil, err
	}
	return resp.ChatItems, nil
}

// Update edits one of the user's own messages.
func (c *Client) Update(ctx context.Context, in ChatRef, itemID int64, content MsgContent) (*AChatItem, error) {
	body := map[string]any{"msgContent": content, "mentions": map[string]int64{}}
	resp, err := c.Expect(ctx, fmt.Sprintf("/_update item %s %d json %s", in, itemID, mustJSON(body)),
		"chatItemUpdated", "chatItemNotChanged")
	if err != nil {
		return nil, err
	}
	return resp.ChatItem, nil
}

// DeleteMode is how far a deletion reaches.
type DeleteMode string

const (
	// DeleteBroadcast deletes for everyone (or marks deleted, where the chat
	// does not allow full deletion).
	DeleteBroadcast DeleteMode = "broadcast"
	// DeleteInternal deletes only from this database.
	DeleteInternal DeleteMode = "internal"
)

// Delete deletes items.
func (c *Client) Delete(ctx context.Context, in ChatRef, mode DeleteMode, itemIDs ...int64) error {
	ids := make([]string, len(itemIDs))
	for i, id := range itemIDs {
		ids[i] = itoa(id)
	}
	_, err := c.Expect(ctx, fmt.Sprintf("/_delete item %s %s %s", in, strings.Join(ids, ","), mode),
		"chatItemsDeleted")
	return err
}

// React adds or removes a reaction.
func (c *Client) React(ctx context.Context, in ChatRef, itemID int64, add bool, emoji string) error {
	onOff := "off"
	if add {
		onOff = "on"
	}
	_, err := c.Expect(ctx, fmt.Sprintf("/_reaction %s %d %s %s", in, itemID, onOff,
		mustJSON(MsgReaction{Type: "emoji", Emoji: emoji})), "chatItemReaction")
	return err
}

// MarkRead marks items as read in the local database. SimpleX does not tell
// the other side.
func (c *Client) MarkRead(ctx context.Context, in ChatRef, itemIDs ...int64) error {
	if len(itemIDs) == 0 {
		return nil
	}
	ids := make([]string, len(itemIDs))
	for i, id := range itemIDs {
		ids[i] = itoa(id)
	}
	_, err := c.Expect(ctx, fmt.Sprintf("/_read chat items %s %s", in, strings.Join(ids, ",")),
		"itemsReadForChat")
	return err
}

// ReceiveFile accepts an incoming file and stores it unencrypted at path.
func (c *Client) ReceiveFile(ctx context.Context, fileID int64, path string) error {
	_, err := c.Expect(ctx, fmt.Sprintf("/freceive %d encrypt=off %s", fileID, path),
		"rcvFileAccepted", "rcvFileAcceptedSndCancelled")
	return err
}

// Contacts lists the user's contacts.
func (c *Client) Contacts(ctx context.Context, userID int64) ([]Contact, error) {
	resp, err := c.Expect(ctx, fmt.Sprintf("/_contacts %d", userID), "contactsList")
	if err != nil {
		return nil, err
	}
	return resp.Contacts, nil
}

// Groups lists the user's groups.
func (c *Client) Groups(ctx context.Context, userID int64) ([]GroupInfo, error) {
	resp, err := c.Expect(ctx, fmt.Sprintf("/_groups %d", userID), "groupsList")
	if err != nil {
		return nil, err
	}
	return resp.Groups, nil
}

// Members lists a group's members (without the user).
func (c *Client) Members(ctx context.Context, groupID int64) (*GroupMembers, error) {
	resp, err := c.Expect(ctx, fmt.Sprintf("/_members #%d", groupID), "groupMembers")
	if err != nil {
		return nil, err
	}
	if resp.Group == nil {
		return nil, fmt.Errorf("groupMembers without a group")
	}
	return resp.Group, nil
}

// JoinGroup accepts a group invitation.
func (c *Client) JoinGroup(ctx context.Context, groupID int64) error {
	_, err := c.Expect(ctx, fmt.Sprintf("/_join #%d", groupID), "userAcceptedGroupSent")
	return err
}

// LeaveGroup leaves a group.
func (c *Client) LeaveGroup(ctx context.Context, groupID int64) error {
	_, err := c.Cmd(ctx, fmt.Sprintf("/_leave #%d", groupID))
	return err
}

// Chat returns the last count items of a chat.
func (c *Client) Chat(ctx context.Context, ref ChatRef, count int) (*AChat, error) {
	resp, err := c.Expect(ctx, fmt.Sprintf("/_get chat %s count=%d", ref, count), "apiChat")
	if err != nil {
		return nil, err
	}
	if resp.Chat == nil {
		return nil, fmt.Errorf("apiChat without a chat")
	}
	return resp.Chat, nil
}

// ChatBefore returns up to count items before itemID.
func (c *Client) ChatBefore(ctx context.Context, ref ChatRef, itemID int64, count int) (*AChat, error) {
	resp, err := c.Expect(ctx, fmt.Sprintf("/_get chat %s before=%d count=%d", ref, itemID, count), "apiChat")
	if err != nil {
		return nil, err
	}
	if resp.Chat == nil {
		return nil, fmt.Errorf("apiChat without a chat")
	}
	return resp.Chat, nil
}

// Plan resolves what a SimpleX link is. It may contact the link's server.
func (c *Client) Plan(ctx context.Context, userID int64, link string) (*Response, error) {
	return c.Expect(ctx, fmt.Sprintf("/_connect plan %d %s", userID, link), "connectionPlan")
}

// PrepareContact creates a chat for a contact link before connecting, so the
// chat exists (and can be shown) while the other side has not answered yet.
func (c *Client) PrepareContact(ctx context.Context, userID int64, link CreatedConnLink, data json.RawMessage) (*AChat, error) {
	resp, err := c.Expect(ctx, fmt.Sprintf("/_prepare contact %d %s %s", userID, link.CmdString(), data),
		"newPreparedChat")
	if err != nil {
		return nil, err
	}
	return resp.Chat, nil
}

// PrepareGroup creates a chat for a group link before joining.
func (c *Client) PrepareGroup(ctx context.Context, userID int64, link CreatedConnLink, data json.RawMessage) (*AChat, error) {
	resp, err := c.Expect(ctx, fmt.Sprintf("/_prepare group %d %s %s", userID, link.CmdString(), data),
		"newPreparedChat")
	if err != nil {
		return nil, err
	}
	return resp.Chat, nil
}

// ConnectPreparedContact sends the connection request for a prepared contact.
func (c *Client) ConnectPreparedContact(ctx context.Context, contactID int64) (*Contact, error) {
	resp, err := c.Expect(ctx, fmt.Sprintf("/_connect contact @%d", contactID),
		"startedConnectionToContact", "contactAlreadyExists")
	if err != nil {
		return nil, err
	}
	return resp.Contact, nil
}

// ConnectPreparedGroup joins a prepared group.
func (c *Client) ConnectPreparedGroup(ctx context.Context, groupID int64) (*GroupInfo, error) {
	resp, err := c.Cmd(ctx, fmt.Sprintf("/_connect group #%d", groupID))
	if err != nil {
		return nil, err
	}
	return resp.GroupInfo, nil
}

// Connect connects through a link without preparing a chat first: the
// fallback for long links, which carry no profile to prepare a chat with.
func (c *Client) Connect(ctx context.Context, link string) (*Response, error) {
	return c.Expect(ctx, "/connect "+link,
		"sentConfirmation", "sentInvitation", "contactAlreadyExists",
		"sentInvitationToContact", "startedConnectionToContact", "startedConnectionToGroup")
}

// DeleteChat deletes a contact or leaves and deletes a group.
func (c *Client) DeleteChat(ctx context.Context, ref ChatRef) error {
	mode := "full"
	if ref.Type == ChatTypeGroup {
		mode = "entity"
	}
	_, err := c.Cmd(ctx, fmt.Sprintf("/_delete %s %s", ref, mode))
	return err
}
