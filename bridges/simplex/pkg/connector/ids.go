package connector

import (
	"strconv"
	"strings"

	"maunium.net/go/mautrix/bridgev2/networkid"

	"github.com/bostrot/sennit/bridges/simplex/pkg/simplex"
)

// SimpleX has no global identifiers: contact, group, member and message ids
// are numbers in one profile's own database. Every id the bridge stores is
// therefore prefixed with the login (one profile) it belongs to, and every
// portal has that login as its receiver.
//
//	portal   <login>.@<contactId>   <login>.#<groupId>
//	ghost    <login>.c<contactId>   <login>.m<groupMemberId>   <login>.me
//	message  <login>.<itemId>
//
// Only lowercase hex, dots and the markers above, so every id is a valid
// Matrix localpart through the bridge's username template.

func portalID(login networkid.UserLoginID, ref simplex.ChatRef) networkid.PortalID {
	return networkid.PortalID(string(login) + "." + ref.String())
}

func portalKey(login networkid.UserLoginID, ref simplex.ChatRef) networkid.PortalKey {
	return networkid.PortalKey{ID: portalID(login, ref), Receiver: login}
}

func parsePortalID(id networkid.PortalID) (networkid.UserLoginID, simplex.ChatRef, bool) {
	login, rest, ok := strings.Cut(string(id), ".")
	if !ok || len(rest) < 2 {
		return "", simplex.ChatRef{}, false
	}
	n, err := strconv.ParseInt(rest[1:], 10, 64)
	if err != nil {
		return "", simplex.ChatRef{}, false
	}
	switch rest[0] {
	case '@':
		return networkid.UserLoginID(login), simplex.ChatRef{Type: simplex.ChatTypeDirect, ID: n}, true
	case '#':
		return networkid.UserLoginID(login), simplex.ChatRef{Type: simplex.ChatTypeGroup, ID: n}, true
	}
	return "", simplex.ChatRef{}, false
}

func contactUserID(login networkid.UserLoginID, contactID int64) networkid.UserID {
	return networkid.UserID(string(login) + ".c" + strconv.FormatInt(contactID, 10))
}

func memberUserID(login networkid.UserLoginID, memberID int64) networkid.UserID {
	return networkid.UserID(string(login) + ".m" + strconv.FormatInt(memberID, 10))
}

func selfUserID(login networkid.UserLoginID) networkid.UserID {
	return networkid.UserID(string(login) + ".me")
}

// ghostRef is what a ghost id points at.
type ghostRef struct {
	Login    networkid.UserLoginID
	Self     bool
	Contact  int64
	Member   int64
	IsMember bool
}

func parseUserID(id networkid.UserID) (ghostRef, bool) {
	login, rest, ok := strings.Cut(string(id), ".")
	if !ok || rest == "" {
		return ghostRef{}, false
	}
	ref := ghostRef{Login: networkid.UserLoginID(login)}
	if rest == "me" {
		ref.Self = true
		return ref, true
	}
	n, err := strconv.ParseInt(rest[1:], 10, 64)
	if err != nil {
		return ghostRef{}, false
	}
	switch rest[0] {
	case 'c':
		ref.Contact = n
	case 'm':
		ref.Member = n
		ref.IsMember = true
	default:
		return ghostRef{}, false
	}
	return ref, true
}

func messageID(login networkid.UserLoginID, itemID int64) networkid.MessageID {
	return networkid.MessageID(string(login) + "." + strconv.FormatInt(itemID, 10))
}

func parseMessageID(id networkid.MessageID) (int64, bool) {
	_, rest, ok := strings.Cut(string(id), ".")
	if !ok {
		return 0, false
	}
	n, err := strconv.ParseInt(rest, 10, 64)
	return n, err == nil
}

// senderID is the ghost that sent an item: the contact in a direct chat, the
// member (or the contact behind them) in a group.
func senderID(login networkid.UserLoginID, info simplex.ChatInfo, dir simplex.Direction) networkid.UserID {
	switch {
	case dir.Sent():
		return selfUserID(login)
	case dir.GroupMember != nil:
		return memberSenderID(login, *dir.GroupMember)
	case info.Contact != nil:
		return contactUserID(login, info.Contact.ContactID)
	}
	return ""
}

// memberSenderID is a group member's ghost: the contact's own ghost when the
// member is also a contact, so one person is one ghost.
func memberSenderID(login networkid.UserLoginID, m simplex.GroupMember) networkid.UserID {
	if m.MemberContactID != nil {
		return contactUserID(login, *m.MemberContactID)
	}
	return memberUserID(login, m.GroupMemberID)
}
