#!/usr/bin/env python3
"""Play-on-display diagnostic harness.

Built to settle three failures that keep recurring, by measuring them rather
than inferring them from a red banner:

  1. "the phone can't reach the display"     -> layered reachability, so the
     answer is a layer (no route / port shut / app not answering), not a guess.
  2. "the % never moves, then it just plays" -> buffer_pct sampled from the
     surface the PHONE actually reads, so we can tell "never reported" from
     "reported as zero".
  3. "video lags, audio runs ahead"          -> A/V drift measured against the
     wall clock, with decode counters when the cache proxy is up.

Three surfaces get polled, each independently. A dead one never blanks the
others — that was the flaw in the first harness, and it cost two field runs.

  SENDER    phone  :8440 /api/v1/stream/stats    bytes the phone has served
  DISPLAY   kiosk  :8440 /api/v1/display/status  stage, buffer_pct, playhead
            ^ the one the phone itself trusts. If this says 'buffering' the
              phone shows "the TV did not start playback", whatever the TV is
              really doing.
  CACHE     kiosk  :8441 /status                 prefill, decode, drops
            ^ exists ONLY during a cache-mode session. Absent on direct play,
              which is normal and is reported as such, not as a fault.

Every run writes a JSONL timeline and ends with a verdict naming the failure
class, so runs are comparable across sprints instead of being read off a
screenshot.

Usage:
  python3 stream_monitor.py --kiosk 192.168.0.117
  python3 stream_monitor.py --discover            # sweep the local /24
  python3 stream_monitor.py --kiosk <ip> --seconds 120 --out run.jsonl

Pure stdlib. Ctrl-C stops early and still prints the verdict.
"""
from __future__ import annotations

import argparse
import ipaddress
import json
import os
import re
import socket
import subprocess
import sys
import time
import urllib.error
import urllib.request
from datetime import datetime

PHONE_PORT = 8440
KIOSK_PORT = 8440          # display status rides the micro-server
CACHE_PORT = 8441          # cache proxy, cache-mode only

STALL_SECONDS = 20.0       # no byte movement and not playing -> stalled
DRIFT_WARN_MS = 400        # playhead vs wall clock before we call it drift


# ── plumbing ────────────────────────────────────────────────────────────────

def now() -> str:
    return datetime.now().strftime("%H:%M:%S")


def get_json(url: str, timeout: float = 2.5):
    """Returns (data, None) or (None, short_reason)."""
    try:
        with urllib.request.urlopen(url, timeout=timeout) as r:
            return json.loads(r.read().decode("utf-8")), None
    except urllib.error.HTTPError as e:
        return None, f"HTTP {e.code}"
    except urllib.error.URLError as e:
        return None, _why(e.reason)
    except socket.timeout:
        return None, "timed out"
    except Exception as e:  # noqa: BLE001 - a dead endpoint is a valid signal
        return None, type(e).__name__


def _why(reason) -> str:
    """Turn a socket error into the thing an operator should act on."""
    text = str(reason)
    errno = getattr(reason, "errno", None)
    if errno == 111 or "refused" in text.lower():
        return "port closed"
    if errno == 113 or errno == 101 or "unreachable" in text.lower():
        return "no route"
    if errno == -2 or errno == -3 or "name or service" in text.lower() \
            or "no address associated" in text.lower():
        return "bad address"
    if "timed out" in text.lower():
        return "timed out"
    return text[:40]


def mb(n) -> str:
    try:
        return f"{int(n) / (1024 * 1024):.1f}MB"
    except Exception:
        return "?"


def valid_ip(s: str) -> bool:
    try:
        ipaddress.IPv4Address(s)
        return True
    except Exception:
        return False


# ── reachability ────────────────────────────────────────────────────────────

def tcp_open(host: str, port: int, timeout: float = 1.5) -> tuple[bool, str]:
    s = socket.socket()
    s.settimeout(timeout)
    try:
        s.connect((host, port))
        return True, "open"
    except Exception as e:
        return False, _why(e)
    finally:
        s.close()


def pingable(host: str) -> bool:
    try:
        return subprocess.run(
            ["ping", "-c", "1", "-W", "1", host],
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=4
        ).returncode == 0
    except Exception:
        return False


