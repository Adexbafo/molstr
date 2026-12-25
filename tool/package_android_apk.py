#!/usr/bin/env python3
"""Inspect a locally built APK before exporting it. Never reads signing secrets.

Requires Android SDK apkanalyzer and apksigner on PATH (or explicit paths).
Release export requires an independently recorded certificate SHA-256 pin.
This is an artifact guard, not proof of reproducibility or device compatibility.
"""
import argparse
import hashlib
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET

PACKAGES = {"debug": "com.rizful.molstr.debug", "profile": "com.rizful.molstr.profile", "release": "com.rizful.molstr"}
LABELS = {"debug": "MolStr Dev", "profile": "MolStr Profile", "release": "MolStr"}
ANDROID = "{http://schemas.android.com/apk/res/android}"


def run(args, cwd=None):
    completed = subprocess.run(args, cwd=cwd, capture_output=True, text=True, timeout=120)
    if completed.returncode:
        # Do not echo arbitrary external tool diagnostics into artifact metadata.
        raise ValueError(f"{Path(str(args[0])).name} failed; no artifact exported.")
    return completed.stdout


def fingerprint(value):
    normalized = value.replace(":", "").strip().lower()
    if not re.fullmatch(r"[0-9a-f]{64}", normalized):
        raise ValueError("Expected a 64-hex SHA-256 certificate fingerprint.")
    return normalized


def inspect_manifest(raw, mode):
    root = ET.fromstring(raw)
    app = root.find("application")
    if root.tag != "manifest" or root.get("package") != PACKAGES[mode] or app is None:
        raise ValueError("APK package ID does not match the requested channel.")
    if app.get(ANDROID + "label") != LABELS[mode]:
        raise ValueError("APK label does not match the requested channel (must be a literal resolved label).")
    debug = app.get(ANDROID + "debuggable", "false")
    if debug not in ("true", "false") or (mode == "release" and debug != "false") or (mode == "debug" and debug != "true"):
        raise ValueError("APK debuggable flag does not match the channel.")
    name, code = root.get(ANDROID + "versionName", ""), root.get(ANDROID + "versionCode", "")
    if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z.-]+)?", name) or not re.fullmatch(r"[1-9][0-9]{0,9}", code):
        raise ValueError("Unsupported APK version metadata.")
    if not 101 <= int(code) <= 2099999999:
        raise ValueError("APK version code is outside the project bounds.")
    return {"package_id": PACKAGES[mode], "label": LABELS[mode], "debuggable": debug == "true", "version": name, "build": int(code)}


def inspect_signature(raw, mode, expected=None):
    digests = re.findall(r"^Signer #[0-9]+ certificate SHA-256 digest:\s*([0-9a-fA-F:]+)\s*$", raw, re.MULTILINE)
    if len(digests) != 1:
        raise ValueError("Exactly one verified APK signer is required by this helper.")
    actual = fingerprint(digests[0])
    if mode == "release":
        if not expected:
            raise ValueError("Release export requires --expected-cert-sha256 from your independently recorded release certificate.")
        if re.search(r"^Signer #[0-9]+ certificate DN:.*CN\s*=\s*Android Debug(?:\s*[,\r\n]|\s*$)", raw, re.MULTILINE | re.IGNORECASE):
            raise ValueError("Refusing an Android Debug certificate for release export.")
    if expected and actual != fingerprint(expected):
        raise ValueError("APK signing certificate does not match the expected pin.")
    return actual


def clean_checkout_commit(root):
    if run(["git", "status", "--porcelain"], root).strip():
        raise ValueError("Commit/review source changes first; refusing a dirty checkout.")
    commit = run(["git", "rev-parse", "HEAD"], root).strip()
    if not re.fullmatch(r"[0-9a-f]{40,64}", commit):
        raise ValueError("Cannot identify source commit.")
    return commit


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--mode", choices=PACKAGES, required=True)
    parser.add_argument("--apk", type=Path, required=True)
    parser.add_argument("--output-dir", type=Path, required=True)
    parser.add_argument("--expected-cert-sha256")
    parser.add_argument("--apkanalyzer", default="apkanalyzer")
    parser.add_argument("--apksigner", default="apksigner")
    args = parser.parse_args(argv)
    root = Path(__file__).resolve().parent.parent
    if args.mode == "release" and not args.expected_cert_sha256:
        raise ValueError("Release export requires --expected-cert-sha256. Do not infer trust from the APK being checked.")
    if args.expected_cert_sha256:
        fingerprint(args.expected_cert_sha256)
    commit = clean_checkout_commit(root)
    if not args.apk.is_file():
        raise ValueError("APK file not found.")
    args.output_dir.mkdir(parents=True, exist_ok=True)
    # Inspect a private snapshot, so an APK rebuild cannot change exported bytes
    # between signature verification, hashing and copy. Never overwrite an export.
    with tempfile.TemporaryDirectory(prefix=".molstr-apk-", dir=args.output_dir) as temp:
        snapshot = Path(temp) / "input.apk"
        shutil.copyfile(args.apk, snapshot)
        metadata = inspect_manifest(run([args.apkanalyzer, "manifest", "print", str(snapshot)]), args.mode)
        cert = inspect_signature(run([args.apksigner, "verify", "--verbose", "--print-certs", str(snapshot)]), args.mode, args.expected_cert_sha256)
        hasher = hashlib.sha256()
        with snapshot.open("rb") as data:
            for chunk in iter(lambda: data.read(1024 * 1024), b""):
                hasher.update(chunk)
        digest = hasher.hexdigest()
        # Inspection tools can take time. Do not publish a stale checkout label
        # if source changed during inspection; this is still not build attestation.
        if clean_checkout_commit(root) != commit:
            raise ValueError("Source commit changed during inspection; no artifact exported.")
        folder = args.output_dir / f"MolStr-{metadata['version']}+{metadata['build']}-{args.mode}-{commit[:12]}-{digest[:12]}"
        folder.mkdir()  # Fail if an export already exists; never overwrite it.
        try:
            target = folder / (folder.name + ".apk")
            shutil.copyfile(snapshot, target)
            metadata.update(channel=args.mode, source_commit=commit, apk_sha256=digest, signing_certificate_sha256=cert,
                            provenance="Reported checkout commit; not a reproducible-build or APK-source attestation.")
            (folder / "artifact.json").write_text(json.dumps(metadata, indent=2) + "\n")
            (folder / "SHA256SUMS").write_text(f"{digest}  {target.name}\n")
        except Exception:
            shutil.rmtree(folder)
            raise
    print(f"Verified/exported: {target}\nPackage: {metadata['package_id']}\nCertificate SHA-256: {cert}")
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (ValueError, OSError, subprocess.SubprocessError, ET.ParseError) as error:
        print(f"STOP: {error}", file=sys.stderr)
        sys.exit(1)
