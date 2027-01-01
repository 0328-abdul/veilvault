import 'portable_recovery.dart';
import 'package:flutter/services.dart';
import '../../experience.dart';
import 'package:flutter/material.dart';
import 'auth_service.dart';

class AuthScreen extends StatefulWidget {
  final bool autoPrompt;
  final AuthService authService;
  final Future<void> Function(String, AuthService, int) onUnlocked;

  const AuthScreen({
    super.key,
    required this.authService,
    this.autoPrompt = false,
    required this.onUnlocked,
  });

  @override
  State<AuthScreen> createState() => _AuthScreenState();
}

class _AuthScreenState extends State<AuthScreen> {
  final _passwordController = TextEditingController();
  final _confirmController = TextEditingController();

  int? _intent;
  bool _visible = false;
  bool _useRecovery = false;
  bool _bio = false;
  int _failures = 0;
  DateTime _retryAfter = DateTime.fromMillisecondsSinceEpoch(0);

  @override
  void dispose() {
    _passwordController.dispose();
    _confirmController.dispose();
    super.dispose();
  }

  bool _isInit = false;
  bool _isVaultSetup = false;
  bool _isLoading = false;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _checkVaultStatus();
  }

  Future<void> _checkVaultStatus() async {
    final bool isSetup;
    try {
      isSetup = await widget.authService.isVaultInitialized();
    } catch (_) {
      if (mounted) setState(() => _errorMessage = 'Secure storage is unavailable. Existing files have been preserved.');
      return;
    }
    if (!mounted) return;
    setState(() {
      _errorMessage = null;
      _isVaultSetup = isSetup;
      _isInit = true;
    });

    if (isSetup && await widget.authService.isBiometricsEnabled() && mounted) {
      setState(() => _bio = true);
      if (widget.autoPrompt && WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
        await _tryBiometricUnlock();
      }
    }
  }

  Future<void> _tryBiometricUnlock() async {
    if (!mounted || _isLoading) return;
    setState(() { _isLoading = true; _errorMessage = null; });
    try {
      final password = await widget.authService.authenticateWithBiometrics();
      if (mounted && password != null) {
        await widget.onUnlocked(password, widget.authService, 0);
      }
    } catch (e) {
      if (mounted) {
        setState(() => _errorMessage = e is PlatformException
            ? e.message ?? 'Use your master password.'
            : 'Unlock with your password and enable biometrics again in Settings.');
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _handleSetup() async {
    if (_isLoading) return;
    final pass = _passwordController.text.trim();
    final confirm = _confirmController.text.trim();

    if (pass.length < 12) {
      setState(() => _errorMessage = 'Password must be at least 12 characters');
      return;
    }
    if (pass != confirm) {
      setState(() => _errorMessage = 'Passwords do not match');
      return;
    }

    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      await widget.authService.setupMasterPassword(pass);
      if (mounted) await widget.onUnlocked(pass, widget.authService, _intent == 0 ? 3 : (_intent ?? 0));
      if (mounted) setState(() { _isLoading = false; _isVaultSetup = true; });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _errorMessage = 'Could not save the password. Please retry.';
      });
    }
  }

  Future<void> _handleUnlock({bool portable = false}) async {
    if (_isLoading) return;
    if (DateTime.now().isBefore(_retryAfter)) {
      setState(() => _errorMessage = 'Please wait 30 seconds before trying again.');
      return;
    }
    final pass = _passwordController.text.trim();

    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    AuthService? selected;
    String? recovered;
    try {
      if (portable) {
        recovered = await PortableRecovery.pick(context, null);
        if (!mounted) return;
        if (recovered == null) {
          setState(() => _isLoading = false);
          return;
        }
        selected = await widget.authService.match(recovered);
      } else if (_useRecovery) {
        try { recovered = await widget.authService.recover(pass); } on Exception { recovered = null; }
        if (recovered != null) selected = widget.authService;
      } else {
        selected = await widget.authService.match(pass);
      }
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _errorMessage = 'Unable to read vault credentials. Please retry.';
      });
      return;
    }
    if (selected != null) {
      try {
        if (mounted) await widget.onUnlocked(recovered ?? pass, selected, 0);
      } catch (e) {
        if (mounted) setState(() => _errorMessage = friendly(e));
      } finally {
        if (mounted) setState(() => _isLoading = false);
      }
    } else {
      if (!mounted) return;
      _failures++;
      if (_failures >= 5) _retryAfter = DateTime.now().add(const Duration(seconds: 30));
      setState(() {
        _isLoading = false;
        _errorMessage = portable ? 'This recovery file does not match a current vault.'
              : _useRecovery ? 'Invalid recovery key for this device' : 'Incorrect master password';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_isInit && _errorMessage != null) {
      return Scaffold(body: SafeArea(child: Center(child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(_errorMessage!, textAlign: TextAlign.center),
          FilledButton(onPressed: () {
            setState(() => _errorMessage = null);
            _checkVaultStatus();
          }, child: const Text('Retry')),
        ]),
      ))));
    }
    if (!_isInit) {
      return const Scaffold(
        body: Center(child: CircularProgressIndicator()),
      );
    }

    if (!_isVaultSetup && _intent == null) {
      return Scaffold(body: SafeArea(child: Center(child: SingleChildScrollView(
        padding: const EdgeInsets.all(24), child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420), child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Image.asset('assets/icon/app_icon.png', height: 78),
              const SizedBox(height: 20),
              Text('VeilVault', textAlign: TextAlign.center, style: Theme.of(context).textTheme.headlineMedium),
              const SizedBox(height: 8),
              const Text('Private files, protected on your device.', textAlign: TextAlign.center),
          const SizedBox(height: 12),
          const Text('After setup, save your recovery file and code separately, then make an encrypted backup. See Settings → Setup checklist.',
              textAlign: TextAlign.center),
          const SizedBox(height: 24),
              FilledButton.icon(onPressed: () => setState(() => _intent = 0), icon: const Icon(Icons.add), label: const Text('Create new vault')),
              OutlinedButton.icon(onPressed: () => setState(() => _intent = 1), icon: const Icon(Icons.cloud_download_outlined), label: const Text('Restore from Google Drive')),
              OutlinedButton.icon(onPressed: () => setState(() => _intent = 2), icon: const Icon(Icons.folder_open), label: const Text('Restore from file')),

          ]))))));
    }
    return Scaffold(
      appBar: _isVaultSetup ? null : AppBar(leading: BackButton(onPressed: () => setState(() {
        _intent = null; _passwordController.clear(); _confirmController.clear(); _errorMessage = null;
      }))),
      body: SafeArea(child: Center(child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: SingleChildScrollView(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(20),
                  child: Image.asset(
                    'assets/icon/app_icon.png',
                    width: 90,
                    height: 90,
                    fit: BoxFit.cover,
                  ),
                ),
                const SizedBox(height: 16),
                Text(
                  _isVaultSetup ? 'Unlock VeilVault' : 'Set master password',
                  style: TextStyle(
                    fontSize: 24,
                    fontWeight: FontWeight.bold,
                    color: Theme.of(context).colorScheme.onSurface,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  _isVaultSetup
                  ? (_useRecovery ? 'Use this device’s key here and again as the current password in Settings to change your password.' : 'Enter your master password')
                  : _intent == 0 ? 'Use at least 12 characters. Without a password or a previously saved recovery key you cannot unlock your files.'
                  : 'First set a password for this new vault. Then choose your backup and use its original password or portable recovery file and code.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
                ),
                const SizedBox(height: 32),
                TextField(
                  controller: _passwordController,
                  enableSuggestions: false,
                  autocorrect: false,
                  obscureText: !_visible,
                  decoration: InputDecoration(
                    labelText: _useRecovery ? 'Recovery key' : 'Master password',
                  suffixIcon: IconButton(tooltip: 'Show or hide', icon: Icon(_visible ? Icons.visibility_off : Icons.visibility),
                    onPressed: () => setState(() => _visible = !_visible)),
                    focusedBorder: OutlineInputBorder(
                      borderSide: BorderSide(color: Theme.of(context).colorScheme.primary),
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                ),
                if (!_isVaultSetup) ...[
                  ValueListenableBuilder<TextEditingValue>(
                    valueListenable: _passwordController,
                    builder: (_, value, child) {
                    final pass = value.text.trim();
                    final score = pass.length < 12 ? 0.25 : pass.split('').toSet().length < 6 ? 0.4 : pass.length < 18 ? 0.7 : 1.0;
                    return Column(children: [
                      LinearProgressIndicator(value: pass.isEmpty ? 0 : score),
                      Text(score < .5 ? 'Use 12+ characters with more variety' : score < 1 ? 'Try a longer passphrase' : 'Long passphrase • keep it unique'),
                    ]);
                  },
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    controller: _confirmController,
                    obscureText: true,
                    decoration: InputDecoration(
                      labelText: 'Confirm master password',
                      focusedBorder: OutlineInputBorder(
                        borderSide: BorderSide(color: Theme.of(context).colorScheme.primary),
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                  ),
                ],
                if (_errorMessage != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    _errorMessage!,
                    style: TextStyle(color: Theme.of(context).colorScheme.error),
                  ),
                ],
                const SizedBox(height: 24),
                ElevatedButton(
                  onPressed: _isLoading ? null : (_isVaultSetup ? _handleUnlock : _handleSetup),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFFFFD700),
                    foregroundColor: Colors.black,
                    minimumSize: const Size.fromHeight(50),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  child: _isLoading
                      ? const SizedBox(
                          height: 20,
                          width: 20,
                          child: CircularProgressIndicator(strokeWidth: 2, color: Colors.black),
                        )
                      : Text(_isVaultSetup ? 'Unlock vault' : _intent == 0 ? 'Create my vault' : 'Continue to restore'),
                ),
                if (_isVaultSetup) TextButton(onPressed: _isLoading ? null : () => setState(() {
                _useRecovery = !_useRecovery; _visible = false; _errorMessage = null; _passwordController.clear();
              }), child: Text(_useRecovery ? 'Use password' : 'Use device recovery key')),
              if (_isVaultSetup) TextButton(
                  onPressed: _isLoading ? null : () => _handleUnlock(portable: true),
                  child: const Text('Use recovery file'),
                ),
                if (_isVaultSetup && _bio) ...[
                  const SizedBox(height: 16),
                  OutlinedButton.icon(
                    icon: const Icon(Icons.fingerprint),
                    onPressed: _isLoading ? null : _tryBiometricUnlock,
                    label: const Text('Unlock with biometrics'),
                  ),
                ],
              ],
            ),
          ),
        ),
      ))),
    );
  }
}
