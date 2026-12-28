"""Integration and latency checks. No access to personal data or client settings."""
from pathlib import Path
import tempfile, sqlite3, json, os, time, subprocess, statistics as stats, sys

base = Path(__file__).resolve().parents[1]
test = base/'build/mcp-test'
test.parent.mkdir(exist_ok=True)
subprocess.run(['swiftc','-O','-D','MCP_TEST',str(base/'Access.swift'),*map(str, (base/'MCP').glob('*.swift')),'-o',str(test)],check=True)
tmp = tempfile.TemporaryDirectory(prefix="fixture-", dir=base/"build")
root = Path(tmp.name).resolve()
archive = root/'.wacli/wacli.db'
archive.parent.mkdir()
grant = root/'Library/Application Support/Wacli Bar/MCP/other.enabled'
grant.parent.mkdir(parents=True)
grant.touch()
db = sqlite3.connect(archive)
db.executescript("""
PRAGMA journal_mode=WAL;
CREATE TABLE retrieval_state(id INTEGER PRIMARY KEY,last_sync_at INTEGER);
INSERT INTO retrieval_state VALUES(1,1750000000);
CREATE TABLE chats(jid TEXT PRIMARY KEY, name TEXT,kind TEXT,last_message_ts INTEGER,unread INTEGER,unread_count INTEGER,archived INTEGER DEFAULT 0,pinned INTEGER DEFAULT 0);
CREATE TABLE contacts(jid TEXT PRIMARY KEY,phone TEXT,full_name TEXT,system_name TEXT,first_name TEXT,business_name TEXT,push_name TEXT,updated_at INTEGER);
INSERT INTO contacts VALUES('100@user','555000','Alex','Alex','Alex',NULL,NULL,1);
CREATE TABLE messages(rowid INTEGER PRIMARY KEY,chat_jid TEXT,chat_name TEXT,msg_id TEXT,sender_name TEXT,sender_jid TEXT,quoted_msg_id TEXT,filename TEXT,mime_type TEXT,file_length INTEGER,
ts INTEGER,from_me INTEGER,text TEXT,display_text TEXT,media_type TEXT,media_caption TEXT,deleted_at INTEGER,
payload_purged_at INTEGER, revoked INTEGER DEFAULT 0,deleted_for_me INTEGER DEFAULT 0,awaiting_original INTEGER DEFAULT 0,
UNIQUE(chat_jid,msg_id));
CREATE TABLE starred(chat_jid TEXT,msg_id TEXT,PRIMARY KEY(chat_jid,msg_id));
CREATE TABLE groups(jid TEXT PRIMARY KEY, name TEXT,updated_at INTEGER);
CREATE TABLE group_participants(group_jid TEXT,user_jid TEXT,role TEXT,PRIMARY KEY(group_jid,user_jid));
CREATE TABLE call_events(chat_jid TEXT,chat_name TEXT,call_id TEXT,event_type TEXT,direction TEXT,media TEXT,outcome TEXT,duration_secs INTEGER,ts INTEGER,sender_name TEXT);
CREATE INDEX idx_messages_chat_ts ON messages(chat_jid,ts);
CREATE INDEX idx_messages_ts ON messages(ts);
CREATE VIRTUAL TABLE messages_fts USING fts5(text,media_caption,filename,chat_name,sender_name,display_text);
""")
count = 100000
db.executemany("INSERT INTO chats(jid,name,kind,last_message_ts,unread,unread_count) VALUES(?,?,'dm',?,?,?)", ((str(i)+'@user','Client '+str(i),1750000000+i,int(i==1),int(i==1)) for i in range(250)))
def fill():
    for i in range(count):
        msg = ('Meet me at the boathouse for lunch' if i%137==0 else 'Thanks for your message regarding the new project '+str(i))
        yield (str(i%250)+'@user','Client '+str(i%250),str(i),'Alex',1750000000+i//3,i%2,msg,msg)
db.executemany('INSERT INTO messages(chat_jid,chat_name,msg_id,sender_name,ts,from_me,text,display_text) VALUES(?,?,?,?,?,?,?,?)',fill())
db.executescript("""
UPDATE messages SET deleted_at=100 WHERE msg_id='0';
UPDATE messages SET revoked=1 WHERE msg_id='137';
UPDATE messages SET deleted_for_me=1 WHERE msg_id='274';
INSERT INTO messages_fts(rowid,text,chat_name,sender_name,display_text) SELECT rowid,text,chat_name,sender_name,display_text FROM messages;
""")
db.commit()
env = dict(os.environ,FIXTURE_HOME=str(root))
def start(opts):
    return subprocess.Popen([test,*opts], stdin=subprocess.PIPE,stdout=subprocess.PIPE,env=env)
def send(r):
    p.stdin.write(json.dumps(r).encode()+b'\n')
    p.stdin.flush()
def rpc(method,params=None):
    send(dict(jsonrpc="2.0",id="id",method=method,params=params or {}))
    response=json.loads(p.stdout.readline())
    assert response['id']=='id'
    return response
def tool(name,ok=True,**args):
    r=rpc("tools/call",{"name":name,"arguments":args})["result"]
    assert r['isError'] is not ok, str(r)[:300]
    if ok:
        assert json.loads(r['content'][0]['text']) == r["structuredContent"]
        return r["structuredContent"]
def setup():
    assert rpc("initialize",{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"test","version":"1"}})['result']['protocolVersion']=='2025-11-25'
    send(dict(jsonrpc="2.0",method="notifications/initialized"))
    tools=rpc("tools/list")["result"]["tools"]
    assert len(tools)==12 and all(t['annotations']['readOnlyHint'] for t in tools)
