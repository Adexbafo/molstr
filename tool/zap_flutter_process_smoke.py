#!/usr/bin/env python3
"""Linux-only Flutter worker SIGKILL/observer smoke test; no payment APIs.

Run externally from the repository root: python3 tool/zap_flutter_process_smoke.py
Needs flutter on PATH, Python 3.9+ with pidfd support, and Linux pidfds.
"""

import json
import os
from pathlib import Path
import secrets
import select
import shutil
import signal
import socket
import struct
import subprocess
import sys
import tempfile
import threading
import time

ROOT = Path(__file__).resolve().parent.parent
WORKER = 'test/support/zap_flutter_process_smoke_worker_test.dart'
START_TIMEOUT = 180
EXIT_TIMEOUT = 60

# This wrapper remains a live session/group leader until the supervisor kills
# its group. Consequently cleanup never signals a recycled process-group ID.
WRAPPER = r'''
import os, pathlib, signal, subprocess
result = subprocess.run(['flutter', 'test', '--no-pub', '--reporter', 'expanded',
                         os.environ['MOLSTR_SMOKE_WORKER']])
pathlib.Path(os.environ['MOLSTR_SMOKE_STATUS']).write_text(str(result.returncode))
while True:
    signal.pause()
'''


def proc_info(pid):
    # Linux /proc stat: after the final ')' come state, ppid, pgrp, session.
    value = Path(f'/proc/{pid}/stat').read_text()
    fields = value[value.rfind(')') + 2:].split()
    return fields[0], int(fields[1]), int(fields[2]), int(fields[3]), int(fields[19])


def is_descendant(pid, ancestor):
    seen = set()
    while pid > 1 and pid not in seen:
        if pid == ancestor:
            return True
        seen.add(pid)
        _, pid, _, _, _ = proc_info(pid)
    return False


def live_group_members(group):
    members = []
    for entry in Path('/proc').iterdir():
        if not entry.name.isdecimal():
            continue
        try:
            state, _, pgrp, session, _ = proc_info(int(entry.name))
            if pgrp == group and session == group and state != 'Z':
                members.append(int(entry.name))
        except (FileNotFoundError, ProcessLookupError, PermissionError):
            pass
    return members


def wait_for_group_exit(group):
    deadline = time.monotonic() + 15
    while time.monotonic() < deadline:
        if not live_group_members(group):
            return
        time.sleep(0.05)
    raise RuntimeError('owned process group did not terminate')


def wait_for_status(path, wrapper, seconds):
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        if path.exists():
            content = path.read_text().strip()
            if content:
                return int(content)
        if wrapper.poll() is not None:
            raise RuntimeError('session wrapper exited before Flutter status')
        time.sleep(0.05)
    raise TimeoutError('Flutter launcher did not exit within the deadline')


