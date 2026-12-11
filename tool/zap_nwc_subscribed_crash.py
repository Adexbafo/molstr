#!/usr/bin/env python3
"""Linux test: real NWC subscription, killed worker, real journal reopen.

Run externally: python3 tool/zap_nwc_subscribed_crash.py
Uses only disposable keys and an invalid invoice; no real wallet or app restart.
"""

import base64
import hashlib
import json
import os
from pathlib import Path
import shutil
import select
import socket
import sys
import tempfile
import time

import zap_flutter_process_smoke as smoke
from zap_loopback_websocket_fixture import HoldingLoopbackRelay

WORKER = 'test/support/zap_real_reservation_crash_worker_test.dart'


def _self_test_relay():
    """A separate fixture proves it recognizes both REQ and forbidden EVENT."""
    relay = HoldingLoopbackRelay()
    try:
        with socket.create_connection(('127.0.0.1', relay.port), timeout=2) as client:
            client.settimeout(2)
            key = base64.b64encode(b'test-fixture-key').decode('ascii')
            client.sendall(('GET / HTTP/1.1\r\nHost: 127.0.0.1\r\n'
                            'Upgrade: websocket\r\nConnection: Upgrade\r\n'
                            f'Sec-WebSocket-Key: {key}\r\n'
                            'Sec-WebSocket-Version: 13\r\n\r\n').encode('ascii'))
            response = b''
            while b'\r\n\r\n' not in response and len(response) < 16384:
                chunk = client.recv(4096)
                if not chunk:
                    raise RuntimeError('fixture closed the handshake')
                response += chunk
            accept = base64.b64encode(hashlib.sha1(
                (key + '258EAFA5-E914-47DA-95CA-C5AB0DC85B11').encode('ascii')
            ).digest())
            if b'101 Switching Protocols' not in response or accept not in response:
                raise RuntimeError('fixture WebSocket handshake self-test failed')
            for message in [['REQ', 'fixture', {'kinds': [23195]}],
                            ['EVENT', {'test_only': True}]]:
                payload = json.dumps(message).encode('utf8')
                if len(payload) >= 126:
                    raise RuntimeError('invalid self-test frame')
                mask = b'\x01\x02\x03\x04'
                masked = bytes(b ^ mask[i % 4] for i, b in enumerate(payload))
                client.sendall(bytes([0x81, 0x80 | len(payload)]) + mask + masked)
            if not relay.subscribed.wait(2):
                raise RuntimeError('fixture did not observe self-test REQ')
            deadline = time.monotonic() + 2
            while time.monotonic() < deadline:
                connections, reqs, events = relay.snapshot()
                if (connections, len(reqs), events) == (1, 1, 1):
                    break
                time.sleep(0.02)
            else:
                raise RuntimeError('fixture failed to count self-test EVENT')
            # This fixture must leave the subscription pending, not send EOSE.
            if select.select([client], [], [], 0.2)[0]:
                raise RuntimeError('fixture unexpectedly sent data or closed')
    finally:
        relay.close()


def main():
    if not sys.platform.startswith('linux'):
        raise RuntimeError('this experiment requires Linux')
    if not hasattr(os, 'pidfd_open') or not hasattr(smoke.signal, 'pidfd_send_signal'):
        raise RuntimeError('Python/Linux pidfd support is required')
    if shutil.which('flutter') is None or not (smoke.ROOT / WORKER).is_file():
        raise RuntimeError('flutter or the test worker is missing')
    _self_test_relay()
    with tempfile.TemporaryDirectory(prefix='molstr-nwc-subscribe-') as temp:
        directory = Path(temp)
        os.chmod(directory, 0o700)
        relay = HoldingLoopbackRelay()
        try:
            env = {'MOLSTR_SLICE_DIR': str(directory),
                   'MOLSTR_SLICE_PORT': str(relay.port),
                   'MOLSTR_SLICE_BOUNDARY': 'subscribed'}

            def release_and_wait(ipc):
                # The sender PID has already been authenticated. Allow its real
                # reservation callback to return and wait for the actual REQ.
                ipc.sendall(b'\x01')
                if not relay.subscribed.wait(6):
                    raise TimeoutError('relay did not observe an NWC subscription')
                connections, requests, events = relay.snapshot()
                if connections != 1 or len(requests) != 1 or events != 0:
                    raise RuntimeError('unexpected relay activity before worker kill')
                request_id = (directory / 'expected-id').read_text()
                if (requests[0].get('#e') != [request_id] or
                        requests[0].get('kinds') != [23195]):
                    raise RuntimeError('subscription does not match signed request')
                # The relay has not sent EOSE. Return immediately: the real
                # transport has an eight-second subscription timeout.

            sender = smoke.run_phase('sender', directory, worker=WORKER,
                                     extra_env=env,
                                     before_sender_kill=release_and_wait)
            observer = smoke.run_phase('observer', directory, worker=WORKER,
                                       extra_env=env, ack_observer=True)
            if sender == observer:
                raise RuntimeError('observer is not a fresh process')
            # Relay remains alive through the observer and a bounded quiet wait.
            time.sleep(0.3)
            connections, requests, events = relay.snapshot()
            if connections != 1 or len(requests) != 1 or events != 0:
                raise RuntimeError('unexpected relay activity after worker kill')
        finally:
            relay.close()
    print('PASS: real NWC subscription observed; EOSE withheld; no payment EVENT')
    print('PASS: reservation and request ID survived; duplicate probe blocked')
    print('Scope: test workers and loopback relay only; no wallet or app recovery')


if __name__ == '__main__':
    try:
        main()
    except (OSError, ValueError, RuntimeError, TimeoutError) as error:
        print(f'FAIL: {error}', file=sys.stderr)
        sys.exit(1)
