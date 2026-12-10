// Package simplex talks to a simplex-chat CLI over its WebSocket API.
//
// The CLI runs as a separate process (see process.go) and is reached at
// ws://127.0.0.1:<port>. Only the fields the bridge reads are declared here;
// the API documents itself as generated and unversioned, so every type
// tolerates unknown fields and unknown union members.
package simplex

import (
	"encoding/json"
	"time"
)

// User is a SimpleX profile in the local database.
type User struct {
	UserID           int64        `json:"userId"`
	UserContactID    int64        `json:"userContactId"`
	LocalDisplayName string       `json:"localDisplayName"`
	Profile          LocalProfile `json:"profile"`
}

// Profile is what a contact or the user publishes about themselves.
type Profile struct {
	DisplayName string `json:"displayName"`
	FullName    string `json:"fullName"`
	ShortDescr  string `json:"shortDescr,omitempty"`
	Image       string `json:"image,omitempty"`
	ContactLink string `json:"contactLink,omitempty"`
}

// LocalProfile is a Profile as stored locally.
type LocalProfile struct {
	ProfileID   int64  `json:"profileId"`
	DisplayName string `json:"displayName"`
	FullName    string `json:"fullName"`
	ShortDescr  string `json:"shortDescr,omitempty"`
	Image       string `json:"image,omitempty"`
	ContactLink string `json:"contactLink,omitempty"`
	LocalAlias  string `json:"localAlias"`
}

// Name is the best human-readable name of the profile.
func (p LocalProfile) Name() string {
	switch {
	case p.LocalAlias != "":
		return p.LocalAlias
	case p.FullName != "":
		return p.FullName
	default:
		return p.DisplayName
	}
}

// Contact is a direct connection with another SimpleX user.
type Contact struct {
	ContactID        int64        `json:"contactId"`
	LocalDisplayName string       `json:"localDisplayName"`
	Profile          LocalProfile `json:"profile"`
	ContactStatus    string       `json:"contactStatus"`
	ChatDeleted      bool         `json:"chatDeleted"`
}

// GroupProfile describes a group.
type GroupProfile struct {
	DisplayName string `json:"displayName"`
	FullName    string `json:"fullName"`
	Description string `json:"description,omitempty"`
	Image       string `json:"image,omitempty"`
}

// GroupInfo is a group the user is in.
type GroupInfo struct {
	GroupID          int64        `json:"groupId"`
	LocalDisplayName string       `json:"localDisplayName"`
	GroupProfile     GroupProfile `json:"groupProfile"`
	Membership       GroupMember  `json:"membership"`
}

// GroupMember is someone in a group, possibly the user themselves.
type GroupMember struct {
	GroupMemberID    int64        `json:"groupMemberId"`
	GroupID          int64        `json:"groupId"`
	MemberID         string       `json:"memberId"`
	MemberRole       string       `json:"memberRole"`
	MemberCategory   string       `json:"memberCategory"`
	MemberStatus     string       `json:"memberStatus"`
	LocalDisplayName string       `json:"localDisplayName"`
	MemberProfile    LocalProfile `json:"memberProfile"`
	MemberContactID  *int64       `json:"memberContactId,omitempty"`
}

// Active reports whether the member is (still) part of the group.
func (m GroupMember) Active() bool {
	switch m.MemberStatus {
	case "removed", "left", "deleted", "rejected", "unknown":
		return false
	}
	return true
}

// ChatType is the kind of chat a ChatRef points at.
type ChatType string

const (
	ChatTypeDirect ChatType = "direct"
	ChatTypeGroup  ChatType = "group"
	ChatTypeLocal  ChatType = "local"
)

// ChatRef addresses a chat in commands: @3 for contact 3, #5 for group 5.
type ChatRef struct {
	Type ChatType
	ID   int64
}

func (r ChatRef) String() string {
	switch r.Type {
	case ChatTypeGroup:
		return "#" + itoa(r.ID)
	case ChatTypeLocal:
		return "*" + itoa(r.ID)
	default:
		return "@" + itoa(r.ID)
	}
}

