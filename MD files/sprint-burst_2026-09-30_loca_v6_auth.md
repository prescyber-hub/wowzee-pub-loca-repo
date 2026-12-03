# Sprint Burst — loca_v6 AUTH (Supabase anonymous) — Flutter side

**Date:** 2026-09-30  
**Author:** Grok  
**Timestamp:** 2026-09-30T13:07:00+03:00  
**Type:** Setup instructions + product notes — **AUTH layer only**. No e2 / outbox code yet.  
**Continues:** `sprint-burst_2026-09-29.md` (Availability layer backlog).  
**Scope:** Flutter (loca_v6) project only. chainz2 side is independent.

---

## 1. Goal

Produce a stable, persistent `user_id` (UUID) on first boot that becomes the immutable wallet prefix:

```
wallets/{user_id}/
```

- Always anonymous (no email / phone / social required).
- Access token lifetime = 1 hour (Supabase default + confirmed).
- CAPTCHA skipped for prototype (IP rate limit + path entropy still apply).
- Session restored + auto-refreshed on every subsequent launch.
- `device_id` = `wallet_id` = this `user_id`. Stop generating `device_${timestamp}`.

AUTH is completely decoupled from chainz2 and from IDrive e2 credentials.

---

## 2. Prerequisites (already done on Supabase dashboard)

| Step | Status | Notes |
|------|--------|-------|
| Project created (free tier) | ✅ | Managed cloud |
| `anon` public key + Project URL copied | ✅ | From Project Settings → API |
| Anonymous sign-ins enabled | ✅ | Authentication → Sign In / Providers |
| JWT expiry = 3600 s | ✅ | Authentication → Sessions (or JWT Keys) |
| CAPTCHA | ❌ Skipped | Attack Protection left OFF for prototype |
| Rate limit on anonymous | Default (30/h/IP) | Can tighten later in Rate Limits |

Keep the `service_role` key out of the APK forever.

---

## 3. Flutter dependencies

Add to `pubspec.yaml`:

```yaml
dependencies:
  supabase_flutter: ^2.8.0   # or latest
  flutter_secure_storage: ^9.2.2
```

Then:

```bash
flutter pub get
```

---

## 4. Initialization (once, early in app lifecycle)

```dart
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

Future<void> initAuth() async {
  await Supabase.initialize(
    url: 'https://YOUR_PROJECT_REF.supabase.co',
    anonKey: 'YOUR_ANON_PUBLIC_KEY',
    authOptions: const FlutterAuthClientOptions(
      // persist session across restarts
      authFlowType: AuthFlowType.pkce, // default is fine
    ),
  );
}
```

Call this in `main()` before `runApp`, or in a bootstrap service.

---

## 5. First-boot vs subsequent launches

```dart
class AuthService {
  final _client = Supabase.instance.client;
  final _storage = const FlutterSecureStorage();

  /// Returns the permanent wallet / device id (UUID).
  Future<String> ensureUserId() async {
    // 1. Try restore existing session
    final session = _client.auth.currentSession;
    if (session != null && session.user != null) {
      return session.user!.id;
    }

    // 2. No session → first boot (or cleared storage)
    final res = await _client.auth.signInAnonymously();
    if (res.user == null) {
      throw Exception('Anonymous sign-in failed');
    }

    final userId = res.user!.id;

    // Optional: also persist a local flag so we never call signInAnonymously again
    await _storage.write(key: 'has_anonymous_session', value: 'true');

    return userId;
  }

  /// Call on every launch / resume to keep the 1 h token fresh.
  Future<void> refreshIfNeeded() async {
    final session = _client.auth.currentSession;
    if (session == null) return;

    // supabase_flutter auto-refreshes; force if you want
    await _client.auth.refreshSession();
  }

  String? get currentUserId => _client.auth.currentUser?.id;
}
```

Usage pattern:

```dart
final auth = AuthService();
final userId = await auth.ensureUserId();

// Lock identity for the rest of the app
// device_id = wallet_id = userId
// All future e2 paths: wallets/$userId/...
```

---

## 6. Rules for the rest of loca_v6

| Rule | Enforcement |
|------|-------------|
| `user_id` is immutable | Never regenerate; never fall back to `device_${timestamp}` |
| Tokens in UI are read-only | Come only from `GET wallets/{user_id}/client_device.json` |
| Never PUT `client_device.json` | Only chainz2 may write balances |
| No e2 credentials in APK | All catalog / balance / outbox calls are unauthenticated |
| Session lifetime | Access token 1 h; refresh token long-lived; client auto-refreshes |

---

## 7. Verification checklist (before moving to e2 reads/writes)

- [ ] `signInAnonymously()` succeeds and returns a UUID.
- [ ] Kill app → reopen → same UUID is restored.
- [ ] Wait > 1 h or call `refreshSession()` → new access token, same `user.id`.
- [ ] Supabase Dashboard → Authentication → Users shows the anonymous row (`is_anonymous = true`).
- [ ] No `service_role` key appears in any Dart file or build.

---

## 8. What is still paused (do not implement yet)

- Catalog GET from e2
- Balance GET from e2
- Outbox PUT for payment / txn / pending
- Any change to `device_registration_service.dart` beyond locking the new UUID
- Feature-flag cutover from `AppConfig.baseUrl`

Those belong to B4 / B5 and will be documented in a later sprint-burst once AUTH is confirmed working.

---

## 9. Decisions locked for Flutter side

| Topic | Decision |
|-------|----------|
| Provider | Supabase Auth (managed free tier) |
| Mode | Always anonymous |
| Token lifetime | 1 hour access + auto-refresh |
| CAPTCHA | Skipped for prototype |
| Identity key | `user.id` (UUID) = `device_id` = `wallet_id` |
| Persistence | supabase_flutter session + optional secure-storage flag |

---

**Next:** Once this AUTH path is verified on device, we proceed to testing the identity lock, then open B4 (reads) on a separate instruction set.
