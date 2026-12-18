from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlsplit
import re, socket, sys, time
BODY = bytes(range(256)) * 16384
class Handler(BaseHTTPRequestHandler):
    first = set()
    def do_GET(self):
        path = urlsplit(self.path).path
        interrupted = path not in self.first
        self.first.add(path)
        redirects = {'/redirect': '/second#', '/second': '/redirected.zip?token=a%2Bb#section', '/loop': '/loop'}
        if path in redirects:
            self.send_response(307 if path == '/second' else 302)
            self.send_header('Location', redirects[path])
            self.end_headers()
            return
        if path == '/redirected.zip':
            assert self.path.endswith('?token=a%2Bb')
        if path in ('/empty', '/not-found', '/unrequested-range', '/xhtml', '/no-content', '/no-size'):
            code = {'/not-found': 404, '/unrequested-range': 206, '/no-content': 204}.get(path, 200)
            body = b'' if path in ('/empty', '/no-content') else b'fixture'
            self.send_response(code)
            self.send_header('Content-Type', 'application/xhtml+xml' if path == '/xhtml' else 'application/octet-stream')
            if path != '/no-size':
                self.send_header('Content-Length', str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        if path in ('/retry-502', '/retry-504', '/denied-403') and (interrupted or path == '/denied-403'):
            self.send_response(int(path[-3:]))
            self.send_header('Content-Length', '0')
            self.end_headers()
            return
        if path == '/login':
            self.send_response(200)
            self.send_header('Content-Type','text/html')
            self.end_headers()
            self.wfile.write(b'<html>Login first</html>')
            return
        if path == '/':
            page = b'<html><a id="download" href="/demo.zip" download>Download test ZIP</a> <a id="normal" href="/page">Normal link</a></html>'
            self.send_response(200)
            self.send_header('Content-Type','text/html')
            self.send_header('Content-Length',str(len(page)))
            self.end_headers()
            self.wfile.write(page)
            return
        range_ = self.headers.get('Range')
        end = len(BODY) - 1
        tag = 'W/"demo-v1"' if path == "/weak.zip" else '"demo-v1"'
        if range_ and path == '/changed.zip':
            tag = '"demo-v2"'
        if range_ and path not in ('/changed.zip','/no-range.zip'):
            if path == '/weak.zip':
                tag = 'W/"demo-v2"'
            else:
                assert self.headers.get('If-Range') == tag
            offset = int(re.fullmatch(r'bytes=(\d+)-', range_)[1])
            actual = offset + (1 if path == '/bad-range.zip' else 0)
            if path == '/capped.zip':
                end = min(end, offset + 699_999)
            self.send_response(206)
            self.send_header('Content-Range', f'bytes {actual}-{end}/{len(BODY)}')
        else:
            offset = 0
            self.send_response(200)
        if not (range_ and path in ('/omit-tag.zip','/changed-no-tag.zip')):
            self.send_header('ETag',tag)
        self.send_header('Last-Modified', 'Thu, 11 Jun 2026 09:00:00 GMT' if range_ and path == '/changed-no-tag.zip' else 'Wed, 10 Jun 2026 09:00:00 GMT')
        self.send_header('Content-Type','application/zip')
        self.send_header('Content-Disposition','attachment; filename="demo.zip"')
        self.send_header('Content-Length',str(end + 1 - offset))
        self.end_headers()
        try:
            if path == '/pause.zip' and not range_:
                for pos in range(0,len(BODY),65536):
                    self.wfile.write(BODY[pos:pos+65536])
                    time.sleep(.025)
                return
            if interrupted and path in ('/redirected.zip','/demo.zip','/changed.zip','/bad-range.zip','/no-range.zip','/capped.zip','/weak.zip','/omit-tag.zip','/changed-no-tag.zip'):
                self.wfile.write(BODY[:1_300_123])
                self.wfile.flush()
                time.sleep(.15)
                self.connection.shutdown(socket.SHUT_RDWR)
                self.connection.close()
            else:
                self.wfile.write((BODY[::-1] if range_ and path in ('/weak.zip','/changed-no-tag.zip') else BODY)[offset:end + 1])
        except (ConnectionResetError, BrokenPipeError):
            pass
server = ThreadingHTTPServer(('127.0.0.1', int(sys.argv[1]) if len(sys.argv) > 1 else 0),Handler)
print(server.server_address[1],flush=True)
server.serve_forever()
