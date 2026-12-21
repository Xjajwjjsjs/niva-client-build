"""Closed-loop HTTP destination for the tested Mihomo HTTP outbound. Never forwards to a destination."""
import http.server
import threading

CHECK_TARGET = "192.0.2.33:18082"


class Fixture(http.server.BaseHTTPRequestHandler):
    tunnel = False

    def log_message(self, *args):
        return

    def do_CONNECT(self):
        if self.server.server_port != 18081 or self.path != CHECK_TARGET or self.tunnel:
            self.send_error(403)
            return
        self.connection.settimeout(8)
        self.send_response_only(200, "Connection Established")
        self.end_headers()
        self.tunnel = True
        self.close_connection = False

    def do_GET(self):
        if self.path == "/fixture" and self.server.server_port == 18080:
            data = b"proxies:\n  - {name: NIVA-Fixture, type: http, server: 127.0.0.1, port: 18081}\nproxy-groups:\n  - {name: NIVA-Test, type: select, proxies: [NIVA-Fixture]}\nrules:\n  - MATCH,NIVA-Test\n"
            print("SUBSCRIPTION OK", flush=True)
        elif self.path == "http://niva.test:18082/proof" and self.server.server_port == 18081 and not self.tunnel:
            data = b"NIVA-LOOPBACK"
            print("DIRECT CONTROL ONLY", flush=True)
        elif self.tunnel and self.server.server_port == 18081 and self.headers.get("Host") == CHECK_TARGET and self.path == "/proof":
            data = b"NIVA-LOOPBACK"
            print("PROXY GET /proof OK", flush=True)
        else:
            self.send_error(404)
            return
        self.send_response(200)
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Content-Type", "text/plain")
        self.send_header("Connection", "close")
        self.end_headers()
        self.wfile.write(data)
        self.close_connection = True


if __name__ == "__main__":
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 18081), Fixture)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    http.server.ThreadingHTTPServer(("127.0.0.1", 18080), Fixture).serve_forever()
