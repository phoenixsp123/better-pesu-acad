import 'package:flutter/material.dart';
import '../state/app_state.dart';

Future<void> showPesuLoginDialog(BuildContext context, AppState state) async {
  await showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => _PesuLoginDialog(state: state),
  );
}

class _PesuLoginDialog extends StatefulWidget {
  final AppState state;
  const _PesuLoginDialog({required this.state});

  @override
  State<_PesuLoginDialog> createState() => _PesuLoginDialogState();
}

class _PesuLoginDialogState extends State<_PesuLoginDialog> {
  final _userCtrl = TextEditingController();
  final _passCtrl = TextEditingController();
  final _otpCtrl = TextEditingController();

  bool _awaitingOtp = false;
  bool _loading = false;
  String? _error;
  String _otpInfo = 'Enter the OTP sent to your registered email/mobile.';

  @override
  void dispose() {
    _userCtrl.dispose();
    _passCtrl.dispose();
    _otpCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      if (_awaitingOtp) {
        final res = await widget.state.verifyPesuOtp(_otpCtrl.text);
        if (!mounted) return;
        if (res.success) {
          Navigator.of(context).pop();
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(res.message)),
          );
          return;
        }
        setState(() {
          _awaitingOtp = res.requiresOtp;
          _error = res.message;
        });
      } else {
        final res = await widget.state.loginPesu(_userCtrl.text, _passCtrl.text);
        if (!mounted) return;
        if (res.success) {
          Navigator.of(context).pop();
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(res.message)),
          );
          return;
        }
        if (res.requiresOtp) {
          setState(() {
            _awaitingOtp = true;
            _otpInfo = res.message;
          });
        } else {
          setState(() => _error = res.message);
        }
      }
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _resendOtp() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final msg = await widget.state.pesuService.resendOtp();
    if (mounted) {
      setState(() {
        _loading = false;
        _otpInfo = msg;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.state.theme;
    return AlertDialog(
      backgroundColor: t.bgCard,
      title: const Text('Connect PESU Academy'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Credentials go directly from your device to pesuacademy.com and are never sent anywhere else.',
              style: TextStyle(fontSize: 12, color: t.textSubtle),
            ),
            const SizedBox(height: 14),
            if (!_awaitingOtp) ...[
              TextField(
                controller: _userCtrl,
                decoration: const InputDecoration(
                  labelText: 'PRN / SRN / Username',
                  hintText: 'e.g. PES1UG24CS001',
                ),
                textInputAction: TextInputAction.next,
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _passCtrl,
                obscureText: true,
                decoration: const InputDecoration(labelText: 'Password'),
                onSubmitted: (_) => _submit(),
              ),
            ] else ...[
              Text(_otpInfo, style: TextStyle(fontSize: 12.5, color: t.textSubtle)),
              const SizedBox(height: 10),
              TextField(
                controller: _otpCtrl,
                keyboardType: TextInputType.number,
                maxLength: 6,
                decoration: const InputDecoration(labelText: 'One-Time Password (OTP)'),
                onSubmitted: (_) => _submit(),
              ),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: _loading ? null : _resendOtp,
                  child: const Text('Resend OTP'),
                ),
              ),
            ],
            if (_error != null) ...[
              const SizedBox(height: 10),
              Text(_error!, style: const TextStyle(color: Color(0xFFF87171), fontSize: 12)),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _loading ? null : () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _loading ? null : _submit,
          child: Text(_loading
              ? (_awaitingOtp ? 'Verifying…' : 'Logging in…')
              : (_awaitingOtp ? 'Verify OTP' : 'Log In')),
        ),
      ],
    );
  }
}
