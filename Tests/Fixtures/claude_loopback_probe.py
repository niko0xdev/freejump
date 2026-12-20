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
    data=json.loads(self.rfile.read(int(self.headers["Content-Length"])))
    user=str(data.get('messages'))
    standard=self.path.split("?",1)[0]
    model=data.get("model")
    tools=[tool.get('name') for tool in data.get('tools',[])]
    if self.headers.get("x-api-key") != "fake-inert":
      calls.append(("wrong-key",user,tools,model))
      return self.error(401,"authentication_error")
    if 'count_tokens' in standard: return self.reply({"input_tokens":10})
    if standard != "/v1/messages":
      calls.append(("wrong-endpoint",user,tools,model))
      return self.error(404,"not_found_error")
    if "RATE-LIMIT" in user:
      calls.append(("rate-limit",user,tools,model))
      return self.error(429,"rate_limit_error")
    calls.append(("ok",user,tools,model))
    if "JSON-TEXT" in user:
      text='{"answer":"fixture"}'
    elif "ZEBRA-ONE" in user and "SECOND-TURN" not in user:
      text="ONE"
    else:
      text="TWO-WITH-HISTORY" if "ZEBRA-ONE" in user else "TWO-NO-HISTORY"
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
  def error(self,status,kind):
    body=enc({"type":"error","error":{"type":kind,"message":"synthetic fixture refusal"}})
    self.send_response(status)
    if status == 429:
      self.send_header("Retry-After","0")
      self.send_header("x-should-retry","false")
    self.send_header("Content-Type","application/json")
    self.send_header("Content-Length",str(len(body)))
    self.end_headers();self.wfile.write(body)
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
  def make_wrapper(name, suffix=""):
    wrapper = Path(d)/name
    wrapper.write_text(
      "#!/bin/sh\nset -eu\nexport ANTHROPIC_BASE_URL=" + quote(f"http://127.0.0.1:{port}{suffix}") +
      "\nexec /usr/bin/sandbox-exec -p " + quote(policy) + " " + quote(binary) + ' "$@"\n')
    wrapper.chmod(0o700)
    return wrapper
  wrapper = make_wrapper("cli-wrapper")
  wrong_endpoint = make_wrapper("wrong-endpoint", "/wrong-prefix")
  source = Path(d) / "Harness.swift"
  source.write_text('import Foundation\nimport Darwin\n@main struct Harness {\n    static func main() async throws {\n        let runtime = ClaudeRuntime(timeout: 8)\n        let profile = RouterProfile(executablePath: CommandLine.arguments[1],\n            baseURL: URL(string: "https://example.invalid")!, model: "claude-sonnet-4-6", authMode: .apiKey)\n        let prompt = CommandLine.arguments[2]\n        let secret = prompt == "WRONG-KEY" ? "wrong-fixture" : "fake-inert"\n        do {\n            let a = try await runtime.run(prompt: prompt, profile: profile, secret: secret, onDelta: { _ in })\n            if prompt == "ZEBRA-ONE" {\n                let b = try await runtime.run(prompt: "SECOND-TURN", profile: profile, secret: secret, onDelta: { _ in })\n                guard a == "ONE", b == "TWO-WITH-HISTORY" else { exit(4) }\n                print("SWIFT RESULTS ONE TWO-WITH-HISTORY")\n            } else if prompt == "JSON-TEXT" {\n                let json = try JSONSerialization.jsonObject(with: Data(a.utf8)) as? [String: String]\n                guard json == ["answer": "fixture"] else { exit(4) }\n                print("SWIFT RESULTS JSON-IS-INERT-TEXT")\n            } else {\n                print("UNEXPECTED SUCCESS")\n                exit(4)\n            }\n            await runtime.stop()\n        } catch {\n            await runtime.stop()\n            guard ["WRONG-KEY", "WRONG-ENDPOINT", "RATE-LIMIT"].contains(prompt),\n                  let failure = error as? ClaudeRuntimeError,\n                  [.modelFailure, .noTerminal, .transportFailed, .malformedEvent].contains(failure) else {\n                print("UNEXPECTED ERROR", error)\n                exit(5)\n            }\n            print("SWIFT REJECTED", prompt, failure.rawValue)\n        }\n    }\n}\n', encoding="utf-8")
  executable = Path(d) / "harness"
  runtime = Path(__file__).resolve().parents[2] / "Sources/FreeJumpCore/ClaudeRuntime.swift"
  subprocess.run(["/usr/bin/swiftc", "-parse-as-library", str(runtime), str(source), "-o", str(executable)], check=True, timeout=30)
  for prompt, runner, outcome in [
      ("ZEBRA-ONE",wrapper,"SWIFT RESULTS ONE TWO-WITH-HISTORY"),
      ("JSON-TEXT",wrapper,"SWIFT RESULTS JSON-IS-INERT-TEXT"),
      ("WRONG-KEY",wrapper,"SWIFT REJECTED WRONG-KEY"),
      ("WRONG-ENDPOINT",wrong_endpoint,"SWIFT REJECTED WRONG-ENDPOINT"),
      ("RATE-LIMIT",wrapper,"SWIFT REJECTED RATE-LIMIT"),
  ]:
    harness=subprocess.run([str(executable), str(runner), prompt], capture_output=True, timeout=22)
    output=harness.stdout.decode().strip()
    print(output, harness.returncode)
    assert harness.returncode == 0 and outcome in output
  relevant=[c for c in calls if "ZEBRA-ONE" in c[1] or "SECOND-TURN" in c[1]]
  assert len(relevant)==2 and "ZEBRA-ONE" in relevant[1][1] and "SECOND-TURN" in relevant[1][1]
  assert not any(c[2] for c in calls), "unexpected model tools"
  assert all(c[3] == "claude-sonnet-4-6" for c in calls), "unexpected model or fallback"
  for kind,prompt in [("wrong-key","WRONG-KEY"),("wrong-endpoint","WRONG-ENDPOINT"),("rate-limit","RATE-LIMIT")]:
    observed=[c for c in calls if prompt in c[1]]
    assert observed and all(c[0]==kind for c in observed), "unexpected route or accepted refusal"
    print("FIXTURE", kind, len(observed), "request(s), no fallback")
