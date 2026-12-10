package connector

import (
	"context"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"

	"github.com/rs/zerolog"
	"maunium.net/go/mautrix/bridgev2"
	"maunium.net/go/mautrix/bridgev2/database"
	"maunium.net/go/mautrix/bridgev2/networkid"
	"maunium.net/go/mautrix/bridgev2/simplevent"
	"maunium.net/go/mautrix/event"

	"github.com/bostrot/sennit/bridges/simplex/pkg/simplex"
)

// handleEvents processes SimpleX events in order, one at a time.
func (c *Client) handleEvents() {
	for {
		select {
		case <-c.stop:
			return
		case evt := <-c.events:
			c.handleEvent(evt)
		}
	}
}

func (c *Client) handleEvent(evt *simplex.Response) {
	ctx, cancel := context.WithTimeout(c.log.WithContext(context.Background()), 2*time.Minute)
	defer cancel()
	log := c.log.With().Str("event_type", evt.Type).Logger()
	switch evt.Type {
	case "newChatItems":
		for _, item := range evt.ChatItems {
			c.handleNewItem(ctx, item)
		}
	case "chatItemUpdated":
		if evt.ChatItem != nil {
			c.handleUpdatedItem(*evt.ChatItem)
		}
	case "chatItemsDeleted":
		for _, deletion := range evt.ChatItemDeletions {
			c.handleDeletedItem(deletion)
		}
	case "chatItemReaction":
		if evt.Reaction != nil {
			c.handleReaction(*evt.Reaction, evt.Added)
		}
	case "chatItemsStatusesUpdated":
		c.handleStatuses(evt.ChatItems)
	case "contactConnected", "contactSndReady", "acceptingContactRequest":
		if evt.Contact != nil {
			c.rememberContact(*evt.Contact)
			c.resyncChat(simplex.ChatRef{Type: simplex.ChatTypeDirect, ID: evt.Contact.ContactID}, true)
		}
	case "contactUpdated":
		if evt.ToContact != nil {
			c.rememberContact(*evt.ToContact)
			c.updateGhost(ctx, contactUserID(c.login.ID, evt.ToContact.ContactID), contactInfo(*evt.ToContact))
		}
	case "receivedContactRequest":
		if evt.ContactRequest != nil {
			// Only sent with auto-accept off: the request waits in simplex-chat.
			log.Info().Int64("request_id", evt.ContactRequest.ContactRequestID).
				Msg("Contact request waiting (auto_accept_contacts is off)")
		}
	case "receivedGroupInvitation":
		if evt.GroupInfo != nil && c.connector.Config.AutoJoinGroups {
			if cli, err := c.api(); err == nil {
				if err := cli.JoinGroup(ctx, evt.GroupInfo.GroupID); err != nil {
					log.Err(err).Msg("Could not join a group")
				}
			}
		}
	case "userJoinedGroup", "groupUpdated", "joinedGroupMember", "connectedToGroupMember",
		"leftMember", "deletedMember", "memberRole", "groupMemberUpdated":
		if evt.GroupInfo != nil {
			c.rememberGroup(*evt.GroupInfo)
			c.resyncChat(simplex.ChatRef{Type: simplex.ChatTypeGroup, ID: evt.GroupInfo.GroupID}, evt.Type == "userJoinedGroup")
		}
	case "rcvFileComplete":
		if evt.ChatItem != nil {
			c.handleFileComplete(*evt.ChatItem, "")
		}
	case "rcvFileError", "rcvFileSndCancelled":
		if evt.ChatItem != nil {
			c.handleFileComplete(*evt.ChatItem, "The file could not be downloaded from SimpleX.")
		}
	case "sndFileCompleteXFTP", "sndFileError":
		if evt.ChatItem != nil && evt.ChatItem.ChatItem.File != nil {
			c.forgetSentFile(evt.ChatItem.ChatItem.File.FileID)
		}
	case "hostDisconnected", "hostConnected", "subscriptionStatus", "connectionsDiff":
		// Relay servers come and go; simplex-chat reconnects by itself.
	default:
		log.Trace().Msg("Unhandled SimpleX event")
	}
}

