"""Publish a release APK to the public Supabase Storage bucket (`wowzee-bot`,
S3 protocol), in parts, plus the `latest.json` manifest phones read.

Why parts: Supabase's Free plan caps EVERY file at 50 MB; the universal APK
is ~216 MB, so a single object can never be stored there. The APK is split
into <=45 MiB parts under catalog/apps/build-<N>/, each verified after
upload, and only then is catalog/apps/latest.json (the one file phones poll)
replaced. A phone therefore never sees a manifest pointing at a half-uploaded
release. The app downloads the parts on one connection each, checks every
part's and the whole file's sha256, then installs (see
lib/services/app_update_service.dart). No device id is sent or stored
anywhere in this path.

Env (required; names kept from the old e2 setup, values are Supabase's):
  E2_ENDPOINT    e.g. https://<ref>.storage.supabase.co/storage/v1/s3
  E2_ACCESS_KEY  Supabase S3 access key id
  E2_SECRET      Supabase S3 secret access key
  E2_BUCKET      wowzee-bot
Optional:
  E2_REGION      default eu-west-1 (the current project's region)
  E2_PUBLIC_BASE e.g. https://<ref>.supabase.co/storage/v1/object/public/wowzee-bot

Usage:
  python3 scripts/ci/upload_apk_e2.py <apk_path> <version_code> <version_name> [commit]
"""
from __future__ import annotations

import datetime
import hashlib
import json
import os
import sys
import zipfile

PART_BYTES = 45 * 1024 * 1024  # under the Free plan's 50 MB per-file cap


def _has_arm64(path: str) -> bool:
    try:
        with zipfile.ZipFile(path) as z:
            return any(n.startswith("lib/arm64-v8a/libflutter.so") for n in z.namelist())
    except zipfile.BadZipFile:
        return False


def main() -> int:
    args = sys.argv[1:]
    if len(args) < 3:
        print(__doc__, file=sys.stderr)
        return 2
    path, code_s, name = args[0], args[1], args[2]
    commit = args[3] if len(args) > 3 else ""
    code = int(code_s)
    if not os.path.isfile(path):
        print(f"missing file: {path}", file=sys.stderr)
        return 1
    # Phones only ever get the universal build (an x86-only APK is "invalid").
    if not _has_arm64(path):
        print(f"refusing: {path} has no lib/arm64-v8a/libflutter.so", file=sys.stderr)
        return 1

    endpoint = os.environ.get("E2_ENDPOINT", "").rstrip("/")
    key_id = os.environ.get("E2_ACCESS_KEY", "")
    secret = os.environ.get("E2_SECRET", "")
    bucket = os.environ.get("E2_BUCKET", "")
    # Must match the project's region: Supabase's S3 gateway signs with SigV4,
    # which includes the region in the signing key. A stale region fails the
    # signature and the service reports it as a credentials problem -- which
    # is a long way from "this script's default is from the old project".
    # CI passes E2_REGION explicitly; this default is for hand runs.
    region = os.environ.get("E2_REGION", "") or "eu-west-1"
    public_base = os.environ.get("E2_PUBLIC_BASE", "").rstrip("/")
    if not all([endpoint, key_id, secret, bucket]):
        print("E2_ENDPOINT/ACCESS_KEY/SECRET/BUCKET required", file=sys.stderr)
        return 1

    import boto3
    from botocore.client import Config

    s3 = boto3.client(
        "s3",
        endpoint_url=endpoint,
        aws_access_key_id=key_id,
        aws_secret_access_key=secret,
        region_name=region,
        config=Config(signature_version="s3v4", s3={"addressing_style": "path"}),
    )

    whole = hashlib.sha256()
    size = os.path.getsize(path)
    prefix = f"catalog/apps/build-{code}"
    parts = []
    with open(path, "rb") as f:
        index = 0
        while True:
            chunk = f.read(PART_BYTES)
            if not chunk:
                break
            whole.update(chunk)
            key = f"{prefix}/part-{index:03d}"
            digest = hashlib.sha256(chunk).hexdigest()
            print(f"PUT s3://{bucket}/{key} ({len(chunk)} bytes)")
            s3.put_object(
                Bucket=bucket,
                Key=key,
                Body=chunk,
                ContentType="application/octet-stream",
            )
            head = s3.head_object(Bucket=bucket, Key=key)
            if int(head["ContentLength"]) != len(chunk):
                print(f"size mismatch after upload for {key}: {head['ContentLength']} != {len(chunk)}", file=sys.stderr)
                return 1
            parts.append({"key": key, "size": len(chunk), "sha256": digest})
            index += 1

    manifest = {
        "version_code": code,
        "version_name": name,
        "size": size,
        "sha256": whole.hexdigest(),
        "parts": parts,
        "commit": commit,
        "published_at": datetime.datetime.now(datetime.timezone.utc).isoformat(),
    }
    body = json.dumps(manifest, indent=2).encode()
    # Written last, and never cached: it is the switch that releases the build.
    s3.put_object(
        Bucket=bucket,
        Key="catalog/apps/latest.json",
        Body=body,
        ContentType="application/json",
        CacheControl="no-cache, max-age=0",
    )
    base = public_base or f"{endpoint}/{bucket}"
    print(f"✅ build {code}: {len(parts)} parts, sha256 {manifest['sha256']}")
    print(f"   manifest: {base}/catalog/apps/latest.json")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
