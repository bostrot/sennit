---
type: reference
title: AI Companion Tools
created: 2026-12-23
tags:
  - llm
  - mcp
  - security
related:
  - '[[auto-reply]]'
  - '[[backup-restore]]'
---

# AI Companion Tools

The companion can use Sennit's own MCP tools and tools of MCP servers the user
adds. All of it is off until the user turns it on. This page is about who
decides what, because the model reads text that strangers wrote.

## The pieces

| Piece | Where |
| --- | --- |
| What is on, the mode, the trusted chats, the servers | `CompanionToolSettings`, stored as `companion.tools` |
| Whether a call asks | `companionToolAsks`, the only place it is decided |
| What the model is offered, and running a call | `CompanionToolKit` |
| The requests to the model | `askCompanionWithTools` |
| Every message to somebody | `CompanionOutbox`, shown as a card |
| "Using …", questions and Stop | `CompanionToolDesk` |
| Which chats exist for it | `companionChats`, `VisibleChatsDataSource` |
| Talking to another server | `McpHttpClient` in `weft_mcp` |

Sennit's own tools run through `WeftToolRegistry.view`: the MCP server's
registry over a narrower data source, called in-process. No port, no key, and
the server may be off.

## Rules that hold in every mode

- A switch decides what exists; a mode only decides what asks.
- The settings are written by the screens alone. No tool changes them. The one
  exception is a server's list of tools, which can only take permission away.
- A chat the inbox does not show, or the user left out, is not refused but
  missing: it is not listed, found, read or written to.
- What a tool returns is passed on between random marks, as data from others.
  That lowers the chance of a model following it; the permissions are what the
  design relies on.
- A new tool starts off. A tool whose definition changed (a hash of all of it)
  loses its permission and asks again, in Yolo as well.
- `readOnlyHint` is shown and never relied on.
- At most 8 calls and 3 unasked messages per answer, 10 unasked messages per
  hour. Past those it asks.
- A message the companion starts itself never gets a tool.
- What came through a tool is not remembered about the user.

## Modes

| | Read Sennit | Send to a trusted chat | Send elsewhere | Another server's tool |
| --- | --- | --- | --- | --- |
| Ask every time | asks | asks | asks | asks |
| Ask before acting | runs | asks | asks | asks unless allowed |
| Trusted chats | runs | runs | asks | asks unless allowed |
| Yolo | runs | runs | runs | runs |

A trusted chat is its id together with the rooms behind it when it was picked:
a conversation merged into it later is not trusted.

## Other servers

Streamable HTTP over https; plain http only to an address that is local by
itself. Redirects are not followed, answers are cut off at 1 MB, and requests
from the server are ignored. Address and token are in the platform keychain;
the settings hold the name, the host and the decisions. Not there: OAuth,
stdio.

## Models

Whether a model can use tools is tried once with a harmless request and kept
per endpoint and model. One that cannot answers without them, and the settings
say so. The model on the device gets none.
