import json
from http.server import BaseHTTPRequestHandler, HTTPServer

calls = []


class MetaFixture(BaseHTTPRequestHandler):
    def respond(self, status, data):
        body = json.dumps(data).encode()
        self.send_response(status)
        self.send_header('Content-Type', 'application/json')
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, _format, *_args):
        return

    def do_GET(self):
        if self.path == '/_canary/count':
            self.respond(200, {'calls': len(calls), 'correct': sum(calls)})
        else:
            self.respond(404, {})

    def do_POST(self):
        size = int(self.headers.get('Content-Length', '0'))
        if not 0 < size < 32768:
            self.respond(422, {})
            return
        payload = json.loads(self.rfile.read(size))
        correct = (self.path == '/v13.0/71321/messages' and payload.get('to') == '15555550123'
                   and payload.get('type') == 'text' and payload.get('messaging_product') == 'whatsapp'
                   and payload.get('text', {}).get('body') == 'Canary reply from Chromium')
        calls.append(correct)
        if correct:
            self.respond(200, {'messages': [{'id': 'wamid.canary.accepted'}]})
        else:
            self.respond(400, {'error': {'message': 'Unexpected synthetic destination'}})


HTTPServer(('0.0.0.0', 5135), MetaFixture).serve_forever()