def run_phase(phase, directory, *, worker=WORKER, extra_env=None,
              ack_observer=False, before_sender_kill=None):
    token = secrets.token_hex(32)
    endpoint = str(directory / f'{phase}.sock')
    status = directory / f'{phase}.status'
    env = os.environ.copy()
    env.update(extra_env or {})
    env.update(MOLSTR_SMOKE_SOCKET=endpoint, MOLSTR_SMOKE_TOKEN=token,
               MOLSTR_SMOKE_PHASE=phase, MOLSTR_SMOKE_STATUS=str(status),
               MOLSTR_SMOKE_WORKER=worker)
    server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    wrapper = None
    connection = None
    pidfd = None
    lines = []
    log_thread = None
    try:
        server.bind(endpoint)
        os.chmod(endpoint, 0o600)
        server.listen(1)
        server.settimeout(0.25)
        wrapper = subprocess.Popen([sys.executable, '-c', WRAPPER], cwd=ROOT,
                                   env=env, start_new_session=True,
                                   stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                   stderr=subprocess.STDOUT, text=True,
                                   errors='replace', bufsize=1)

        def drain():
            for line in wrapper.stdout:
                # A fixed bounded tail is only shown on failure. Smoke logs do
                # not contain wallet data, tokens or other user information.
                lines.append(line.rstrip()[:1000])
                if len(lines) > 60:
                    del lines[0]

        log_thread = threading.Thread(target=drain, daemon=True)
        log_thread.start()
        deadline = time.monotonic() + START_TIMEOUT
        while True:
            if wrapper.poll() is not None:
                raise RuntimeError('session wrapper exited before worker handshake')
            if status.exists():
                raise RuntimeError('Flutter exited before worker handshake')
            if time.monotonic() >= deadline:
                raise TimeoutError('worker handshake did not arrive within the deadline')
            try:
                connection, _ = server.accept()
                break
            except socket.timeout:
                pass
        connection.settimeout(15)
        peer_pid, peer_uid, _ = struct.unpack(
            '3i', connection.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, 12))
        if peer_uid != os.getuid() or not is_descendant(peer_pid, wrapper.pid):
            raise RuntimeError('IPC peer is not an owned launcher descendant')
        state, _, group, session, start = proc_info(peer_pid)
        if state == 'Z' or group != wrapper.pid or session != wrapper.pid:
            raise RuntimeError('worker is not alive in the owned process group')
        if Path(os.readlink(f'/proc/{peer_pid}/exe')).name != 'flutter_tester':
            raise RuntimeError('IPC peer is not the flutter_tester executable')
        pidfd = os.pidfd_open(peer_pid)
        if proc_info(peer_pid)[4] != start:
            raise RuntimeError('worker identity changed during pidfd acquisition')
        data = b''
        while b'\n' not in data and len(data) < 2048:
            chunk = connection.recv(2048 - len(data))
            if not chunk:
                raise RuntimeError('worker closed IPC before handshake')
            data += chunk
        message = json.loads(data.split(b'\n', 1)[0])
        if message != {'token': token, 'phase': phase, 'pid': peer_pid}:
            raise RuntimeError('worker handshake did not match the IPC peer')
        if phase == 'sender':
            # The sender must still own an open connection when we signal it.
            # MSG_PEEK observes closure without consuming protocol data.
            connection.setblocking(False)
            try:
                extra = connection.recv(1, socket.MSG_PEEK)
            except BlockingIOError:
                extra = None
            finally:
                connection.settimeout(15)
            if extra is not None:
                raise RuntimeError('sender IPC closed or sent unexpected data')
            if before_sender_kill is not None:
                before_sender_kill(connection)
            signal.pidfd_send_signal(pidfd, signal.SIGKILL)
            poller = select.poll()
            poller.register(pidfd, select.POLLIN)
            if not poller.poll(15000):
                raise TimeoutError('worker did not terminate after SIGKILL')
            result = wait_for_status(status, wrapper, EXIT_TIMEOUT)
            if result == 0:
                raise RuntimeError('Flutter reported success after its worker was killed')
            print('PASS: verified flutter_tester worker killed; launcher reported failure')
        else:
            if ack_observer:
                connection.sendall(b'\x01')
            result = wait_for_status(status, wrapper, EXIT_TIMEOUT)
            if result != 0:
                raise RuntimeError(f'observer Flutter test failed (exit {result})')
            print('PASS: fresh flutter_tester observer completed successfully')
        return peer_pid, start
    except Exception:
        if lines:
            print('Flutter output (last lines):', file=sys.stderr)
            for line in lines:
                print(line, file=sys.stderr)
        raise
    finally:
        if connection:
            connection.close()
        server.close()
        if pidfd is not None:
            os.close(pidfd)
        # The still-live wrapper owns this session, so killpg cannot target a
        # recycled group. If it is already dead, refuse an unverified kill.
        if wrapper is not None and wrapper.poll() is None:
            os.killpg(wrapper.pid, signal.SIGKILL)
            wrapper.wait(timeout=15)
            wait_for_group_exit(wrapper.pid)
        if log_thread:
            log_thread.join(timeout=5)


def main():
    if not sys.platform.startswith('linux'):
        raise RuntimeError('this smoke test requires Linux')
    if not hasattr(os, 'pidfd_open') or not hasattr(signal, 'pidfd_send_signal'):
        raise RuntimeError('Python/Linux pidfd support is required')
    if shutil.which('flutter') is None:
        raise RuntimeError('flutter must be on PATH')
    if not (ROOT / WORKER).is_file():
        raise RuntimeError('smoke worker is missing')
    with tempfile.TemporaryDirectory(prefix='molstr-flutter-smoke-') as temp:
        directory = Path(temp)
        os.chmod(directory, 0o700)
        sender = run_phase('sender', directory)
        observer = run_phase('observer', directory)
        if sender == observer:
            raise RuntimeError('observer is not a fresh process')
    print('PASS: process-control smoke test (no journal, relay, or payment)')


if __name__ == '__main__':
    try:
        main()
    except (OSError, ValueError, RuntimeError, TimeoutError) as error:
        print(f'FAIL: {error}', file=sys.stderr)
        sys.exit(1)
