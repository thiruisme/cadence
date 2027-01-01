# A bad line: rough.py <listen> <to> ; control through /_ctl?rate=KBps&cut=bytes&down=seconds&lag=ms
import asyncio,sys,time,urllib.parse
L,T=int(sys.argv[1]),int(sys.argv[2]); c=dict(rate=0,cut=0,down=0.0,lag=0); log=[]
async def one(r,w):
    try:
        head=await r.readuntil(b'\r\n\r\n')
        line=head.split(b'\r\n')[0].decode()
        if '/_ctl' in line:
            q=dict(urllib.parse.parse_qsl(line.split()[1].partition('?')[2]))
            for k,v in q.items(): c[k]=float(v) if k!='down' else time.time()+float(v)
            b=('\n'.join(log)).encode(); 
            if 'clear' in q: log.clear()
            w.write(b'HTTP/1.1 200 OK\r\nContent-Length: %d\r\nConnection: close\r\n\r\n'%len(b)+b); await w.drain(); return
        if time.time()<c['down']: return
        if c['lag']: await asyncio.sleep(c['lag']/1000)
        rng=[h.decode() for h in head.split(b'\r\n') if h.lower().startswith(b'range')]
        log.append(line.split('?')[0]+' '+' '.join(rng))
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
