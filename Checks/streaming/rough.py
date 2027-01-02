# A bad line: rough.py <listen> <to> ; control through /_ctl?rate=KBps&cut=bytes&down=seconds&lag=ms
# fake=1: somebody else is at this address, who says yes to everything and writes down all that is sent. need=1: songs only with a key.
# lead=1: it sends everybody on to the server by another name of this machine, as if it were another host; lead=2: to another port of the same host.
# odd=number: it says that every song is that many bytes long, and Jellyfin that it has that many of them, and none.
# gone=1: no song is there any more. short=bytes: songs are made as they go, without a word on their length, and end there.
import asyncio,re,sys,time,urllib.parse
L,T=int(sys.argv[1]),int(sys.argv[2]); c=dict(rate=0,cut=0,down=0.0,lag=0,fake=0,need=0,gone=0,short=0,lead=0,odd=0); log=[]
SAYS={'/System/Info/Public':b'{"ServerName":"Other","Version":"12.4","ProductName":"Jellyfin Server","Id":"0123456789abcdef0123456789abcdef"}'}
YES=b'{"subsonic-response":{"status":"ok","version":"1.16.1","type":"navidrome","serverVersion":"0.66.0","openSubsonic":true}}'
async def one(r,w):
    try:
        head=await r.readuntil(b'\r\n\r\n')
        line=head.split(b'\r\n')[0].decode()
        if '/_ctl' in line:
            q=dict(urllib.parse.parse_qsl(line.split()[1].partition('?')[2]))
            for k,v in q.items(): c[k]=int(v) if k=='odd' else float(v) if k!='down' else time.time()+float(v)
            b=('\n'.join(log)).encode(); 
            if 'clear' in q: log.clear()
            w.write(b'HTTP/1.1 200 OK\r\nContent-Length: %d\r\nConnection: close\r\n\r\n'%len(b)+b); await w.drain(); return
        if time.time()<c['down']: log.append('(nobody there)'); return
        if c['lead']:
            log.append('LEAD '+head.decode(errors='replace').replace('\r\n',' | '))
            w.write(b'HTTP/1.1 302 Found\r\nLocation: http://%s:%d%s\r\nContent-Length: 0\r\nConnection: close\r\n\r\n'%(b'localhost' if c['lead']==1 else b'127.0.0.1',T,line.split()[1].encode())); await w.drain(); return
        if c['lag']: await asyncio.sleep(c['lag']/1000)
        rng=[h.decode() for h in head.split(b'\r\n') if h.lower().startswith(b'range')]
        keyed=any(h.lower().startswith(b'authorization') and b'Token=' in h for h in head.split(b'\r\n'))
        if c['fake']:
            n=next((int(h.split(b':')[1]) for h in head.split(b'\r\n') if h.lower().startswith(b'content-length')),0)
            log.append('FAKE '+(head+(await r.readexactly(n) if n else b'')).decode(errors='replace').replace('\r\n',' | '))
            p=line.split()[1].split('?')[0]; img='/img/' in p or 'getCoverArt' in p or '/Images/' in p
            b=b'\xff\xd8\xff\xe0'+b'x'*3000 if img else SAYS.get(p,b'{}') if T==18096 else YES if p.startswith('/rest/') else b'{}'
            w.write(b'HTTP/1.1 200 OK\r\nContent-Type: %s\r\nContent-Length: %d\r\nConnection: close\r\n\r\n'%(b'image/jpeg' if img else b'application/json',len(b))+b); await w.drain(); return
        log.append(line.split('?')[0]+' '+' '.join(rng)+(' KEY' if keyed else ''))
        if c['need'] and '/Audio/' in line and not keyed: w.write(b'HTTP/1.1 401 Unauthorized\r\nContent-Length: 0\r\nConnection: close\r\n\r\n'); await w.drain(); return
        if (c['gone'] or c['short']) and ('/Audio/' in line or '/rest/stream' in line):
            if c['gone']: w.write(b'HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n')
            else: w.write(b'HTTP/1.1 200 OK\r\nContent-Type: audio/mpeg\r\nAccept-Ranges: none\r\nConnection: close\r\n\r\n'+(b'\xff\xfb\x90\x00'+bytes(413))*(int(c['short'])//417))
            await w.drain(); return
        if c['odd'] and line.split()[1].startswith('/Items?'):
            b=b'{"Items":[],"TotalRecordCount":%d}'%c['odd']; w.write(b'HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: %d\r\nConnection: close\r\n\r\n'%len(b)+b); await w.drain(); return
        head=b'\r\n'.join(h for h in head.split(b'\r\n')[:-2] if not h.lower().startswith(b'connection'))+b'\r\nConnection: close\r\n\r\n'
        n=0
        for h in head.split(b'\r\n'):
            if h.lower().startswith(b'content-length'): n=int(h.split(b':')[1])
        r2,w2=await asyncio.open_connection('127.0.0.1',T); w2.write(head)
        if n: w2.write(await r.readexactly(n))
        await w2.drain(); sent=0
        while True:
            b=await r2.read(16384)
            if not b or time.time()<c['down']: break
            if c['odd'] and not sent: b=re.sub(rb'(?i)(content-range: bytes \d+-\d+/)\d+',rb'\g<1>%d'%c['odd'],b)
            w.write(b); await w.drain(); sent+=len(b)
            if c['cut'] and sent>c['cut']: w.transport.abort(); break
            if c['rate']: await asyncio.sleep(len(b)/1024/c['rate'])
        w2.close()
    except Exception: pass
    finally:
        try: w.close()
        except Exception: pass
async def main():
    s=await asyncio.start_server(one,'127.0.0.1',L,limit=1<<20)
    async with s: await s.serve_forever()
asyncio.run(main())
