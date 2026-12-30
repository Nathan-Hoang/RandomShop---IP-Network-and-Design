import json
import os
import socket
import ssl
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.request import Request, urlopen

PRODUCTS = [
    {"id": "field-pack", "name": "Field Pack", "category": "Carry", "price": 6400, "detail": "A compact daypack with room for the essentials."},
    {"id": "steel-flask", "name": "Steel Flask", "category": "Hydrate", "price": 2600, "detail": "A double-wall bottle for coffee or cold water."},
    {"id": "camp-lantern", "name": "Camp Lantern", "category": "Light", "price": 3900, "detail": "A small rechargeable light with a warm glow."}
]
BY_ID = {item["id"]: item for item in PRODUCTS}
REDIS = "redis.data.svc.cluster.local"
PAYMENTS = os.environ["PAYMENT_URL"]
TLS = ssl.create_default_context(cafile="/payment/payment.crt")
ADMIN_DEMO = {
    "demo": True,
    "warehouse": "Demo North",
    "pending_shipments": 12,
    "stock_review": ["field-pack"],
}

def save_order(order):
    fields = [b"SET", ("randomshop:order:" + order["id"]).encode(), json.dumps(order).encode()]
    command = b"*3\r\n" + b"".join(b"$%d\r\n" % len(field) + field + b"\r\n" for field in fields)
    with socket.create_connection((REDIS, 6379), timeout=3) as connection:
        connection.sendall(command)
        with connection.makefile("rb") as reply:
            if reply.readline(128) != b"+OK\r\n":
                raise OSError("Redis rejected the write")

class API(BaseHTTPRequestHandler):
    def respond(self, status, data):
        body = json.dumps(data).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if self.path == "/products":
            self.respond(200, {"products": PRODUCTS})
        elif self.path == "/healthz":
            self.respond(200, {"status": "ready"})
        elif self.path == "/admin":
            self.respond(200, ADMIN_DEMO)
        else:
            self.respond(404, {"error": "Unknown route"})

    def do_POST(self):
        if self.path != "/orders":
            self.respond(404, {"error": "Unknown route"})
            return
        try:
            length = int(self.headers.get("Content-Length", "0"))
            if not 0 < length <= 4096:
                raise ValueError()
            incoming = json.loads(self.rfile.read(length))
            product = BY_ID[incoming["product"]]
        except (ValueError, KeyError, TypeError):
            self.respond(400, {"error": "Choose a product to order"})
            return
        order = {"id": str(uuid.uuid4()), "product": product["name"], "amount": product["price"]}
        try:
            request = Request(PAYMENTS, data=json.dumps({"order": order["id"], "amount": order["amount"]}).encode(),
                              headers={"Content-Type": "application/json"}, method="POST")
            with urlopen(request, context=TLS, timeout=4) as response:
                payment = json.load(response)
            if payment.get("status") != "approved":
                raise OSError("Mock gateway did not approve")
            order["payment"] = payment["reference"]
            save_order(order)
        except (OSError, KeyError, ValueError) as error:
            self.log_error("Checkout failed: %s", error)
            self.respond(503, {"error": "Checkout could not be completed"})
            return
        self.respond(201, order)

ThreadingHTTPServer(("0.0.0.0", 8080), API).serve_forever()