func (c *Client) updateGhost(ctx context.Context, id networkid.UserID, info *bridgev2.UserInfo) {
	ghost, err := c.connector.Bridge.GetGhostByID(ctx, id)
	if err != nil || ghost == nil {
		return
	}
	ghost.UpdateInfo(ctx, info)
}

func (c *Client) sender(info simplex.ChatInfo, dir simplex.Direction) bridgev2.EventSender {
	if dir.Sent() {
		return bridgev2.EventSender{IsFromMe: true, SenderLogin: c.login.ID, Sender: selfUserID(c.login.ID)}
	}
	if dir.GroupMember != nil {
		c.rememberMember(*dir.GroupMember)
	}
	return bridgev2.EventSender{Sender: senderID(c.login.ID, info, dir)}
}

func (c *Client) handleNewItem(ctx context.Context, item simplex.AChatItem) {
	ref, ok := item.ChatInfo.Ref()
	if !ok || !item.ChatItem.Content.IsMessage() {
		return
	}
	if file := item.ChatItem.File; file != nil && !item.ChatItem.ChatDir.Sent() {
		if c.fetchFile(ctx, ref, item) {
			// Bridged once the file is here (handleFileComplete).
			return
		}
	}
	c.queueMessage(ref, item, "")
}

// fetchFile starts downloading an incoming file. It reports whether the
// message now waits for the download.
func (c *Client) fetchFile(ctx context.Context, ref simplex.ChatRef, item simplex.AChatItem) bool {
	file := item.ChatItem.File
	if file.FileStatus.Type != "rcvInvitation" || file.FileSize > c.connector.Config.MaxFileSize {
		return false
	}
	cli, err := c.api()
	if err != nil {
		return false
	}
	path := c.incomingPath(file)
	c.mu.Lock()
	c.pendingFiles[file.FileID] = item
	c.mu.Unlock()
	if err := cli.ReceiveFile(ctx, file.FileID, path); err != nil {
		zerolog.Ctx(ctx).Err(err).Int64("file_id", file.FileID).Msg("Could not accept a file")
		c.mu.Lock()
		delete(c.pendingFiles, file.FileID)
		c.mu.Unlock()
		return false
	}
	return true
}

// incomingPath is where a received file is stored until it is uploaded to
// Matrix. The name comes from the sender, so only its extension is kept.
func (c *Client) incomingPath(file *simplex.File) string {
	ext := strings.ToLower(filepath.Ext(file.FileName))
	if len(ext) > 10 || strings.ContainsAny(ext, `/\ `) {
		ext = ""
	}
	dir := c.connector.processConfig(string(c.login.ID), "").FilesDir()
	return filepath.Join(dir, "in-"+strconv.FormatInt(file.FileID, 10)+ext)
}

func (c *Client) handleFileComplete(item simplex.AChatItem, failure string) {
	file := item.ChatItem.File
	if file == nil {
		return
	}
	c.mu.Lock()
	pending, ok := c.pendingFiles[file.FileID]
	delete(c.pendingFiles, file.FileID)
	c.mu.Unlock()
	if !ok {
		return
	}
	ref, ok := pending.ChatInfo.Ref()
	if !ok {
		return
	}
	// The completed item knows where the file was stored.
	pending.ChatItem.File = file
	c.queueMessage(ref, pending, failure)
}

func (c *Client) queueMessage(ref simplex.ChatRef, item simplex.AChatItem, fileFailure string) {
	ci := item.ChatItem
	c.login.QueueRemoteEvent(&simplevent.Message[simplex.AChatItem]{
		EventMeta: simplevent.EventMeta{
			Type:         bridgev2.RemoteEventMessage,
			PortalKey:    portalKey(c.login.ID, ref),
			Sender:       c.sender(item.ChatInfo, ci.ChatDir),
			CreatePortal: true,
			Timestamp:    ci.Meta.ItemTs,
			StreamOrder:  ci.Meta.ItemID,
		},
		ID:   messageID(c.login.ID, ci.Meta.ItemID),
		Data: item,
		ConvertMessageFunc: func(ctx context.Context, portal *bridgev2.Portal, intent bridgev2.MatrixAPI, data simplex.AChatItem) (*bridgev2.ConvertedMessage, error) {
			return c.convertMessage(ctx, portal, intent, data, fileFailure)
		},
	})
}

