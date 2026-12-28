"""Synthetic, offline integration checks for read_attachment on the build Mac.

Run python3 Tests/media.py. A private MCP_TEST executable, archive, permission
files and fake read-only wacli live in one temporary directory. No real chat,
network connection, microphone, media files or WhatsApp login are required.
"""
import base64
import contextlib
import hashlib
import json
import select
from pathlib import Path
import sqlite3
import struct
import subprocess
import sys
import tempfile
import time

sys.dont_write_bytecode = True
from agent_eval import ROOT, RPC as BaseRPC, SCHEMA, HIDDEN, check_shape

CHAT = '15550100101@s.whatsapp.net'
META = {'io.modelcontextprotocol/protocolVersion': '2026-07-28',
        'io.modelcontextprotocol/clientCapabilities': {}}
APP = ROOT/'build/Wacli Bar.app/Contents'
HIDDEN_FIELDS = ('revoked', 'deleted_at', 'payload_purged_at', 'awaiting_original', 'deleted_for_me')


class RPC(BaseRPC):
    def reply(self):
        # Allow time for the fixture process and file verification.
        # Once the response starts, keep the normal framing and size limits.
        if not self.buffer and not select.select([self.process.stdout], [], [], 55)[0]:
            raise TimeoutError('No attachment response')
        return super().reply()


# Render two pages and a high-contrast camera test card using built-in fonts.
CARDS = r'''
import Foundation
import CoreText
import CoreGraphics
import ImageIO
var rect = CGRect(x: 0, y: 0, width: 1280, height: 440)
func card(_ ctx: CGContext, _ title: String) {
    ctx.setFillColor(CGColor(gray: 1, alpha: 1))
    ctx.fill(rect)
    ctx.setFillColor(CGColor(gray: 0, alpha: 1))
    let font = CTFontCreateWithName("Helvetica-Bold" as CFString, 100, nil)
    let text = NSAttributedString(string:title, attributes:[NSAttributedString.Key(kCTFontAttributeName as String):font])
    ctx.textPosition = CGPoint(x: 80,y: 170)
    CTLineDraw(CTLineCreateWithAttributedString(text),ctx)
}
let pdf = CGContext(URL(fileURLWithPath:"pages.pdf") as CFURL, mediaBox:&rect, nil)!
for title in ["ORANGE TICKETS", "PURPLE ROCKETS"] {
    pdf.beginPDFPage(nil)
    card(pdf,title)
    pdf.endPDFPage()
}
pdf.closePDF()
let ctx = CGContext(data:nil,width:1280,height:440,bitsPerComponent:8,bytesPerRow:0,
    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue)!
card(ctx,"ORANGE TICKETS")
let jpg = CGImageDestinationCreateWithURL(URL(fileURLWithPath:"photo.jpg") as CFURL,"public.jpeg" as CFString,1,nil)!
CGImageDestinationAddImage(jpg,ctx.makeImage()!,nil)
precondition(CGImageDestinationFinalize(jpg))
'''


