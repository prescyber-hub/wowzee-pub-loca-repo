import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:web3dart/crypto.dart';
import 'package:web3dart/web3dart.dart';

import '../config/app_config.dart';
import 'wallet_key_service.dart';

/// Device-signed path to StToken on Celo Sepolia only.
///
///   bindDevice / requestRedeem / spend / balanceOf
///
/// RPC + contract come from [AppConfig] embeds. The APK never calls Termux,
/// chainz2 HTTP, or drip endpoints — gas is funded off-device (desk faucet).
/// chainz2 indexer watches the same contract and updates local SQL.
class ChainClient {
  ChainClient._();
  static final ChainClient instance = ChainClient._();

  static const _abi = '''[
    {"name":"bindDevice","type":"function","stateMutability":"nonpayable",
     "inputs":[{"name":"deviceIdHash","type":"bytes32"},{"name":"msisdnHash","type":"bytes32"}],"outputs":[]},
    {"name":"requestRedeem","type":"function","stateMutability":"nonpayable",
     "inputs":[{"name":"boundCodeHash","type":"bytes32"}],"outputs":[]},
    {"name":"spend","type":"function","stateMutability":"nonpayable",
     "inputs":[{"name":"amount","type":"uint256"},{"name":"itemId","type":"bytes32"}],"outputs":[]},
    {"name":"balanceOf","type":"function","stateMutability":"view",
     "inputs":[{"name":"who","type":"address"}],"outputs":[{"name":"","type":"uint256"}]}
  ]''';

  Web3Client? _client;
  DeployedContract? _contract;
  int _chainId = 0;

  Future<bool> _ready({bool needContract = false}) async {
    // MVP: Celo off — every mint/spend/bind path no-ops cleanly.
    if (!AppConfig.celoEnabled) {
      return false;
    }
    if (_client != null && (!needContract || _contract != null)) {
      return true;
    }
    final rpc = AppConfig.celoRpcDefault;
    final addr = AppConfig.celoContractDefault;
    _chainId = AppConfig.celoChainIdDefault;
    if (rpc.isEmpty) {
      debugPrint('⛓ no RPC embed');
      return false;
    }
    _client = Web3Client(rpc, http.Client());
    if (addr.isEmpty) {
      debugPrint('⛓ no contract embed');
      _contract = null;
      return !needContract;
    }
    try {
      // web3dart requires EIP-55; accept lower/mixed embeds via enforceEip55: false
      final contractAddr = EthereumAddress.fromHex(addr, enforceEip55: false);
      _contract = DeployedContract(
        ContractAbi.fromJson(_abi, 'StToken'),
        contractAddr,
      );
      debugPrint(
        '⛓ contract ${contractAddr.hexEip55} chainId=$_chainId rpc=$rpc',
      );
    } catch (e) {
      debugPrint('⛓ bad contract embed $addr: $e');
      _contract = null;
      return !needContract;
    }
    return true;
  }

