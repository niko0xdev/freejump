"""Standalone Codex CLI loopback compatibility probe.

Run on macOS: python3 Tests/Fixtures/codex_loopback_probe.py
Routes all Codex CLI traffic to a synthetic OpenAI-format loopback server inside
an isolated temporary CODEX_HOME so ~/.codex/config.toml and history are never touched.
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
        auth = self.headers.get("Authorization", "")
        path = self.path.split("?", 1)[0]
        raw_text = json.dumps(data)

        if auth != "Bearer fake-codex-key":
            calls.append(("wrong-key", path, raw_text))
            self.send_error_json(401, "invalid_api_key")
            return

        if path not in ("/v1/responses", "/responses", "/v1/chat/completions", "/chat/completions"):
            calls.append(("wrong-endpoint", path, raw_text))
            self.send_error_json(404, "not_found")
            return

        calls.append(("ok", path, raw_text))
        reply = "TWO-WITH-HISTORY" if ("ZEBRA-ONE" in raw_text and "SECOND-TURN" in raw_text) else "ONE"

        if "responses" in path:
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.end_headers()
            item = {"id": "msg_1", "type": "message", "role": "assistant", "status": "completed",
                    "content": [{"type": "output_text", "text": reply, "annotations": []}]}
            resp_obj = {"id": f"resp_{len(calls)}", "object": "response", "status": "completed",
                        "output": [item], "usage": {"input_tokens": 5, "output_tokens": 2, "total_tokens": 7}}
            events = [
                ("response.created", {"type": "response.created", "response": {"id": resp_obj["id"], "status": "in_progress"}}),
                ("response.output_item.added", {"type": "response.output_item.added", "output_index": 0, "item": {**item, "content": []}}),
                ("response.output_text.delta", {"type": "response.output_text.delta", "output_index": 0, "content_index": 0, "delta": reply}),
                ("response.output_item.done", {"type": "response.output_item.done", "output_index": 0, "item": item}),
                ("response.completed", {"type": "response.completed", "response": resp_obj}),
            ]
            for name, payload in events:
                self.wfile.write(f"event: {name}\ndata: {json.dumps(payload)}\n\n".encode())
                self.wfile.flush()
        else:
            payload = {
                "id": f"chatcmpl_{len(calls)}",
                "object": "chat.completion",
                "model": data.get("model", "fixture-model"),
                "choices": [{"index": 0, "message": {"role": "assistant", "content": reply}, "finish_reason": "stop"}],
                "usage": {"prompt_tokens": 5, "completion_tokens": 2, "total_tokens": 7},
            }
            out = enc(payload)
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(out)))
            self.end_headers()
            self.wfile.write(out)

    def send_error_json(self, status, code):
        out = enc({"error": {"message": "synthetic fixture refusal", "type": code, "code": code}})
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(out)))
        self.end_headers()
        self.wfile.write(out)

def main():
    binary = os.environ.get("CODEX_BIN", "/opt/homebrew/bin/codex")
    if not os.path.exists(binary):
        print("SKIP: codex not installed at", binary)
        return 0

    server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    port = server.server_port

    version = subprocess.run([binary, "--version"], capture_output=True, text=True, timeout=10)
    print("VERSION:", version.stdout.strip(), version.returncode)

    with tempfile.TemporaryDirectory(prefix="freejump-codex-probe-") as d:
        env = {
            "HOME": d,
            "CODEX_HOME": d,
            "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin",
            "FREEJUMP_ROUTER_KEY": "fake-codex-key",
            "NO_COLOR": "1",
        }
        base_args = [
            binary, "exec", "--json", "--skip-git-repo-check",
            "--ignore-user-config", "--ignore-rules",
            "-m", "fixture-model", "-C", d, "-s", "read-only",
            "-c", 'model_provider="freejump"',
            "-c", 'model_providers.freejump.name="FreeJump"',
            "-c", f'model_providers.freejump.base_url="http://127.0.0.1:{port}/v1"',
            "-c", 'model_providers.freejump.wire_api="responses"',
            "-c", 'model_providers.freejump.env_key="FREEJUMP_ROUTER_KEY"',
            "-c", 'approval_policy="never"',
            "-",
        ]
        r1 = subprocess.run(base_args, input="ZEBRA-ONE", text=True, env=env, capture_output=True, timeout=20)
        print("TURN1 EXIT:", r1.returncode)
        thread_id = None
        turn1_text = ""
        for line in r1.stdout.splitlines():
            try:
                ev = json.loads(line)
            except Exception:
                continue
            if ev.get("type") == "thread.started":
                thread_id = ev.get("thread_id")
            if ev.get("type") == "item.completed" and ev.get("item", {}).get("type") == "agent_message":
                turn1_text += ev["item"].get("text", "")
        print("TURN1 THREAD:", thread_id, "TEXT:", repr(turn1_text))
        if r1.returncode != 0 or not turn1_text:
            print("TURN1 STDERR:", r1.stderr[:500])
            return 1

        # Turn 2 resume (codex exec resume omits -C and -s; uses cwd and -c sandbox_mode)
        if thread_id:
            resume_args = [
                binary, "exec", "resume", "--json", "--skip-git-repo-check",
                "--ignore-user-config", "--ignore-rules",
                "-m", "fixture-model",
                "-c", 'sandbox_mode="read-only"',
                "-c", 'model_provider="freejump"',
                "-c", 'model_providers.freejump.name="FreeJump"',
                "-c", f'model_providers.freejump.base_url="http://127.0.0.1:{port}/v1"',
                "-c", 'model_providers.freejump.wire_api="responses"',
                "-c", 'model_providers.freejump.env_key="FREEJUMP_ROUTER_KEY"',
                "-c", 'approval_policy="never"',
                thread_id, "-",
            ]
            r2 = subprocess.run(resume_args, input="SECOND-TURN", text=True, cwd=d, env=env, capture_output=True, timeout=20)
            print("TURN2 EXIT:", r2.returncode)
            turn2_text = ""
            for line in r2.stdout.splitlines():
                try:
                    ev = json.loads(line)
                except Exception:
                    continue
                if ev.get("type") == "item.completed" and ev.get("item", {}).get("type") == "agent_message":
                    turn2_text += ev["item"].get("text", "")
            print("TURN2 TEXT:", repr(turn2_text))
            assert r2.returncode == 0 and turn2_text == "TWO-WITH-HISTORY", f"Unexpected turn2: rc={r2.returncode} text={turn2_text!r} stderr={r2.stderr[:300]!r}"

        # Wrong key check
        bad_env = dict(env)
        bad_env["FREEJUMP_ROUTER_KEY"] = "wrong-key"
        rb = subprocess.run(base_args, input="AUTH-CHECK", text=True, env=bad_env, capture_output=True, timeout=20)
        print("WRONG-KEY EXIT:", rb.returncode)
        assert rb.returncode != 0, "Expected wrong key to fail"
        print("FIXTURE CALLS:", [(c[0], c[1]) for c in calls])
    return 0

if __name__ == "__main__":
    sys.exit(main())
