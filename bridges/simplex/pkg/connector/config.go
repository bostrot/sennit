package connector

import (
	_ "embed"
	"errors"
	"os/exec"
	"strings"

	up "go.mau.fi/util/configupgrade"
)

//go:embed example-config.yaml
var ExampleConfig string

// Config is the network section of the bridge config.
type Config struct {
	// SimplexChatPath is the simplex-chat executable.
	SimplexChatPath string `yaml:"simplex_chat_path"`
	// DataDir holds one folder per SimpleX profile.
	DataDir string `yaml:"data_dir"`
	// SMPServers and XFTPServers replace SimpleX's preset relays when set.
	SMPServers  []string `yaml:"smp_servers"`
	XFTPServers []string `yaml:"xftp_servers"`
	// ExtraArgs are added to every simplex-chat command line.
	ExtraArgs []string `yaml:"extra_args"`

	// AutoAcceptContacts accepts everyone who connects through the address.
	AutoAcceptContacts bool `yaml:"auto_accept_contacts"`
	// AutoJoinGroups joins groups that contacts invite the profile to.
	AutoJoinGroups bool `yaml:"auto_join_groups"`
	// ProfileNote goes into the new profile's bio, so contacts can see that
	// the profile is relayed through a bridge. Empty for none.
	ProfileNote string `yaml:"profile_note"`
	// MaxFileSize is the largest file fetched from SimpleX, in bytes.
	MaxFileSize int64 `yaml:"max_file_size"`
}

func upgradeConfig(helper up.Helper) {
	helper.Copy(up.Str, "simplex_chat_path")
	helper.Copy(up.Str, "data_dir")
	helper.Copy(up.List, "smp_servers")
	helper.Copy(up.List, "xftp_servers")
	helper.Copy(up.List, "extra_args")
	helper.Copy(up.Bool, "auto_accept_contacts")
	helper.Copy(up.Bool, "auto_join_groups")
	helper.Copy(up.Str, "profile_note")
	helper.Copy(up.Int, "max_file_size")
}

// Validate refuses settings the bridge cannot run with.
func (c *Config) Validate() error {
	if c.SimplexChatPath == "" {
		return errors.New("network.simplex_chat_path is empty")
	}
	if _, err := exec.LookPath(c.SimplexChatPath); err != nil {
		return errors.New("network.simplex_chat_path: " + err.Error())
	}
	if strings.TrimSpace(c.DataDir) == "" {
		return errors.New("network.data_dir is empty")
	}
	if c.MaxFileSize <= 0 {
		c.MaxFileSize = 100 << 20
	}
	return nil
}
