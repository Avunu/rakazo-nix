# Serves fixed responses on a unix socket or a loopback TCP port, standing in
# for the Docker daemon, the web UI and the API.
#   fake-server.py unix:<path>|tcp:<port> <routes.json>
# routes.json maps a request path (without its query) to a JSON body; any
# other path answers 404.
import json
import socketserver
import sys
from http.server import BaseHTTPRequestHandler

listen, routes_file = sys.argv[1], sys.argv[2]
with open(routes_file) as f:
    routes = {path: json.dumps(body).encode() for path, body in json.load(f).items()}


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        body = routes.get(self.path.split("?")[0])
        self.send_response(200 if body is not None else 404)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body or b"")))
        self.end_headers()
        self.wfile.write(body or b"")

    def log_message(self, *args):
        pass


kind, _, where = listen.partition(":")
if kind == "unix":
    class Server(socketserver.ThreadingMixIn, socketserver.UnixStreamServer):
        daemon_threads = True

    Server(where, Handler).serve_forever()
else:
    class Server(socketserver.ThreadingMixIn, socketserver.TCPServer):
        daemon_threads = True
        allow_reuse_address = True

    Server(("127.0.0.1", int(where)), Handler).serve_forever()