func (c *Client) convertMessage(ctx context.Context, portal *bridgev2.Portal, intent bridgev2.MatrixAPI, item simplex.AChatItem, fileFailure string) (*bridgev2.ConvertedMessage, error) {
	ci := item.ChatItem
	mc := ci.Content.MsgContent
	converted := &bridgev2.ConvertedMessage{}
	if q := ci.QuotedItem; q != nil && q.ItemID != nil {
		converted.ReplyTo = &networkid.MessageOptionalPartID{MessageID: messageID(c.login.ID, *q.ItemID)}
	}

	text := textContent(mc.Text, ci.FormattedText)
	if mc.Type == "link" && mc.Preview != nil && !strings.Contains(mc.Text, mc.Preview.URI) {
		text.Body = strings.TrimSpace(mc.Text + "\n" + mc.Preview.URI)
		text.Format, text.FormattedBody = "", ""
	}

	file := ci.File
	switch {
	case file == nil:
		converted.Parts = []*bridgev2.ConvertedMessagePart{{Type: event.EventMessage, Content: text}}
		return converted, nil
	case fileFailure != "":
		converted.Parts = []*bridgev2.ConvertedMessagePart{{Type: event.EventMessage, Content: fallbackNotice("%s", fileFailure)}}
	case file.FileSize > c.connector.Config.MaxFileSize:
		converted.Parts = []*bridgev2.ConvertedMessagePart{{Type: event.EventMessage,
			Content: fallbackNotice("%s (%d MB) is larger than this bridge fetches from SimpleX.", file.FileName, file.FileSize>>20)}}
	default:
		part, err := c.uploadIncoming(ctx, portal, intent, item)
		if err != nil {
			zerolog.Ctx(ctx).Err(err).Msg("Could not bridge a SimpleX file")
			part = &bridgev2.ConvertedMessagePart{Type: event.EventMessage,
				Content: fallbackNotice("%s could not be bridged.", file.FileName)}
		}
		converted.Parts = []*bridgev2.ConvertedMessagePart{part}
	}
	if strings.TrimSpace(mc.Text) != "" {
		converted.Parts = append(converted.Parts, &bridgev2.ConvertedMessagePart{Type: event.EventMessage, Content: text})
		converted.MergeCaption()
	}
	return converted, nil
}

func (c *Client) uploadIncoming(ctx context.Context, portal *bridgev2.Portal, intent bridgev2.MatrixAPI, item simplex.AChatItem) (*bridgev2.ConvertedMessagePart, error) {
	file := item.ChatItem.File
	path := c.incomingPath(file)
	if file.FileSource != nil && file.FileSource.FilePath != "" {
		path = file.FileSource.FilePath
		if !filepath.IsAbs(path) {
			path = filepath.Join(c.connector.processConfig(string(c.login.ID), "").FilesDir(), path)
		}
	}
	defer os.Remove(path)
	data, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	content := mediaContent(item.ChatItem.Content.MsgContent, file.FileName, data)
	content.URL, content.File, err = intent.UploadMedia(ctx, portal.MXID, data, content.FileName, content.Info.MimeType)
	if err != nil {
		return nil, err
	}
	return &bridgev2.ConvertedMessagePart{Type: event.EventMessage, Content: content}, nil
}

