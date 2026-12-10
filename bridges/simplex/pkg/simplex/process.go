package simplex

import (
	"bufio"
	"context"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"

	"github.com/rs/zerolog"
)

// ProcessConfig is how to start one simplex-chat process for one profile.
type ProcessConfig struct {
	// Binary is the simplex-chat executable.
	Binary string
	// Dir holds the profile's databases and files. It is created if missing.
	Dir string
	// Key encrypts the databases. Required: profiles are never stored in
	// plain SQLite.
	Key string
	// DisplayName creates the profile on the first start.
	DisplayName string
	// SMPServers and XFTPServers replace the preset relay servers when set.
	SMPServers  []string
	XFTPServers []string
	// ExtraArgs are passed through as they are (e.g. a SOCKS proxy).
	ExtraArgs []string
}

// FilesDir is where received and outgoing files live.
func (pc ProcessConfig) FilesDir() string { return filepath.Join(pc.Dir, "files") }

// TempDir is the CLI's scratch folder for encrypted transfers.
func (pc ProcessConfig) TempDir() string { return filepath.Join(pc.Dir, "tmp") }

func (pc ProcessConfig) dbPrefix() string { return filepath.Join(pc.Dir, "simplex") }

// Exists reports whether the profile's database is already on disk.
func (pc ProcessConfig) Exists() bool {
	_, err := os.Stat(pc.dbPrefix() + "_chat.db")
	return err == nil
}

// Process is a running simplex-chat with its WebSocket API on Port.
type Process struct {
	Port int

	cmd  *exec.Cmd
	done chan struct{}
	mu   sync.Mutex
	err  error
}

// FreePort asks the kernel for an unused localhost TCP port. There is a short
// window in which another program could take it; Start retries on that.
func FreePort() (int, error) {
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		return 0, err
	}
	defer l.Close()
	return l.Addr().(*net.TCPAddr).Port, nil
}

// Args are the command-line arguments for a process on port.
func (pc ProcessConfig) Args(port int) []string {
	args := []string{
		"-d", pc.dbPrefix(),
		"-k", pc.Key,
		"-p", strconv.Itoa(port),
		"--files-folder", pc.FilesDir(),
		"--temp-folder", pc.TempDir(),
		"--yes-migrate",
		// The bridge decides which files to accept and when.
		"--auto-accept-files", "0",
	}
	if pc.DisplayName != "" && !pc.Exists() {
		args = append(args, "--user-display-name", pc.DisplayName)
	}
	if len(pc.SMPServers) > 0 {
		args = append(args, "--server", strings.Join(pc.SMPServers, " "))
	}
	if len(pc.XFTPServers) > 0 {
		args = append(args, "--xftp-server", strings.Join(pc.XFTPServers, " "))
	}
	return append(args, pc.ExtraArgs...)
}

// StartProcess starts simplex-chat and waits until its API accepts
// connections.
func StartProcess(ctx context.Context, pc ProcessConfig, log zerolog.Logger) (*Process, error) {
	if pc.Key == "" {
		return nil, errors.New("no database key")
	}
	for _, dir := range []string{pc.Dir, pc.FilesDir(), pc.TempDir()} {
		if err := os.MkdirAll(dir, 0o700); err != nil {
			return nil, err
		}
	}
	var lastErr error
	for attempt := 0; attempt < 3; attempt++ {
		port, err := FreePort()
		if err != nil {
			return nil, err
		}
		p, err := startOn(ctx, pc, port, log)
		if err == nil {
			return p, nil
		}
		lastErr = err
	}
	return nil, lastErr
}

func startOn(ctx context.Context, pc ProcessConfig, port int, log zerolog.Logger) (*Process, error) {
	cmd := exec.Command(pc.Binary, pc.Args(port)...)
	cmd.Dir = pc.Dir
	// Nothing to read from a terminal: the CLI would otherwise prompt.
	cmd.Stdin = nil
	cmd.Env = append(os.Environ(), "HOME="+pc.Dir)
	cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
	out, err := cmd.StdoutPipe()
	if err != nil {
		return nil, err
	}
	cmd.Stderr = cmd.Stdout
	if err := cmd.Start(); err != nil {
		return nil, fmt.Errorf("start %s: %w", pc.Binary, err)
	}
	p := &Process{Port: port, cmd: cmd, done: make(chan struct{})}
	go pipeLog(out, log)
	go func() {
		err := cmd.Wait()
		p.mu.Lock()
		p.err = err
		p.mu.Unlock()
		close(p.done)
	}()

	deadline := time.NewTimer(90 * time.Second)
	defer deadline.Stop()
	tick := time.NewTicker(250 * time.Millisecond)
	defer tick.Stop()
	for {
		conn, err := net.DialTimeout("tcp", p.Addr(), time.Second)
		if err == nil {
			conn.Close()
			return p, nil
		}
		select {
		case <-p.done:
			return nil, fmt.Errorf("simplex-chat exited during start: %v", p.Err())
		case <-ctx.Done():
			p.Stop()
			return nil, ctx.Err()
		case <-deadline.C:
			p.Stop()
			return nil, errors.New("simplex-chat did not open its API within 90s")
		case <-tick.C:
		}
	}
}

// pipeLog forwards the CLI's terminal output at trace level: it echoes
// commands and chat traffic, message text included, so it stays out of every
// level a server normally logs at.
func pipeLog(r io.Reader, log zerolog.Logger) {
	scanner := bufio.NewScanner(r)
	scanner.Buffer(make([]byte, 64*1024), 1024*1024)
	for scanner.Scan() {
		log.Trace().Str("simplex_chat", scanner.Text()).Msg("CLI output")
	}
}

// Addr is the API's host:port.
func (p *Process) Addr() string { return "127.0.0.1:" + strconv.Itoa(p.Port) }

// URL is the API's WebSocket URL.
func (p *Process) URL() string { return "ws://" + p.Addr() }

// Done is closed when the process exits.
func (p *Process) Done() <-chan struct{} { return p.done }

// Err is how the process exited.
func (p *Process) Err() error {
	p.mu.Lock()
	defer p.mu.Unlock()
	return p.err
}

// Stop asks the process to exit and kills it if it has not after 10s.
func (p *Process) Stop() {
	select {
	case <-p.done:
		return
	default:
	}
	_ = syscall.Kill(-p.cmd.Process.Pid, syscall.SIGINT)
	select {
	case <-p.done:
	case <-time.After(10 * time.Second):
		_ = syscall.Kill(-p.cmd.Process.Pid, syscall.SIGKILL)
		<-p.done
	}
}
