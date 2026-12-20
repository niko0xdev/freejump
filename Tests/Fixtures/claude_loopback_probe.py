"""Standalone Claude CLI compatibility smoke; no FreeJump app integration claim.

Run on macOS: python3 Tests/Fixtures/claude_loopback_probe.py
The trusted installed CLI defaults to /opt/homebrew/bin/claude. All inference
routes to a synthetic loopback server inside an ephemeral sandbox, after a
second loopback listener is explicitly denied. No user settings are loaded.
"""
from http.server import ThreadingHTTPServer, BaseHTTPRequestHandler
import json, os, select, socket, subprocess, sys, tempfile, threading, time
def enc(x): return json.dumps(x).encode()
calls=[]
class H(BaseHTTPRequestHandler):
  def log_message(self,*a): pass
  def do_GET(self):
    self.send_response(404);self.end_headers()
  def do_POST(self):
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
  args=['--bare','--print','--input-format','stream-json','--output-format','stream-json','--verbose','--include-partial-messages','--tools','','--strict-mcp-config','--mcp-config','{"mcpServers":{}}','--setting-sources','','--no-chrome','--no-session-persistence','--permission-mode','dontAsk','--max-turns','1','--model','claude-sonnet-4-6']
  p=subprocess.Popen(['/usr/bin/sandbox-exec','-p',policy,binary,*args],env=env,cwd=d,stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.DEVNULL,bufsize=0)
  pending=b''
  def turn(text):
    global pending
    p.stdin.write(enc({"type":"user","message":{"role":"user","content":[{"type":"text","text":text}]},"parent_tool_use_id":None,"session_id":""})+b'\n')
    deadline=time.monotonic()+12
    while time.monotonic()<deadline:
      while b'\n' in pending:
        line,pending=pending.split(b'\n',1)
        o=json.loads(line)
        if o.get('type')=='result': return o.get("result")
      if select.select([p.stdout],[],[],0.2)[0]:
        b=os.read(p.stdout.fileno(),65536)
        if not b: raise RuntimeError("CLI ended without terminal result")
        pending+=b
    raise RuntimeError("response timeout")
  try:
    a=turn("ZEBRA-ONE"); b=turn("SECOND-TURN")
    relevant=[c for c in calls if "ZEBRA-ONE" in c[0] or "SECOND-TURN" in c[0]]
    print("RELEVANT CALLS",[(("ZEBRA-ONE" in c[0]),("SECOND-TURN" in c[0]),c[1]) for c in relevant])
    print("RESULTS",a,b)
    assert a=="ONE" and b=="TWO-WITH-HISTORY" and not any(c[1] for c in relevant)
  finally:
     if p.poll() is None: p.kill()
     p.wait(5)
