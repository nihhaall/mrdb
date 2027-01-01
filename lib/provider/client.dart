import 'package:flutter/material.dart';

class ClientProvider extends ChangeNotifier {
  String? _clientId;

  String? get clientId => _clientId;

  void setClientId(String? id) {
    final normalized = (id == null || id.trim().isEmpty) ? null : id.trim();
    if (_clientId == normalized) return;
    _clientId = normalized;
    notifyListeners();
  }
}
