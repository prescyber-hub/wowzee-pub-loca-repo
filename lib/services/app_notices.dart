import 'package:flutter/material.dart';

/// App-wide snackbar channel for services that have no BuildContext.
///
/// Wired into MaterialApp.scaffoldMessengerKey in main.dart. Used so a
/// refusal (e.g. "one download at a time") reaches the person no matter
/// which of the several Download / Resume / Restart buttons they tapped.
class AppNotices {
  AppNotices._();

  static final GlobalKey<ScaffoldMessengerState> messengerKey =
      GlobalKey<ScaffoldMessengerState>();

  static void show(String message) {
    final messenger = messengerKey.currentState;
    if (messenger == null) {
      debugPrint('ℹ️ notice (no messenger yet): $message');
      return;
    }
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          backgroundColor: Colors.blueGrey,
        ),
      );
  }
}
