"""Local stand-in for the 3 usage services (127.0.0.1 only). Prints its port, then serves until killed.
GET /claude/<case>: ok (full usage JSON), auth (200 only for the renewed token, else 401), 401, 429 (Retry-After: 90),
html (unexpected body), redirect (302 to /elsewhere on this server, so a followed redirect shows in the log), 500.
GET /codex/ok: a Codex usage reply with an 80% used week.
POST /exa.language_server_pb.LanguageServerService/RetrieveUserQuotaSummary: an Antigravity quota summary when the
X-Codeium-Csrf-Token header is the test token, else 403.
Every request's path and the headers the widget must send are appended to the file given as argv[1]."""
import http.server
import json
import sys

CLAUDE = {
    "five_hour": {"utilization": 22.5, "resets_at": "2030-11-13T01:59:59.912345+00:00"},
    "seven_day": {"utilization": 61, "resets_at": "2030-11-19T02:59:41.5+00:00"},
    "seven_day_opus": {"utilization": 80, "resets_at": "2030-11-19T02:59:41+00:00"},
    "extra_usage": {"is_enabled": True, "monthly_limit": 5000, "used_credits": 1250, "utilization": 25.0},
}
CODEX = {
    "plan_type": "plus",
    "rate_limit": {
        "primary_window": {"used_percent": 30, "limit_window_seconds": 18000, "reset_after_seconds": 3600},
        "secondary_window": {"used_percent": 80, "limit_window_seconds": 604800, "reset_after_seconds": 200000},
    },
}
AGY = {"response": {"groups": [
    {"displayName": "Gemini Models", "buckets": [
        {"bucketId": "gemini-weekly", "window": "weekly", "remainingFraction": 0.6, "resetTime": "2030-11-19T00:00:00Z"},
        {"bucketId": "gemini-5h", "window": "5h", "remainingFraction": 0.9, "resetTime": "2030-11-13T00:00:00Z"}]},
    {"displayName": "Claude and GPT models", "buckets": [
        {"bucketId": "3p-weekly", "window": "weekly", "remainingFraction": 0.25, "resetTime": "2030-11-19T00:00:00Z"},
        {"bucketId": "3p-5h", "window": "5h", "resetTime": "2030-11-13T00:00:00Z"}]}]}}
RPC = "/exa.language_server_pb.LanguageServerService/RetrieveUserQuotaSummary"
HEADERS = ["Authorization", "anthropic-beta", "chatgpt-account-id", "X-Codeium-Csrf-Token", "Connect-Protocol-Version", "User-Agent"]


class Handler(http.server.BaseHTTPRequestHandler):
    def log(self):
        with open(sys.argv[1], "a") as f:
            f.write(self.command + " " + self.path + " " + " ".join(f"{h}={self.headers.get(h)}" for h in HEADERS) + "\n")

    def reply(self, status, body, extra=None):
        self.send_response(status)
        for k, v in (extra or {}).items():
            self.send_header(k, v)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        self.log()
        p = self.path
        if p == "/claude/ok":
            self.reply(200, json.dumps(CLAUDE).encode())
        elif p == "/claude/auth":
            ok = self.headers.get("Authorization") == "Bearer renewed-claude-test-token"
            self.reply(200 if ok else 401, json.dumps(CLAUDE).encode() if ok else b"{}")
        elif p == "/claude/html":
            self.reply(200, b"<html>maintenance</html>")
        elif p == "/claude/redirect":
            self.reply(302, b"", {"Location": f"http://127.0.0.1:{self.server.server_port}/elsewhere"})
        elif p == "/claude/429":
            self.reply(429, b"{}", {"Retry-After": "90"})
        elif p == "/codex/ok":
            self.reply(200, json.dumps(CODEX).encode())
        else:
            tail = p.rsplit("/", 1)[-1]
            self.reply(int(tail) if tail.isdigit() else 404, b"{}")

    def do_POST(self):
        self.log()
        self.rfile.read(int(self.headers.get("Content-Length") or 0))
        if self.path == RPC and self.headers.get("X-Codeium-Csrf-Token") == "agy-test-csrf-token":
            self.reply(200, json.dumps(AGY).encode())
        else:
            self.reply(403, b"{}")

    def log_message(self, *args):
        pass


server = http.server.HTTPServer(("127.0.0.1", 0), Handler)
print(server.server_port, flush=True)
server.serve_forever()
