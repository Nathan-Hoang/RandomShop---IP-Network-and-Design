import json
import os
import ssl
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

class MockPayment(BaseHTTPRequestHandler):
    def respond(self, status, data):
        body = json.dumps(data).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        self.respond(200, {"status": "mock", "host": self.server.server_address[0]})

    def do_POST(self):
        if self.server.server_address[0] != "198.18.42.2" or self.path != "/charge":
            self.respond(404, {"status": "not found"})
            return
        try:
            length = int(self.headers.get("Content-Length", "0"))
            if not 0 < length <= 4096:
                raise ValueError()
            data = json.loads(self.rfile.read(length))
            if not isinstance(data["order"], str) or not isinstance(data["amount"], int):
                raise ValueError()
            reference = "mock-" + data["order"][:8]
        except (ValueError, KeyError, TypeError):
            self.respond(400, {"status": "invalid mock payment"})
            return
        self.respond(200, {"status": "approved", "reference": reference})

if __name__ == "__main__":
    from threading import Thread
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain("/opt/randomshop/payment.crt", "/opt/randomshop/payment.key")
    servers = [ThreadingHTTPServer((address, 443), MockPayment) for address in ("198.18.42.2", "198.18.42.3")]
    for server in servers:
        server.socket = context.wrap_socket(server.socket, server_side=True)
    os.setgroups([])
    os.setgid(65534)
    os.setuid(65534)
    Thread(target=servers[1].serve_forever, daemon=True).start()
    servers[0].serve_forever()