func (c *Client) handleUpdatedItem(item simplex.AChatItem) {
	ref, ok := item.ChatInfo.Ref()
	ci := item.ChatItem
	if !ok || !ci.Content.IsMessage() || !ci.Meta.ItemEdited || ci.ChatDir.Sent() {
		return
	}
	c.login.QueueRemoteEvent(&simplevent.Message[simplex.AChatItem]{
		EventMeta: simplevent.EventMeta{
			Type:      bridgev2.RemoteEventEdit,
			PortalKey: portalKey(c.login.ID, ref),
			Sender:    c.sender(item.ChatInfo, ci.ChatDir),
			Timestamp: time.Now(),
		},
		ID:            messageID(c.login.ID, ci.Meta.ItemID),
		TargetMessage: messageID(c.login.ID, ci.Meta.ItemID),
		Data:          item,
		ConvertEditFunc: func(ctx context.Context, portal *bridgev2.Portal, intent bridgev2.MatrixAPI, existing []*database.Message, data simplex.AChatItem) (*bridgev2.ConvertedEdit, error) {
			content := textContent(data.ChatItem.Content.MsgContent.Text, data.ChatItem.FormattedText)
			// The caption of a file is the part that changes; it is the
			// last part (or the only one, merged).
			target := existing[len(existing)-1]
			return &bridgev2.ConvertedEdit{ModifiedParts: []*bridgev2.ConvertedEditPart{{
				Part:    target,
				Type:    event.EventMessage,
				Content: content,
			}}}, nil
		},
	})
}

func (c *Client) handleDeletedItem(deletion simplex.ChatItemDeletion) {
	item := deletion.DeletedChatItem
	ref, ok := item.ChatInfo.Ref()
	if !ok || item.ChatItem.ChatDir.Sent() {
		return
	}
	c.login.QueueRemoteEvent(&simplevent.MessageRemove{
		EventMeta: simplevent.EventMeta{
			Type:      bridgev2.RemoteEventMessageRemove,
			PortalKey: portalKey(c.login.ID, ref),
			Sender:    c.sender(item.ChatInfo, item.ChatItem.ChatDir),
			Timestamp: time.Now(),
		},
		TargetMessage: messageID(c.login.ID, item.ChatItem.Meta.ItemID),
	})
}

func (c *Client) handleReaction(reaction simplex.ACIReaction, added bool) {
	ref, ok := reaction.ChatInfo.Ref()
	r := reaction.ChatReaction
	if !ok || r.ChatDir.Sent() || r.Reaction.Type != "emoji" {
		return
	}
	evtType := bridgev2.RemoteEventReaction
	if !added {
		evtType = bridgev2.RemoteEventReactionRemove
	}
	emoji := reactionForMatrix(r.Reaction.Emoji)
	c.login.QueueRemoteEvent(&simplevent.Reaction{
		EventMeta: simplevent.EventMeta{
			Type:      evtType,
			PortalKey: portalKey(c.login.ID, ref),
			Sender:    c.sender(reaction.ChatInfo, r.ChatDir),
			Timestamp: r.SentAt,
		},
		TargetMessage: messageID(c.login.ID, r.ChatItem.Meta.ItemID),
		EmojiID:       networkid.EmojiID(r.Reaction.Emoji),
		Emoji:         emoji,
	})
}

// handleStatuses turns SimpleX delivery receipts into Matrix delivery
// receipts. SimpleX sends no read receipts: "delivered" is the most it says.
func (c *Client) handleStatuses(items []simplex.AChatItem) {
	for _, item := range items {
		ref, ok := item.ChatInfo.Ref()
		ci := item.ChatItem
		if !ok || ref.Type != simplex.ChatTypeDirect || !ci.ChatDir.Sent() || !ci.Meta.ItemStatus.Delivered() {
			continue
		}
		id := messageID(c.login.ID, ci.Meta.ItemID)
		c.login.QueueRemoteEvent(&simplevent.Receipt{
			EventMeta: simplevent.EventMeta{
				Type:      bridgev2.RemoteEventDeliveryReceipt,
				PortalKey: portalKey(c.login.ID, ref),
				Sender:    bridgev2.EventSender{Sender: contactUserID(c.login.ID, ref.ID)},
				Timestamp: time.Now(),
			},
			LastTarget: id,
			Targets:    []networkid.MessageID{id},
		})
	}
}

func (c *Client) forgetSentFile(fileID int64) {
	c.mu.Lock()
	path, ok := c.sentFiles[fileID]
	delete(c.sentFiles, fileID)
	c.mu.Unlock()
	if ok {
		_ = os.RemoveAll(filepath.Dir(path))
	}
}