# ── TV launch path ──────────────────────────────────────────────────────────
#
# "Display not reachable" is the phone failing to reach :8440 on the TV. That
# is the LAST link in the chain, and on its own it cannot tell apart a TV that
# is off, a kiosk that crashed, and a kiosk that was never started. Those need
# different fixes, and the third one is invisible from :8440 because nothing
# is listening either way.
#
# Three independent channels reach an Android TV box, and only the third is
# ours:
#   6467/6466  Android TV Remote v2 - pairing then D-pad keys
#   8008/8009  DIAL + Cast          - launches apps BY REGISTERED NAME
#   8440/8441  Wowzee kiosk         - exists only once the kiosk is running
#
# A remote that pairs and other apps that launch prove the first two are fine
# and say nothing about the third. So this probes all of them and names the
# first broken link.

TV_PORTS = {
    5555: "ADB (sideload / am start)",
    6466: "ATV remote v2 (keys)",
    6467: "ATV remote v2 (pairing)",
    8008: "DIAL / Cast REST",
    8009: "Cast TLS",
    8440: "Wowzee kiosk micro-server",
    8441: "Wowzee playback cache",
}

# DIAL ids the box is expected to know. Used as a control: if YouTube answers
# and our app 404s, DIAL itself is healthy and simply has no registration for
# a sideloaded app - which is the normal, unfixable-by-retry case.
DIAL_CONTROL_APPS = ("YouTube", "Netflix")
DIAL_WOWZEE_NAMES = ("Wowzee", "loca_v6", "com.example.loca_v6")


def dial_base(host: str, timeout: float = 3.0) -> tuple[str | None, str]:
    """Find the box's DIAL REST base, the way the app does.

    SSDP first, then the conventional :8008 root, reading the Application-URL
    response header per the DIAL spec.
    """
    msg = (
        "M-SEARCH * HTTP/1.1\r\n"
        "HOST: 239.255.255.250:1900\r\n"
        'MAN: "ssdp:discover"\r\n'
        "MX: 1\r\n"
        "ST: urn:dial-multiscreen-org:service:dial:1\r\n\r\n"
    )
    try:
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        s.settimeout(timeout)
        s.sendto(msg.encode(), ("239.255.255.250", 1900))
        deadline = time.time() + timeout
        while time.time() < deadline:
            try:
                data, addr = s.recvfrom(4096)
            except socket.timeout:
                break
            if addr[0] != host:
                continue
            for line in data.decode(errors="replace").split("\r\n"):
                if line.lower().startswith("location:"):
                    loc = line.split(":", 1)[1].strip()
                    base, err = _application_url(loc, timeout)
                    if base:
                        return base, f"SSDP → {loc}"
        s.close()
    except Exception as e:
        pass
    # SSDP is routinely dropped by consumer routers; :8008 is the convention.
    base, err = _application_url(f"http://{host}:8008/", timeout)
    if base:
        return base, "no SSDP reply; Application-URL off :8008"
    return None, f"no SSDP reply and :8008 gave nothing ({err})"


def _application_url(url: str, timeout: float) -> tuple[str | None, str]:
    try:
        req = urllib.request.Request(url, headers={"User-Agent": "wowzee-harness"})
        with urllib.request.urlopen(req, timeout=timeout) as r:
            app_url = r.headers.get("Application-URL")
            if app_url:
                return app_url.rstrip("/") + "/", ""
            return None, "no Application-URL header"
    except Exception as e:
        return None, _why(e)


def dial_app_state(base: str, app: str, timeout: float = 3.0) -> tuple[int, str]:
    """GET <base>/<app>. 200 = the box knows it, 404 = no registration."""
    try:
        req = urllib.request.Request(base + app, headers={"User-Agent": "wowzee-harness"})
        with urllib.request.urlopen(req, timeout=timeout) as r:
            body = r.read(400).decode(errors="replace")
            state = "unknown"
            m = re.search(r"<state>([^<]+)</state>", body)
            if m:
                state = m.group(1)
            return r.code, state
    except urllib.error.HTTPError as e:
        return e.code, "not registered" if e.code == 404 else _why(e)
    except Exception as e:
        return 0, _why(e)


