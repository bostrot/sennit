package connector

import (
	"context"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"fmt"
	"strings"

	"go.mau.fi/util/ptr"
	"maunium.net/go/mautrix/bridgev2"
	"maunium.net/go/mautrix/bridgev2/database"
	"maunium.net/go/mautrix/bridgev2/networkid"
	"maunium.net/go/mautrix/bridgev2/simplevent"
	"maunium.net/go/mautrix/event"

	"github.com/bostrot/sennit/bridges/simplex/pkg/simplex"
)

// AllowedReactions is SimpleX's fixed reaction set. Anything else is
// refused by simplex-chat ("Failed reading: empty").
var AllowedReactions = []string{"👍", "👎", "😀", "😂", "😢", "❤", "🚀", "✅"}

// MaxReactionsPerUser is how many of them one person may put on one message.
const MaxReactionsPerUser = 3

// NormalizeReaction maps an emoji onto SimpleX's set, "" when it has no
// equivalent. Matrix clients send the heart with a variation selector.
func NormalizeReaction(emoji string) string {
	emoji = strings.TrimSuffix(strings.TrimSpace(emoji), "️")
	for _, allowed := range AllowedReactions {
		if emoji == allowed {
			return allowed
		}
	}
	return ""
}

// reactionForMatrix is how a SimpleX reaction is shown on Matrix: the heart
// gets its usual emoji presentation back.
func reactionForMatrix(emoji string) string {
	if emoji == "❤" {
		return "❤️"
	}
	return emoji
}

var capabilities = &event.RoomFeatures{
	ID: "com.bostrot.sennit.simplex.capabilities.2026_12_10",
	Formatting: event.FormattingFeatureMap{
		event.FmtBold:          event.CapLevelFullySupported,
		event.FmtItalic:        event.CapLevelFullySupported,
		event.FmtStrikethrough: event.CapLevelFullySupported,
		event.FmtInlineCode:    event.CapLevelFullySupported,
		event.FmtCodeBlock:     event.CapLevelPartialSupport,
		event.FmtInlineLink:    event.CapLevelPartialSupport,
	},
	File: event.FileFeatureMap{
		event.MsgImage: {
			MimeTypes: map[string]event.CapabilitySupportLevel{
				"image/jpeg": event.CapLevelFullySupported,
				"image/png":  event.CapLevelFullySupported,
				"image/gif":  event.CapLevelFullySupported,
				"image/webp": event.CapLevelFullySupported,
			},
			Caption: event.CapLevelFullySupported,
			MaxSize: 1 << 30,
		},
		event.MsgFile: {
			MimeTypes: map[string]event.CapabilitySupportLevel{"*/*": event.CapLevelFullySupported},
			Caption:   event.CapLevelFullySupported,
			MaxSize:   1 << 30,
		},
		event.MsgVideo: {
			MimeTypes: map[string]event.CapabilitySupportLevel{"*/*": event.CapLevelPartialSupport},
			Caption:   event.CapLevelFullySupported,
			MaxSize:   1 << 30,
		},
		event.MsgAudio: {
			MimeTypes: map[string]event.CapabilitySupportLevel{"*/*": event.CapLevelPartialSupport},
			Caption:   event.CapLevelFullySupported,
			MaxSize:   1 << 30,
		},
	},
	// simplex-chat's own limit is about 15 kB of message; characters vary
	// in bytes, so this stays well under it.
	MaxTextLength:    3800,
	Reply:            event.CapLevelFullySupported,
	Edit:             event.CapLevelFullySupported,
	Delete:           event.CapLevelFullySupported,
	Reaction:         event.CapLevelFullySupported,
	ReactionCount:    MaxReactionsPerUser,
	AllowedReactions: []string{"👍", "👎", "😀", "😂", "😢", "❤️", "🚀", "✅"},
}

func (c *Client) GetCapabilities(ctx context.Context, portal *bridgev2.Portal) *event.RoomFeatures {
	return capabilities
}

// avatarFromImage turns a profile picture (a data: URI) into an avatar.
func avatarFromImage(image string) *bridgev2.Avatar {
	if image == "" {
		return &bridgev2.Avatar{Remove: true}
	}
	_, data, ok := strings.Cut(image, ",")
	if !ok {
		return nil
	}
	sum := sha256.Sum256([]byte(data))
	return &bridgev2.Avatar{
		ID: networkid.AvatarID(hex.EncodeToString(sum[:8])),
		Get: func(ctx context.Context) ([]byte, error) {
			return base64.StdEncoding.DecodeString(data)
		},
	}
}

func contactInfo(contact simplex.Contact) *bridgev2.UserInfo {
	return &bridgev2.UserInfo{
		Name:   ptr.Ptr(contact.Profile.Name()),
		Avatar: avatarFromImage(contact.Profile.Image),
		IsBot:  ptr.Ptr(false),
	}
}

func memberInfo(member simplex.GroupMember) *bridgev2.UserInfo {
	return &bridgev2.UserInfo{
		Name:   ptr.Ptr(member.MemberProfile.Name()),
		Avatar: avatarFromImage(member.MemberProfile.Image),
		IsBot:  ptr.Ptr(false),
	}
}

