# Serves fixed responses on a unix socket or a loopback TCP port, standing in
# for the Docker daemon, the web UI and the API.
#   fake-server.py unix:<path>|tcp:<port> <routes.json>
# routes.json maps a request path (without its query) to a JSON body; any
# other path answers 404. A body of {"__status": <code>, "body": <json>}
# answers with that status instead of 200. POST is answered like GET.
import json
import socketserver
import sys
from http.server import BaseHTTPRequestHandler

listen, routes_file = sys.argv[1], sys.argv[2]
with open(routes_file) as f:
    spec = json.load(f)
routes = {}
for path, body in spec.items():
    status = 200
    if isinstance(body, dict) and "__status" in body:
        status, body = body["__status"], body["body"]
    routes[path] = (status, json.dumps(body).encode())


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        status, body = routes.get(self.path.split("?")[0], (404, b""))
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self):
        self.rfile.read(int(self.headers.get("Content-Length") or 0))
        self.do_GET()

    def log_message(self, format, *args):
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
