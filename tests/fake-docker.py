# Serves a fixed /version body on a unix socket, standing in for a Docker daemon.
import socketserver
import sys
from http.server import BaseHTTPRequestHandler

socket_path, body = sys.argv[1], sys.argv[2].encode()


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


class Server(socketserver.ThreadingMixIn, socketserver.UnixStreamServer):
    daemon_threads = True


Server(socket_path, Handler).serve_forever()
