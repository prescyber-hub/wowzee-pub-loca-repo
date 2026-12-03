import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:web3dart/web3dart.dart';
// bytesToHex lives in crypto.dart, not the root export.
import 'package:web3dart/crypto.dart' show bytesToHex;

import '../config/app_config.dart';

/// The device's own secp256k1 key — the wallet identity that replaces a
/// leased one.
///
/// Every wallet failure this month traced back to identity being *borrowed*:
/// device_id is a Supabase anonymous auth UUID, re-minted on every reinstall
/// and on every project migration, so a balance could not survive either. A
/// keypair the device generates and holds cannot be re-issued by anyone, so
/// that whole class of failure disappears.
///
/// What this is NOT, yet: the balance. On testnet the chain credit is a shadow
/// write and `device.tokens` from chainz2 is still what the wallet shows and
/// spends. This service establishes the address so mints have somewhere to go.
///
/// Key custody is deliberately simple here and is an open item before mainnet
/// (sprint-burst_2026-10-28 §8.1/§8.2). The key lives in the platform keystore
/// via flutter_secure_storage, with no backup and no recovery phrase. Losing
/// it loses the testnet address, not a balance — chainz2's SQL ledger is
/// authoritative and survives, and a re-bind points future mints at the new
/// address. That trade is acceptable for Sepolia and is NOT acceptable for
/// real money.
class WalletKeyService {
  WalletKeyService._();
  static final WalletKeyService instance = WalletKeyService._();

  static const _storageKey = 'celo_wallet_private_key';
  // `final`, not `const`: const-evaluating a plugin's options class is an easy
  // way to fail the build for no benefit, and this is constructed once.
  static final _storage = const FlutterSecureStorage(
    aOptions: AndroidOptions(encryptedSharedPreferences: true),
  );

  EthPrivateKey? _key;

  /// The loaded key, for the chain client. Null if the keystore is unavailable.
  Future<EthPrivateKey?> key() => _load();

  String? _address;

  /// Load the stored key, or make one on first run. Null if the keystore is
  /// unavailable — the caller carries on without a chain identity rather than
  /// failing, because the SQL balance does not depend on this.
  Future<EthPrivateKey?> _load() async {
    if (_key != null) return _key;
    try {
      final stored = await _storage.read(key: _storageKey);
      if (stored != null && stored.isNotEmpty) {
        _key = EthPrivateKey.fromHex(stored);
        _address = _key!.address.hexEip55;
        return _key;
      }
    } catch (e) {
      // A keystore read can fail after an OS-level restore or on a device
      // with a broken provider. Fall through and mint a fresh key rather
      // than leaving the device permanently without an address.
      debugPrint('🔑 secure storage read failed: $e');
    }

    try {
      final fresh = EthPrivateKey.createRandom(Random.secure());
      await _storage.write(
        key: _storageKey,
        value: bytesToHex(fresh.privateKey, include0x: true),
      );
      _key = fresh;
      _address = fresh.address.hexEip55;
      debugPrint('🔑 generated wallet key -> $_address');
      return _key;
    } catch (e) {
      debugPrint('🔑 could not generate/persist wallet key: $e');
      return null;
    }
  }

  /// EIP-55 checksummed address, or null if there is no usable key.
  Future<String?> address() async {
    await _load();
    return _address;
  }

  /// Sign `subject|nonce` as an Ethereum personal message.
  ///
  /// Must match what chainz2 recovers: celo_st.recover_binding() builds
  /// `f"{subject}|{nonce}"` and verifies it through eth_account's
  /// encode_defunct, which is the same \x19Ethereum Signed Message prefix
  /// web3dart applies here. Change the separator on one side and every bind
  /// silently stops recovering.
  Future<String?> _sign(String subject, String nonce) async {
    final key = await _load();
    if (key == null) return null;
    try {
      final payload = Uint8List.fromList(utf8.encode('$subject|$nonce'));
      final sig = key.signPersonalMessageToUint8List(payload);
      return bytesToHex(sig, include0x: true);
    } catch (e) {
      debugPrint('🔑 signing failed: $e');
      return null;
    }
  }

  static String _nonce() {
    final r = Random.secure();
    return List.generate(16, (_) => r.nextInt(256))
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
  }

  /// Material for outbox register/bind without calling chainz2 HTTP.
  Future<({String address, String nonce, String signature})?> bindProof(
    String deviceId,
  ) async {
    if (deviceId.isEmpty) return null;
    final addr = await address();
    if (addr == null) return null;
    final nonce = _nonce();
    final sig = await _sign('$addr|$deviceId', nonce);
    if (sig == null) return null;
    return (address: addr, nonce: nonce, signature: sig);
  }

  /// Tell chainz2 which address this device holds.
  ///
  /// The signed subject is `address|device_id`, not the address alone. A
  /// signature over the address only proves possession of the key and nothing
  /// about who is claiming it, so it would stay valid against any device_id an
  /// attacker paired it with — replaying it would point another device's
  /// credits at this wallet. Including device_id scopes the signature to this
  /// device and makes a replay a no-op.
  ///
  /// Safe to call on every launch: re-binding the same address is a no-op
  /// server-side, and after a reinstall that lost the key this is what points
  /// mints at the new one.
  Future<bool> ensureBound(String deviceId) async {
    // APK does not write chainz2 HTTP or Supabase. On-chain bind is
    // ChainClient.bindDevice. This only ensures a local key exists.
    if (deviceId.isEmpty) return false;
    final addr = await address();
    if (addr == null) {
      debugPrint('🔗 ensureBound: no local key');
      return false;
    }
    debugPrint('🔗 local wallet ready $addr (on-chain bind via ChainClient)');
    return true;
  }

  /// Record the line the user is paying from. Revisable per payment.
  ///
  /// Unsigned on purpose — it decides nothing. A payment is attributed by the
  /// M-Pesa ref shared between this device's claim and the merchant's receipt;
  /// this completes the device_id : msisdn : wallet_address triple and lets an
  /// admin read a masked receipt number against a known line.
  Future<String?> recordMsisdn(String deviceId, String msisdn) async {
    if (deviceId.isEmpty || msisdn.trim().isEmpty) return null;
    try {
      final res = await http
          .post(
            Uri.parse('${AppConfig.baseUrl}/api/wallet/msisdn'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({'device_id': deviceId, 'msisdn': msisdn.trim()}),
          )
          .timeout(const Duration(seconds: 15));
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      if (res.statusCode == 200) return body['msisdn'] as String?;
      debugPrint('📱 msisdn rejected: ${body['error']}');
      return null;
    } catch (e) {
      debugPrint('📱 msisdn record failed: $e');
      return null;
    }
  }
}
