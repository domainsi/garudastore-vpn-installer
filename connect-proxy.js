'use strict';

// HTTP CONNECT proxy khusus payload SSH (HTTP Injector / HTTP Custom / NapsternetV).
// Hanya mengizinkan CONNECT ke port 22 lokal — tidak bisa dipakai sebagai
// open proxy ke internet (host lain selalu diteruskan ke 127.0.0.1:22).
const http = require('node:http');
const net = require('node:net');

const PORT = Number.parseInt(process.env.CONNECT_PROXY_PORT, 10) || 8880;

const server = http.createServer((req, res) => {
  res.writeHead(426, { 'Content-Type': 'text/plain' });
  res.end('CONNECT proxy only');
});

server.on('connect', (req, clientSocket, head) => {
  const targetPort = Number(String(req.url || '').split(':').pop());
  if (targetPort !== 22) {
    clientSocket.end('HTTP/1.1 403 Forbidden\r\n\r\n');
    return;
  }

  const upstream = net.connect(22, '127.0.0.1', () => {
    clientSocket.write('HTTP/1.1 200 Connection Established\r\n\r\n');
    if (head && head.length) upstream.write(head);
    upstream.pipe(clientSocket);
    clientSocket.pipe(upstream);
  });

  upstream.on('error', () => clientSocket.destroy());
  clientSocket.on('error', () => upstream.destroy());
});

server.listen(PORT, '0.0.0.0', () => {
  console.log(`[connect-proxy] listen ${PORT} -> 127.0.0.1:22`);
});
