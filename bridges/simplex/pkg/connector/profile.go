package connector

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"strings"

	"maunium.net/go/mautrix"
	"maunium.net/go/mautrix/bridgev2"
	"maunium.net/go/mautrix/id"

	"github.com/bostrot/sennit/bridges/simplex/pkg/simplex"
)

var _ bridgev2.ProfileUpdatingNetworkAPI = (*Client)(nil)

// UpdateProfile changes the SimpleX profile's picture and/or name: the
// provisioning API's POST /v3/profile and the bot's set-profile command.
// SimpleX sends the new profile to every contact itself.
func (c *Client) UpdateProfile(ctx context.Context, params *bridgev2.ProfileUpdateParams) error {
	cli, err := c.api()
	if err != nil {
		return bridgev2.RespError(mautrix.MUnknown.WithMessage("SimpleX is not running yet, try again in a moment").
			WithStatus(http.StatusServiceUnavailable).WithCanRetry(true))
	}
	c.profileMu.Lock()
	defer c.profileMu.Unlock()
	c.mu.RLock()
	current := c.user
	c.mu.RUnlock()
	var currentProfile simplex.LocalProfile
	if current != nil {
		currentProfile = current.Profile
	}
	set, remove, err := profileChanges(ctx, params, currentProfile, c.downloadAvatar)
	if err != nil {
		return err
	}
	user, err := cli.PatchProfile(ctx, set, remove...)
	if err != nil {
		var cmdErr *simplex.CmdError
		if errors.As(err, &cmdErr) {
			return bridgev2.RespError(mautrix.MInvalidParam.WithMessage("%s", cmdErrorMessage(cmdErr)))
		}
		return err
	}
	c.mu.Lock()
	c.user = user
	c.mu.Unlock()

	c.updateGhost(ctx, selfUserID(c.login.ID), &bridgev2.UserInfo{
		Name:   &user.Profile.DisplayName,
		Avatar: avatarFromImage(user.Profile.Image),
	})
	c.login.RemoteName = user.Profile.DisplayName
	c.login.RemoteProfile.Name = user.Profile.DisplayName
	if params.Avatar != nil {
		c.login.RemoteProfile.Avatar = *params.Avatar
	}
	if err := c.login.Save(ctx); err != nil {
		c.log.Err(err).Msg("Could not save the updated profile")
	}
	return nil
}

// downloadAvatar fetches an avatar from the homeserver, refusing anything
// larger than the bridge would fetch from SimpleX.
func (c *Client) downloadAvatar(ctx context.Context, uri id.ContentURIString) ([]byte, error) {
	data, err := c.connector.Bridge.Bot.DownloadMedia(ctx, uri, nil)
	if err != nil {
		return nil, fmt.Errorf("%w: %w", bridgev2.ErrMediaDownloadFailed, err)
	}
	if limit := c.connector.Config.MaxFileSize; limit > 0 && int64(len(data)) > limit {
		return nil, bridgev2.RespError(mautrix.MTooLarge.WithMessage("The picture is larger than %d bytes", limit))
	}
	return data, nil
}

// profileChanges turns a profile update into the fields to set and remove
// in the SimpleX profile. download fetches the avatar's bytes.
func profileChanges(
	ctx context.Context,
	params *bridgev2.ProfileUpdateParams,
	current simplex.LocalProfile,
	download func(context.Context, id.ContentURIString) ([]byte, error),
) (set map[string]any, remove []string, err error) {
	set = map[string]any{}
	if params.Avatar != nil {
		if *params.Avatar == "" {
			remove = append(remove, "image")
		} else {
			data, err := download(ctx, *params.Avatar)
			if err != nil {
				return nil, nil, err
			}
			image, err := profileImageDataURI(data)
			if err != nil {
				return nil, nil, bridgev2.RespError(mautrix.MInvalidParam.WithMessage("%s", err))
			}
			set["image"] = image
		}
	}
	if params.Name != nil {
		name := strings.TrimSpace(*params.Name)
		if name == "" {
			return nil, nil, bridgev2.RespError(mautrix.MInvalidParam.WithMessage("SimpleX needs a name"))
		}
		set["displayName"] = name
		// The full name is shown in place of the display name; one that
		// only repeated the old name would hide the new one.
		if current.FullName == current.DisplayName {
			set["fullName"] = ""
		}
	}
	return set, remove, nil
}

// cmdErrorMessage words a refused profile update for the person.
func cmdErrorMessage(err *simplex.CmdError) string {
	if err.ErrorType() == "invalidDisplayName" {
		var shape struct {
			ErrorType struct {
				ValidName string `json:"validName"`
			} `json:"errorType"`
		}
		_ = json.Unmarshal(err.Raw, &shape)
		if shape.ErrorType.ValidName != "" {
			return fmt.Sprintf("SimpleX does not allow this name; %q would work", shape.ErrorType.ValidName)
		}
		return "SimpleX does not allow this name"
	}
	return "SimpleX refused the profile: " + err.Detail()
}