def probe_launch_path(kiosk: str) -> dict:
    """Why the kiosk is not answering: which link in the chain is broken."""
    out: dict = {"host": kiosk, "ports": {}, "dial": {}}
    print(f"\nLaunch-path probe  {kiosk}")

    out["ping"] = pingable(kiosk)
    print(f"  ping                       {'reply' if out['ping'] else 'no ICMP reply'}")

    for port, label in sorted(TV_PORTS.items()):
        ok, detail = tcp_open(kiosk, port, timeout=1.0)
        out["ports"][port] = {"open": ok, "label": label, "detail": detail}
        print(f"  :{port:<5} {'OPEN  ' if ok else 'closed'}  {label}"
              + ("" if ok else f"  ({detail})"))

    base, how = dial_base(kiosk)
    out["dial"]["base"] = base
    out["dial"]["discovery"] = how
    print(f"  DIAL base                  {base or '(none)'}  [{how}]")

    if base:
        for app in DIAL_CONTROL_APPS:
            code, state = dial_app_state(base, app)
            out["dial"][app] = {"code": code, "state": state}
            print(f"    control {app:<10} HTTP {code}  {state}")
        for app in DIAL_WOWZEE_NAMES:
            code, state = dial_app_state(base, app)
            out["dial"][app] = {"code": code, "state": state}
            print(f"    wowzee  {app:<10} HTTP {code}  {state}")

    # ---- verdict -----------------------------------------------------------
    p = out["ports"]
    kiosk_up = p.get(8440, {}).get("open")
    remote_up = p.get(6466, {}).get("open") or p.get(6467, {}).get("open")
    dial_up = bool(base)
    adb_up = p.get(5555, {}).get("open")
    control_ok = any(out["dial"].get(a, {}).get("code") == 200 for a in DIAL_CONTROL_APPS)
    wowzee_known = any(out["dial"].get(a, {}).get("code") == 200 for a in DIAL_WOWZEE_NAMES)

    if kiosk_up:
        out["verdict"] = "kiosk-listening"
        out["detail"] = "the kiosk is up; 'not reachable' is a phone-side or routing problem, not a launch one"
    elif not out["ping"] and not any(v["open"] for v in p.values()):
        out["verdict"] = "tv-unreachable"
        out["detail"] = "nothing answers at all - wrong address, different subnet, or the box is off"
    elif dial_up and control_ok and not wowzee_known:
        out["verdict"] = "dial-cannot-launch-sideloaded"
        out["detail"] = (
            "DIAL is healthy (a control app answers 200) but has no registration for "
            "Wowzee, so DIAL can never start it. DIAL launches by REGISTERED app "
            "name; a sideloaded app has no registration. Retrying the launch button "
            "cannot fix this. Start the kiosk another way: ADB (:5555 "
            "'am start'), the box's own launcher, or a D-pad walk over :6466."
        )
    elif remote_up and not dial_up:
        out["verdict"] = "remote-only"
        out["detail"] = ("the remote is up but no DIAL base was found, so there is no "
                         "launch channel at all - only key presses")
    elif not remote_up and not dial_up:
        out["verdict"] = "no-control-channel"
        out["detail"] = "box answers something but neither DIAL nor the remote is open"
    else:
        out["verdict"] = "kiosk-not-listening"
        out["detail"] = ("control channels are up and :8440 is closed - the kiosk was "
                         "not started, or it started and died. Check the TV for the "
                         "Wowzee screen before blaming the network.")

    out["adb_available"] = bool(adb_up)
    if adb_up:
        out["adb_hint"] = (f"adb connect {kiosk}:5555 && adb -s {kiosk}:5555 shell am start "
                           "-n com.example.loca_v6/.MainActivity")
    print(f"\n  → {out['verdict']}: {out['detail']}")
    if adb_up:
        print(f"    ADB is open: {out['adb_hint']}")
    return out


