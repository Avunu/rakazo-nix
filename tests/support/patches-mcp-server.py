"""A minimal MCP server for the VM test: streamable HTTP, JSON answers, one tool.

It listens on every address with TLS and prints one line per request, so the test can tell
whether the API reached it.
"""

import json
import ssl
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def reply(self, status, body=b"", headers=None):
        self.send_response(status)
        for name, value in (headers or {}).items():
            self.send_header(name, value)
        self.send_header("content-length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        print(f"request GET {self.path} host={self.headers.get('host')}", flush=True)
        self.reply(405)

    def do_DELETE(self):
        print(f"request DELETE {self.path}", flush=True)
        self.reply(200)

    def do_POST(self):
        length = int(self.headers.get("content-length", 0))
        raw = self.rfile.read(length)
        print(f"request POST {self.path} host={self.headers.get('host')}", flush=True)
        if self.path == "/redirect":
            return self.reply(
                302, headers={"location": "https://tools.example.test:8443/mcp"}
            )
        message = json.loads(raw or b"{}")
        if "id" not in message:
            return self.reply(202)
        method = message.get("method")
        if method == "initialize":
            result = {
                "protocolVersion": message["params"]["protocolVersion"],
                "capabilities": {"tools": {}},
                "serverInfo": {"name": "stand-in", "version": "1"},
            }
        elif method == "tools/list":
            result = {
                "tools": [
                    {
                        "name": "ping",
                        "description": "Answers pong.",
                        "inputSchema": {"type": "object", "properties": {}},
                    }
                ]
            }
        else:
            result = {}
        body = json.dumps(
            {"jsonrpc": "2.0", "id": message["id"], "result": result}
        ).encode()
        self.reply(200, body, {"content-type": "application/json"})


context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
context.load_cert_chain(sys.argv[1], sys.argv[2])
server = ThreadingHTTPServer(("0.0.0.0", 8443), Handler)
server.socket = context.wrap_socket(server.socket, server_side=True)
server.serve_forever()
