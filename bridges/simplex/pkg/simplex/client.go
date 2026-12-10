package simplex

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"strconv"
	"sync"
	"sync/atomic"
	"time"

	"github.com/coder/websocket"
	"github.com/rs/zerolog"
)

// ErrClosed is returned for commands on a client whose connection is gone.
var ErrClosed = errors.New("simplex-chat connection closed")

// EventHandler receives every message the CLI sends without a correlation
// id: new messages, edits, reactions, connection changes. It runs on the
// read loop, so it must not block on further commands to the same client.
type EventHandler func(*Response)

// Client is one WebSocket connection to one simplex-chat process.
type Client struct {
	conn    *websocket.Conn
	log     zerolog.Logger
	handler EventHandler

	nextID  atomic.Int64
	mu      sync.Mutex
	pending map[string]chan result
	closed  chan struct{}
	err     error
	once    sync.Once
}

type result struct {
	resp *Response
	err  error
}

// Dial connects to a simplex-chat WebSocket API at url.
func Dial(ctx context.Context, url string, log zerolog.Logger, handler EventHandler) (*Client, error) {
	conn, _, err := websocket.Dial(ctx, url, nil)
	if err != nil {
		return nil, err
	}
	// Chat lists and file events can be large; the CLI has no frame limit.
	conn.SetReadLimit(64 << 20)
	c := &Client{
		conn:    conn,
		log:     log,
		handler: handler,
		pending: make(map[string]chan result),
		closed:  make(chan struct{}),
	}
	go c.readLoop()
	return c, nil
}

// Done is closed when the connection ends.
func (c *Client) Done() <-chan struct{} { return c.closed }

// Err is why the connection ended, once Done is closed.
func (c *Client) Err() error {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.err
}

// Close ends the connection.
func (c *Client) Close() {
	c.shutdown(ErrClosed)
	_ = c.conn.Close(websocket.StatusNormalClosure, "")
}

func (c *Client) shutdown(err error) {
	c.once.Do(func() {
		c.mu.Lock()
		c.err = err
		pending := c.pending
		c.pending = nil
		c.mu.Unlock()
		for _, ch := range pending {
			ch <- result{err: ErrClosed}
		}
		close(c.closed)
	})
}

type wireRequest struct {
	CorrID string `json:"corrId"`
	Cmd    string `json:"cmd"`
}

type wireMessage struct {
	CorrID string          `json:"corrId,omitempty"`
	Resp   json.RawMessage `json:"resp"`
}

func (c *Client) readLoop() {
	ctx := context.Background()
	for {
		_, data, err := c.conn.Read(ctx)
		if err != nil {
			c.shutdown(fmt.Errorf("read: %w", err))
			return
		}
		var msg wireMessage
		if err := json.Unmarshal(data, &msg); err != nil {
			c.log.Warn().Err(err).Msg("Undecodable message from simplex-chat")
			continue
		}
		resp, err := decodeResponse(msg.Resp)
		if err != nil {
			c.log.Warn().Err(err).Msg("Undecodable response from simplex-chat")
			if msg.CorrID == "" {
				continue
			}
		}
		if msg.CorrID != "" {
			c.mu.Lock()
			ch, ok := c.pending[msg.CorrID]
			delete(c.pending, msg.CorrID)
			c.mu.Unlock()
			if ok {
				ch <- result{resp: resp, err: err}
			}
			continue
		}
		if c.handler != nil && resp != nil {
			c.handler(resp)
		}
	}
}

func decodeResponse(raw json.RawMessage) (*Response, error) {
	var resp Response
	if err := json.Unmarshal(raw, &resp); err != nil {
		// A field changed shape: keep at least the type so callers can tell
		// what it was.
		var head struct {
			Type string `json:"type"`
		}
		_ = json.Unmarshal(raw, &head)
		return &Response{Type: head.Type, Raw: raw}, err
	}
	resp.Raw = raw
	return &resp, nil
}

// Cmd sends one command and waits for its response. A "chatCmdError"
// response comes back as a *CmdError.
func (c *Client) Cmd(ctx context.Context, cmd string) (*Response, error) {
	id := strconv.FormatInt(c.nextID.Add(1), 10)
	ch := make(chan result, 1)
	c.mu.Lock()
	if c.pending == nil {
		c.mu.Unlock()
		return nil, ErrClosed
	}
	c.pending[id] = ch
	c.mu.Unlock()

	payload, err := json.Marshal(wireRequest{CorrID: id, Cmd: cmd})
	if err != nil {
		return nil, err
	}
	writeCtx, cancel := context.WithTimeout(ctx, 30*time.Second)
	err = c.conn.Write(writeCtx, websocket.MessageText, payload)
	cancel()
	if err != nil {
		c.forget(id)
		return nil, fmt.Errorf("send %q: %w", commandName(cmd), err)
	}

	select {
	case res := <-ch:
		if res.err != nil {
			return res.resp, res.err
		}
		if res.resp.Type == "chatCmdError" || res.resp.Type == "chatError" {
			return res.resp, &CmdError{Command: cmd, Raw: res.resp.ChatError}
		}
		return res.resp, nil
	case <-ctx.Done():
		c.forget(id)
		return nil, ctx.Err()
	}
}

func (c *Client) forget(id string) {
	c.mu.Lock()
	if c.pending != nil {
		delete(c.pending, id)
	}
	c.mu.Unlock()
}

// Expect runs cmd and checks the response type is one of want.
func (c *Client) Expect(ctx context.Context, cmd string, want ...string) (*Response, error) {
	resp, err := c.Cmd(ctx, cmd)
	if err != nil {
		return resp, err
	}
	for _, w := range want {
		if resp.Type == w {
			return resp, nil
		}
	}
	return resp, fmt.Errorf("unexpected response %q to %q", resp.Type, commandName(cmd))
}