def voice_note(base):
    """macOS writes Opus packets to CAF but may only read Ogg. Use the same
    packets in a short, mono Ogg stream so this covers WhatsApp's actual format."""
    subprocess.run(['/usr/bin/say', '-o', 'voice.aiff',
                    'The train leaves London at six tomorrow morning. Please remember your ticket.'],
                   cwd=base, check=True, timeout=20)
    subprocess.run(['/usr/bin/afconvert', '-f', 'caff', '-d', 'opus@48000#960', '-c', '1',
                    '-b', '24000', 'voice.aiff', 'voice.caf'], cwd=base, check=True)
    data = (base/'voice.caf').read_bytes()[8:]
    chunks = {}
    while data:
        kind, size = struct.unpack_from('>4sq', data)
        assert 0 <= size <= len(data)-12
        chunks[kind], data = data[12:12+size], data[12+size:]
    count, frames, skip, _ = struct.unpack_from('>qqii', chunks[b'pakt'])
    sizes, payload = iter(chunks[b'pakt'][24:]), chunks[b'data'][4:]

    def page(seq, position, flags, packet):
        lacing = bytes([255]) * (len(packet)//255) + bytes([len(packet)%255])
        header = struct.pack('<4sBBQIIIB', b'OggS', 0, flags, position, 42, seq, 0, len(lacing))
        raw = bytearray(header + lacing + packet)
        crc = 0
        for byte in raw:
            crc ^= byte << 24
            for _ in range(8):
                crc = ((crc << 1) ^ (0x04C11DB7 if crc & 0x80000000 else 0)) & 0xffffffff
        struct.pack_into('<I', raw, 22, crc)
        return raw

    out = page(0, 0, 2, b'OpusHead' + struct.pack('<BBHIhB', 1, 1, skip, 48000, 0, 0))
    out += page(1, 0, 0, b'OpusTags' + struct.pack('<I4sI', 4, b'test', 0))
    for i in range(count):
        size = 0
        for b in sizes:  # Core Audio's variable-size packet table
            size = (size << 7) | (b & 127)
            if b < 128:
                break
        assert 0 < size <= len(payload)
        last = i == count - 1
        out += page(i+2, frames + skip if last else (i+1)*960, 4 if last else 0, payload[:size])
        payload = payload[size:]
    assert not payload
    (base/'voice.ogg').write_bytes(out)


STUB = r'''#!/usr/bin/python3 -I
import json, os, stat, sys, time
from pathlib import Path
base = Path(__file__).parent.resolve()
a = sys.argv[1:]
def option(key):
    return a[a.index(key)+1]
target = Path(option('--output'))
mid = option('--id')
with (base/'invocations').open('a') as log:
    print(json.dumps([mid, str(target), a]), file=log)
assert '--read-only' in a and a[a.index('media')+1] == 'download'
assert Path(option('--store')).resolve() == base/'.wacli'
assert option('--max-size-mb') == '24'
assert option('--chat') == '15550100101@s.whatsapp.net'
assert base in target.parent.resolve().parents and stat.S_IMODE(target.parent.stat().st_mode) == 0o700
source = base/'payloads'/mid
assert source.resolve().parent == base/'payloads'
if mid == 'symlink':
    target.symlink_to(source)
elif mid == 'hardlink':
    os.link(source, target)
else:
    target.write_bytes(source.read_bytes())
if mid == 'failed':
    print('OMITTED_SENTINEL private download error', file=sys.stderr)
    sys.exit(1)
if mid == 'pending':
    (base/'ready').touch()
    for i in range(200):
        if (base/'resume').exists():
            break
        time.sleep(.02)
'''


class Fixture:
    def __init__(self, base):
        self.base = base
        self.log = base/'invocations'
        self.log.touch()
        flags = base/'Library/Application Support/Wacli Bar/MCP'
        flags.mkdir(mode=0o700, parents=True)
        self.read, self.media = flags/'other.enabled', flags/'other.media'
        (base/'.wacli').mkdir(mode=0o700)
        payloads = base/'payloads'
        payloads.mkdir(mode=0o700)
        (base/'wacli').write_text(STUB)
        (base/'wacli').chmod(0o700)
        subprocess.run(['swift', '-'], input=CARDS, text=True, cwd=base, check=True)
        voice_note(base)
        self.files = {}
        with contextlib.closing(sqlite3.connect(base/'.wacli/wacli.db')) as db:
            db.executescript(SCHEMA + 'ALTER TABLE messages ADD COLUMN file_sha256 BLOB;')
            db.execute("INSERT INTO chats(jid,kind,name,last_message_ts) VALUES(?,'dm','Synthetic',1)", (CHAT,))

            def seed(mid, kind='document', mime='text/plain', data=b'Synthetic fixture text'):
                (payloads/mid).write_bytes(data)
                self.files[mid] = (kind, mime, len(data))
                size = {'oversize': 25 * 1024**2, 'wrongsize': len(data)+1}.get(mid, len(data))
                digest = bytes(32) if mid == 'checksum' else hashlib.sha256(data).digest()
                db.execute('''INSERT INTO messages(chat_jid,msg_id,ts,from_me,media_type,mime_type,file_length,
                              file_sha256,media_key,direct_path,local_path,filename)
                              VALUES(?,?,1,0,?,?,?,?,?,?,?,?)''',
                           (CHAT, mid, kind, mime, size, digest, bytes(32), HIDDEN, HIDDEN, 'fixture'))
            for mid in ('plain', 'pending', 'failed', 'oversize', 'wrongsize', 'checksum', 'symlink', 'hardlink'):
                seed(mid)
            for field in HIDDEN_FIELDS:
                seed(field)
                db.execute(f'UPDATE messages SET {field}=1 WHERE msg_id=?', (field,))
            seed('photo', 'image', 'image/jpeg', (base/'photo.jpg').read_bytes())
            seed('pages', 'document', 'application/pdf', (base/'pages.pdf').read_bytes())
            seed('voice', 'audio', 'audio/ogg', (base/'voice.ogg').read_bytes())
            seed('longtext', data=b'x'*23999 + '🍋'.encode())
            seed('broken', 'image', 'image/jpeg', b'This is not a photo')
            db.commit()

    def calls(self):
        calls = [json.loads(row) for row in self.log.read_text().splitlines()]
        for mid, output, argv in calls:
            assert mid in self.files and HIDDEN not in str(argv)
            assert not Path(output).parent.exists(), 'Private attachment directory was retained'
        return len(calls)


def catalog(cli, enabled):
    tools = cli.rpc('tools/list', {'_meta': META})['result']['tools']
    selected = [spec for spec in tools if spec['name'] == 'read_attachment']
    assert len(selected) == int(enabled)
    if enabled:
        tool = selected[0]
        schema = tool['inputSchema']
        assert set(schema['required']) == {'chat_id', 'message_id'}
        assert schema['additionalProperties'] is False
        assert set(schema['properties']['mode']['enum']) == {'file', 'text', 'preview', 'inline'}
        assert not {'path', 'url', 'local_path'} & set(schema['properties'])
        cli.output = tool['outputSchema']


def params(mid, **extra):
    return dict(name='read_attachment', arguments=dict({'chat_id': CHAT, 'message_id': mid}, **extra), _meta=META)


def failure(f, cli, mid, *, reached=False, disabled=False, **extra):
    before = f.calls()
    reply = cli.rpc('tools/call', params(mid, **extra))
    assert f.calls() == before + int(reached), ('Unexpected download count', mid, extra)
    if 'error' in reply:
        assert disabled and reply['error']['code'] == -32602, reply
    else:
        result = reply['result']
        assert result.get('isError') and not result.get('structuredContent'), str(result)[:180]
        assert [b['type'] for b in result['content']] == ['text']
    assert str(f.base) not in json.dumps(reply)


def read(f, cli, mid, expected=None, **extra):
    before = f.calls()
    r = cli.rpc('tools/call', params(mid, **extra))['result']
    assert not r.get('isError'), (mid, str(r)[:240])
    assert f.calls() == before + 1
    if expected != 'resource_link': assert str(f.base) not in json.dumps(r)
    meta = r['structuredContent']
    check_shape(cli.output, meta, 'read_attachment')
    assert json.loads(r['content'][0]['text']) == meta
    assert (meta['chat_id'], meta['message_id']) == (CHAT, mid)
    assert (meta['media_type'], meta['mime_type'], meta['bytes']) == f.files[mid]
    blocks = r['content'][1:]
    assert [b['type'] for b in blocks] == ([expected] if expected else [])
    if blocks:
        block = blocks[0]
        original = (f.base/'payloads'/mid).read_bytes()
        if expected == 'resource_link':
            path = Path(meta['local_path'])
            assert path.parent == f.base/'Library/Caches/local.waclibar.menu/Attachments'
            assert path.as_uri() == block['uri'] == meta['file_uri']
            assert path.read_bytes() == original and (path.stat().st_mode & 0o777) == 0o600
            assert meta['expires_at'] and 'text' not in meta and 'language' not in meta
            assert subprocess.check_output(['/usr/bin/xattr','-p','com.apple.quarantine',str(path)])
        elif expected == 'resource':
            assert base64.b64decode(block['resource']['blob'],validate=True) == original
        else:
            raw = base64.b64decode(block['data'], validate=True)
            if extra.get('mode') == 'inline':
                assert raw == original and block['mimeType'] == meta['mime_type']
                assert 'text' not in meta and 'local_path' not in meta
            elif expected == 'image':
                assert block['mimeType'] == 'image/jpeg' and raw[:2] == b'\xff\xd8' and raw[-2:] == b'\xff\xd9'
                assert 0 < max(meta['width'], meta['height']) <= 1440 and len(raw) <= 1_000_000
    return meta


def run(f):
    f.media.touch(mode=0o600)
    for opts in (['--check'], ['--client', 'other']):
        with contextlib.closing(RPC(f.base, *opts)) as cli:
            catalog(cli, False)
            failure(f, cli, 'plain', disabled=True)
    f.read.touch(mode=0o600)
    f.read.with_name('grok.enabled').touch(mode=0o600)
    with contextlib.closing(RPC(f.base, '--client', 'grok')) as cli:
        catalog(cli, False)
        failure(f, cli, 'plain', disabled=True)
    with contextlib.closing(RPC(f.base, '--client', 'other')) as cli:
        f.media.unlink()
        catalog(cli, False)
        failure(f, cli, 'plain', disabled=True)
        f.media.touch(mode=0o600)
        catalog(cli, True)
        for mid in [*HIDDEN_FIELDS, 'oversize', 'missing', '--output']:
            failure(f, cli, mid)
        for bad in [dict(chat_id='different'), dict(path='/fake'), dict(url='https://invalid.invalid'),
                    dict(local_path='/fake'), dict(mode='playback'), dict(mode='audio'), dict(page=0),
                    dict(page=True), dict(start_seconds=-1), dict(start_seconds=1)]:
            failure(f, cli, 'plain', **bad)
        assert f.calls() == 0
        assert read(f, cli, 'plain',mode='text')['text'] == 'Synthetic fixture text'
        longtext = read(f, cli, 'longtext', mode='text')
        assert longtext['truncated'] and longtext['text'] == 'x'*23999
        for mid in ['failed', 'checksum', 'wrongsize', 'symlink', 'hardlink']:
            failure(f, cli, mid, reached=True)
        print('PASS grants, hidden rows, input restrictions, temporary cleanup, size, checksum and link checks')

        failure(f,cli,'broken',reached=True,mode='preview')
        read(f,cli,'photo','image',mode='preview')
        read(f,cli,'photo','image',mode='inline')
        read(f,cli,'photo','resource_link')
        read(f,cli,'pages','resource',mode='inline')
        read(f,cli,'pages','image',mode='preview',page=1)
        assert read(f, cli, 'pages',mode='text',page=2)['pages']==2
        failure(f,cli,'pages',mode='preview',page=3,reached=True)
        print('PASS JPEG preview, original photos, PDF source, pagination and embedded text')
        failure(f,cli,'voice',mode='text')
        failure(f,cli,'voice',mode='file',start_seconds=1)
        failure(f,cli,'voice',mode='inline',language='en')
        m = read(f,cli,'voice','resource_link')
        assert m['local_path'].endswith('.ogg')
        read(f,cli,'voice','audio',mode='inline')
        print('PASS exact original Ogg Opus bytes, file permissions, quarantine and inline audio')

        cli.serial += 1
        cli.send(dict(jsonrpc='2.0', id=cli.serial, method='tools/call', params=params('pending')))
        deadline = time.monotonic()+3
        while not (f.base/'ready').exists():
            assert time.monotonic() < deadline, 'Download did not start'
            time.sleep(.02)
        f.media.unlink()
        (f.base/'resume').touch()
        reply = cli.reply()
        assert reply['id'] == cli.serial and reply['result']['isError']
        assert 'Synthetic fixture text' not in json.dumps(reply)
        catalog(cli, False)
        failure(f, cli, 'photo', disabled=True)
        f.media.touch(mode=0o600)
        f.read.unlink()
        catalog(cli, False)
        failure(f, cli, 'photo', disabled=True)
        print('PASS live media revocation, including during download')


def main():
    if not __debug__:
        raise RuntimeError('Run tests without python -O.')
    with tempfile.TemporaryDirectory(dir='/tmp', prefix='wa-media-') as tmp:
        base = Path(tmp).resolve()
        sources = [ROOT/'Access.swift', *sorted((ROOT/'MCP').glob('*.swift'))]
        subprocess.run(['swiftc', '-O', '-D', 'MCP_TEST', *sources, '-o', base/'mcp-test'], check=True)
        run(Fixture(base))


if __name__ == '__main__':
    main()
