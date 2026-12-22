# The fake Internet: web, DNS and DNS-over-HTTPS. Web answers with the visitor's IP.
import http.server,ssl,socketserver,threading,socket,struct
WORLD='45.90.0.2'
names={'www.gstatic.com':'142.250.1.1','vpn.example.com':'45.90.9.10','iran-hosted.com':'109.162.249.212'}
def answer(q,src,how):
    i,l=12,[]
    while q[i]: l.append(q[i+1:i+1+q[i]].decode()); i+=q[i]+1
    name='.'.join(l).lower(); typ=struct.unpack('>H',q[i+1:i+3])[0]; question=q[12:i+5]
    open('/run/dns.log','a').write(f'{how} {src} {name}\n')
    a=b'\xc0\x0c'+struct.pack('>HHIH',1,1,5,4)+socket.inet_aton(names.get(name,'45.90.9.9')) if typ==1 else b''
    return q[:2]+b'\x81\x80'+struct.pack('>HHHH',1,1 if a else 0,0,0)+question+a
class H(http.server.BaseHTTPRequestHandler):
    protocol_version='HTTP/1.1'
    def log_message(s,*a): pass
    def out(s,c,b,t='text/plain'):
        s.send_response(c); s.send_header('Content-Type',t)
        if c!=204: s.send_header('Content-Length',str(len(b)))
        s.end_headers(); s.wfile.write(b if c!=204 else b'')
    def do_GET(s): s.out(204,b'') if s.path=='/generate_204' else s.out(200,s.client_address[0].encode())
    def do_POST(s): s.out(200,answer(s.rfile.read(int(s.headers['Content-Length'])),s.client_address[0],'doh'),'application/dns-message')
class S(http.server.ThreadingHTTPServer): daemon_threads=True
class U(socketserver.BaseRequestHandler):
    def handle(s): s.request[1].sendto(answer(s.request[0],s.client_address[0],'udp'),s.client_address)
web=S(('',80),H); tls=S(('',443),H)
c=ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER); c.load_cert_chain('/run/cert.pem','/run/key.pem')
tls.socket=c.wrap_socket(tls.socket,server_side=True,do_handshake_on_connect=False)
for x in [web,tls]+[socketserver.ThreadingUDPServer((ip,53),U) for ip in (WORLD,'1.1.1.1')]:
    threading.Thread(target=x.serve_forever).start()
