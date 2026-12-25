import 'package:flutter/material.dart';

// Localizations
import 'package:chameleonultragui/generated/i18n/app_localizations.dart';

/// Asks for a port and stays open until [onConnect] succeeds for it.
class ManualConnect extends StatefulWidget {
  const ManualConnect({super.key, required this.onConnect});

  final Future<bool> Function(String port) onConnect;

  @override
  State<ManualConnect> createState() => ManualConnectState();
}

class ManualConnectState extends State<ManualConnect> {
  final TextEditingController portController = TextEditingController();
  bool _connecting = false;
  bool _failed = false;

  @override
  void dispose() {
    portController.dispose();
    super.dispose();
  }

  Future<void> _connect() async {
    setState(() {
      _connecting = true;
      _failed = false;
    });

    final connected = await widget.onConnect(portController.text);
    if (!mounted) {
      return;
    }

    if (connected) {
      Navigator.of(context).pop();
      return;
    }

    setState(() {
      _connecting = false;
      _failed = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    var localizations = AppLocalizations.of(context)!;

    return AlertDialog(
      title: Text(localizations.connect_manually),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: portController,
            enabled: !_connecting,
            onChanged: (_) => setState(() => _failed = false),
            decoration: InputDecoration(
              labelText: localizations.port,
              hintText: localizations.port_hint,
              errorText: _failed
                  ? localizations.connection_failed(portController.text)
                  : null,
              errorMaxLines: 5,
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () {
            Navigator.of(context).pop();
          },
          child: Text(localizations.cancel),
        ),
        TextButton(
          onPressed: _connecting || portController.text.isEmpty
              ? null
              : _connect,
          child: Text(localizations.connect),
        ),
      ],
    );
  }
}
