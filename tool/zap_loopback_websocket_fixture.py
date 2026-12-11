"""Narrow Nostr WebSocket fixture for Linux subprocess tests, not a wallet.

It accepts masked, unfragmented WebSocket text frames and records REQ/EVENT.
It withholds EOSE unless explicitly released by the test. It binds only IPv4
loopback. It sends a test-provided wallet response only when explicitly asked.
It does not verify signatures, pay invoices, or model a complete relay or wallet.
"""

import base64
import hashlib
import json
import socket
import struct
import threading


class HoldingLoopbackRelay:
    def __init__(self):
        self.server = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        self.server.bind(('127.0.0.1', 0))
        self.server.listen(16)
        self.server.settimeout(0.1)
        self.port = self.server.getsockname()[1]
        self.stop = threading.Event()
        self.subscribed = threading.Event()
        self.published = threading.Event()
        self.lock = threading.Lock()
        self.connections = 0
        self.requests = []
        self.subscriptions = []
        self.events = []
        self.event_count = 0
        self.errors = []
        self.clients = set()
        self.threads = []
        self.thread = threading.Thread(target=self._accept, daemon=True)
        self.thread.start()

    def _accept(self):
        while not self.stop.is_set():
            try:
                client, _ = self.server.accept()
            except socket.timeout:
                continue
            except OSError as error:
                if not self.stop.is_set():
                    with self.lock:
                        self.errors.append(error)
                return
            client.settimeout(0.1)
            with self.lock:
                self.connections += 1
                self.clients.add(client)
            thread = threading.Thread(target=self._serve, args=(client,), daemon=True)
            self.threads.append(thread)
            thread.start()

    def _exact(self, client, size):
        output = bytearray()
        while len(output) < size and not self.stop.is_set():
            try:
                chunk = client.recv(size - len(output))
            except socket.timeout:
                continue
            if not chunk:
                if output:
                    raise ValueError('truncated WebSocket data')
                return None
            output.extend(chunk)
        return bytes(output) if len(output) == size else None

    def _require(self, client, size):
        data = self._exact(client, size)
        if data is None:
            raise EOFError()
        return data

    def _serve(self, client):
        try:
            header = bytearray()
            while not header.endswith(b'\r\n\r\n'):
                if len(header) >= 16384:
                    raise ValueError('oversized WebSocket handshake')
                header.extend(self._require(client, 1))
            lines = bytes(header).decode('ascii').split('\r\n')
            if not lines[0].startswith('GET '):
                raise ValueError('not a WebSocket GET request')
            headers = {}
            for line in lines[1:]:
                if line:
                    key, value = line.split(':', 1)
                    headers[key.strip().lower()] = value.strip()
            if headers.get('upgrade', '').lower() != 'websocket':
                raise ValueError('missing WebSocket upgrade')
            key = headers['sec-websocket-key']
            accept = base64.b64encode(hashlib.sha1(
                (key + '258EAFA5-E914-47DA-95CA-C5AB0DC85B11').encode('ascii')
            ).digest()).decode('ascii')
            client.sendall(('HTTP/1.1 101 Switching Protocols\r\n'
                            'Upgrade: websocket\r\nConnection: Upgrade\r\n'
                            f'Sec-WebSocket-Accept: {accept}\r\n\r\n').encode('ascii'))
            while not self.stop.is_set():
                first = self._exact(client, 2)
                if first is None:
                    return
                flags, length = first
                opcode = flags & 0x0f
                if flags & 0xf0 != 0x80 or not length & 0x80:
                    raise ValueError('unsupported WebSocket flags')
                length &= 0x7f
                if length == 126:
                    length = struct.unpack('!H', self._require(client, 2))[0]
                elif length == 127:
                    length = struct.unpack('!Q', self._require(client, 8))[0]
                if length > 65536:
                    raise ValueError('oversized WebSocket frame')
                mask = self._require(client, 4)
                encoded = self._require(client, length)
                body = bytes(b ^ mask[i % 4] for i, b in enumerate(encoded))
                if opcode == 8:
                    return
                if opcode == 9:
                    if length > 125:
                        raise ValueError('oversized ping')
                    client.sendall(bytes([0x8a, length]) + body)
                    continue
                if opcode == 10:
                    continue
                if opcode != 1:
                    raise ValueError('unsupported WebSocket opcode')
                message = json.loads(body.decode('utf8'))
                if not isinstance(message, list) or not message:
                    raise ValueError('invalid Nostr message')
                if message[0] == 'REQ':
                    if (len(message) != 3 or not isinstance(message[1], str) or
                            not isinstance(message[2], dict)):
                        raise ValueError('invalid REQ')
                    with self.lock:
                        self.requests.append(message[2])
                        self.subscriptions.append((client, message[1]))
                    self.subscribed.set()
                    # EOSE remains withheld until explicitly released.
                elif message[0] == 'EVENT':
                    with self.lock:
                        self.event_count += 1
                        self.events.append(message)
                    self.published.set()
                elif message[0] != 'CLOSE':
                    raise ValueError('unexpected Nostr message')
        except (EOFError, ConnectionResetError, BrokenPipeError):
            pass
        except Exception as error:
            # Any parser or I/O error makes the experiment fail, rather than
            # silently losing the thread that counts payment EVENT frames.
            if not self.stop.is_set():
                with self.lock:
                    self.errors.append(error)
        finally:
            with self.lock:
                self.clients.discard(client)
            client.close()

    def release_eose(self):
        with self.lock:
            subscriptions = list(self.subscriptions)
        if len(subscriptions) != 1:
            raise RuntimeError('expected exactly one loopback subscription')
        client, sub_id = subscriptions[0]
        payload = json.dumps(['EOSE', sub_id], separators=(',', ':')).encode('utf8')
        if len(payload) >= 126:
            raise RuntimeError('fixture subscription ID is too long')
        client.sendall(bytes([0x81, len(payload)]) + payload)

    def send_fake_wallet_event(self, event):
        # The caller supplies a synthetic, pre-signed fixture event. This relay
        # does not verify or produce signatures and cannot access real wallets.
        with self.lock:
            subscriptions = list(self.subscriptions)
        if len(subscriptions) != 1 or not isinstance(event, dict):
            raise RuntimeError('invalid fake-wallet fixture response')
        client, sub_id = subscriptions[0]
        payload = json.dumps(['EVENT', sub_id, event],
                             separators=(',', ':')).encode('utf8')
        length = len(payload)
        if length > 65536:
            raise RuntimeError('fake-wallet response is too large')
        if length < 126:
            header = bytes([0x81, length])
        elif length <= 65535:
            header = bytes([0x81, 126]) + struct.pack('!H', length)
        else:
            header = bytes([0x81, 127]) + struct.pack('!Q', length)
        client.sendall(header + payload)

    def captured_events(self):
        with self.lock:
            return list(self.events)

    def snapshot(self):
        with self.lock:
            if self.errors:
                raise RuntimeError('loopback WebSocket fixture failed') from self.errors[0]
            if not self.stop.is_set() and not self.thread.is_alive():
                raise RuntimeError('loopback WebSocket listener stopped unexpectedly')
            return self.connections, list(self.requests), self.event_count

    def close(self):
        self.stop.set()
        self.thread.join(timeout=2)
        self.server.close()
        with self.lock:
            clients = list(self.clients)
        for client in clients:
            try:
                client.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass
        for thread in self.threads:
            thread.join(timeout=2)
        if self.thread.is_alive() or any(t.is_alive() for t in self.threads):
            raise RuntimeError('loopback WebSocket fixture did not terminate')
