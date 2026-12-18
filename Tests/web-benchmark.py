"""Run with SIZE_MiB and one or more compiled WebBenchmark binaries. MBPS caps the loopback server."""
import os, time
import http.server, hashlib, pathlib, subprocess, tempfile, threading, sys
chunk = bytes(range(256))*4096
mbps = float(os.environ.get("MBPS", 0))
size = int(sys.argv[1])
digest = hashlib.sha256()
for _ in range(size): digest.update(chunk)
class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200)
        self.send_header('Content-Length',str(len(chunk)*size))
        self.end_headers()
        started = time.monotonic()
        for n in range(size):
            if mbps:
                deadline = started + (n+1)*len(chunk)*8/(mbps*1_000_000)
                time.sleep(max(0, deadline-time.monotonic()))
            self.wfile.write(chunk)
    def log_message(self,*args): pass
with http.server.ThreadingHTTPServer(('127.0.0.1',0),Handler) as server:
    threading.Thread(target=server.serve_forever,daemon=True).start()
    for i in range(3):
        for binary in sys.argv[2:]:
            with tempfile.TemporaryDirectory() as folder:
                target = pathlib.Path(folder)/'sample.bin'
                print(binary,size,'MiB',flush=True)
                subprocess.run([binary,'http://127.0.0.1:%d/file.bin'%server.server_port,target],check=True)
                actual = hashlib.sha256()
                with target.open('rb') as src:
                    for block in iter(lambda:src.read(1048576),b''): actual.update(block)
                assert actual.digest()==digest.digest()
    server.shutdown()
