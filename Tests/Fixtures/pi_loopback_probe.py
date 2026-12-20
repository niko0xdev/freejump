"""Standalone Pi coding agent (`pi-coding-agent`) loopback compatibility probe.

Run on macOS:
  PI_BIN=/path/to/pi python3 Tests/Fixtures/pi_loopback_probe.py

Uses an isolated temporary PI_CODING_AGENT_DIR with a custom `models.json`
provider pointing at a synthetic loopback HTTP server so no user config is touched.
"""
from http.server import ThreadingHTTPServer, BaseHTTPRequestHandler
import json, os, shutil, subprocess, sys, tempfile, threading
from pathlib import Path

calls = []

def enc(obj):
    return json.dumps(obj).encode()

class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_POST(self):
        length = int(self.headers.get("Content-Length", "0"))
        body = self.rfile.read(length) if length else b"{}"
        try:
            data = json.loads(body)
        except Exception:
            data = {}
        path = self.path.split("?", 1)[0]
        auth = self.headers.get("Authorization", "")
        raw_text = json.dumps(data)

        if auth != "Bearer fake-pi-key":
            calls.append(("wrong-key", path))
            out = enc({"error": {"message": "synthetic auth refusal", "type": "invalid_api_key"}})
            self.send_response(401)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(out)))
            self.end_headers()
            self.wfile.write(out)
            return

        calls.append(("ok", path))
        reply = "PI-TWO-WITH-HISTORY" if ("ZEBRA-ONE" in raw_text and "SECOND-TURN" in raw_text) else "PI-ONE"

        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.end_headers()
        c1 = {
            "id": "chatcmpl_1",
            "object": "chat.completion.chunk",
            "model": data.get("model", "fixture-model"),
            "choices": [{"index": 0, "delta": {"role": "assistant", "content": reply}, "finish_reason": None}],
        }
        c2 = {
            "id": "chatcmpl_1",
            "object": "chat.completion.chunk",
            "model": data.get("model", "fixture-model"),
            "choices": [{"index": 0, "delta": {}, "finish_reason": "stop"}],
            "usage": {"prompt_tokens": 5, "completion_tokens": 3, "total_tokens": 8},
        }
        self.wfile.write(f"data: {json.dumps(c1)}\n\n".encode())
        self.wfile.write(f"data: {json.dumps(c2)}\n\n".encode())
        self.wfile.write(b"data: [DONE]\n\n")
        self.wfile.flush()

def main():
    binary = os.environ.get("PI_BIN") or shutil.which("pi")
    if not binary or not os.path.exists(binary):
        print("SKIP: pi not installed (set PI_BIN=/path/to/pi)")
        return 0

    server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    port = server.server_port

    version = subprocess.run([binary, "--version"], capture_output=True, text=True, timeout=10)
    print("VERSION:", version.stdout.strip(), version.returncode)

    with tempfile.TemporaryDirectory(prefix="freejump-pi-probe-") as d:
        agent_dir = Path(d) / "agent"
        agent_dir.mkdir(mode=0o700)
        models_cfg = {
            "providers": {
                "freejump": {
                    "baseUrl": f"http://127.0.0.1:{port}/v1",
                    "api": "openai-completions",
                    "apiKey": "FREEJUMP_ROUTER_KEY",
                    "models": [
                        {
                            "id": "fixture-model",
                            "name": "Fixture Model",
                            "reasoning": False,
                            "input": ["text"],
                            "cost": {"input": 0, "output": 0, "cacheRead": 0, "cacheWrite": 0},
                            "contextWindow": 32768,
                            "maxTokens": 4096,
                        }
                    ],
                }
            }
        }
        (agent_dir / "models.json").write_text(json.dumps(models_cfg))
        session_file = str(Path(d) / "session.jsonl")
        env = {
            "HOME": d,
            "PI_CODING_AGENT_DIR": str(agent_dir),
            "PI_OFFLINE": "1",
            "PATH": os.environ.get("PATH", "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"),
            "FREEJUMP_ROUTER_KEY": "fake-pi-key",
            "NO_COLOR": "1",
        }
        base = [
            binary, "--mode", "json", "--print",
            "--provider", "freejump", "--model", "fixture-model",
            "--session", session_file,
            "--tools", "read,grep,find,ls",
            "--no-extensions", "--no-skills", "--no-prompt-templates", "--no-themes", "--no-context-files",
            "--offline",
        ]
        r1 = subprocess.run(base + ["ZEBRA-ONE"], cwd=d, env=env, capture_output=True, text=True, timeout=25)
        print("TURN1 EXIT:", r1.returncode)
        if r1.stdout:
            print("TURN1 EVENT_TYPES:", [json.loads(l).get("type") for l in r1.stdout.splitlines() if l.strip().startswith("{")])
        if r1.returncode != 0:
            print("TURN1 STDERR:", r1.stderr[:500])
            print("TURN1 STDOUT:", r1.stdout[:500])
            return 1

        r2 = subprocess.run(base + ["SECOND-TURN"], cwd=d, env=env, capture_output=True, text=True, timeout=25)
        print("TURN2 EXIT:", r2.returncode)
        t2_text = ""
        for line in r2.stdout.splitlines():
            if not line.strip().startswith("{"):
                continue
            ev = json.loads(line)
            if ev.get("type") == "message_update":
                sub = ev.get("assistantMessageEvent", {})
                if sub.get("type") == "text_delta":
                    t2_text += sub.get("delta", "")
        print("TURN2 TEXT:", repr(t2_text))
        assert r2.returncode == 0 and "PI-TWO-WITH-HISTORY" in t2_text, f"Unexpected turn2: rc={r2.returncode} text={t2_text!r}"

        # Wrong key refusal
        bad_env = dict(env)
        bad_env["FREEJUMP_ROUTER_KEY"] = "wrong-key"
        rb = subprocess.run(base + ["AUTH-CHECK"], cwd=d, env=bad_env, capture_output=True, text=True, timeout=25)
        print("WRONG-KEY EXIT:", rb.returncode, "HAS_ERROR_EVENT:", ("error" in rb.stdout.lower() or "401" in rb.stdout or "401" in rb.stderr))
        print("CALLS:", calls)
    return 0

if __name__ == "__main__":
    sys.exit(main())
