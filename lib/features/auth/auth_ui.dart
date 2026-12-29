import 'package:flutter/material.dart';
import 'auth_service.dart';

class AuthScreen extends StatefulWidget {
  final AuthService authService;
  final Function(String password) onUnlocked;

  const AuthScreen({
    super.key,
    required this.authService,
    required this.onUnlocked,
  });

  @override
  State<AuthScreen> createState() => _AuthScreenState();
}

class _AuthScreenState extends State<AuthScreen> {
  final _passwordController = TextEditingController();
  final _confirmController = TextEditingController();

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

    if (isSetup) {
      _tryBiometricUnlock(isAutoPrompt: true);
    }
  }

  Future<void> _tryBiometricUnlock({bool isAutoPrompt = false}) async {
    try {
      final password = await widget.authService.authenticateWithBiometrics();
      if (mounted && password != null) {
        widget.onUnlocked(password);
      }
    } catch (e) {
      if (!isAutoPrompt && mounted) {
        final errStr = e.toString().toLowerCase();
        final isLockout = errStr.contains('lockedout') || errStr.contains('lockout') || errStr.contains('many attempts');
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              isLockout
                  ? 'Too many failed biometric attempts. Please unlock using your Master Password.'
                  : e.toString().replaceAll('Exception: ', ''),
            ),
            backgroundColor: Colors.amber[900],
          ),
        );
      }
    }
  }

  Future<void> _handleSetup() async {
    if (_isLoading) return;
    final pass = _passwordController.text.trim();
    final confirm = _confirmController.text.trim();

    if (pass.length < 6) {
      setState(() => _errorMessage = 'Password must be at least 6 characters');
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
      if (mounted) widget.onUnlocked(pass);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _errorMessage = 'Could not save the password. Please retry.';
      });
    }
  }

  Future<void> _handleUnlock() async {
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

    final bool isValid;
    try {
      isValid = await widget.authService.verifyPassword(pass);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _errorMessage = 'Unable to read vault credentials. Please retry.';
      });
      return;
    }
    if (isValid) {
      if (mounted) widget.onUnlocked(pass);
    } else {
      if (!mounted) return;
      _failures++;
      if (_failures >= 5) _retryAfter = DateTime.now().add(const Duration(seconds: 30));
      setState(() {
        _isLoading = false;
        _errorMessage = 'Incorrect Master Password';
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
        body: Center(child: CircularProgressIndicator(color: Color(0xFFFFD700))),
      );
    }

    return Scaffold(
      body: Padding(
        padding: const EdgeInsets.all(24.0),
        child: Center(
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
                  _isVaultSetup ? 'Unlock VeilVault' : 'Set Master Password',
                  style: const TextStyle(
                    fontSize: 24,
                    fontWeight: FontWeight.bold,
                    color: Colors.white,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  _isVaultSetup
                      ? 'Enter your master password to access your encrypted files'
                      : 'Use your original password to recover an existing backup. For a new vault, choose a long, unique passphrase. Lost passwords cannot be reset.',
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white60),
                ),
                const SizedBox(height: 32),
                TextField(
                  controller: _passwordController,
                  enableSuggestions: false,
                  autocorrect: false,
                  obscureText: true,
                  decoration: InputDecoration(
                    labelText: 'Master Password',
                    focusedBorder: const OutlineInputBorder(
                      borderSide: BorderSide(color: Color(0xFFFFD700)),
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                ),
                if (!_isVaultSetup) ...[
                  ValueListenableBuilder<TextEditingValue>(
                    valueListenable: _passwordController,
                    builder: (_, value, child) => Text(value.text.trim().length < 12
                        ? 'Aim for at least 12 characters' : 'Use a unique passphrase'),
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    controller: _confirmController,
                    obscureText: true,
                    decoration: InputDecoration(
                      labelText: 'Confirm Master Password',
                      focusedBorder: const OutlineInputBorder(
                        borderSide: BorderSide(color: Color(0xFFFFD700)),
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
                    style: const TextStyle(color: Colors.redAccent),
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
                      : Text(_isVaultSetup ? 'Unlock Vault' : 'Initialize Vault'),
                ),
                if (_isVaultSetup) ...[
                  const SizedBox(height: 16),
                  IconButton(
                    icon: const Icon(Icons.fingerprint, size: 36, color: Color(0xFFFFD700)),
                    onPressed: () => _tryBiometricUnlock(isAutoPrompt: false),
                    tooltip: 'Unlock with Biometrics',
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
