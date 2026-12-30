import json
import ssl
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from threading import Thread


class Payment(BaseHTTPRequestHandler):
    def do_POST(self):
        if self.path != "/charge":
            self.send_error(404)
            return
        try:
            size = int(self.headers.get("Content-Length", "0"))
            if not 0 < size <= 4096:
                raise ValueError()
            order = json.loads(self.rfile.read(size))
            if not isinstance(order["order"], str) or not isinstance(order["amount"], int):
                raise ValueError()
        except (ValueError, TypeError, KeyError):
            self.send_error(400)
            return
        body = json.dumps({"status": "approved", "reference": "mock-" + order["order"][:8]}).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


def listener(directory, address, certificate):
    server = ThreadingHTTPServer((address, 443), Payment)
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(directory / (certificate + ".crt"), directory / (certificate + ".key"))
    server.socket = context.wrap_socket(server.socket, server_side=True)
    return server


if __name__ == "__main__":
    keys = Path(sys.argv[1])
    approved = listener(keys, "198.18.43.2", "approved")
    alternate = listener(keys, "198.18.43.3", "alternate")
    Thread(target=alternate.serve_forever, daemon=True).start()
    approved.serve_forever()
