#!/usr/bin/env python3
"""
P2P Chain Client - Scan network and activate this device via P2P session chaining.

A self-contained CLI tool for:
  - Discovering nearby micro-servers running on port 8440
  - Checking this device's session status
  - Activating this device via P2P from an active peer

Usage:
    ./p2p_client.py scan              # Discover nearby devices
    ./p2p_client.py status [ip]       # Check session status of a device
    ./p2p_client.py chain <ip>        # Activate this device from an active peer
    ./p2p_client.py self-activate     # Self-activate (15 days, for testing)
    ./p2p_client.py reset <ip>        # Reset device session to pending
    ./p2p_client.py list              # Scan + show all devices with status
    ./p2p_client.py interactive       # Interactive mode

Environment:
    MICRO_PORT   - micro-server port (default: 8440)
    TARGET_IP    - target device IP for single-device commands
"""

import json
import os
import socket
import sys
import time
import urllib.request
import uuid
from urllib.error import URLError

MICRO_PORT = int(os.environ.get('MICRO_PORT', '8440'))
CLIENT_ID = os.environ.get('CLIENT_ID', f'p2p_client_{uuid.uuid4().hex[:8]}')
BROADCAST_PORT = 8441
DISCOVERY_MSG = 'MICRO_SERVER_DISCOVERY'
TIMEOUT = 5


def bold(text):
    """Return bold text if terminal supports it"""
    return f"\033[1m{text}\033[0m" if sys.stdout.isatty() else text


def color(text, code):
    """Return colored text if terminal supports it"""
    return f"\033[{code}m{text}\033[0m" if sys.stdout.isatty() else text


def green(text): return color(text, '92')
def yellow(text): return color(text, '93')
def red(text): return color(text, '91')
def cyan(text): return color(text, '96')
def magenta(text): return color(text, '95')


def get_devices_via_udp():
    """Discover micro-servers via UDP broadcast."""
    print(f"\n{cyan('📡')} Scanning for broadcasts on UDP port {BROADCAST_PORT}...")
    devices = set()

    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM, socket.IPPROTO_UDP)
    sock.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
    sock.settimeout(TIMEOUT)

    # Broadcast discovery message
    msg = json.dumps({
        'type': DISCOVERY_MSG,
        'device_id': CLIENT_ID,
        'port': MICRO_PORT
    }).encode()
    try:
        sock.sendto(msg, ('255.255.255.255', BROADCAST_PORT))
        print(f"   Broadcast sent on port {BROADCAST_PORT}")
    except Exception as e:
        print(f"   {yellow('⚠️')} Broadcast failed: {e}")

    # Listen for responses
    start = time.time()
    try:
        while time.time() - start < TIMEOUT:
            data, addr = sock.recvfrom(1024)
            ip = addr[0]
            if ip != '127.0.0.1' and ip not in devices:
                payload = data.decode(errors='ignore')
                print(f"   {green('⏺')} Response from {ip}: {payload[:80]}...")
                devices.add(ip)
    except socket.timeout:
        pass
    finally:
        sock.close()

    return list(devices)


def get_devices_via_http_scan():
    """Scan common subnet ranges for micro-servers via HTTP."""
    print(f"\n{cyan('🔎')} HTTP-scanning network for micro-servers on port {MICRO_PORT}...")
    devices = []

    # Get our IP to determine subnet
    try:
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        s.connect(('8.8.8.8', 80))
        local_ip = s.getsockname()[0]
        s.close()
        subnet_prefix = '.'.join(local_ip.split('.')[:2])
        third_octet = int(local_ip.split('.')[2])
        print(f"   Local IP: {local_ip}, scanning /24 subnet")
        ranges = [f"{subnet_prefix}.{third_octet}."]  # Scan same /24
    except Exception:
        print(f"   {yellow('⚠️')} Could not detect local IP, using common ranges")
        ranges = ['192.168.1.', '192.168.0.', '10.0.0.']

    for base in ranges:
        for last_octet in range(1, 255):
            ip = f'{base}{last_octet}'
            url = f'http://{ip}:{MICRO_PORT}/api/status'
            try:
                req = urllib.request.Request(url)
                with urllib.request.urlopen(req, timeout=1.0) as resp:
                    if resp.status == 200:
                        data = json.loads(resp.read())
                        device_id = data.get("device_id", "?")
                        print(f"   {green('✅')} Found device at {ip}: {device_id}")
                        devices.append(ip)
            except (URLError, socket.timeout, json.JSONDecodeError, OSError):
                pass

    return devices


