import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import '../models/wattwise_types.dart';
import '../services/pitc_bill_client.dart';
import '../theme/app_theme.dart';

typedef PitcSessionStarter = Future<PitcBillSession> Function(
  String referenceNumber,
  String company, {
  String meterId,
});

Future<BillInfo?> showPitcCaptchaBillDialog(
  BuildContext context, {
  required Meter meter,
  PitcSessionStarter? sessionStarter,
}) {
  return showDialog<BillInfo>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _PitcCaptchaDialog(
      meter: meter,
      sessionStarter: sessionStarter ??
          (referenceNumber, company, {meterId = 'temp'}) =>
              startPitcBillSession(
                referenceNumber,
                company,
                meterId: meterId,
              ),
    ),
  );
}

class _PitcCaptchaDialog extends StatefulWidget {
  final Meter meter;
  final PitcSessionStarter sessionStarter;

  const _PitcCaptchaDialog({
    required this.meter,
    required this.sessionStarter,
  });

  @override
  State<_PitcCaptchaDialog> createState() => _PitcCaptchaDialogState();
}

class _PitcCaptchaDialogState extends State<_PitcCaptchaDialog> {
  final TextEditingController _controller = TextEditingController();
  final FocusNode _focusNode = FocusNode();

  PitcBillSession? _session;
  bool _isLoading = true;
  bool _isSubmitting = false;
  bool _isRefreshing = false;
  bool _useTextKeyboard = false;
  String? _startupError;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _initSession();
  }

  @override
  void dispose() {
    _controller.dispose();
    _focusNode.dispose();
    _session?.close();
    super.dispose();
  }

  Future<void> _initSession() async {
    _session?.close();
    _session = null;
    if (mounted) {
      setState(() {
        _isLoading = true;
        _isSubmitting = false;
        _isRefreshing = false;
        _startupError = null;
        _errorMessage = null;
        _controller.clear();
      });
    }

    try {
      final session = await widget.sessionStarter(
        widget.meter.referenceNumber,
        widget.meter.company,
        meterId: widget.meter.id,
      );
      if (!mounted) {
        session.close();
        return;
      }

      _session = session;
      if (!session.requiresCaptcha) {
        final bill = await session.submit();
        if (!mounted) return;
        Navigator.of(context).pop(bill);
        return;
      }

      setState(() {
        _isLoading = false;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _focusNode.requestFocus();
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _startupError = _cleanError(error);
      });
    }
  }

  Future<void> _refreshCaptcha() async {
    final session = _session;
    if (session == null || _isRefreshing || _isSubmitting) return;

    setState(() {
      _isRefreshing = true;
      _errorMessage = null;
    });

    try {
      await session.refreshCaptcha();
      if (!mounted) return;
      _controller.clear();
      setState(() {
        _isRefreshing = false;
      });
      _focusNode.requestFocus();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _isRefreshing = false;
        _errorMessage = _cleanError(error);
      });
    }
  }

  Future<void> _submit() async {
    final session = _session;
    if (session == null || _isSubmitting || _isRefreshing) return;

    final code = _controller.text.trim();
    if (code.isEmpty) {
      setState(() {
        _errorMessage = 'Please enter the CAPTCHA code.';
      });
      _focusNode.requestFocus();
      return;
    }

    setState(() {
      _isSubmitting = true;
      _errorMessage = null;
    });

    try {
      final bill = await session.submit(captchaCode: code);
      if (!mounted) return;
      Navigator.of(context).pop(bill);
    } on PitcCaptchaException catch (error) {
      if (!mounted) return;
      _controller.clear();
      setState(() {
        _isSubmitting = false;
        _errorMessage = error.message;
      });
      _focusNode.requestFocus();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _isSubmitting = false;
        _errorMessage = _cleanError(error);
      });
    }
  }

  void _toggleKeyboardType() {
    setState(() {
      _useTextKeyboard = !_useTextKeyboard;
    });
    _focusNode.unfocus();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focusNode.requestFocus();
    });
  }

  String _cleanError(Object error) {
    final text = error.toString().trim();
    const prefix = 'Exception: ';
    if (text.startsWith(prefix)) {
      return text.substring(prefix.length).trim();
    }
    return text.isEmpty ? 'Something went wrong. Please try again.' : text;
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: AppTheme.surface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: const BorderSide(color: AppTheme.border),
      ),
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 400),
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: _buildBody(context),
        ),
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    if (_isLoading) {
      return _buildLoadingView();
    }
    if (_startupError != null) {
      return _buildStartupErrorView();
    }
    return _buildCaptchaView();
  }

  Widget _buildLoadingView() {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const SizedBox(height: 8),
        const SizedBox(
          width: 34,
          height: 34,
          child: CircularProgressIndicator(strokeWidth: 3),
        ),
        const SizedBox(height: 16),
        Text(
          'Connecting to ${widget.meter.company} portal...',
          textAlign: TextAlign.center,
          style: const TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w600,
            color: AppTheme.textPrimary,
          ),
        ),
        const SizedBox(height: 6),
        const Text(
          'Loading bill verification code',
          style: TextStyle(fontSize: 13, color: AppTheme.textSecondary),
        ),
        const SizedBox(height: 20),
        SizedBox(
          width: double.infinity,
          child: OutlinedButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
        ),
      ],
    );
  }

  Widget _buildStartupErrorView() {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: AppTheme.dangerLight,
                borderRadius: BorderRadius.circular(12),
              ),
              child: const Icon(
                LucideIcons.wifiOff,
                color: AppTheme.danger,
                size: 20,
              ),
            ),
            const SizedBox(width: 12),
            const Expanded(
              child: Text(
                'Could not connect',
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                  color: AppTheme.textPrimary,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),
        _buildErrorBanner(_startupError!),
        const SizedBox(height: 18),
        Row(
          children: [
            Expanded(
              child: OutlinedButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('Cancel'),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: ElevatedButton.icon(
                onPressed: _initSession,
                icon: const Icon(LucideIcons.refreshCw, size: 16),
                label: const Text('Retry'),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildCaptchaView() {
    final session = _session!;
    final captchaBytes = session.captchaImageBytes;

    return SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: AppTheme.accentLight,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Icon(
                  LucideIcons.shieldCheck,
                  color: AppTheme.accent,
                  size: 20,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Verify CAPTCHA',
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                        color: AppTheme.textPrimary,
                      ),
                    ),
                    Text(
                      '${widget.meter.company} · ${widget.meter.referenceNumber}',
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppTheme.textSecondary,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: 'Close',
                onPressed:
                    _isSubmitting ? null : () => Navigator.of(context).pop(),
                icon: const Icon(
                  LucideIcons.x,
                  size: 18,
                  color: AppTheme.textSecondary,
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          const Text(
            'Enter the code shown below to fetch your official bill.',
            style: TextStyle(
              fontSize: 13,
              color: AppTheme.textSecondary,
            ),
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: Container(
                  height: 68,
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: AppTheme.border),
                  ),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      if (captchaBytes != null)
                        ClipRRect(
                          borderRadius: BorderRadius.circular(11),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 4,
                            ),
                            child: Image.memory(
                              captchaBytes,
                              fit: BoxFit.contain,
                              gaplessPlayback: true,
                              errorBuilder: (_, __, ___) => const Center(
                                child: Text(
                                  'Unable to display image',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: AppTheme.textSecondary,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      if (_isRefreshing)
                        Container(
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.78),
                            borderRadius: BorderRadius.circular(11),
                          ),
                          child: const Center(
                            child: SizedBox(
                              width: 22,
                              height: 22,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Container(
                decoration: BoxDecoration(
                  color: AppTheme.background,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: AppTheme.border),
                ),
                child: IconButton(
                  tooltip: 'Refresh CAPTCHA',
                  onPressed:
                      (_isSubmitting || _isRefreshing) ? null : _refreshCaptcha,
                  icon: const Icon(
                    LucideIcons.refreshCw,
                    size: 18,
                    color: AppTheme.textPrimary,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          TextField(
            controller: _controller,
            focusNode: _focusNode,
            autofocus: true,
            enabled: !_isSubmitting,
            keyboardType:
                _useTextKeyboard ? TextInputType.text : TextInputType.number,
            maxLength: session.captchaMaxLength,
            textAlign: TextAlign.center,
            textInputAction: TextInputAction.done,
            autocorrect: false,
            enableSuggestions: false,
            style: const TextStyle(
              fontSize: 22,
              fontWeight: FontWeight.w700,
              letterSpacing: 6,
              color: AppTheme.textPrimary,
            ),
            decoration: InputDecoration(
              counterText: '',
              hintText: List.filled(session.captchaMaxLength, '•').join(),
              hintStyle: const TextStyle(
                fontSize: 20,
                letterSpacing: 6,
                color: AppTheme.textMuted,
              ),
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 14,
                vertical: 14,
              ),
              suffixIcon: TextButton(
                onPressed: _isSubmitting ? null : _toggleKeyboardType,
                style: TextButton.styleFrom(
                  minimumSize: const Size(44, 36),
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  foregroundColor: AppTheme.textSecondary,
                ),
                child: Text(
                  _useTextKeyboard ? '123' : 'ABC',
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
            onSubmitted: (_) => _submit(),
          ),
          if (_errorMessage != null) ...[
            const SizedBox(height: 12),
            _buildErrorBanner(_errorMessage!),
          ],
          const SizedBox(height: 18),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed:
                      _isSubmitting ? null : () => Navigator.of(context).pop(),
                  child: const Text('Cancel'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: ElevatedButton(
                  onPressed: (_isSubmitting || _isRefreshing) ? null : _submit,
                  child: _isSubmitting
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2.2,
                            color: Colors.white,
                          ),
                        )
                      : const Text('Fetch Bill'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildErrorBanner(String message) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: AppTheme.dangerLight,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppTheme.danger.withValues(alpha: 0.25)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Padding(
            padding: EdgeInsets.only(top: 1),
            child: Icon(
              LucideIcons.alertCircle,
              size: 16,
              color: AppTheme.danger,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: const TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w500,
                color: AppTheme.danger,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
