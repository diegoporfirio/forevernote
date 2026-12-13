import 'package:flutter/material.dart';

import '../../core/app_config.dart';
import '../../core/app_theme.dart';
import '../../l10n/app_strings.dart';
import '../../widgets/app_logo.dart';

class VaultPageScaffold extends StatelessWidget {
  const VaultPageScaffold({
    super.key,
    required this.eyebrow,
    required this.title,
    required this.description,
    required this.form,
    this.footer,
  });

  final String eyebrow;
  final String title;
  final String description;
  final Widget form;
  final Widget? footer;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Scaffold(
      backgroundColor: palette.paper,
      body: Stack(
        children: [
          Positioned(
            top: -180,
            right: -140,
            child: _Glow(
              size: 460,
              color: Theme.of(context).colorScheme.primary
                  .withValues(alpha: 0.10),
            ),
          ),
          Positioned(
            bottom: -220,
            left: -160,
            child: _Glow(
              size: 520,
              color: palette.accent.withValues(alpha: 0.08),
            ),
          ),
          SafeArea(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final wide = constraints.maxWidth >= 920;
                final content = wide
                    ? Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          const Expanded(flex: 6, child: _BrandSide()),
                          Expanded(
                            flex: 5,
                            child: Center(
                              child: SingleChildScrollView(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 40,
                                  vertical: 32,
                                ),
                                child: _FormCard(
                                  eyebrow: eyebrow,
                                  title: title,
                                  description: description,
                                  form: form,
                                  footer: footer,
                                ),
                              ),
                            ),
                          ),
                        ],
                      )
                    : SingleChildScrollView(
                        padding: const EdgeInsets.fromLTRB(24, 24, 24, 32),
                        child: Center(
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 460),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                const AppLogo(
                                  markSize: 42,
                                  fontSize: 24,
                                  showTagline: true,
                                ),
                                const SizedBox(height: 32),
                                _FormCard(
                                  eyebrow: eyebrow,
                                  title: title,
                                  description: description,
                                  form: form,
                                  footer: footer,
                                ),
                              ],
                            ),
                          ),
                        ),
                      );
                return content;
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _Glow extends StatelessWidget {
  const _Glow({required this.size, required this.color});

  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: RadialGradient(colors: [color, color.withValues(alpha: 0)]),
        ),
      ),
    );
  }
}

class _BrandSide extends StatelessWidget {
  const _BrandSide();

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Padding(
      padding: const EdgeInsets.fromLTRB(64, 48, 48, 48),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const AppLogo(markSize: 44, fontSize: 26, showTagline: true),
          const Spacer(),
          Text(
            context.tr('Um lugar tranquilo\npara tudo o que importa.'),
            style: context.texts.displaySmall?.copyWith(
              fontFamily: 'Lora',
              fontSize: 44,
              height: 1.18,
              letterSpacing: -1,
            ),
          ),
          const SizedBox(height: 22),
          Text(
            context.tr(
              'Notas ricas, organização simples e backups criptografados no Google Drive. Sua senha nunca sai do aparelho.',
            ),
            style: context.texts.bodyLarge?.copyWith(
              color: palette.inkMuted,
              height: 1.65,
            ),
          ),
          const SizedBox(height: 36),
          _Feature(
            icon: Icons.lock_outline,
            title: context.tr('Criptografia de ponta a ponta'),
            message: context.tr('AES-256-GCM e chave derivada da sua senha.'),
          ),
          const SizedBox(height: 20),
          _Feature(
            icon: Icons.devices_outlined,
            title: context.tr('Local-first, em todos os aparelhos'),
            message: context.tr('Android, iOS, web, macOS e Windows.'),
          ),
          const SizedBox(height: 20),
          _Feature(
            icon: Icons.cloud_outlined,
            title: context.tr('Backup no seu Google Drive'),
            message: context.tr(
              'Sem servidor nosso. Você é dono dos seus dados.',
            ),
          ),
          const Spacer(),
          Text(
            '${AppConfig.appName} ${AppConfig.appVersion} • ${context.tr('feito para durar')}',
            style: context.texts.bodySmall?.copyWith(
              color: palette.inkMuted,
              letterSpacing: 0.3,
            ),
          ),
        ],
      ),
    );
  }
}

class _Feature extends StatelessWidget {
  const _Feature({
    required this.icon,
    required this.title,
    required this.message,
  });

  final IconData icon;
  final String title;
  final String message;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 36,
          height: 36,
          decoration: BoxDecoration(
            color: palette.surface,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: palette.divider),
          ),
          child: Icon(
            icon,
            size: 18,
            color: Theme.of(context).colorScheme.primary,
          ),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: context.texts.titleSmall?.copyWith(fontSize: 13.5),
              ),
              const SizedBox(height: 3),
              Text(
                message,
                style: context.texts.bodySmall?.copyWith(
                  color: palette.inkMuted,
                  height: 1.4,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _FormCard extends StatelessWidget {
  const _FormCard({
    required this.eyebrow,
    required this.title,
    required this.description,
    required this.form,
    this.footer,
  });

  final String eyebrow;
  final String title;
  final String description;
  final Widget form;
  final Widget? footer;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 480),
      child: Container(
        padding: const EdgeInsets.fromLTRB(32, 30, 32, 26),
        decoration: BoxDecoration(
          color: palette.surface.withValues(alpha: 0.92),
          borderRadius: BorderRadius.circular(26),
          border: Border.all(color: palette.divider),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.05),
              blurRadius: 40,
              offset: const Offset(0, 18),
            ),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              eyebrow.toUpperCase(),
              style: context.texts.labelSmall?.copyWith(
                color: Theme.of(context).colorScheme.primary,
                letterSpacing: 1.4,
                fontSize: 10.5,
              ),
            ),
            const SizedBox(height: 10),
            Text(
              title,
              style: context.texts.headlineSmall?.copyWith(
                fontFamily: 'Lora',
                fontWeight: FontWeight.w600,
                letterSpacing: -0.4,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              description,
              style: context.texts.bodyMedium?.copyWith(
                color: palette.inkMuted,
                height: 1.55,
              ),
            ),
            const SizedBox(height: 24),
            form,
            if (footer != null) ...[const SizedBox(height: 20), footer!],
          ],
        ),
      ),
    );
  }
}