def get_device_status(ip, device_id=None):
    """Fetch status from a device's micro-server."""
    # First get the device's own device_id if not provided
    if device_id is None:
        try:
            url = f'http://{ip}:{MICRO_PORT}/api/status'
            with urllib.request.urlopen(url, timeout=2) as resp:
                data = json.loads(resp.read())
                device_id = data.get('device_id', 'unknown')
        except Exception:
            device_id = 'unknown'

    # Now get session status
    url = f'http://{ip}:{MICRO_PORT}/api/session/status/{device_id}'
    try:
        with urllib.request.urlopen(url, timeout=2) as resp:
            return json.loads(resp.read())
    except Exception as e:
        return {'error': str(e), 'ip': ip}


def list_devices(devices):
    """List all discovered devices with their session status."""
    entries = []
    for ip in devices:
        status = get_device_status(ip)
        if 'error' in status:
            entries.append({'ip': ip, 'device_id': red('<error>'), 'session_status': '?', 'days_remaining': '?', 'icon': '❌'})
        else:
            s = status.get('session_status', '?')
            days = status.get('days_remaining', '?')
            d_id = status.get('device_id', '?')[:28]
            icon_map = {'active': green('🟢'), 'expired': red('🔴'), 'pending': yellow('🟡')}
            icon = icon_map.get(s, '⚪')
            entries.append({'ip': ip, 'device_id': d_id, 'session_status': s, 'days_remaining': days, 'icon': icon})

    print(f"\n{bold('📋 Discovered Devices')} ({len(entries)} found):")
    print('=' * 90)
    print(f"  {'Icon':<6} {'IP':<18} {'Device ID':<30} {'Status':<12} {'Days Left':<10}")
    print('=' * 90)
    for e in entries:
        print(f"  {e['icon']:<6} {e['ip']:<18} {e['device_id']:<30} {e['session_status']:<12} {str(e['days_remaining']):<10}")
    print('=' * 90)
    return entries


def chain_device(target_ip, activation_type='re_activation'):
    """Send P2P activation to target device (activates THEM from US)."""
    print(f"\n{cyan('🔗')} Sending P2P activation to {target_ip}...")
    print(f"   Client ID: {CLIENT_ID}")
    print(f"   Type: {activation_type}")

    # First get the target's device_id
    status = get_device_status(target_ip)
    target_id = status.get('device_id', 'unknown')

    payload = json.dumps({
        'target_device_id': target_id,
        'sender_device_id': CLIENT_ID,
        'activation_type': activation_type,
        'channel': 'p2p_client'
    }).encode()

    url = f'http://{target_ip}:{MICRO_PORT}/api/session/p2p-activate'
    try:
        req = urllib.request.Request(url, data=payload, headers={'Content-Type': 'application/json'})
        with urllib.request.urlopen(req, timeout=5) as resp:
            result = json.loads(resp.read())
            if result.get('success'):
                print(f"   {green('✅')} Activation successful!")
                print(f"   Type: {result.get('activation_type', '?')}")
                print(f"   Days granted: {bold(str(result.get('days_granted', '?')))} days")
            else:
                print(f"   {red('❌')} Activation failed: {result}")
            return result
    except Exception as e:
        print(f"   {red('❌')} Activation error: {e}")
        return None


def _fetch_device_id():
    """Fetch the actual device_id from the micro-server status endpoint."""
    try:
        url = f'http://127.0.0.1:{MICRO_PORT}/api/status'
        with urllib.request.urlopen(url, timeout=3) as resp:
            data = json.loads(resp.read())
            return data.get('device_id', CLIENT_ID)
    except Exception:
        return CLIENT_ID


