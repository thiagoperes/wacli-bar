"""Use the real bundled wacli in cache-only mode over HTTP with synthetic files."""
from pathlib import Path
import base64, json, os, shutil, sqlite3, subprocess, sys, tempfile, http.client
from urllib.parse import urlsplit
sys.dont_write_bytecode = True
from media import ROOT, META, CHAT, Fixture, APP

def main():
    with tempfile.TemporaryDirectory(prefix='wa-cache-',dir='/tmp') as tmp:
        base=Path(tmp).resolve()
        src=[ROOT/'Access.swift', *sorted((ROOT/'MCP').glob('*.swift')), *sorted((ROOT/'HTTP').glob('*.swift')), ROOT/'Tests/HTTPHarness.swift']
        binary=base/'http-test'
        subprocess.run(['swiftc','-O','-whole-module-optimization','-D','MCP_TEST','-D','LOCAL_HTTP',*src,'-o',binary],check=True)
        f=Fixture(base)
        shutil.copy2(APP/'Helpers/wacli',base/'wacli')
        db=sqlite3.connect(base/'.wacli/wacli.db')
        db.executescript('''ALTER TABLE messages ADD COLUMN file_enc_sha256 BLOB;
            ALTER TABLE messages ADD COLUMN downloaded_at INTEGER;
            UPDATE messages SET media_key=NULL,direct_path=NULL,local_path=NULL;''')
        for mid in ['photo','pages','voice']:
            db.execute("UPDATE messages SET local_path=? WHERE msg_id=?",(str(base/'payloads'/mid),mid))
        db.commit()
        db.close()
        with subprocess.Popen([binary],stdin=subprocess.PIPE,stdout=subprocess.PIPE,text=True,
                              env={'FIXTURE_HOME':str(base),'HOME':str(base),'PATH':'/usr/bin:/bin','TMPDIR':str(base)}) as p:
            try:
                grok, other = (urlsplit(p.stdout.readline().strip()) for _ in range(2))
                def call(endpoint, mid, **opts):
                    assert endpoint.hostname=='127.0.0.1'
                    c=http.client.HTTPConnection(endpoint.hostname, endpoint.port, timeout=55)
                    body=dict(jsonrpc='2.0',id=7,method='tools/call',params=dict(name='read_attachment',_meta=META,arguments=dict(chat_id=CHAT,message_id=mid,**opts)))
                    c.request('POST',endpoint.path,json.dumps(body),{'Content-Type':'application/json','Accept':'application/json, text/event-stream','Mcp-Method':'tools/call','MCP-Protocol-Version':'2026-07-28','Mcp-Name':'read_attachment'})
                    r=c.getresponse()
                    assert r.status==200 and r.getheader('Cache-Control')=='no-store'
                    payload=r.read()
                    c.close()
                    assert not list(base.glob('waclibar-*'))
                    return json.loads(payload)['result']
                assert call(other,'photo')['isError']
                f.media.touch(mode=0o600)
                assert call(grok,'photo')['isError']
                photo=call(other,'photo',mode='preview')
                assert not photo['isError'],str(photo)[:200]
                assert base64.b64decode(photo['content'][1]['data']).startswith(b'\xff\xd8')
                assert call(other,'pages',page=2,mode='text')['structuredContent']['pages']==2
                voice=call(other,'voice')
                original=(base/'voice.ogg').read_bytes()
                assert Path(voice['structuredContent']['local_path']).read_bytes()==original
                assert 'text' not in voice['structuredContent']
                inline=call(other,'voice',mode='inline')['content'][1]
                assert inline['mimeType']=='audio/ogg' and base64.b64decode(inline['data'])==original
                f.media.unlink()
                assert call(other,'voice')['isError']
                print('PASS HTTP media permission isolation, real wacli cache, JPEG, PDF, original voice note and cleanup')
            finally:
                p.terminate()
if __name__=='__main__': main()