def preflight(phone: str, kiosk: str) -> dict:
    """Answer 'can the phone reach the display' with a layer, not a feeling.

    Each layer is checked in order so the first failure is the real one. An IP
    that is merely mistyped used to look exactly like a dead TV - a malformed
    address produced 'no address associated with hostname' every second for
    three minutes and the whole run was wasted.
    """
    out = {"phone": phone, "kiosk": kiosk, "layers": []}

    def record(name, ok, detail):
        out["layers"].append({"layer": name, "ok": ok, "detail": detail})
        flag = "ok  " if ok else "FAIL"
        print(f"  [{flag}] {name:<26} {detail}")
        return ok

    print(f"\nPreflight  phone={phone}  kiosk={kiosk}")

    if not record("kiosk address is an IPv4", valid_ip(kiosk),
                  kiosk if valid_ip(kiosk) else f"{kiosk!r} is not a dotted quad"):
        out["verdict"] = "bad-kiosk-address"
        return out

    record("kiosk responds to ping", pingable(kiosk),
           "host is up" if pingable(kiosk) else "no ICMP reply (may still be firewalled)")

    # Everything downstream hinges on this one check, so give it room and
    # retry. The 1.5s default is fine for sweeping a port list, but against a
    # TV that is busy decoding video it produces "timed out" for a kiosk that
    # is actually there -- and "timed out" then reads as "not running", which
    # is a different fault with a different fix. Distinguish them properly:
    # a dead port answers RST immediately (refused), so a genuine timeout
    # after several seconds means packets are being dropped, not that the
    # app is gone.
    ok, detail = False, ""
    for attempt, budget in enumerate((5.0, 5.0, 8.0), start=1):
        ok, detail = tcp_open(kiosk, KIOSK_PORT, timeout=budget)
        if ok:
            if attempt > 1:
                detail = f"open (on attempt {attempt}; slow to accept)"
            break
        if "refused" in detail.lower():
            detail = f"{detail} -- nothing is listening (app not running)"
            break
        detail = f"{detail} after {budget:.0f}s"
    if not record(f"kiosk :{KIOSK_PORT} accepts TCP", ok, detail):
        # This is the moment the launch-path probe is worth running: :8440 is
        # silent, and from here alone a TV that is off looks identical to a
        # kiosk that was never started. Running it now means one command
        # produces the answer instead of a second trip to the device.
        out["verdict"] = "kiosk-unreachable"
        out["launch_path"] = probe_launch_path(kiosk)
        out["verdict"] = out["launch_path"]["verdict"]
        return out

    data, err = get_json(f"http://{kiosk}:{KIOSK_PORT}/api/v1/display/status")
    if not record("kiosk serves display status", data is not None, err or
                  f"stage={data.get('current_stage')!r} ready={data.get('ready')}"):
        out["verdict"] = "kiosk-not-wowzee"
        return out

    cok, cdetail = tcp_open(kiosk, CACHE_PORT)
    record(f"kiosk :{CACHE_PORT} cache proxy", cok,
           cdetail if cok else f"{cdetail} (normal unless a cache session is running)")

    pok, pdetail = tcp_open(phone, PHONE_PORT)
    if not record(f"phone :{PHONE_PORT} micro-server", pok, pdetail):
        out["verdict"] = "phone-server-down"
        return out

    out["verdict"] = "ready"
    return out


def discover(port: int = KIOSK_PORT) -> list[str]:
    """Find kiosks by asking every host on this /24 for a display status.

    Beats typing an address from a screenshot, which is how a three-octet
    kiosk IP got into a run and made every sample meaningless.
    """
    base = local_ip()
    if not base:
        return []
    net = ipaddress.ip_network(base + "/24", strict=False)
    print(f"Sweeping {net} for a Wowzee display on :{port} …")
    found = []
    for host in net.hosts():
        h = str(host)
        ok, _ = tcp_open(h, port, timeout=0.25)
        if not ok:
            continue
        data, _ = get_json(f"http://{h}:{port}/api/v1/display/status", timeout=1.5)
        if data and "current_stage" in data:
            print(f"  found display at {h} (stage={data.get('current_stage')!r})")
            found.append(h)
    return found


def local_ip() -> str | None:
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        s.connect(("8.8.8.8", 80))
        return s.getsockname()[0]
    except Exception:
        return None
    finally:
        s.close()


# ── sampling ────────────────────────────────────────────────────────────────

def sum_sent(stats: dict, kiosk_ip: str | None) -> int:
    streams = stats.get("active_streams") or []
    if kiosk_ip:
        mine = [s for s in streams if str(s.get("client_ip", "")).endswith(kiosk_ip)]
        if mine:
            return sum(int(s.get("bytes_served", 0)) for s in mine)
    return sum(int(s.get("bytes_served", 0)) for s in streams)


