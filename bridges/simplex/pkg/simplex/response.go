package simplex

import (
	"encoding/json"
	"fmt"
	"strconv"
)

// Response is a command response or an event. SimpleX sends both as a
// discriminated union on "type"; the fields of every member the bridge reads
// are flattened into one struct, and Raw keeps the original for the rest.
type Response struct {
	Type string `json:"type"`
	User *User  `json:"user,omitempty"`

	ChatItems         []AChatItem        `json:"chatItems,omitempty"`
	ChatItem          *AChatItem         `json:"chatItem,omitempty"`
	Reaction          *ACIReaction       `json:"reaction,omitempty"`
	Added             bool               `json:"added,omitempty"`
	ChatItemDeletions []ChatItemDeletion `json:"chatItemDeletions,omitempty"`

	Contact        *Contact            `json:"contact,omitempty"`
	FromContact    *Contact            `json:"fromContact,omitempty"`
	ToContact      *Contact            `json:"toContact,omitempty"`
	ContactRequest *UserContactRequest `json:"contactRequest,omitempty"`
	Contacts       []Contact           `json:"contacts,omitempty"`

	GroupInfo *GroupInfo    `json:"groupInfo,omitempty"`
	Member    *GroupMember  `json:"member,omitempty"`
	Group     *GroupMembers `json:"group,omitempty"`
	Groups    []GroupInfo   `json:"groups,omitempty"`

	ConnLinkContact *CreatedConnLink `json:"connLinkContact,omitempty"`
	ConnLink        *CreatedConnLink `json:"connLink,omitempty"`
	ContactLink     *UserContactLink `json:"contactLink,omitempty"`
	ConnectionPlan  *ConnectionPlan  `json:"connectionPlan,omitempty"`

	Chat  *AChat  `json:"chat,omitempty"`
	Chats []AChat `json:"chats,omitempty"`

	ChatError json.RawMessage `json:"chatError,omitempty"`

	Raw json.RawMessage `json:"-"`
}

// GroupMembers is a group with its member list.
type GroupMembers struct {
	GroupInfo GroupInfo     `json:"groupInfo"`
	Members   []GroupMember `json:"members"`
}

// CmdError is a command SimpleX refused ("chatCmdError").
type CmdError struct {
	Command string
	Raw     json.RawMessage
}

func (e *CmdError) Error() string {
	return fmt.Sprintf("simplex-chat refused %q: %s", commandName(e.Command), e.Detail())
}

// Detail is the most specific error description in the response.
func (e *CmdError) Detail() string {
	var shape struct {
		Type      string `json:"type"`
		ErrorType struct {
			Type    string `json:"type"`
			Message string `json:"message"`
		} `json:"errorType"`
		StoreError *struct {
			Type string `json:"type"`
		} `json:"storeError"`
	}
	if json.Unmarshal(e.Raw, &shape) != nil {
		return string(e.Raw)
	}
	switch {
	case shape.ErrorType.Message != "":
		return shape.ErrorType.Message
	case shape.ErrorType.Type != "":
		return shape.ErrorType.Type
	case shape.StoreError != nil:
		return shape.StoreError.Type
	}
	return shape.Type
}

// ErrorType is the inner error type, e.g. "invalidChatItemUpdate".
func (e *CmdError) ErrorType() string {
	var shape struct {
		ErrorType struct {
			Type string `json:"type"`
		} `json:"errorType"`
	}
	_ = json.Unmarshal(e.Raw, &shape)
	return shape.ErrorType.Type
}

// commandName keeps message bodies out of error strings and logs: only the
// verb and its plain arguments, never the JSON payload.
func commandName(cmd string) string {
	for i := 0; i < len(cmd); i++ {
		if cmd[i] == '{' || cmd[i] == '[' {
			return cmd[:i] + "…"
		}
	}
	if len(cmd) > 80 {
		return cmd[:80] + "…"
	}
	return cmd
}

func itoa(n int64) string { return strconv.FormatInt(n, 10) }
