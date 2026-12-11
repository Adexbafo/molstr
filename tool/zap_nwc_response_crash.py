#!/usr/bin/env python3
"""Linux test: fake NWC response, kill test worker, reopen real journal.

Run externally: python3 tool/zap_nwc_response_crash.py
Replies are signed in the same sender process with public disposable keys; no
independent wallet, production app recovery or real payment is involved.
"""

import json
import os
from pathlib import Path
import select
import shutil
import sys
import tempfile
import time

import zap_flutter_process_smoke as smoke
from zap_loopback_websocket_fixture import HoldingLoopbackRelay
from zap_nwc_subscribed_crash import _self_test_relay

WORKER = 'test/support/zap_real_reservation_crash_worker_test.dart'


def _read_fixture(path):
    raw = json.loads(path.read_text())
    if not isinstance(raw, dict):
        raise RuntimeError('invalid synthetic response fixture')
    return raw


def _expect_no_checkpoint(ipc):
    # A bounded negative observation, not proof of all possible scheduling.
    if select.select([ipc], [], [], 0.35)[0]:
        raise RuntimeError('worker exited or completed on an invalid reply')


def _wait_response_checkpoint(ipc):
    ipc.settimeout(12)
    data = b''
    while b'\n' not in data and len(data) < 128:
        chunk = ipc.recv(128 - len(data))
        if not chunk:
            raise RuntimeError('worker exited before the response checkpoint')
        data += chunk
    if data != b'ZAP_FAKE_RESPONSE_OBSERVED\n':
        raise RuntimeError('unexpected post-response checkpoint')


def main():
    if not sys.platform.startswith('linux'):
        raise RuntimeError('this experiment requires Linux')
    if not hasattr(os, 'pidfd_open') or not hasattr(smoke.signal, 'pidfd_send_signal'):
        raise RuntimeError('Python/Linux pidfd support is required')
    if shutil.which('flutter') is None or not (smoke.ROOT / WORKER).is_file():
        raise RuntimeError('flutter or the test worker is missing')
    _self_test_relay()
    with tempfile.TemporaryDirectory(prefix='molstr-nwc-response-') as temp:
        directory = Path(temp)
        os.chmod(directory, 0o700)
        relay = HoldingLoopbackRelay()
        try:
            env = {'MOLSTR_SLICE_DIR': str(directory),
                   'MOLSTR_SLICE_PORT': str(relay.port),
                   'MOLSTR_SLICE_BOUNDARY': 'response'}

            def release_and_wait(ipc):
                # This is still the PID-authenticated sender's IPC socket. The
                # fake replies were prepared in that same test process before
                # the real transport opened the loopback socket.
                ipc.sendall(b'\x01')
                if not relay.subscribed.wait(6):
                    raise TimeoutError('relay did not observe an NWC subscription')
                connections, requests, events = relay.snapshot()
                if connections != 1 or len(requests) != 1 or events != 0:
                    raise RuntimeError('unexpected relay activity before EOSE')
                request_id = (directory / 'expected-id').read_text()
                if (requests[0].get('#e') != [request_id] or
                        requests[0].get('kinds') != [23195]):
                    raise RuntimeError('subscription does not match signed request')
                relay.release_eose()
                if not relay.published.wait(6):
                    raise TimeoutError('relay did not observe a request EVENT')
                connections, requests, events = relay.snapshot()
                captured = relay.captured_events()
                if (connections != 1 or len(requests) != 1 or events != 1 or
                        len(captured) != 1):
                    raise RuntimeError('unexpected relay publication count')
                frame = captured[0]
                if (len(frame) != 2 or not isinstance(frame[1], dict) or
                        frame[1].get('id') != request_id):
                    raise RuntimeError('observed EVENT is not the reserved request')
                with (directory / 'observed-event.json').open('x') as output:
                    json.dump(frame[1], output, separators=(',', ':'))

                relay.send_fake_wallet_event(_read_fixture(directory / 'wrong-signer.json'))
                _expect_no_checkpoint(ipc)
                relay.send_fake_wallet_event(_read_fixture(directory / 'wrong-request.json'))
                _expect_no_checkpoint(ipc)
                relay.send_fake_wallet_event(_read_fixture(directory / 'fake-response.json'))
                # This marker is sent on the original authenticated IPC socket
                # only after the real NWC transport returns and the worker's
                # response/preimage checks pass. No response outcome is stored.
                _wait_response_checkpoint(ipc)
                # Supervisor immediately SIGKILLs the authenticated worker.

            sender = smoke.run_phase('sender', directory, worker=WORKER,
                                     extra_env=env,
                                     before_sender_kill=release_and_wait)
            observer = smoke.run_phase('observer', directory, worker=WORKER,
                                       extra_env=env, ack_observer=True)
            if sender == observer:
                raise RuntimeError('observer is not a fresh process')
            time.sleep(0.3)
            connections, requests, events = relay.snapshot()
            if connections != 1 or len(requests) != 1 or events != 1:
                raise RuntimeError('unexpected relay activity after worker kill')
        finally:
            relay.close()
    print('PASS: transport returned correlated signed fake response with matching preimage')
    print('PASS: fresh observer treats reservation as unknown and duplicate is blocked')
    print('Scope: fake reply generated inside test worker; no wallet or app recovery')


if __name__ == '__main__':
    try:
        main()
    except (OSError, ValueError, RuntimeError, TimeoutError) as error:
        print(f'FAIL: {error}', file=sys.stderr)
        sys.exit(1)
