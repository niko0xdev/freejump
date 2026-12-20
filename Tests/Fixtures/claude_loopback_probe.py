"""Standalone Claude CLI compatibility smoke; no FreeJump app integration claim.

Run on macOS: python3 Tests/Fixtures/claude_loopback_probe.py
Needs the Swift compiler. Compiles the real Swift runtime into a temporary test
harness; HTTPS validation is unchanged, and the fixture-only wrapper routes
the synthetic profile to the sandboxed local HTTP destination.
The trusted installed CLI defaults to /opt/homebrew/bin/claude. All inference
routes to a synthetic loopback server inside an ephemeral sandbox, after a
second loopback listener is explicitly denied. No user settings are loaded.
"""
from http.server import ThreadingHTTPServer, BaseHTTPRequestHandler
import json, socket, subprocess, sys, tempfile, threading
def enc(x): return json.dumps(x).encode()
calls=[]
class H(BaseHTTPRequestHandler):
  def log_message(self,*a): pass
  def do_GET(self):
    self.send_response(404);self.end_headers()
  def do_POST(self):
    if self.headers.get("x-api-key") != "fake-inert":
      self.send_response(401);self.end_headers();return
    data=json.loads(self.rfile.read(int(self.headers["Content-Length"])))
    if 'count_tokens' in self.path: return self.reply({"input_tokens":10})
    if not self.path.startswith('/v1/messages'): return self.reply({})
    user=str(data.get('messages'))
    calls.append((user,[tool.get('name') for tool in data.get('tools',[])]))
    text="ONE" if "ZEBRA-ONE" in user and "SECOND-TURN" not in user else ("TWO-WITH-HISTORY" if "ZEBRA-ONE" in user else "TWO-NO-HISTORY")
    events=[("message_start",{"message":{"id":f"msg_{len(calls)}","type":"message","role":"assistant","content":[],"model":data["model"],"stop_reason":None,"stop_sequence":None,"usage":{"input_tokens":10,"output_tokens":0}}}),
      ("content_block_start",{"index":0,"content_block":{"type":"text","text":""}}),
      ("content_block_delta",{"index":0,"delta":{"type":"text_delta","text":text}}),
      ("content_block_stop",{"index":0}),
      ("message_delta",{"delta":{"stop_reason":"end_turn","stop_sequence":None},"usage":{"output_tokens":3}}),
      ("message_stop",{})]
    self.send_response(200);self.send_header("Content-Type","text/event-stream");self.end_headers()
    for t,v in events:
      self.wfile.write(b"event: "+t.encode()+b"\ndata: "+enc({"type":t,**v})+b"\n\n")
      self.wfile.flush()
  def reply(self,v):
    self.send_response(200);self.send_header("Content-Type","application/json");self.end_headers();self.wfile.write(enc(v))
server=ThreadingHTTPServer(('127.0.0.1',0),H)
threading.Thread(target=server.serve_forever,daemon=True).start()
port=server.server_port
with tempfile.TemporaryDirectory() as d, socket.socket() as trap:
  trap.bind(('127.0.0.1',0));trap.listen()
  env={"HOME":d,"CLAUDE_CONFIG_DIR":d,"PATH":"/usr/bin:/bin","ANTHROPIC_BASE_URL":f"http://127.0.0.1:{port}","ANTHROPIC_API_KEY":"fake-inert","CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC":"1"}
  policy=f'(version 1) (allow default) (deny network*) (allow network-outbound (remote ip "localhost:{port}"))'
  pre=subprocess.run(['/usr/bin/sandbox-exec','-p',policy,sys.executable,'-c',f'import socket; socket.create_connection(("127.0.0.1",{port}),1).close(); print("ALLOWED",flush=True); socket.create_connection(("127.0.0.1",{trap.getsockname()[1]}),1).close()'],env=env,capture_output=True)
  assert pre.returncode and b'ALLOWED' in pre.stdout and b'Operation not permitted' in pre.stderr, 'loopback sandbox did not enforce fixture-only egress'
  binary='/opt/homebrew/bin/claude'
  def run(args):
    return subprocess.run(['/usr/bin/sandbox-exec','-p',policy,binary,*args],env=env,cwd=d,capture_output=True,timeout=10)
  version=run(['--version']);print("VERSION:",version.stdout.decode().strip(),version.returncode)

  from pathlib import Path
  from shlex import quote
  wrapper = Path(d)/"cli-wrapper"
  wrapper.write_text(
    "#!/bin/sh\nset -eu\nexport ANTHROPIC_BASE_URL=" + quote(f"http://127.0.0.1:{port}") +
    "\nexec /usr/bin/sandbox-exec -p " + quote(policy) + " " + quote(binary) + ' "$@"\n')
  wrapper.chmod(0o700)
  source = Path(d) / "Harness.swift"
  source.write_text('import Foundation\nimport Darwin\n@main struct Harness {\n    static func main() async throws {\n        let runtime = ClaudeRuntime(timeout: 10)\n        let profile = RouterProfile(executablePath: CommandLine.arguments[1],\n            baseURL: URL(string: "https://example.invalid")!, model: "claude-sonnet-4-6", authMode: .apiKey)\n        do {\n            let a = try await runtime.run(prompt: "ZEBRA-ONE", profile: profile, secret: "fake-inert", onDelta: { _ in })\n            let b = try await runtime.run(prompt: "SECOND-TURN", profile: profile, secret: "fake-inert", onDelta: { _ in })\n            await runtime.stop()\n            print("SWIFT RESULTS", a, b)\n            guard a == "ONE", b == "TWO-WITH-HISTORY" else { exit(4) }\n        } catch {\n            print("SWIFT FAILED", error)\n            await runtime.stop()\n            exit(5)\n        }\n    }\n}\n', encoding="utf-8")
  executable = Path(d) / "harness"
  runtime = Path(__file__).resolve().parents[2] / "Sources/FreeJumpCore/ClaudeRuntime.swift"
  subprocess.run(["/usr/bin/swiftc", "-parse-as-library", str(runtime), str(source), "-o", str(executable)], check=True, timeout=30)
  harness=subprocess.run([str(executable), str(wrapper)], capture_output=True, timeout=22)
  print(harness.stdout.decode().strip(), harness.returncode)
  relevant=[c for c in calls if "ZEBRA-ONE" in c[0] or "SECOND-TURN" in c[0]]
  print("RELEVANT CALLS",[(("ZEBRA-ONE" in c[0]),("SECOND-TURN" in c[0]),c[1]) for c in relevant])
  assert harness.returncode == 0
  assert len(relevant)==2 and "ZEBRA-ONE" in relevant[1][0] and "SECOND-TURN" in relevant[1][0]
  assert not any(c[1] for c in relevant)
