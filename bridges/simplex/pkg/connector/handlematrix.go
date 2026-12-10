package connector

import (
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"time"

	"maunium.net/go/mautrix/bridgev2"
	"maunium.net/go/mautrix/bridgev2/database"
	"maunium.net/go/mautrix/bridgev2/networkid"
	"maunium.net/go/mautrix/event"

	"github.com/bostrot/sennit/bridges/simplex/pkg/simplex"
)

func (c *Client) portalRef(portal *bridgev2.Portal) (simplex.ChatRef, error) {
	login, ref, ok := parsePortalID(portal.ID)
	if !ok || login != c.login.ID {
		return simplex.ChatRef{}, fmt.Errorf("portal %s does not belong to this login", portal.ID)
	}
	return ref, nil
}

func (c *Client) HandleMatrixMessage(ctx context.Context, msg *bridgev2.MatrixMessage) (*bridgev2.MatrixMessageResponse, error) {
	ref, err := c.portalRef(msg.Portal)
	if err != nil {
		return nil, err
	}
	cli, err := c.api()
	if err != nil {
		return nil, err
	}
	composed := simplex.ComposedMessage{}
	if msg.ReplyTo != nil {
		if id, ok := parseMessageID(msg.ReplyTo.ID); ok {
			composed.QuotedItemID = &id
		}
	}

	content := msg.Content
	var sentFile string
	switch content.MsgType {
	case event.MsgText, event.MsgNotice, event.MsgEmote:
		composed.MsgContent = simplex.MsgContent{Type: "text", Text: simplexText(ctx, content)}
	case event.MsgImage, event.MsgFile, event.MsgVideo, event.MsgAudio:
		sentFile, err = c.prepareOutgoingFile(ctx, msg, &composed)
		if err != nil {
			return nil, err
		}
	case event.MsgLocation:
		composed.MsgContent = simplex.MsgContent{Type: "text", Text: content.Body + "\n" + content.GeoURI}
	default:
		return nil, fmt.Errorf("%w: %s", bridgev2.ErrUnsupportedMessageType, content.MsgType)
	}

	items, err := cli.Send(ctx, ref, composed)
	if err != nil {
		if sentFile != "" {
			_ = os.RemoveAll(filepath.Dir(sentFile))
		}
		return nil, err
	}
	if len(items) == 0 {
		return nil, errors.New("simplex-chat returned no message")
	}
	ci := items[0].ChatItem
	if sentFile != "" && ci.File != nil {
		c.mu.Lock()
		c.sentFiles[ci.File.FileID] = sentFile
		c.mu.Unlock()
	}
	return &bridgev2.MatrixMessageResponse{
		DB: &database.Message{
			ID:        messageID(c.login.ID, ci.Meta.ItemID),
			SenderID:  selfUserID(c.login.ID),
			Timestamp: ci.Meta.ItemTs,
		},
		StreamOrder: ci.Meta.ItemID,
	}, nil
}

// prepareOutgoingFile downloads Matrix media into the profile's files
// folder, where simplex-chat picks it up for upload.
func (c *Client) prepareOutgoingFile(ctx context.Context, msg *bridgev2.MatrixMessage, composed *simplex.ComposedMessage) (string, error) {
	content := msg.Content
	data, err := c.connector.Bridge.Bot.DownloadMedia(ctx, content.URL, content.File)
	if err != nil {
		return "", fmt.Errorf("%w: %w", bridgev2.ErrMediaDownloadFailed, err)
	}
	mime := ""
	if content.Info != nil {
		mime = content.Info.MimeType
	}
	name := content.FileName
	caption := ""
	if name == "" {
		name = content.Body
	} else if content.Body != "" && content.Body != content.FileName {
		caption = simplexText(ctx, content)
	}
	name = outgoingName(name, mime)

	// SimpleX shows the file's own name, so each file gets a folder of its
	// own instead of a prefix.
	dir := filepath.Join(c.connector.processConfig(string(c.login.ID), "").FilesDir(),
		fmt.Sprintf("out-%d", time.Now().UnixNano()))
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return "", err
	}
	path := filepath.Join(dir, name)
	if err := os.WriteFile(path, data, 0o600); err != nil {
		_ = os.RemoveAll(dir)
		return "", err
	}
	composed.FileSource = &simplex.CryptoFile{FilePath: path}
	composed.MsgContent = simplex.MsgContent{Type: "file", Text: caption}
	if content.MsgType == event.MsgImage {
		if thumb, ok := thumbnailDataURI(data); ok {
			composed.MsgContent = simplex.MsgContent{Type: "image", Text: caption, Image: thumb}
		}
	}
	return path, nil
}

