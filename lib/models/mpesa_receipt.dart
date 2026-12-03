import 'package:uuid/uuid.dart';
import 'package:crypto/crypto.dart';
import 'dart:convert';

enum ZapStatus { none, pending, completed, failed }

class MpesaReceipt {
  final String id;
  final String senderPhone;
  final String receiverPhone;
  final double amount;
  final DateTime timestamp;
  final String txnId;
  final String receiptNumber;
  final String rawText;
  final Map<String, double> nluConfidence;
  final ZapStatus zapStatus;
  final double miningReward;
  final String? peerDeviceId;
  final String? createdAt;
  final String contentHash;

  MpesaReceipt({
    String? id,
    required this.senderPhone,
    required this.receiverPhone,
    required this.amount,
    required this.timestamp,
    required this.txnId,
    required this.receiptNumber,
    required this.rawText,
    required this.nluConfidence,
    this.zapStatus = ZapStatus.none,
    this.miningReward = 0.0,
    this.peerDeviceId,
    this.createdAt,
    String? contentHash, // Add optional parameter for hash
  }) :
    id = id ?? const Uuid().v4(),
    contentHash = contentHash ?? sha256.convert(utf8.encode(rawText)).toString();

  MpesaReceipt copyWith({
    String? id,
    String? senderPhone,
    String? receiverPhone,
    double? amount,
    DateTime? timestamp,
    String? txnId,
    String? receiptNumber,
    String? rawText,
    Map<String, double>? nluConfidence,
    ZapStatus? zapStatus,
    double? miningReward,
    String? peerDeviceId,
    String? createdAt,
  }) {
    return MpesaReceipt(
      id: id ?? this.id,
      senderPhone: senderPhone ?? this.senderPhone,
      receiverPhone: receiverPhone ?? this.receiverPhone,
      amount: amount ?? this.amount,
      timestamp: timestamp ?? this.timestamp,
      txnId: txnId ?? this.txnId,
      receiptNumber: receiptNumber ?? this.receiptNumber,
      rawText: rawText ?? this.rawText,
      nluConfidence: nluConfidence ?? this.nluConfidence,
      zapStatus: zapStatus ?? this.zapStatus,
      miningReward: miningReward ?? this.miningReward,
      peerDeviceId: peerDeviceId ?? this.peerDeviceId,
      createdAt: createdAt ?? this.createdAt,
    );
  }

  bool get isValid => nluConfidence['overall']! > 0.8;

  String get peerId {
    final phones = [senderPhone, receiverPhone];
    phones.sort((a, b) => int.parse(a).compareTo(int.parse(b)));
    return '${phones[0]}_${phones[1]}_$txnId';
  }



  Map<String, dynamic> toMap() => {
    'id': id,
    'sender_phone': senderPhone,
    'receiver_phone': receiverPhone,
    'amount': amount,
    'timestamp': timestamp.toIso8601String(),
    'txn_id': txnId,
    'receipt_number': receiptNumber,
    'raw_text': rawText,
    'nlu_confidence': nluConfidence.toString(), // Serialize as string for DB
    'zap_status': zapStatus.toString().split('.').last,
    'mining_reward': miningReward,
    'peer_device_id': peerDeviceId,
    'created_at': createdAt ?? DateTime.now().toIso8601String(),
    'content_hash': contentHash, // Add hash to persisted data
  };

  factory MpesaReceipt.fromMap(Map<String, dynamic> map) {
    final confidenceStr = map['nlu_confidence'] as String?;
    Map<String, double> confidence = {};
    if (confidenceStr != null) {
      // Simple parsing; improve with JSON in production
      confidence = {'amount': 0.95, 'phones': 0.95, 'timestamp': 0.95}; // Placeholder
    }
    
    final rawText = map['raw_text'] ?? '';
    final existingHash = map['content_hash'] as String?;
    
    // Calculate hash if missing (backward compatibility)
    final contentHash = existingHash ?? sha256.convert(utf8.encode(rawText)).toString();
    
    return MpesaReceipt(
      id: map['id'],
      senderPhone: map['sender_phone'] ?? '',
      receiverPhone: map['receiver_phone'] ?? '',
      amount: (map['amount'] ?? 0).toDouble(),
      timestamp: DateTime.tryParse(map['timestamp'] ?? '') ?? DateTime.now(),
      txnId: map['txn_id'] ?? '',
      receiptNumber: map['receipt_number'] ?? '',
      rawText: rawText,
      nluConfidence: confidence,
      zapStatus: ZapStatus.values.firstWhere(
        (e) => e.toString().split('.').last == (map['zap_status'] ?? 'none'),
        orElse: () => ZapStatus.none,
      ),
      miningReward: (map['mining_reward'] ?? 0).toDouble(),
      peerDeviceId: map['peer_device_id'],
      createdAt: map['created_at'],
      contentHash: contentHash, // Pass hash through constructor
    );
  }

}