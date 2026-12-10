package connector

import (
	"context"
	"errors"
	"fmt"
	"net/http"
	"strings"

	"maunium.net/go/mautrix/bridgev2"

	"github.com/bostrot/sennit/bridges/simplex/pkg/simplex"
)

// errNotALink is the answer to anything but a SimpleX link: SimpleX has no
// user names or phone numbers to look up.
var errNotALink = bridgev2.RespError{
	ErrCode:    "FI.MAU.BAD_INPUT",
	Err:        "Paste a SimpleX link (contact address, one-time invitation or group link). SimpleX has no user names or numbers to search for.",
	StatusCode: http.StatusBadRequest,
}

// ResolveIdentifier connects to a SimpleX link. The chat is created at once
// (SimpleX "prepares" it from the data in a short link), and the other side
// answers in it once they accept.
func (c *Client) ResolveIdentifier(ctx context.Context, identifier string, createChat bool) (*bridgev2.ResolveIdentifierResponse, error) {
	link := strings.TrimSpace(identifier)
	if !simplex.IsLink(link) {
		if found := simplex.FindLink(link); found != "" {
			link = found
		} else {
			return nil, errNotALink
		}
	}
	cli, err := c.api()
	if err != nil {
		return nil, err
	}
	c.mu.RLock()
	userID := c.user.UserID
	c.mu.RUnlock()

	plan, err := cli.Plan(ctx, userID, link)
	if err != nil {
		return nil, fmt.Errorf("SimpleX could not read the link: %w", err)
	}
	connLink := simplex.CreatedConnLink{ConnFullLink: link}
	if plan.ConnLink != nil {
		connLink = *plan.ConnLink
	}
	cp := plan.ConnectionPlan
	if cp == nil {
		return nil, errors.New("SimpleX returned no plan for the link")
	}

	switch cp.Type {
	case "invitationLink", "contactAddress":
		lp := cp.InvitationLinkPlan
		if lp == nil {
			lp = cp.ContactAddressPlan
		}
		if lp == nil {
			return nil, errors.New("SimpleX returned an empty plan for the link")
		}
		return c.resolveContact(ctx, cli, userID, link, connLink, lp, createChat)
	case "groupLink":
		return c.resolveGroup(ctx, cli, userID, link, connLink, cp.GroupLinkPlan, createChat)
	case "error":
		return nil, errors.New("SimpleX could not use the link")
	}
	return nil, fmt.Errorf("unsupported SimpleX link (%s)", cp.Type)
}

func (c *Client) dmResponse(ctx context.Context, contact simplex.Contact) (*bridgev2.ResolveIdentifierResponse, error) {
	c.rememberContact(contact)
	ref := simplex.ChatRef{Type: simplex.ChatTypeDirect, ID: contact.ContactID}
	userID := contactUserID(c.login.ID, contact.ContactID)
	ghost, err := c.connector.Bridge.GetGhostByID(ctx, userID)
	if err != nil {
		return nil, err
	}
	info, err := c.directChatInfo(ctx, contact.ContactID)
	if err != nil {
		return nil, err
	}
	return &bridgev2.ResolveIdentifierResponse{
		Ghost:    ghost,
		UserID:   userID,
		UserInfo: contactInfo(contact),
		Chat: &bridgev2.CreateChatResponse{
			PortalKey:  portalKey(c.login.ID, ref),
			PortalInfo: info,
		},
	}, nil
}

func (c *Client) resolveContact(ctx context.Context, cli *simplex.Client, userID int64, link string, connLink simplex.CreatedConnLink, lp *simplex.LinkPlan, createChat bool) (*bridgev2.ResolveIdentifierResponse, error) {
	switch lp.Type {
	case "ownLink":
		return nil, bridgev2.RespError{ErrCode: "FI.MAU.BAD_INPUT", Err: "That is this profile's own address.", StatusCode: http.StatusBadRequest}
	case "known", "contactViaAddress", "connectingProhibit":
		contact := lp.Contact
		if contact == nil {
			contact = lp.ContactMaybe
		}
		if contact == nil {
			return nil, errors.New("SimpleX knows the link but returned no contact")
		}
		return c.dmResponse(ctx, *contact)
	}
	if !createChat {
		return &bridgev2.ResolveIdentifierResponse{}, nil
	}
	if lp.ContactSLinkData != nil {
		chat, err := cli.PrepareContact(ctx, userID, connLink, *lp.ContactSLinkData)
		if err != nil {
			return nil, err
		}
		if chat == nil || chat.ChatInfo.Contact == nil {
			return nil, errors.New("SimpleX prepared no contact")
		}
		contact, err := cli.ConnectPreparedContact(ctx, chat.ChatInfo.Contact.ContactID)
		if err != nil {
			return nil, err
		}
		if contact == nil {
			contact = chat.ChatInfo.Contact
		}
		return c.dmResponse(ctx, *contact)
	}
	// A long link has no profile in it: the chat appears once the other side
	// accepts.
	resp, err := cli.Connect(ctx, link)
	if err != nil {
		return nil, err
	}
	if resp.Contact != nil {
		return c.dmResponse(ctx, *resp.Contact)
	}
	return nil, bridgev2.RespError{
		ErrCode:    "COM.BOSTROT.SENNIT.SIMPLEX.PENDING",
		Err:        "Connection request sent. The chat appears when the other side accepts it.",
		StatusCode: http.StatusAccepted,
	}
}

func (c *Client) resolveGroup(ctx context.Context, cli *simplex.Client, userID int64, link string, connLink simplex.CreatedConnLink, gp *simplex.GroupLinkPlan, createChat bool) (*bridgev2.ResolveIdentifierResponse, error) {
	if gp == nil {
		return nil, errors.New("SimpleX returned an empty plan for the group link")
	}
	var group *simplex.GroupInfo
	switch gp.Type {
	case "ownLink", "known":
		group = gp.GroupInfo
	case "connectingProhibit":
		group = gp.GroupInfoMaybe
	case "ok":
		if !createChat {
			return &bridgev2.ResolveIdentifierResponse{}, nil
		}
		if gp.GroupSLinkData != nil {
			chat, err := cli.PrepareGroup(ctx, userID, connLink, *gp.GroupSLinkData)
			if err != nil {
				return nil, err
			}
			if chat != nil && chat.ChatInfo.GroupInfo != nil {
				if _, err := cli.ConnectPreparedGroup(ctx, chat.ChatInfo.GroupInfo.GroupID); err != nil {
					return nil, err
				}
				group = chat.ChatInfo.GroupInfo
			}
		} else if _, err := cli.Connect(ctx, link); err != nil {
			return nil, err
		}
	default:
		return nil, fmt.Errorf("this group link cannot be joined (%s)", gp.Type)
	}
	if group == nil {
		return nil, bridgev2.RespError{
			ErrCode:    "COM.BOSTROT.SENNIT.SIMPLEX.PENDING",
			Err:        "Join request sent. The group appears once you are let in.",
			StatusCode: http.StatusAccepted,
		}
	}
	c.rememberGroup(*group)
	ref := simplex.ChatRef{Type: simplex.ChatTypeGroup, ID: group.GroupID}
	return &bridgev2.ResolveIdentifierResponse{
		Chat: &bridgev2.CreateChatResponse{PortalKey: portalKey(c.login.ID, ref)},
	}, nil
}
