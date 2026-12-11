#!/usr/bin/env python3
"""Linux SIGKILL checks of the test-only guarded coordinator candidate.

Uses a surviving IPv4 loopback relay in the supervisor process and verified
pidfd worker kills at pre-send (after v3 journal reservation, before socket)
and post-send (after synchronous final gate and single request EVENT, with
wallet response withheld). No real wallet, live HTTP, app restart, settlement,
power-loss certification, or exactly-once claim.

Run from repository root: python3 tool/zap_guarded_candidate_crash.py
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

WORKER = 'test/support/zap_guarded_candidate_crash_worker_test.dart'


def _run_boundary(boundary):
    with tempfile.TemporaryDirectory(prefix=f'molstr-guarded-{boundary}-') as temp:
        directory = Path(temp)
        os.chmod(directory, 0o700)
        relay = HoldingLoopbackRelay()
        try:
            env = {
                'MOLSTR_CANDIDATE_DIR': str(directory),
                'MOLSTR_CANDIDATE_BOUNDARY': boundary,
                'MOLSTR_CANDIDATE_PORT': str(relay.port),
            }

            def before_kill(ipc):
                connections, requests, events = relay.snapshot()
                if connections != 0 or requests or events != 0:
                    raise RuntimeError('unexpected relay connection before reservation release')
                if boundary == 'pre':
                    return
                ipc.sendall(b'\x01')
                if not relay.subscribed.wait(6):
                    raise TimeoutError('surviving relay did not observe candidate subscription')
                connections, requests, events = relay.snapshot()
                if connections != 1 or len(requests) != 1 or events != 0:
                    raise RuntimeError('unexpected relay state before EOSE')
                expected_id = (directory / 'expected-id').read_text()
                if (requests[0].get('#e') != [expected_id] or
                        requests[0].get('kinds') != [23195]):
                    raise RuntimeError('subscription filter did not match reserved request')
                relay.release_eose()
                if not relay.published.wait(6):
                    raise TimeoutError('surviving relay did not observe candidate publication')
                connections, requests, events = relay.snapshot()
                captured = relay.captured_events()
                if (connections != 1 or len(requests) != 1 or events != 1 or
                        len(captured) != 1):
                    raise RuntimeError('unexpected candidate publication count')
                frame = captured[0]
                if (len(frame) != 2 or not isinstance(frame[1], dict) or
                        frame[1].get('id') != expected_id):
                    raise RuntimeError('published EVENT did not match reserved request ID')
                with (directory / 'observed-event.json').open('x') as output:
                    json.dump(frame[1], output, separators=(',', ':'))

            sender = smoke.run_phase(
                'sender',
                directory,
                worker=WORKER,
                extra_env=env,
                before_sender_kill=before_kill,
            )
            observer = smoke.run_phase(
                'observer',
                directory,
                worker=WORKER,
                extra_env=env,
                ack_observer=True,
            )
            if sender == observer:
                raise RuntimeError('observer was not a fresh process')
            time.sleep(0.3)
            connections, requests, events = relay.snapshot()
            if boundary == 'pre':
                if connections != 0 or requests or events != 0:
                    raise RuntimeError('unexpected relay activity across pre-send crash/observer')
            else:
                if connections != 1 or len(requests) != 1 or events != 1:
                    raise RuntimeError('unexpected relay activity across post-send crash/observer')
        finally:
            relay.close()
    print(f'PASS: candidate {boundary} boundary survived SIGKILL; unknown preserved and duplicate blocked')


def main():
    if not sys.platform.startswith('linux'):
        raise RuntimeError('this experiment requires Linux')
    if not hasattr(os, 'pidfd_open') or not hasattr(smoke.signal, 'pidfd_send_signal'):
        raise RuntimeError('Python/Linux pidfd support is required')
    if shutil.which('flutter') is None or not (smoke.ROOT / WORKER).is_file():
        raise RuntimeError('flutter or candidate worker is missing')
    _self_test_relay()
    _run_boundary('pre')
    _run_boundary('post')
    print('Scope: surviving loopback relay and synthetic fixtures only; no real wallet or app recovery')


if __name__ == '__main__':
    try:
        main()
    except (OSError, ValueError, RuntimeError, TimeoutError) as error:
        print(f'FAIL: {error}', file=sys.stderr)
        sys.exit(1)
