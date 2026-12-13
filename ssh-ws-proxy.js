'use strict';

// Forwarder WebSocket -> SSH lokal (127.0.0.1:22) untuk SSH-over-WebSocket.
// Client (HTTP Injector / HTTP Custom / NapsternetV mode WS) membuka
// koneksi WebSocket ke port ini; stream-nya diteruskan mentah ke sshd lokal.
const http = require('node:http');
const net = require('node:net');
const { WebSocketServer } = require('ws');

const PORT = Number.parseInt(process.env.SSH_WS_PORT, 10) || 2082;

const server = http.createServer((req, res) => {
  // Mode longgar HTTP polos (payload Injector gaya lama tanpa header Upgrade):
  // balas 101 palsu ala ws-stunnel, lalu teruskan stream mentah ke sshd.
  const upstream = net.connect(22, '127.0.0.1', () => {
    req.socket.write(
      'HTTP/1.1 101 Switching Protocols\r\n' +
      'Upgrade: websocket\r\n' +
      'Connection: Upgrade\r\n' +
      'Content-Length: 104857600000\r\n' +
      '\r\n',
    );
    upstream.pipe(req.socket);
    req.socket.pipe(upstream);
  });
  upstream.on('error', () => req.socket.destroy());
  req.socket.on('error', () => upstream.destroy());
});

const wss = new WebSocketServer({ noServer: true });

server.on('upgrade', (req, socket, head) => {
  // Mode longgar ala ws-stunnel (Blueblue): payload Injector/Custom hasil
  // copy-tempel sering tidak membawa Sec-WebSocket-Key. Balas 101 mentah
  // lalu teruskan stream TCP-nya apa adanya ke sshd lokal.
  if (!req.headers['sec-websocket-key']) {
    const upstream = net.connect(22, '127.0.0.1', () => {
      socket.write('HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n\r\n');
      if (head && head.length) upstream.write(head);
      upstream.pipe(socket);
      socket.pipe(upstream);
    });
    upstream.on('error', () => socket.destroy());
    socket.on('error', () => upstream.destroy());
    return;
  }

  wss.handleUpgrade(req, socket, head, (ws) => {
    const upstream = net.connect(22, '127.0.0.1', () => {
      if (head && head.length) upstream.write(head);
      ws.on('message', (data) => upstream.write(data));
      upstream.on('data', (data) => {
        if (ws.readyState === ws.OPEN) ws.send(data, { binary: true });
      });
    });

    ws.on('close', () => upstream.destroy());
    ws.on('error', () => upstream.destroy());
    upstream.on('close', () => {
      try { ws.close(); } catch { /* abaikan */ }
    });
    upstream.on('error', () => {
      try { ws.close(); } catch { /* abaikan */ }
    });
  });
});

server.listen(PORT, '0.0.0.0', () => {
  console.log(`[ssh-ws] listen ${PORT} -> 127.0.0.1:22`);
});
