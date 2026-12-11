#!/usr/bin/env python3
"""Linux test: observe one real NWC request, kill worker, reopen journal.

Run externally: python3 tool/zap_nwc_published_crash.py
The relay and keys are synthetic; the invoice is not a valid BOLT11 invoice.
There is no wallet response, real wallet, app restart, or settlement claim.
"""

import json
import os
from pathlib import Path
import shutil
import sys
import tempfile
import time

import zap_flutter_process_smoke as smoke
from zap_loopback_websocket_fixture import HoldingLoopbackRelay
from zap_nwc_subscribed_crash import _self_test_relay

WORKER = 'test/support/zap_real_reservation_crash_worker_test.dart'


def main():
    if not sys.platform.startswith('linux'):
        raise RuntimeError('this experiment requires Linux')
    if not hasattr(os, 'pidfd_open') or not hasattr(smoke.signal, 'pidfd_send_signal'):
        raise RuntimeError('Python/Linux pidfd support is required')
    if shutil.which('flutter') is None or not (smoke.ROOT / WORKER).is_file():
        raise RuntimeError('flutter or the test worker is missing')
    _self_test_relay()
    with tempfile.TemporaryDirectory(prefix='molstr-nwc-published-') as temp:
        directory = Path(temp)
        os.chmod(directory, 0o700)
        relay = HoldingLoopbackRelay()
        try:
            env = {'MOLSTR_SLICE_DIR': str(directory),
                   'MOLSTR_SLICE_PORT': str(relay.port),
                   'MOLSTR_SLICE_BOUNDARY': 'published'}

            def release_and_wait(ipc):
                # Sender identity was authenticated while beforePublish was held.
                # The relay stays alive and never sends any wallet response.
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
                # The fresh Flutter worker validates the signature, correlation
                # and synthetic encrypted body using the real Dart APIs. This
                # private file is disposable and never printed in normal logs.
                with (directory / 'observed-event.json').open('x') as output:
                    json.dump(frame[1], output, separators=(',', ':'))
                # Return immediately: supervisor SIGKILLs the verified worker.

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
    print('PASS: relay observed exactly one request EVENT; response withheld')
    print('PASS: captured request verified against reservation; duplicate probe blocked')
    print('Scope: synthetic relay only; no wallet settlement or app recovery')


if __name__ == '__main__':
    try:
        main()
    except (OSError, ValueError, RuntimeError, TimeoutError) as error:
        print(f'FAIL: {error}', file=sys.stderr)
        sys.exit(1)
