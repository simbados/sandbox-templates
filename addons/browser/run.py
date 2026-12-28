"""Runs inside page-test's container: serves /page on 127.0.0.1, then runs /script.py with
PAGE_URL and OUT set. Mounted read-only, like everything else but /out and /tmp."""
import functools
import http.server
import runpy
import sys
import threading

sys.path.insert(0, "/site")  # playwright, installed by page-test in the sandbox


class Handler(http.server.SimpleHTTPRequestHandler):
    def log_request(self, code="-", size="-"):
        if str(int(code)) >= "400":  # a missing file explains a broken page
            print(f"page-test: {int(code)} {self.path}", file=sys.stderr)

    def log_error(self, *args):
        pass  # log_request has it


server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), functools.partial(Handler, directory="/page"))
threading.Thread(target=server.serve_forever, daemon=True).start()
sys.argv = ["/script.py"]
runpy.run_path("/script.py", run_name="__main__",
               init_globals={"PAGE_URL": f"http://127.0.0.1:{server.server_port}", "OUT": "/out"})
