"""Writes megolm_vectors.json: a room key and messages from vodozemac itself.

The Swift decryptor is checked against these rather than against an encryptor
of its own, which would only prove it agrees with itself. Rerun with
`pip install vodozemac` and `python3 make_megolm_vectors.py > megolm_vectors.json`
(the key and ciphertexts change on every run; the tests do not care which).
"""
import json

import vodozemac as v

INDEXES = (0, 1, 255, 256, 299, 65536, 69999)

g = v.GroupSession()
inbound = v.InboundGroupSession(g.session_key)
messages = {}
for i in range(max(INDEXES) + 1):
    plaintext = json.dumps({
        "type": "m.room.message",
        "content": {"msgtype": "m.text", "body": f"Hallo {i} 👋"},
        "room_id": "!room:example.org",
    })
    message = g.encrypt(plaintext.encode())
    if i in INDEXES:
        messages[i] = message.to_base64()

print(json.dumps({
    "session_id": g.session_id,
    "export0": inbound.export_at(0).to_base64(),
    "export5": inbound.export_at(5).to_base64(),
    "export300": inbound.export_at(300).to_base64(),
    "messages": messages,
}, indent=1))