def sample(phone: str, kiosk: str) -> dict:
    """One observation across all three surfaces. Never raises."""
    row: dict = {"t": time.time(), "clock": now()}

    s, err = get_json(f"http://{phone}:{PHONE_PORT}/api/v1/stream/stats")
    row["sender"] = {"err": err} if err else {
        "sent": sum_sent(s, kiosk),
        "clients": len(s.get("active_streams") or []),
        "hotspot": bool(s.get("is_hotspot_ap")),
    }

    d, err = get_json(f"http://{kiosk}:{KIOSK_PORT}/api/v1/display/status")
    row["display"] = {"err": err} if err else {
        "stage": d.get("current_stage"),
        "playing": d.get("playing"),
        "ready": d.get("ready"),
        "buffer_pct": d.get("buffer_pct"),
        "position_ms": d.get("position_ms"),
        "duration_ms": d.get("duration_ms"),
        "now_playing": d.get("now_playing"),
        "error": d.get("error"),
        # Real demuxer cache depth, not the old hardcoded 0. A kiosk holding
        # minutes of runway while the picture crawls is not short of bytes.
        "buffered_ahead_secs": d.get("buffered_ahead_secs"),
        # The kiosk's own frame-loss classification, once it has one.
        "loss_diagnosis": d.get("loss_diagnosis"),
    }

    c, err = get_json(f"http://{kiosk}:{CACHE_PORT}/status")
    row["cache"] = {"err": err} if err else {
        "received": c.get("received_total"),
        "cached": c.get("cached_bytes"),
        "total": c.get("total_bytes"),
        "preparing": c.get("preparing"),
        "hwdec": c.get("hwdec"),
        "fps": c.get("fps"),
        "drops": c.get("drops"),
        "drops_decoder": c.get("drops_decoder"),
        "error": c.get("error"),
    }
    return row


def collect_diag(phone: str, kiosk: str) -> dict:
    """Pull the flight recorder off both devices at the end of a run.

    Both halves run the same app, so the same `/api/v1/diag` route answers on
    each, and each knows things the other cannot see: the phone knows when its
    watchdog nearly killed a live socket, the kiosk knows which decoder it got
    and whether loss was decode- or render-bound. Collected here, one artifact
    carries both sides, and the tester hands back a file instead of a symptom
    described from memory.

    The route is not session-gated on purpose: a failed run is exactly when
    there is no valid session left to present.
    """
    out: dict = {}
    for label, host, port in (("phone", phone, PHONE_PORT),
                              ("kiosk", kiosk, KIOSK_PORT)):
        # Recorders can hold a few hundred events, so allow longer than a
        # status poll. Failure here must never cost the run its artifact.
        body, err = get_json(f"http://{host}:{port}/api/v1/diag", timeout=8.0)
        if err:
            out[label] = {"err": err, "host": host}
            continue
        out[label] = body
    return out


def diag_highlights(diag: dict) -> list[str]:
    """The handful of recorder lines worth printing at the terminal.

    The artifact keeps everything; this is what a tester should actually read
    before deciding whether the run is worth sending back.
    """
    keep = {"watchdog", "cache", "decode"}
    lines: list[str] = []
    for label in ("phone", "kiosk"):
        side = diag.get(label) or {}
        if "err" in side:
            lines.append(f"  {label:<6} recorder unreachable ({side['err']})")
            continue
        events = side.get("events") or []
        hits = [e for e in events if e.get("tag") in keep]
        lines.append(f"  {label:<6} {len(events)} events"
                     f" (role={side.get('role')}), {len(hits)} notable")
        for e in hits[-6:]:
            data = e.get("data") or {}
            extra = " ".join(f"{k}={v}" for k, v in data.items())
            lines.append(f"    [{e.get('tag')}] {e.get('msg')}"
                         + (f"  {extra}" if extra else ""))
    return lines


def render(row: dict, prev: dict | None, dt: float) -> str:
    """One line. A failed surface shows why and never hides the others."""
    parts = []

    snd = row["sender"]
    if "err" in snd:
        parts.append(f"sender {snd['err']}")
    else:
        rate = ""
        if prev and "err" not in prev["sender"]:
            rate = f" {(snd['sent'] - prev['sender']['sent']) / dt / 1048576:+.2f}MB/s"
        parts.append(f"sent {mb(snd['sent'])}{rate}")

    dsp = row["display"]
    if "err" in dsp:
        parts.append(f"display {dsp['err']}")
    else:
        pct = dsp.get("buffer_pct")
        pct_s = "–" if pct is None else f"{float(pct) * 100:.0f}%"
        parts.append(f"stage {dsp.get('stage')} buf {pct_s}"
                     + (" PLAYING" if dsp.get("playing") else ""))
        ahead = dsp.get("buffered_ahead_secs")
        if ahead:
            parts.append(f"ahead {float(ahead):.0f}s")
        if dsp.get("error"):
            parts.append(f"ERR {dsp['error']}")

    cch = row["cache"]
    if "err" not in cch:
        parts.append(f"rx {mb(cch.get('received'))}")
        if cch.get("hwdec"):
            parts.append(f"{cch['hwdec']} {float(cch.get('fps') or 0):.1f}fps "
                         f"drop {cch.get('drops')}/{cch.get('drops_decoder')}")

    return f"[{row['clock']}] " + " | ".join(parts)