func (c *Client) GetUserInfo(ctx context.Context, ghost *bridgev2.Ghost) (*bridgev2.UserInfo, error) {
	ref, ok := parseUserID(ghost.ID)
	if !ok || ref.Login != c.login.ID {
		return nil, nil
	}
	switch {
	case ref.Self:
		c.mu.RLock()
		user := c.user
		c.mu.RUnlock()
		if user == nil {
			return nil, nil
		}
		return &bridgev2.UserInfo{
			Name:   ptr.Ptr(user.Profile.DisplayName),
			Avatar: avatarFromImage(user.Profile.Image),
		}, nil
	case ref.IsMember:
		c.mu.RLock()
		member, ok := c.members[ref.Member]
		c.mu.RUnlock()
		if !ok {
			return nil, nil
		}
		return memberInfo(member), nil
	default:
		contact, ok := c.contact(ctx, ref.Contact)
		if !ok {
			return nil, nil
		}
		return contactInfo(contact), nil
	}
}

func (c *Client) GetChatInfo(ctx context.Context, portal *bridgev2.Portal) (*bridgev2.ChatInfo, error) {
	login, ref, ok := parsePortalID(portal.ID)
	if !ok || login != c.login.ID {
		return nil, fmt.Errorf("portal %s does not belong to this login", portal.ID)
	}
	if ref.Type == simplex.ChatTypeDirect {
		return c.directChatInfo(ctx, ref.ID)
	}
	return c.groupChatInfo(ctx, ref.ID)
}

func (c *Client) selfMember() bridgev2.ChatMember {
	return bridgev2.ChatMember{
		EventSender: bridgev2.EventSender{
			IsFromMe:    true,
			SenderLogin: c.login.ID,
			Sender:      selfUserID(c.login.ID),
		},
		Membership: event.MembershipJoin,
	}
}

func (c *Client) directChatInfo(ctx context.Context, contactID int64) (*bridgev2.ChatInfo, error) {
	contact, ok := c.contact(ctx, contactID)
	if !ok {
		return nil, fmt.Errorf("unknown SimpleX contact %d", contactID)
	}
	other := contactUserID(c.login.ID, contactID)
	members := bridgev2.ChatMemberMap{}
	members.Set(c.selfMember())
	members.Set(bridgev2.ChatMember{
		EventSender: bridgev2.EventSender{Sender: other},
		Membership:  event.MembershipJoin,
		UserInfo:    contactInfo(contact),
	})
	return &bridgev2.ChatInfo{
		Type: ptr.Ptr(database.RoomTypeDM),
		Members: &bridgev2.ChatMemberList{
			IsFull:      true,
			OtherUserID: other,
			MemberMap:   members,
		},
		CanBackfill: false,
	}, nil
}

func (c *Client) groupChatInfo(ctx context.Context, groupID int64) (*bridgev2.ChatInfo, error) {
	cli, err := c.api()
	if err != nil {
		return nil, err
	}
	group, err := cli.Members(ctx, groupID)
	if err != nil {
		return nil, err
	}
	c.rememberGroup(group.GroupInfo)
	members := bridgev2.ChatMemberMap{}
	members.Set(c.selfMember())
	for _, member := range group.Members {
		c.rememberMember(member)
		if !member.Active() {
			continue
		}
		info := memberInfo(member)
		if member.MemberContactID != nil {
			if contact, ok := c.contact(ctx, *member.MemberContactID); ok {
				info = contactInfo(contact)
			}
		}
		members.Set(bridgev2.ChatMember{
			EventSender: bridgev2.EventSender{Sender: memberSenderID(c.login.ID, member)},
			Membership:  event.MembershipJoin,
			UserInfo:    info,
		})
	}
	profile := group.GroupInfo.GroupProfile
	name := profile.DisplayName
	if profile.FullName != "" && profile.FullName != profile.DisplayName {
		name = profile.FullName
	}
	return &bridgev2.ChatInfo{
		Name:   ptr.Ptr(name),
		Topic:  ptr.Ptr(profile.Description),
		Avatar: avatarFromImage(profile.Image),
		Type:   ptr.Ptr(database.RoomTypeDefault),
		Members: &bridgev2.ChatMemberList{
			IsFull:    true,
			MemberMap: members,
		},
	}, nil
}

// resyncChat asks the bridge to (create and) refresh a portal's room.
func (c *Client) resyncChat(ref simplex.ChatRef, create bool) {
	c.login.QueueRemoteEvent(&simplevent.ChatResync{
		EventMeta: simplevent.EventMeta{
			Type:         bridgev2.RemoteEventChatResync,
			PortalKey:    portalKey(c.login.ID, ref),
			CreatePortal: create,
		},
		GetChatInfoFunc: func(ctx context.Context, portal *bridgev2.Portal) (*bridgev2.ChatInfo, error) {
			return c.GetChatInfo(ctx, portal)
		},
	})
}