// ChatInfo says which chat an item belongs to.
type ChatInfo struct {
	Type      string     `json:"type"`
	Contact   *Contact   `json:"contact,omitempty"`
	GroupInfo *GroupInfo `json:"groupInfo,omitempty"`
}

// Ref is the chat's address, ok false for chats the bridge does not map
// (local notes, pending connections, contact requests).
func (ci ChatInfo) Ref() (ChatRef, bool) {
	switch {
	case ci.Type == "direct" && ci.Contact != nil:
		return ChatRef{ChatTypeDirect, ci.Contact.ContactID}, true
	case ci.Type == "group" && ci.GroupInfo != nil:
		return ChatRef{ChatTypeGroup, ci.GroupInfo.GroupID}, true
	}
	return ChatRef{}, false
}

// Direction is who sent a chat item.
type Direction struct {
	Type        string       `json:"type"`
	GroupMember *GroupMember `json:"groupMember,omitempty"`
}

// Sent reports whether the user sent the item.
func (d Direction) Sent() bool {
	switch d.Type {
	case "directSnd", "groupSnd", "localSnd":
		return true
	}
	return false
}

// ItemStatus is an item's delivery state.
type ItemStatus struct {
	Type          string `json:"type"`
	MsgRcptStatus string `json:"msgRcptStatus,omitempty"`
}

// Delivered reports whether the recipient's client confirmed it got the item.
func (s ItemStatus) Delivered() bool {
	return s.Type == "sndRcvd"
}

// Deleted describes how an item was deleted, when it was.
type Deleted struct {
	Type string `json:"type"`
}

// Meta is an item's bookkeeping.
type Meta struct {
	ItemID          int64      `json:"itemId"`
	ItemTs          time.Time  `json:"itemTs"`
	ItemText        string     `json:"itemText"`
	ItemStatus      ItemStatus `json:"itemStatus"`
	ItemSharedMsgID string     `json:"itemSharedMsgId,omitempty"`
	ItemDeleted     *Deleted   `json:"itemDeleted,omitempty"`
	ItemEdited      bool       `json:"itemEdited"`
	CreatedAt       time.Time  `json:"createdAt"`
}

// MsgContent is the body of a message.
type MsgContent struct {
	Type     string          `json:"type"`
	Text     string          `json:"text"`
	Image    string          `json:"image,omitempty"`
	Duration int             `json:"duration,omitempty"`
	Preview  *LinkPreview    `json:"preview,omitempty"`
	ChatLink json.RawMessage `json:"chatLink,omitempty"`
	Tag      string          `json:"tag,omitempty"`
}

// LinkPreview is the card SimpleX attaches to a link message.
type LinkPreview struct {
	URI         string `json:"uri"`
	Title       string `json:"title"`
	Description string `json:"description"`
	Image       string `json:"image"`
}

// Content is what a chat item carries: a message, or one of many events.
type Content struct {
	Type       string      `json:"type"`
	MsgContent *MsgContent `json:"msgContent,omitempty"`
}

// IsMessage reports whether the item is a message a person wrote, as opposed
// to a group event, feature change or call.
func (c Content) IsMessage() bool {
	return (c.Type == "rcvMsgContent" || c.Type == "sndMsgContent") && c.MsgContent != nil
}

// FileStatus is a file transfer's state.
type FileStatus struct {
	Type string `json:"type"`
}

// CryptoFile is a file on disk.
type CryptoFile struct {
	FilePath string `json:"filePath"`
}

// File is a file attached to a chat item.
type File struct {
	FileID       int64       `json:"fileId"`
	FileName     string      `json:"fileName"`
	FileSize     int64       `json:"fileSize"`
	FileSource   *CryptoFile `json:"fileSource,omitempty"`
	FileStatus   FileStatus  `json:"fileStatus"`
	FileProtocol string      `json:"fileProtocol"`
}

// Quote is the message an item replies to.
type Quote struct {
	ChatDir *Direction `json:"chatDir,omitempty"`
	ItemID  *int64     `json:"itemId,omitempty"`
}

// FormattedText is one span of SimpleX markdown.
type FormattedText struct {
	Text   string          `json:"text"`
	Format json.RawMessage `json:"format,omitempty"`
}

