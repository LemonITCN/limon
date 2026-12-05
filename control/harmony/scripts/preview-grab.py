#!/usr/bin/env python3
"""连上 DevEco 预览器的本地 WebSocket，把它推来的每一帧（JPEG）存成文件。
   preview-grab.py <端口> <输出目录> <秒数>"""
import base64, os, socket, struct, sys, time

port, out, wait = int(sys.argv[1]), sys.argv[2], float(sys.argv[3])
os.makedirs(out, exist_ok=True)
deadline = time.time() + 20
while True:
    try:
        s = socket.create_connection(('127.0.0.1', port), timeout=3)
        break
    except OSError:
        if time.time() > deadline:
            sys.exit('连不上预览器')
        time.sleep(0.5)
key = base64.b64encode(os.urandom(16)).decode()
s.send(f"GET / HTTP/1.1\r\nHost: 127.0.0.1:{port}\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
       f"Sec-WebSocket-Key: {key}\r\nSec-WebSocket-Version: 13\r\n\r\n".encode())
buf = b''
while b'\r\n\r\n' not in buf:
    buf += s.recv(4096)
buf = buf.split(b'\r\n\r\n', 1)[1]
s.settimeout(1)

def recvn(n):
    global buf
    while len(buf) < n:
        d = s.recv(1 << 16)
        if not d:
            raise EOFError
        buf += d
    r, buf = buf[:n], buf[n:]
    return r

n, t0 = 0, time.time()
while time.time() - t0 < wait:
    try:
        h = recvn(2)
        ln = h[1] & 0x7f
        if ln == 126:
            ln = struct.unpack('>H', recvn(2))[0]
        elif ln == 127:
            ln = struct.unpack('>Q', recvn(8))[0]
        data = recvn(ln)
    except socket.timeout:
        continue
    except EOFError:
        break
    i = data.find(b'\xff\xd8')
    if (h[0] & 0xf) == 2 and i >= 0:
        n += 1
        with open(os.path.join(out, f'frame-{n:03d}-{time.time() - t0:05.1f}s.jpg'), 'wb') as f:
            f.write(data[i:])
print(f'{n} 帧 → {out}')