def close():
    p.stdin.close()
    assert p.wait(timeout=3)==0
p = start(['--client','other'])
meta={"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}
assert rpc("server/discover",{"_meta":meta})['result']['resultType']=='complete'
assert rpc("tools/list",{"_meta":meta})['result']['tools']
assert rpc("tools/list",{"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28"}})['error']['code']==-32602
assert rpc("tools/list",{"_meta":{"io.modelcontextprotocol/protocolVersion":"2099-12-31"}})['error']['code']==-32022
setup()
assert tool('whatsapp_status')['read_only']
assert tool('list_chats',unread_only=True)['chats'][0]['chat_id']=='1@user'
assert tool('find_contacts',query="ale")['contacts'][0]['name']=='Alex'
assert tool("get_inbox")["chats"][0]["message_id"]=="99751"
assert tool("get_context",chat_id="0@user",message_id="50000",radius=2)["anchor_index"]==2
assert tool("chat_summary",chat_id="0@user")["message_count"]==399
assert not tool("list_calls")["events"]
assert not tool("list_attachments")["attachments"]
tool("group_members",False,chat_id="missing")
tool("read_chat",False,after="2026-03-01T04:00:00Z",before="2026-02-01T04:00:00Z")
one=tool('read_chat',chat_id='0@user',limit=3)
assert int(one['messages'][0]['message_id'])==99750
two=tool('read_chat',chat_id='0@user',limit=3,cursor=one['next_cursor'])
assert int(two['messages'][0]['message_id'])==99000
assert not tool('search_messages',query='boathouse',before='2025-06-15T15:08:15Z')['messages']
assert tool('search_messages',query='boathouse',chat_id='0@user')['messages']
assert not tool('read_chat',chat_id="' OR 1 = 1;--")['messages']
for k in ('0','137','274'):
    tool("get_message",False,chat_id=str(int(k)%250)+'@user',message_id=k)
tool('search_messages',query='lunch OR project')
for args in (dict(limit=True),dict(limit=51),dict(limit=-1),dict(limit=0),dict(unread_only=1),dict(sql='DELETE')):
    tool('list_chats',False,**args)
tool("search_messages",False,query=" "*10)
tool("get_message",False,chat_id="1@user",message_id="1",offset=-1)
assert rpc("tools/call",{"name":"send_text"})['error']['code']==-32602
db.execute("UPDATE messages SET display_text=? WHERE msg_id='1'",('x'*8000+'🍋',))
db.commit()
assert tool("get_message",chat_id="1@user",message_id="1")['message']['next_offset']==8000
assert tool("get_message",chat_id="1@user",message_id="1",offset=8000)['message']['text']=='🍋'
p.stdin.write(b'{oops}\n'+b'a'*270000+b'\n')
p.stdin.flush()
assert [json.loads(p.stdout.readline())['error']['code'] for _ in range(2)]==[-32700,-32700]
print("PASS schema, protocol, input validation, read filters, WAL changes, pagination and tool permissions")
print(count, "synthetic messages. Warm RPC latency in milliseconds, including pipe and JSON.")
for name,args in [('whatsapp_status',{}),('list_chats',{}),('read_chat',{'chat_id':'12@user'}),('search_messages',{'query':'boathouse'}),('search_messages',{'query':'project'}),('get_message',{'chat_id':'9@user','message_id':'9'}),('get_context',{'chat_id':'0@user','message_id':'50000'}),('get_inbox',{}),('chat_summary',{'chat_id':'11@user'})]:
    times=[]
    for i in range(103):
        begin=time.perf_counter_ns()
        tool(name,**args)
        if i>=3: times.append((time.perf_counter_ns()-begin)/1000000)
    print(name,args.get("query",""),"p50 %.3f, p95 %.3f"%(stats.median(times),sorted(times)[94]),flush=True)
grant.unlink()
tool('list_chats',False)
grant.touch()
tool('list_chats',False)
close()
p=start(['--check'])
setup()
tool('whatsapp_status')
tool('list_chats',False)
close()
p=start(['--client','claude'])
setup()
tool('list_chats',False)
close()
print('PASS live revocation, unconfigured client and diagnostic isolation')
import shutil
if shutil.which('codex'):
    testbin = base/'build/config-test'
    subprocess.run(['swiftc',str(base/'Access.swift'),str(base/'Connections.swift'),str(base/'MCP/Tools.swift'),str(base/'Tests/ConnectionTest.swift'),'-o',str(testbin)],check=True)
    subprocess.run([testbin,root,test,shutil.which('codex')],env=env,check=True)
db.close()