# ── verdict ─────────────────────────────────────────────────────────────────

def verdict(rows: list[dict]) -> dict:
    """Name the failure class, so a sprint can target it.

    The whole point of the harness: a run should end in a word we can act on,
    not a wall of samples somebody has to squint at.
    """
    v: dict = {"samples": len(rows)}
    if not rows:
        return {**v, "class": "no-samples", "detail": "nothing was collected"}

    dsp = [r["display"] for r in rows if "err" not in r["display"]]
    snd = [r["sender"] for r in rows if "err" not in r["sender"]]
    cch = [r["cache"] for r in rows if "err" not in r["cache"]]

    v["display_reachable"] = f"{len(dsp)}/{len(rows)}"
    v["cache_up"] = f"{len(cch)}/{len(rows)}"

    if not dsp:
        reasons = {r["display"].get("err") for r in rows}
        return {**v, "class": "display-unreachable",
                "detail": f"display status never answered ({', '.join(sorted(map(str, reasons)))})"}

    stages = [d.get("stage") for d in dsp]
    played = [d for d in dsp if d.get("playing")]
    pcts = [d.get("buffer_pct") for d in dsp if d.get("buffer_pct") is not None]
    moved_pct = any(float(p) > 0.001 for p in pcts)
    v["stages_seen"] = sorted({str(s) for s in stages})
    v["buffer_pct_moved"] = moved_pct

    # Bytes out of the phone across the run.
    if snd:
        v["bytes_served"] = snd[-1]["sent"] - snd[0]["sent"]

    # A/V drift: the playhead follows the AUDIO clock, so if it advances at
    # roughly real time while frames are being dropped, audio is running ahead
    # of the picture - the symptom reported as "sound precedes the video".
    drift = None
    pp = [(d["position_ms"], r["t"]) for d, r in
          zip(dsp, [r for r in rows if "err" not in r["display"]])
          if d.get("position_ms")]
    if len(pp) >= 2:
        dpos = pp[-1][0] - pp[0][0]
        dwall = (pp[-1][1] - pp[0][1]) * 1000.0
        if dwall > 0:
            drift = dpos - dwall
            v["playhead_vs_wall_ms"] = round(drift)
            v["playhead_rate"] = round(dpos / dwall, 3)

    # Deepest runway the kiosk reported. This is what rules starvation in or
    # out: a TV sitting on a minute of buffer while the picture crawls is not
    # waiting on the phone, and no transport change will help it.
    aheads = [float(d["buffered_ahead_secs"]) for d in dsp
              if d.get("buffered_ahead_secs")]
    if aheads:
        v["buffered_ahead_peak_secs"] = round(max(aheads), 1)

    dropped = dropped_dec = 0
    split_known = False
    if cch and cch[-1].get("drops") is not None and cch[0].get("drops") is not None:
        dropped = int(cch[-1]["drops"]) - int(cch[0]["drops"])
        v["frames_dropped"] = dropped
        if cch[0].get("drops_decoder") is not None and cch[-1].get("drops_decoder") is not None:
            split_known = True
            dropped_dec = int(cch[-1]["drops_decoder"]) - int(cch[0]["drops_decoder"])
            v["frames_dropped_decoder"] = dropped_dec
            v["frames_dropped_vo"] = dropped - dropped_dec
        if cch[-1].get("fps") is not None:
            v["fps_last"] = cch[-1]["fps"]
        v["hwdec"] = cch[-1].get("hwdec")

    # The kiosk's own classification, if it reached one. Preferred over ours:
    # it watched every probe tick, we only sampled once a second.
    kiosk_calls = {d["loss_diagnosis"] for d in dsp if d.get("loss_diagnosis")}
    if kiosk_calls:
        v["kiosk_loss_diagnosis"] = sorted(kiosk_calls)

    if played and dropped > 30:
        # Which side of the pipeline shed the frames decides the next sprint,
        # and they call for opposite work. Frames lost in the DECODER mean the
        # SoC cannot decode this bitrate: the answer is a smaller profile.
        # Frames lost at the video OUTPUT mean they decoded fine and died on
        # the way to the screen - which is what mediacodec-copy does, hauling
        # every frame back to the CPU and re-uploading it as a GL texture. The
        # answer there is a SurfaceView path, and shrinking the media fixes
        # nothing. Conflating the two is what made these runs expensive.
        #
        # Without the split the question is genuinely open, and guessing it
        # sends a sprint at the wrong layer. Say so instead: an older kiosk
        # build that does not report drops_decoder must not read as proof the
        # decoder was fine.
        if not split_known:
            runway = v.get("buffered_ahead_peak_secs")
            return {**v, "class": "frame-loss-unsplit",
                    "detail": f"played, but {dropped} frames dropped at "
                              f"{cch[-1].get('fps')}fps on {cch[-1].get('hwdec')}. "
                              "This kiosk build does not report drops_decoder, so "
                              "decode-bound and render-bound cannot be told apart "
                              "and they need opposite fixes. Update the kiosk to a "
                              "build that reports it, then re-run."
                              + (f" Runway peaked at {runway}s, so bytes were not "
                                 f"the constraint." if runway else "")}
        bound = ("decode-bound" if dropped_dec > (dropped - dropped_dec)
                 else "render-bound")
        split = (f"{dropped_dec} in the decoder vs {dropped - dropped_dec} at "
                 f"the output" if dropped_dec or dropped - dropped_dec else "")
        tail = ("the SoC cannot decode this bitrate - the fix is a smaller "
                "profile, not a transport change."
                if bound == "decode-bound" else
                "frames decoded fine and died on the way to the screen, which "
                "is the mediacodec-copy texture path. A SurfaceView output is "
                "the fix; shrinking the media will not help.")
        runway = v.get("buffered_ahead_peak_secs")
        starve = (f" Kiosk held {runway}s of runway, so it was never starved "
                  f"of bytes." if runway else "")
        return {**v, "class": bound,
                "detail": f"played, but {dropped} frames dropped ({split}) at "
                          f"{cch[-1].get('fps')}fps on {cch[-1].get('hwdec')} - "
                          f"{tail}{starve}"}

    if played:
        return {**v, "class": "healthy", "detail": "reached playing and stayed there"}

    if not moved_pct and "buffering" in {str(s) for s in stages}:
        return {**v, "class": "progress-never-reported",
                "detail": "stage reached buffering but buffer_pct stayed 0 for the "
                          "whole run - the kiosk is not reporting prefill progress, "
                          "so the phone has nothing to show and gives up blind."}

    if v.get("bytes_served", 0) == 0:
        return {**v, "class": "never-pulled",
                "detail": "the display never fetched a byte from the phone - "
                          "the play command landed but no transfer began"}

    return {**v, "class": "started-but-stalled",
            "detail": f"{mb(v.get('bytes_served', 0))} moved but playback never "
                      "started within the run"}


