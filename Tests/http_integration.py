"""Private loopback integration with synthetic data. No installed clients needed."""
import concurrent.futures
import contextlib
import http.client
import json
import os
from pathlib import Path
import socket
import statistics
import subprocess
import sys
import tempfile
import time
from urllib.parse import urlsplit
sys.dont_write_bytecode = True
from send_safety import Fixture, ROOT, META, args, AUTH

def test(f, app):
    def command(cmd):
        app.stdin.write(cmd+'\n')
        app.stdin.flush()
        return app.stdout.readline().strip()
    url = app.stdout.readline().strip()
    other = app.stdout.readline().strip()
    assert url and other and url != other
    def inspect():
        ports = subprocess.check_output(['/usr/sbin/lsof','-a','-nP','-p',str(app.pid),'-iTCP','-sTCP:LISTEN'],text=True)
        bound = [s for s in ports.splitlines() if '(LISTEN)' in s]
        assert len(bound)==1 and urlsplit(url).netloc+' (LISTEN)' in bound[0],bound
    inspect()
    if os.environ.get('WACLI_TEST_SDK'):
        subprocess.run(['node',os.environ['WACLI_TEST_SDK']],input=url,text=True,check=True)
    def frame(method,params=None,modern=True):
        params=dict(params or {})
        headers={'Content-Type':'application/json','Accept':'application/json, text/event-stream'}
        message=dict(jsonrpc='2.0',method=method,params=params)
        if not method.startswith('notifications/'):
            message['id']=1
        if modern:
            params['_meta']=META
            headers.update({'Mcp-Method':method,'MCP-Protocol-Version':'2026-07-28'})
            if 'name' in params:headers['Mcp-Name']=params['name']
        return json.dumps(message).encode(),headers
    def rpc(method='ping',params=None,status=200,extra=None,target=None,modern=True,verb='POST',chunks=False):
        dest=urlsplit(target or url)
        assert dest.hostname=='127.0.0.1'
        c=http.client.HTTPConnection(dest.hostname,dest.port,timeout=6)
        body,h=frame(method,params,modern)
        h.update(extra or {})
        c.request(verb,dest.path,iter([body[:5],body[5:]]) if chunks else body,h,encode_chunked=chunks)
        r=c.getresponse()
        raw=r.read()
        assert r.status==status,(method,r.status,raw[:128])
        assert r.getheader('Cache-Control')=='no-store' and r.getheader('Access-Control-Allow-Origin') is None
        c.close()
        if not raw: return {}
        answer=json.loads(raw)
        if status==200: assert answer['id']==1 and 'result' in answer,answer.keys()
        return answer.get('result',answer)
    def call(name,inputs=None,**kw):
        return rpc('tools/call',dict(name=name,arguments=inputs or {}),**kw)

    assert call('whatsapp_status')['structuredContent']['send_policy']=='off'
    assert rpc('server/discover')['resultType']=='complete'
    assert rpc('initialize',dict(protocolVersion='2025-11-25',capabilities={},clientInfo=dict(name='demo',version='0')),modern=False)['protocolVersion']=='2025-11-25'
    rpc('notifications/initialized',modern=False,status=202)
    assert len(rpc('tools/list',modern=False,extra={'MCP-Protocol-Version':'2025-11-25'})['tools'])==12
    assert len(rpc('tools/list',chunks=True)['tools'])==12
    assert call('list_chats')['structuredContent']['chats']
    assert call('whatsapp_status',extra={'Mcp-Name':'=?base64?d2hhdHNhcHBfc3RhdHVz?='})['structuredContent']
    assert rpc('no-such-method',status=404)['error']['code']==-32601
    rpc(verb='GET',status=405)
    rpc(verb='DELETE',status=405)
    rpc(extra={'Host':'elsewhere.invalid'},status=403)
    rpc(extra={'Origin':'https://example.invalid'},status=403)
    rpc(extra={'Origin':'null'},status=403)
    rpc(extra={'Content-Type':'text/plain'},status=415)
    rpc(target=url+'x',status=404)
    rpc(target=url.split('/mcp/')[0]+'/mcp',status=404)
    assert rpc(extra={'MCP-Protocol-Version':'3000-01-01'},status=400)['error']['code']==-32022
    assert rpc(extra={'Mcp-Method':'tools/list'},status=400)['error']['code']==-32020
    assert call('whatsapp_status',extra={'Mcp-Name':'list_chats'},status=400)['error']['code']==-32020
    with concurrent.futures.ThreadPoolExecutor(8) as pool:
        assert all(pool.map(lambda n:call('whatsapp_status')['structuredContent']['read_only'],range(32)))
    t=[]
    for n in range(100):
        start=time.perf_counter_ns()
        assert call('list_chats')['structuredContent']['chats']
        t.append((time.perf_counter_ns()-start)/1e6)
    print('PASS HTTP legacy and modern requests, loopback bind, routing, headers, concurrent IDs, 100 synthetic list_chats calls p50 %.3f ms p95 %.3f ms'%(statistics.median(t),sorted(t)[94]))
    assert command('ask')=='ok'
    assert len(rpc('tools/list')['tools'])==13
    assert len(rpc('tools/list',target=other)['tools'])==12
    f.mode.write_text('wait')
    payload,headers=frame('tools/call',dict(name='send_text',arguments=args()))
    dest=urlsplit(url)
    c=http.client.HTTPConnection(dest.hostname,dest.port,timeout=4)
    c.request('POST',dest.path,payload,headers)
    deadline=time.monotonic()+2
    while not f.prompts() and time.monotonic()<deadline: time.sleep(.02)
    assert f.counts()==(1,0)
    assert call('whatsapp_status')['structuredContent']['send_policy']=='ask_on_mac'
    c.close()
    pid=f.prompts()[0][0]
    deadline=time.monotonic()+1.5
    while True:
        try: os.kill(pid,0)
        except ProcessLookupError: break
        assert time.monotonic()<deadline,'HTTP disconnect did not cancel local approval'
        time.sleep(.01)
    assert command('agent')=='ok'
    send=args(user_authorization=AUTH[0])
    assert call('send_text',send)['structuredContent']['sent']
    assert call('send_text',send)['isError']
    assert f.counts()==(1,1)
    old=url
    url=command('rotate')
    assert old != url
    rpc(target=old,status=404)
    assert call('whatsapp_status')['structuredContent']['send_policy']=='agent_decides'
    old=url
    url=command('restart')
    assert urlsplit(old).path==urlsplit(url).path
    inspect()
    assert len(rpc('tools/list')['tools'])==13
    assert command('disconnect')=='ok'
    rpc(status=404)
    assert command('close')=='closed'
    assert app.wait(timeout=4)==0
    print('PASS HTTP policy isolation, pending prompt cancellation, fake sends, duplicate prevention, rotation, restart, disable and shutdown')

if __name__=='__main__':
    with tempfile.TemporaryDirectory(prefix='wa-http-',dir='/tmp') as tmp:
        base=Path(tmp).resolve()
        src=[ROOT/'Access.swift', *sorted((ROOT/'MCP').glob('*.swift')), *sorted((ROOT/'HTTP').glob('*.swift')), ROOT/'Tests/HTTPHarness.swift']
        binary=base/'http-test'
        subprocess.run(['swiftc','-O','-whole-module-optimization','-D','MCP_TEST','-D','LOCAL_HTTP',*src,'-o',binary],check=True)
        with contextlib.closing(Fixture(base)) as f:
            with subprocess.Popen([binary],stdin=subprocess.PIPE,stdout=subprocess.PIPE,text=True,
                                  env={'FIXTURE_HOME':str(base),'HOME':str(base),'PATH':'/usr/bin:/bin','TMPDIR':str(base)}) as p:
                try: test(f,p)
                finally:
                    if p.poll() is None: p.terminate()
