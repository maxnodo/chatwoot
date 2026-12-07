import select
import socket
import socketserver


class BrowserRelay(socketserver.BaseRequestHandler):
    def handle(self):
        try:
            downstream = socket.create_connection(('web', 3000), timeout=3)
        except OSError:
            return
        with downstream:
            self.request.settimeout(45)
            downstream.settimeout(45)
            peers = {self.request: downstream, downstream: self.request}
            try:
                while True:
                    readable, _, _ = select.select(list(peers), [], [], 45)
                    if not readable:
                        break
                    for peer in readable:
                        data = peer.recv(65_536)
                        if not data:
                            return
                        peers[peer].sendall(data)
            except OSError:
                return


socketserver.ThreadingTCPServer.allow_reuse_address = True
with socketserver.ThreadingTCPServer(('0.0.0.0', 5312), BrowserRelay) as server:
    server.serve_forever()
