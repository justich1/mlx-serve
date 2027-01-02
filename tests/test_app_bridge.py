#!/usr/bin/env python3
"""Read-only integration check against a rebuilt, running macOS app and server.

Run python3 tests/test_app_bridge.py [port] after enabling App Bridge.
Set MLX_TEST_API_KEY only if strict inference-key authentication is enabled.
No model is loaded, no chat or file is modified, and keys are never printed.
"""
import http.client
import json
import os
from pathlib import Path
import sys

port = int(sys.argv[1]) if len(sys.argv) > 1 else 11234
config = json.loads((Path.home() / ".mlx-serve/app-bridge.json").read_text())
key = config["token"]
api_key = os.environ.get("MLX_TEST_API_KEY")


def request(path, bridge_key=None, origin=None):
    connection = http.client.HTTPConnection("127.0.0.1", port, timeout=60)
    headers = {}
    if api_key:
        headers["X-API-Key"] = api_key
    if bridge_key is not None:
        headers["X-App-Bridge-Key"] = bridge_key
    if origin is not None:
        headers["Origin"] = origin
    try:
        connection.request("GET", path, headers=headers)
        response = connection.getresponse()
        return response.status, response.read()
    finally:
        connection.close()


def expect(path, status, bridge_key=None, origin=None):
    actual, body = request(path, bridge_key, origin)
    assert actual == status, f"{path}: expected HTTP {status}, got {actual}"
    return body


expect("/app/v1/capabilities", 401)
expect("/app/v1/capabilities", 401, ("b" if key[0] == "a" else "a") + key[1:])
caps = json.loads(expect("/app/v1/capabilities", 200, key))
assert caps["version"] == 1 and "chats.list" in caps["capabilities"]
assert isinstance(json.loads(expect("/app/v1/chats", 200, key))["chats"], list)
assert isinstance(json.loads(expect("/app/v1/library", 200, key))["files"], list)
expect("/app/v1/capabilities?unexpected=1", 404, key)
expect("/app/v1/capabilities", 403, key, "https://not-allowed.invalid")
print("App Bridge same-port integration passed")
