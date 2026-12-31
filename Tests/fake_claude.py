#!/usr/bin/env python3
"""Stands in for `claude`: same message format, scripted answers, real tool calls."""
import sys,json,subprocess,threading,time,queue
cfg=json.loads(sys.argv[sys.argv.index("--mcp-config")+1])["mcpServers"]["mac"]
m=subprocess.Popen([cfg["command"]]+cfg["args"],stdin=subprocess.PIPE,stdout=subprocess.PIPE,text=True); n=0
def rpc(me,p={}):
    global n; n+=1; m.stdin.write(json.dumps({"jsonrpc":"2.0","id":n,"method":me,"params":p})+"\n"); m.stdin.flush(); return json.loads(m.stdout.readline())
rpc("initialize",{"protocolVersion":"2025-06-18"}); tl=rpc("tools/list")["result"]["tools"]
def out(o): print(json.dumps(o),flush=True)
out({"type":"system","subtype":"init","tools":[t["name"] for t in tl]})
q=queue.Queue(); stop=threading.Event()
def rd():
    for l in sys.stdin:
        d=json.loads(l)
        if d["type"]=="control_request": stop.set()
        else: q.put(d["message"]["content"])
    q.put(None)
threading.Thread(target=rd,daemon=True).start()
def say(t):
    for w in t.split(" "):
        if stop.is_set(): return
        out({"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":w+" "}}}); time.sleep(.03)
while (c:=q.get()) is not None:
    stop.clear(); print("PROMPT",c,file=sys.stderr,flush=True); l=c.lower()
    if "finder" in l:
        r=rpc("tools/call",{"name":"quit_app","arguments":{"name":"Finder"}})["result"]; say("Declined, as you wish." if r["isError"] else "Finder has been asked to quit.")
    elif "status" in l: r=rpc("tools/call",{"name":"system_status","arguments":{}})["result"]; say("Status read.")
    elif "mumbai" in l: r=rpc("tools/call",{"name":"weather","arguments":{"city":"Mumbai"}})["result"]; say("Warm.")
    else: say("Here is a very long story. "+"Once upon a time there was a machine that talked for ages. "*12)
    out({"type":"result","is_error":stop.is_set(),"result":""})