func (c *Client) HandleMatrixEdit(ctx context.Context, msg *bridgev2.MatrixEdit) error {
	ref, err := c.portalRef(msg.Portal)
	if err != nil {
		return err
	}
	itemID, ok := parseMessageID(msg.EditTarget.ID)
	if !ok {
		return fmt.Errorf("unknown message id %s", msg.EditTarget.ID)
	}
	cli, err := c.api()
	if err != nil {
		return err
	}
	// The edit replaces the text; a file message keeps its file and gets a
	// new caption.
	content := simplex.MsgContent{Type: "text", Text: simplexText(ctx, msg.Content)}
	chat, err := cli.Chat(ctx, ref, 200)
	if err == nil {
		for _, ci := range chat.ChatItems {
			if ci.Meta.ItemID == itemID && ci.Content.MsgContent != nil && ci.Content.MsgContent.Type != "text" {
				orig := *ci.Content.MsgContent
				orig.Text = content.Text
				content = orig
			}
		}
	}
	_, err = cli.Update(ctx, ref, itemID, content)
	return err
}

func (c *Client) HandleMatrixMessageRemove(ctx context.Context, msg *bridgev2.MatrixMessageRemove) error {
	ref, err := c.portalRef(msg.Portal)
	if err != nil {
		return err
	}
	itemID, ok := parseMessageID(msg.TargetMessage.ID)
	if !ok {
		return fmt.Errorf("unknown message id %s", msg.TargetMessage.ID)
	}
	cli, err := c.api()
	if err != nil {
		return err
	}
	mode := simplex.DeleteBroadcast
	if msg.TargetMessage.SenderID != selfUserID(c.login.ID) {
		// Someone else's message: gone from this profile only. Group
		// moderation is not bridged.
		mode = simplex.DeleteInternal
	}
	return cli.Delete(ctx, ref, mode, itemID)
}

// ErrReactionNotAllowed is returned for an emoji outside SimpleX's set.
var ErrReactionNotAllowed = bridgev2.WrapErrorInStatus(errors.New(
	"SimpleX only allows these reactions: " + strings.Join(AllowedReactions, " "))).
	WithIsCertain(true).WithSendNotice(true).WithErrorAsMessage()

func (c *Client) PreHandleMatrixReaction(ctx context.Context, msg *bridgev2.MatrixReaction) (bridgev2.MatrixReactionPreResponse, error) {
	emoji := NormalizeReaction(msg.Content.RelatesTo.Key)
	if emoji == "" {
		return bridgev2.MatrixReactionPreResponse{}, ErrReactionNotAllowed
	}
	return bridgev2.MatrixReactionPreResponse{
		SenderID:     selfUserID(c.login.ID),
		EmojiID:      networkid.EmojiID(emoji),
		Emoji:        reactionForMatrix(emoji),
		MaxReactions: MaxReactionsPerUser,
	}, nil
}

func (c *Client) HandleMatrixReaction(ctx context.Context, msg *bridgev2.MatrixReaction) (*database.Reaction, error) {
	ref, err := c.portalRef(msg.Portal)
	if err != nil {
		return nil, err
	}
	itemID, ok := parseMessageID(msg.TargetMessage.ID)
	if !ok {
		return nil, fmt.Errorf("unknown message id %s", msg.TargetMessage.ID)
	}
	cli, err := c.api()
	if err != nil {
		return nil, err
	}
	emoji := string(msg.PreHandleResp.EmojiID)
	err = cli.React(ctx, ref, itemID, true, emoji)
	var cmdErr *simplex.CmdError
	if errors.As(err, &cmdErr) && strings.Contains(cmdErr.Detail(), "too many reactions") {
		// The bridge has already dropped the oldest one on Matrix; drop it on
		// SimpleX too and try again.
		keep := map[string]bool{emoji: true}
		for _, r := range msg.ExistingReactionsToKeep {
			keep[string(r.EmojiID)] = true
		}
		for _, candidate := range AllowedReactions {
			if !keep[candidate] {
				_ = cli.React(ctx, ref, itemID, false, candidate)
			}
		}
		err = cli.React(ctx, ref, itemID, true, emoji)
	}
	return &database.Reaction{}, err
}

func (c *Client) HandleMatrixReactionRemove(ctx context.Context, msg *bridgev2.MatrixReactionRemove) error {
	ref, err := c.portalRef(msg.Portal)
	if err != nil {
		return err
	}
	itemID, ok := parseMessageID(msg.TargetReaction.MessageID)
	if !ok {
		return fmt.Errorf("unknown message id %s", msg.TargetReaction.MessageID)
	}
	cli, err := c.api()
	if err != nil {
		return err
	}
	return cli.React(ctx, ref, itemID, false, string(msg.TargetReaction.EmojiID))
}

// HandleMatrixReadReceipt marks messages read in simplex-chat. SimpleX has
// no read receipts, so the other side learns nothing from it.
func (c *Client) HandleMatrixReadReceipt(ctx context.Context, msg *bridgev2.MatrixReadReceipt) error {
	if msg.ExactMessage == nil {
		return nil
	}
	ref, err := c.portalRef(msg.Portal)
	if err != nil {
		return err
	}
	itemID, ok := parseMessageID(msg.ExactMessage.ID)
	if !ok {
		return nil
	}
	cli, err := c.api()
	if err != nil {
		return err
	}
	return cli.MarkRead(ctx, ref, itemID)
}
