#!/usr/bin/env python3
"""Linux-only real-journal/NWC pre-connection crash experiment.

Run externally: python3 tool/zap_real_reservation_crash.py
Depends on the previously delivered process-smoke supervisor. No real wallet,
valid invoice, production recovery path, or external relay is used.
"""

import os
from pathlib import Path
import shutil
import socket
import sys
import tempfile
import threading
import time

import zap_flutter_process_smoke as smoke

WORKER = 'test/support/zap_real_reservation_crash_worker_test.dart'


class LoopbackConnectionTrap:
    """A TCP listener, not a functional WebSocket relay or fake wallet.

    It counts and immediately closes every accepted connection. This is enough
    to fail this pre-connection experiment if NWC reaches its loopback target;
    it cannot test NWC event publication, a wallet response, or transport I/O.
    """

    def __init__(self):
        self.server = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        self.server.bind(('127.0.0.1', 0))
        self.server.listen(32)
        self.server.settimeout(0.1)
        self.port = self.server.getsockname()[1]
        self.count = 0
        self.error = None
        self.stop = threading.Event()
        self.thread = threading.Thread(target=self._run, daemon=True)
        self.thread.start()

    def _run(self):
        while not self.stop.is_set():
            try:
                connection, _ = self.server.accept()
            except socket.timeout:
                continue
            except OSError as error:
                if not self.stop.is_set():
                    self.error = error
                return
            self.count += 1
            connection.close()

    def assert_one_test_connection(self):
        deadline = time.monotonic() + 2
        while self.count < 1 and time.monotonic() < deadline:
            if self.error is not None:
                raise RuntimeError('loopback connection trap failed') from self.error
            time.sleep(0.02)
        if self.count != 1:
            raise RuntimeError('loopback trap positive control failed')

    def assert_no_connections(self):
        # Bounded quiet window while the listener remains alive.
        time.sleep(0.3)
        if self.error is not None:
            raise RuntimeError('loopback connection trap failed') from self.error
        if self.count != 0:
            raise RuntimeError('NWC reached the loopback connection trap')

    def close(self):
        self.stop.set()
        self.thread.join(timeout=2)
        self.server.close()
        if self.thread.is_alive():
            raise RuntimeError('loopback trap did not terminate')


def main():
    if not sys.platform.startswith('linux'):
        raise RuntimeError('this experiment requires Linux')
    if not hasattr(os, 'pidfd_open') or not hasattr(smoke.signal, 'pidfd_send_signal'):
        raise RuntimeError('Python/Linux pidfd support is required')
    if shutil.which('flutter') is None:
        raise RuntimeError('flutter must be on PATH')
    if not (smoke.ROOT / WORKER).is_file():
        raise RuntimeError('real reservation worker is missing')
    # Positive control: confirm the trap counts an actual loopback connection.
    control = LoopbackConnectionTrap()
    try:
        with socket.create_connection(('127.0.0.1', control.port), timeout=2):
            control.assert_one_test_connection()
    finally:
        control.close()
    with tempfile.TemporaryDirectory(prefix='molstr-real-reserve-') as temp:
        directory = Path(temp)
        os.chmod(directory, 0o700)
        trap = LoopbackConnectionTrap()
        try:
            env = {'MOLSTR_SLICE_DIR': str(directory),
                   'MOLSTR_SLICE_PORT': str(trap.port),
                   'MOLSTR_SLICE_BOUNDARY': 'reserved'}
            sender = smoke.run_phase('sender', directory, worker=WORKER,
                                     extra_env=env)
            trap.assert_no_connections()
            observer = smoke.run_phase('observer', directory, worker=WORKER,
                                       extra_env=env, ack_observer=True)
            if sender == observer:
                raise RuntimeError('observer is not a fresh process')
            trap.assert_no_connections()
        finally:
            trap.close()
    print('PASS: real reservation and request ID survived worker SIGKILL')
    print('PASS: explicit guarded duplicate probe refused; zero loopback connections')
    print('Scope: test worker and TCP trap only; no real wallet or app recovery')


if __name__ == '__main__':
    try:
        main()
    except (OSError, ValueError, RuntimeError, TimeoutError) as error:
        print(f'FAIL: {error}', file=sys.stderr)
        sys.exit(1)
