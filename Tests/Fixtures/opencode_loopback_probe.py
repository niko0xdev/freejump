"""Standalone OpenCode CLI loopback compatibility probe.

Run on macOS: python3 Tests/Fixtures/opencode_loopback_probe.py
Uses an isolated temporary OPENCODE_CONFIG / XDG_* directories so the user's
own OpenCode config is never modified.
"""
from http.server import ThreadingHTTPServer, BaseHTTPRequestHandler
import json, os, subprocess, sys, tempfile, threading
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
        raw_text = json.dumps(data)
        calls.append((path, self.headers.get("Authorization", ""), self.headers.get("x-api-key", "")))

        if "messages" in path:
            # Anthropic Messages format
            events = [
                ("message_start", {"type": "message_start", "message": {"id": "msg_1", "type": "message", "role": "assistant", "content": [], "model": data.get("model", "m"), "stop_reason": None, "usage": {"input_tokens": 5, "output_tokens": 0}}}),
                ("content_block_start", {"type": "content_block_start", "index": 0, "content_block": {"type": "text", "text": ""}}),
                ("content_block_delta", {"type": "content_block_delta", "index": 0, "delta": {"type": "text_delta", "text": "OPENCODE-ANTHROPIC-OK"}}),
                ("content_block_stop", {"type": "content_block_stop", "index": 0}),
                ("message_delta", {"type": "message_delta", "delta": {"stop_reason": "end_turn"}, "usage": {"output_tokens": 4}}),
                ("message_stop", {"type": "message_stop"}),
            ]
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.end_headers()
            for name, payload in events:
                self.wfile.write(f"event: {name}\ndata: {json.dumps(payload)}\n\n".encode())
                self.wfile.flush()
        else:
            # OpenAI Chat Completions format
            chunk = {
                "id": "chatcmpl_1",
                "object": "chat.completion.chunk",
                "model": data.get("model", "m"),
                "choices": [{"index": 0, "delta": {"role": "assistant", "content": "OPENCODE-OPENAI-OK"}, "finish_reason": None}],
            }
            done = {
                "id": "chatcmpl_1",
                "object": "chat.completion.chunk",
                "model": data.get("model", "m"),
                "choices": [{"index": 0, "delta": {}, "finish_reason": "stop"}],
            }
            if data.get("stream"):
                self.send_response(200)
                self.send_header("Content-Type", "text/event-stream")
                self.end_headers()
                self.wfile.write(f"data: {json.dumps(chunk)}\n\n".encode())
                self.wfile.write(f"data: {json.dumps(done)}\n\n".encode())
                self.wfile.write(b"data: [DONE]\n\n")
                self.wfile.flush()
            else:
                resp = enc({
                    "id": "chatcmpl_1",
                    "object": "chat.completion",
                    "model": data.get("model", "m"),
                    "choices": [{"index": 0, "message": {"role": "assistant", "content": "OPENCODE-OPENAI-OK"}, "finish_reason": "stop"}],
                    "usage": {"prompt_tokens": 5, "completion_tokens": 4, "total_tokens": 9},
                })
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(resp)))
                self.end_headers()
                self.wfile.write(resp)

def main():
    home = os.path.expanduser("~")
    binary = os.environ.get("OPENCODE_BIN", f"{home}/.bun/bin/opencode")
    if not os.path.exists(binary):
        print("SKIP: opencode not installed at", binary)
        return 0

    server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    port = server.server_port

    version = subprocess.run([binary, "--version"], capture_output=True, text=True, timeout=10)
    print("VERSION:", version.stdout.strip(), version.returncode)

    for mode, npm, suffix in [
        ("anthropic", "@ai-sdk/anthropic", "/v1"),
        ("openai", "@ai-sdk/openai-compatible", "/v1"),
    ]:
        with tempfile.TemporaryDirectory(prefix=f"freejump-opencode-{mode}-") as d:
            cfg = {
                "$schema": "https://opencode.ai/config.json",
                "provider": {
                    "freejump": {
                        "npm": npm,
                        "name": "FreeJump Fixture",
                        "options": {
                            "baseURL": f"http://127.0.0.1:{port}{suffix}",
                            "apiKey": "{env:FREEJUMP_ROUTER_KEY}",
                        },
                        "models": {"fixture-model": {"name": "fixture-model"}},
                    }
                },
                "model": "freejump/fixture-model",
                "permission": {"edit": "deny", "bash": "deny"},
            }
            cfg_path = Path(d) / "opencode.json"
            cfg_path.write_text(json.dumps(cfg))
            env = {
                "HOME": d,
                "XDG_CONFIG_HOME": str(Path(d) / "config"),
                "XDG_DATA_HOME": str(Path(d) / "data"),
                "XDG_CACHE_HOME": str(Path(d) / "cache"),
                "OPENCODE_CONFIG": str(cfg_path),
                "PATH": f"{home}/.bun/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin",
                "FREEJUMP_ROUTER_KEY": "fake-opencode-key",
                "NO_COLOR": "1",
            }
            r = subprocess.run(
                [binary, "run", "--format", "json", "--standalone", "--archived",
                 "--model", "freejump/fixture-model", "Say ok"],
                cwd=d, env=env, capture_output=True, text=True, timeout=25,
            )
            print(f"MODE={mode} EXIT={r.returncode} STDOUT_LEN={len(r.stdout)} STDERR_LEN={len(r.stderr)}")
            if r.stdout:
                print(f"MODE={mode} STDOUT_PREVIEW:", r.stdout[:300].replace("\n", " | "))
            if r.returncode != 0 and r.stderr:
                print(f"MODE={mode} STDERR_PREVIEW:", r.stderr[:300].replace("\n", " | "))
    print("CALLS:", [(c[0], bool(c[1]), bool(c[2])) for c in calls])
    return 0

if __name__ == "__main__":
    sys.exit(main())