# ── main ────────────────────────────────────────────────────────────────────

def main() -> int:
    ap = argparse.ArgumentParser(description="play-on-display diagnostic harness")
    ap.add_argument("--phone", default="127.0.0.1", help="phone IP (default loopback)")
    ap.add_argument("--kiosk", help="display IP; omit with --discover")
    ap.add_argument("--discover", action="store_true", help="sweep this /24 for a display")
    ap.add_argument("--interval", type=float, default=1.0)
    ap.add_argument("--seconds", type=float, default=180, help="0 runs until Ctrl-C")
    ap.add_argument("--out", default="stream_run.jsonl", help="timeline artifact")
    ap.add_argument("--probe-tv", action="store_true",
                    help="only run the launch-path probe (ports, DIAL, verdict) and exit")
    args = ap.parse_args()

    # Launch-path only. Separate because when the kiosk will not start there is
    # nothing to sample, and a tester should not have to sit through a 180s run
    # to be told the display never came up.
    if args.probe_tv:
        if not args.kiosk:
            print("--probe-tv needs --kiosk <ip> (the TV's address, as the app shows it)")
            return 2
        res = probe_launch_path(args.kiosk)
        with open(args.out, "w", encoding="utf-8") as fh:
            fh.write(json.dumps({"launch_path": res}) + "\n")
        print(f"\nSEND BACK THIS FILE: {os.path.abspath(args.out)}")
        return 0 if res["verdict"] == "kiosk-listening" else 1

    kiosk = args.kiosk
    if args.discover or not kiosk:
        found = discover()
        if not found:
            print("No display found on this network. Give --kiosk explicitly.")
            return 2
        kiosk = found[0]

    pf = preflight(args.phone, kiosk)
    if pf["verdict"] != "ready":
        print(f"\nPREFLIGHT FAILED: {pf['verdict']}")
        lp = pf.get("launch_path")
        if lp:
            print(f"  {lp.get('detail','')}")
            if lp.get("adb_available"):
                print(f"  ADB is open: {lp['adb_hint']}")
        print("Nothing is worth sampling until that layer passes.")
        with open(args.out, "w", encoding="utf-8") as fh:
            fh.write(json.dumps({"preflight": pf}) + "\n")
            # The recorders still hold why the last attempt failed, and the
            # phone's is reachable even when the TV's is not.
            fh.write(json.dumps({"diag": collect_diag(args.phone, kiosk)}) + "\n")
        print(f"\nSEND BACK THIS FILE: {os.path.abspath(args.out)}")
        return 1

    print(f"\nSampling every {args.interval}s"
          + (f" for {args.seconds:.0f}s" if args.seconds else " until Ctrl-C")
          + f"  ->  {os.path.abspath(args.out)}\n"
          + "Press play on the phone now.\n")

    rows: list[dict] = []
    started = time.time()
    fh = open(args.out, "w", encoding="utf-8", buffering=1)
    fh.write(json.dumps({"preflight": pf}) + "\n")
    last_move, last_sent = started, None

    try:
        while True:
            if args.seconds and (time.time() - started) >= args.seconds:
                break
            time.sleep(args.interval)
            row = sample(args.phone, kiosk)
            prev = rows[-1] if rows else None
            dt = max(0.001, row["t"] - prev["t"]) if prev else args.interval
            rows.append(row)
            fh.write(json.dumps(row) + "\n")
            print(render(row, prev, dt))

            snd = row["sender"]
            if "err" not in snd:
                if last_sent is not None and snd["sent"] > last_sent:
                    last_move = row["t"]
                last_sent = snd["sent"]
            dsp = row["display"]
            if ("err" not in dsp and not dsp.get("playing")
                    and row["t"] - last_move > STALL_SECONDS):
                print(f"           ^ no bytes for {STALL_SECONDS:.0f}s and not playing")
                last_move = row["t"]
    except KeyboardInterrupt:
        print("\n(stopped)")

    v = verdict(rows)
    fh.write(json.dumps({"verdict": v}) + "\n")

    # Drain both flight recorders into the same artifact. Done after the
    # verdict so a recorder that cannot be reached still leaves a complete,
    # readable run behind it.
    print("\nCollecting device recorders...")
    diag = collect_diag(args.phone, kiosk)
    fh.write(json.dumps({"diag": diag}) + "\n")
    fh.close()

    print("\n" + "=" * 70)
    print(f"VERDICT: {v['class']}")
    print(f"  {v.get('detail','')}")
    for k in ("samples", "display_reachable", "cache_up", "stages_seen",
              "buffer_pct_moved", "bytes_served", "playhead_rate",
              "playhead_vs_wall_ms", "buffered_ahead_peak_secs",
              "frames_dropped", "frames_dropped_decoder", "frames_dropped_vo",
              "kiosk_loss_diagnosis", "fps_last", "hwdec"):
        if k in v:
            val = mb(v[k]) if k == "bytes_served" else v[k]
            print(f"  {k:<26} {val}")

    print("\nDEVICE RECORDERS")
    for line in diag_highlights(diag):
        print(line)

    print("\n" + "-" * 70)
    print("SEND BACK THIS ONE FILE - it holds the whole run, both devices:")
    print(f"  {os.path.abspath(args.out)}")
    print("=" * 70)
    return 0


if __name__ == "__main__":
    sys.exit(main())