// ChatItem is a message or event in a chat.
type ChatItem struct {
	ChatDir       Direction       `json:"chatDir"`
	Meta          Meta            `json:"meta"`
	Content       Content         `json:"content"`
	FormattedText []FormattedText `json:"formattedText,omitempty"`
	QuotedItem    *Quote          `json:"quotedItem,omitempty"`
	File          *File           `json:"file,omitempty"`
}

// AChatItem is a chat item with its chat.
type AChatItem struct {
	ChatInfo ChatInfo `json:"chatInfo"`
	ChatItem ChatItem `json:"chatItem"`
}

// MsgReaction is a reaction emoji.
type MsgReaction struct {
	Type  string `json:"type"`
	Emoji string `json:"emoji,omitempty"`
}

// CIReaction is one reaction to one item.
type CIReaction struct {
	ChatDir  Direction   `json:"chatDir"`
	ChatItem ChatItem    `json:"chatItem"`
	SentAt   time.Time   `json:"sentAt"`
	Reaction MsgReaction `json:"reaction"`
}

// ACIReaction is a reaction with its chat.
type ACIReaction struct {
	ChatInfo     ChatInfo   `json:"chatInfo"`
	ChatReaction CIReaction `json:"chatReaction"`
}

// ChatItemDeletion is one deleted item.
type ChatItemDeletion struct {
	DeletedChatItem AChatItem  `json:"deletedChatItem"`
	ToChatItem      *AChatItem `json:"toChatItem,omitempty"`
}

// CreatedConnLink is a SimpleX link in its long and (optional) short form.
type CreatedConnLink struct {
	ConnFullLink  string `json:"connFullLink"`
	ConnShortLink string `json:"connShortLink,omitempty"`
}

// Best is the link to show to people: the short one when there is one.
func (l CreatedConnLink) Best() string {
	if l.ConnShortLink != "" {
		return l.ConnShortLink
	}
	return l.ConnFullLink
}

// CmdString is the link as commands take it: "<full>[ <short>]".
func (l CreatedConnLink) CmdString() string {
	if l.ConnShortLink != "" {
		return l.ConnFullLink + " " + l.ConnShortLink
	}
	return l.ConnFullLink
}

// UserContactLink is the user's long-term address.
type UserContactLink struct {
	ConnLinkContact CreatedConnLink `json:"connLinkContact"`
}

// AChat is a chat with (some of) its items.
type AChat struct {
	ChatInfo  ChatInfo   `json:"chatInfo"`
	ChatItems []ChatItem `json:"chatItems"`
}

// ConnectionPlan says what a link is and whether it is already known.
type ConnectionPlan struct {
	Type               string           `json:"type"`
	InvitationLinkPlan *LinkPlan        `json:"invitationLinkPlan,omitempty"`
	ContactAddressPlan *LinkPlan        `json:"contactAddressPlan,omitempty"`
	GroupLinkPlan      *GroupLinkPlan   `json:"groupLinkPlan,omitempty"`
	ChatError          *json.RawMessage `json:"chatError,omitempty"`
}

// LinkPlan is the plan for a contact address or one-time invitation.
type LinkPlan struct {
	Type             string           `json:"type"`
	ContactSLinkData *json.RawMessage `json:"contactSLinkData_,omitempty"`
	Contact          *Contact         `json:"contact,omitempty"`
	ContactMaybe     *Contact         `json:"contact_,omitempty"`
}

// GroupLinkPlan is the plan for a group link.
type GroupLinkPlan struct {
	Type           string           `json:"type"`
	GroupSLinkData *json.RawMessage `json:"groupSLinkData_,omitempty"`
	GroupInfo      *GroupInfo       `json:"groupInfo,omitempty"`
	GroupInfoMaybe *GroupInfo       `json:"groupInfo_,omitempty"`
}

// UserContactRequest is someone asking to connect through the address.
type UserContactRequest struct {
	ContactRequestID int64        `json:"contactRequestId"`
	LocalDisplayName string       `json:"localDisplayName"`
	Profile          LocalProfile `json:"profile"`
}