def self_activate():
    """Self-activate this device directly (15 days, for testing/bootstrap)."""
    device_id = _fetch_device_id()
    print(f"\n{cyan('🌱')} Self-activating this device...")
    print(f"   Device ID: {device_id}")

    payload = json.dumps({
        'device_id': device_id,
        'activation_type': 'first_time'
    }).encode()

    url = f'http://127.0.0.1:{MICRO_PORT}/api/session/activate'
    try:
        req = urllib.request.Request(url, data=payload, headers={'Content-Type': 'application/json'})
        with urllib.request.urlopen(req, timeout=5) as resp:
            result = json.loads(resp.read())
            if result.get('success'):
                print(f"   {green('✅')} Self-activation successful!")
                print(f"   Days granted: {bold(str(result.get('days_granted', '?')))} days")
            else:
                print(f"   {red('❌')} Self-activation failed: {result}")
            return result
    except Exception as e:
        print(f"   {red('❌')} Self-activation error: {e}")
        print(f"   {yellow('💡')} Make sure the micro-server is running on port {MICRO_PORT}")
        return None


def deactivate_device(target_ip):
    """Reset a device's session to pending state."""
    print(f"\n{cyan('🔄')} Resetting session for device at {target_ip}...")

    status = get_device_status(target_ip)
    device_id = status.get('device_id', 'unknown')

    payload = json.dumps({'device_id': device_id}).encode()
    url = f'http://{target_ip}:{MICRO_PORT}/api/session/reset'
    try:
        req = urllib.request.Request(url, data=payload, headers={'Content-Type': 'application/json'})
        with urllib.request.urlopen(req, timeout=5) as resp:
            result = json.loads(resp.read())
            if result.get('success'):
                print(f"   {green('✅')} Session reset: {result.get('new_session_state', 'pending')}")
            else:
                print(f"   {red('❌')} Reset failed: {result}")
            return result
    except Exception as e:
        print(f"   {red('❌')} Reset error: {e}")
        return None


def scan(use_http=True):
    """Run discovery and return unique devices."""
    udp_devices = get_devices_via_udp()
    http_devices = get_devices_via_http_scan() if use_http else []
    # Deduplicate
    all_ips = list(dict.fromkeys(udp_devices + http_devices))
    return all_ips


def show_help():
    print(__doc__)