  Future<bool> get rpcReachable async {
    if (!await _ready(needContract: false)) return false;
    try {
      await _client!.getBlockNumber().timeout(const Duration(seconds: 8));
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<EthPrivateKey?> _key() => WalletKeyService.instance.key();

  /// Wei on the device key (null if RPC/key unavailable). Desk funds this.
  Future<BigInt?> celoBalance() async {
    if (!await _ready(needContract: false)) return null;
    final key = await _key();
    if (key == null) return null;
    try {
      final bal = await _client!.getBalance(key.address);
      return bal.getInWei;
    } catch (e) {
      debugPrint('⛓ balance read failed: $e');
      return null;
    }
  }

  Uint8List _b32(String text) {
    final h = keccak256(utf8.encode(text));
    return Uint8List.fromList(h);
  }

  /// Unset MSISDN must be bytes32(0), not keccak("").
  Uint8List _msisdnHash(String msisdn) {
    final s = msisdn.trim();
    if (s.isEmpty) return Uint8List(32);
    return _b32(s);
  }

  Future<String?> _send(ContractFunction fn, List args, EthPrivateKey key) async {
    final client = _client!;
    final contract = _contract!;
    EtherAmount? gasPrice;
    try {
      gasPrice = await client.getGasPrice();
    } catch (_) {}
    final bal = await client.getBalance(key.address);
    debugPrint(
      '⛓ ${fn.name} from=${key.address.hex} balWei=${bal.getInWei} gasPrice=$gasPrice',
    );
    if (bal.getInWei == BigInt.zero) {
      debugPrint(
        '⛓ ${fn.name} aborted: 0 CELO on device — fund via desk faucet/drip, not APK→Termux',
      );
      return null;
    }
    final tx = Transaction.callContract(
      contract: contract,
      function: fn,
      parameters: args,
      maxGas: 250000,
      gasPrice: gasPrice,
    );
    final hash = await client.sendTransaction(key, tx, chainId: _chainId);
    debugPrint('⛓ ${fn.name} submitted $hash');
    // Wait for mine (or timeout) so UI does not treat mempool as success.
    final ok = await _waitReceipt(hash);
    if (!ok) {
      debugPrint('⛓ ${fn.name} not confirmed: $hash');
      return null;
    }
    debugPrint('⛓ ${fn.name} confirmed $hash');
    return hash;
  }

  Future<bool> _waitReceipt(String hash, {int attempts = 40}) async {
    final client = _client;
    if (client == null || hash.isEmpty) return false;
    final h = hash.startsWith('0x') ? hash : '0x$hash';
    for (var i = 0; i < attempts; i++) {
      try {
        final r = await client.getTransactionReceipt(h);
        if (r != null) {
          // status true = success; false = revert
          final st = r.status;
          if (st == true) return true;
          if (st == false) return false;
          return true; // some RPCs omit status on success
        }
      } catch (e) {
        debugPrint('⛓ receipt poll: $e');
      }
      await Future<void>.delayed(const Duration(seconds: 2));
    }
    // Still pending after ~80s — do not claim success
    return false;
  }

  /// Claim this address as the device. Registration: pass no msisdn (zero hash).
  /// SMS pay may re-bind with msisdn for that submission only.
  Future<bool> bindDevice(String deviceId, {String msisdn = ''}) async {
    _client = null;
    _contract = null;
    if (!await _ready(needContract: true)) {
      debugPrint('⛓ bindDevice aborted: no contract/RPC');
      return false;
    }
    final key = await _key();
    if (key == null) {
      debugPrint('⛓ bindDevice aborted: no key');
      return false;
    }
    debugPrint('⛓ bindDevice deviceId=$deviceId addr=${key.address.hex}');
    try {
      final hash = await _send(
        _contract!.function('bindDevice'),
        [_b32(deviceId), _msisdnHash(msisdn)],
        key,
      );
      debugPrint('⛓ DeviceBound tx $hash');
      return hash != null && hash.isNotEmpty;
    } catch (e) {
      debugPrint('⛓ bindDevice failed: $e');
      return false;
    }
  }

  /// Ask to redeem a TAC. Hash binds the code to this address.
  Future<bool> requestRedeem(String code) async {
    if (!await _ready(needContract: true)) return false;
    final key = await _key();
    if (key == null) return false;
    try {
      final packed = Uint8List.fromList([
        ...utf8.encode(code.trim()),
        ...key.address.addressBytes,
      ]);
      final hash = await _send(
        _contract!.function('requestRedeem'),
        [Uint8List.fromList(keccak256(packed))],
        key,
      );
      return hash != null && hash.isNotEmpty;
    } catch (e) {
      debugPrint('⛓ requestRedeem failed: $e');
      return false;
    }
  }

  /// Burn `amount` ST for an item. The indexer records the Spent event.
  Future<bool> spend(int amount, String item) async {
    if (!await _ready(needContract: true)) return false;
    final key = await _key();
    if (key == null) return false;
    try {
      final hash = await _send(
        _contract!.function('spend'),
        [BigInt.from(amount), _b32(item)],
        key,
      );
      return hash != null && hash.isNotEmpty;
    } catch (e) {
      debugPrint('⛓ spend failed: $e');
      return false;
    }
  }

  /// On-chain balance. Null if the chain is not configured.
  Future<int?> balanceOf() async {
    if (!await _ready(needContract: true)) return null;
    final key = await _key();
    if (key == null) return null;
    try {
      final out = await _client!.call(
        contract: _contract!,
        function: _contract!.function('balanceOf'),
        params: [key.address],
      );
      return (out.first as BigInt).toInt();
    } catch (e) {
      debugPrint('⛓ balanceOf failed: $e');
      return null;
    }
  }
}
