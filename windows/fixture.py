import http.server
import threading


class Fixture(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path == "/fixture":
            data = b"proxies:\n  - {name: NIVA-Fixture, type: http, server: 127.0.0.1, port: 18081}\nproxy-groups:\n  - {name: NIVA-Test, type: select, proxies: [NIVA-Fixture]}\nrules:\n  - MATCH,NIVA-Test\n"
            print("SUBSCRIPTION OK", flush=True)
        elif self.path == "http://niva.test:18082/proof" and self.server.server_port == 18081:
            data = b"NIVA-LOOPBACK"
            print("PROXY GET /proof OK", flush=True)
        else:
            self.send_error(404)
            return
        self.send_response(200)
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Content-Type", "text/plain")
        self.end_headers()
        self.wfile.write(data)


s = http.server.ThreadingHTTPServer(("127.0.0.1", 18081), Fixture)
threading.Thread(target=s.serve_forever, daemon=True).start()
http.server.ThreadingHTTPServer(("127.0.0.1", 18080), Fixture).serve_forever()
