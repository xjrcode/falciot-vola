# Local echo server for the self-test (tools/selftest.sh). Standard library only.
# Answers 200 with the request line and the body (never the headers) and sets a `sid` cookie.
# /__vola_lost_reply/<case> counts a write and disconnects. GET the same path with /count to verify.
# Listens on 127.0.0.1 only, on a free port the system picks; writes that port to the file given as first argument.
# Stops by itself when the process whose id is the second argument is gone, and after ten minutes in any case.
# Usage: echo_server.py <port file> <watched pid>
import http.server, os, sys, threading, time

class Handler(http.server.BaseHTTPRequestHandler):
    writes = {}
    lock = threading.Lock()
    def _answer(self):
        n = int(self.headers.get('Content-Length') or 0)
        body = self.rfile.read(n) if n else b''
        if self.path.startswith("/__vola_lost_reply/"):
            with self.lock:
                if self.command != "GET":
                    self.writes[self.path] = self.writes.get(self.path, 0) + 1
                    self.close_connection = True  # Applied, then disconnected before the response.
                    return
                out = str(self.writes.get(self.path.rsplit("/", 1)[0], 0)).encode()
        else:
            out = (self.requestline + "\n").encode() + body
        self.send_response(200)
        self.send_header('Content-Type', 'text/plain')
        self.send_header('Set-Cookie', 'sid=abc; Path=/')
        self.send_header('Content-Length', str(len(out)))
        self.end_headers()
        self.wfile.write(out)
    do_GET = do_POST = do_PUT = do_PATCH = do_DELETE = _answer
    def log_message(self, *args): pass

def alive(pid):
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True

def watchdog(pid, deadline):
    while alive(pid) and time.time() < deadline:
        time.sleep(0.5)
    os._exit(0)

server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Handler)
threading.Thread(target=watchdog, args=(int(sys.argv[2]), time.time() + 600), daemon=True).start()
port_file = sys.argv[1]
with open(port_file + '.tmp', 'w') as f:
    f.write(str(server.server_address[1]))
os.replace(port_file + '.tmp', port_file)
server.serve_forever()