def interactive_mode():
    """Run interactive CLI session."""
    print(f"\n{bold('🔗 P2P Chain Client - Interactive Mode')}")
    print(f"   Client ID: {CLIENT_ID}")
    print(f"   Micro port: {MICRO_PORT}")
    print(f"   {cyan('Commands')}: scan, list, status <ip>, chain <ip>, self-activate, reset <ip>, help, exit")
    print("=" * 60)

    discovered = []

    while True:
        try:
            cmd_line = input(f"\n{yellow('p2p')}> ").strip().split()
            if not cmd_line:
                continue

            cmd = cmd_line[0].lower()
            args = cmd_line[1:]

            if cmd in ('exit', 'quit', 'q'):
                print(green('👋 Goodbye!'))
                break
            elif cmd in ('help', 'h', '?'):
                print("  scan           - Discover devices via UDP broadcast")
                print("  scan-full      - Discover via UDP + HTTP scan (slower)")
                print("  list           - Scan + show all devices with session status")
                print("  status [ip]    - Show session status of a device")
                print("  chain <ip>     - Activate target device from us")
                print("  self-activate  - Self-activate this device (15 days)")
                print("  reset <ip>     - Reset device session to pending")
                print("  help           - Show this help")
                print("  exit           - Exit")
            elif cmd == 'scan':
                print(f"\n{cyan('🔍')} Scanning for nearby devices (UDP + HTTP)...")
                discovered = scan(use_http=True)
                if discovered:
                    print(f"\n{green('✅')} Discovered {len(discovered)} device(s):")
                    for ip in discovered:
                        print(f"   • {ip}")
                else:
                    print(f"\n{red('❌')} No devices discovered on the network.")
                    print(f"   {yellow('💡')} If the Flutter app is running on this machine, try:")
                    print(f"     ./p2p_client.py self-activate")
                    print(f"   {yellow('💡')} If the app is on another device, make sure:")
                    print(f"     - The device is on the same WiFi network")
                    print(f"     - The micro-server is running (port 8440)")
            elif cmd == 'scan-full':
                print(f"\n{cyan('🔍')} Full scan (UDP + HTTP)...")
                discovered = scan(use_http=True)
                if discovered:
                    print(f"\n{green('✅')} Discovered {len(discovered)} device(s)")
                else:
                    print(f"\n{red('❌')} No devices discovered on the network")
            elif cmd == 'list':
                print(f"\n{cyan('🔍')} Scanning for devices...")
                discovered = scan(use_http=True)
                if discovered:
                    list_devices(discovered)
                else:
                    print(f"\n{red('❌')} No devices discovered")
            elif cmd == 'status':
                ip = args[0] if args else (discovered[0] if discovered else None)
                if not ip:
                    print(f"{red('❌')} No IP provided and no discovered devices. Run 'scan' first.")
                    continue
                result = get_device_status(ip)
                print(f"\n{cyan('📊')} Status for {ip}:")
                print(json.dumps(result, indent=2))
            elif cmd == 'chain':
                if not args:
                    print(f"{red('❌')} Usage: chain <ip>")
                    continue
                target_ip = args[0]
                act_type = args[1] if len(args) > 1 else 're_activation'
                result = chain_device(target_ip, act_type)
                if result:
                    print(f"\n{cyan('📊')} Status after activation:")
                    status = get_device_status(target_ip)
                    print(json.dumps(status, indent=2))
            elif cmd == 'self-activate':
                self_activate()
            elif cmd == 'reset':
                if not args:
                    print(f"{red('❌')} Usage: reset <ip>")
                    continue
                deactivate_device(args[0])
            else:
                print(f"{red('❌')} Unknown command: {cmd}. Type 'help' for commands.")

        except KeyboardInterrupt:
            print(f"\n{green('👋')} Goodbye!")
            break
        except Exception as e:
            print(f"{red('❌')} Error: {e}")


if __name__ == '__main__':
    if len(sys.argv) < 2:
        # Default: interactive mode
        interactive_mode()
        sys.exit(0)

    command = sys.argv[1]

    if command == 'scan':
        devices = scan(use_http=True)
        if devices:
            print(f"\n{green('✅')} Found {len(devices)} device(s):")
            for ip in devices:
                print(f"   • {ip}")
        else:
            print(f"\n{yellow('⚠️')} No devices found. Try '{sys.argv[0]} scan-full' for HTTP fallback.")

    elif command == 'scan-full':
        devices = scan(use_http=True)
        if devices:
            list_devices(devices)
        else:
            print(f"\n{red('❌')} No devices discovered on the network")

    elif command in ('list', 'ls'):
        devices = scan(use_http=True)
        if devices:
            list_devices(devices)
        else:
            print(f"\n{red('❌')} No devices discovered")

    elif command == 'status':
        ip = sys.argv[2] if len(sys.argv) > 2 else None
        if not ip:
            print(f"{red('❌')} Usage: {sys.argv[0]} status <ip>")
            sys.exit(1)
        result = get_device_status(ip)
        print(json.dumps(result, indent=2))

    elif command == 'chain':
        if len(sys.argv) < 3:
            print(f"{red('❌')} Usage: {sys.argv[0]} chain <target_ip> [first_time|re_activation]")
            sys.exit(1)
        target_ip = sys.argv[2]
        act_type = sys.argv[3] if len(sys.argv) > 3 else 're_activation'
        result = chain_device(target_ip, act_type)

    elif command == 'self-activate':
        self_activate()

    elif command == 'reset':
        if len(sys.argv) < 3:
            print(f"{red('❌')} Usage: {sys.argv[0]} reset <ip>")
            sys.exit(1)
        deactivate_device(sys.argv[2])

    elif command in ('help', '--help', '-h'):
        show_help()

    elif command == 'interactive':
        interactive_mode()

    else:
        print(f"{red('❌')} Unknown command: {command}")
        show_help()
        sys.exit(1)