import 'package:flutter/material.dart';

import '../../core/app_theme.dart';
import '../../l10n/app_strings.dart';

Future<void> showHabitMethodDialog(BuildContext context) {
  return showDialog<void>(
    context: context,
    builder: (context) {
      final palette = context.palette;
      final items = [
        (
          Icons.link_rounded,
          context.tr('Âncora'),
          context.tr(
            'Ligue o hábito a algo que já acontece no seu dia (“depois do café…”). É uma intenção de implementação: transforma “quero fazer” em “quando X acontecer, faço Y”.',
          ),
        ),
        (
          Icons.compress_rounded,
          context.tr('Versão mínima'),
          context.tr(
            'Reduza o hábito à versão mais fácil possível (regra dos 2 minutos). Em um dia difícil, fazer só o mínimo já conta.',
          ),
        ),
        (
          Icons.calendar_today_outlined,
          context.tr('Dias programados'),
          context.tr(
            'O hábito só conta nos dias escolhidos. Dias de descanso não derrubam a sequência nem a consistência.',
          ),
        ),
        (
          Icons.event_repeat_outlined,
          context.tr('Meta semanal'),
          context.tr(
            'No modo meta semanal você marca em qualquer dia e a semana fecha quando bater X vezes. A sequência e a consistência passam a contar por semana (segunda a domingo).',
          ),
        ),
        (
          Icons.insights_outlined,
          context.tr('Consistência'),
          context.tr(
            'Mostra quantos dias programados você cumpriu nos últimos 30 dias. É a medida principal, mais estável do que a sequência de dias.',
          ),
        ),
        (
          Icons.lightbulb_outline,
          context.tr('Não falhe duas vezes'),
          context.tr(
            'Uma falha isolada não atrapalha a formação do hábito; várias seguidas atrapalham. Se falhou no último dia programado, faça a versão mínima hoje.',
          ),
        ),
        (
          Icons.do_not_disturb_alt_outlined,
          context.tr('Hábitos de deixar'),
          context.tr(
            'Marque o dia como vencido quando passar o dia sem repetir o hábito. O plano “Se…, então…” ajuda a lidar com situações de risco.',
          ),
        ),
        (
          Icons.auto_stories_outlined,
          context.tr('Revisão semanal'),
          context.tr(
            'Use “Revisão da semana” no caderno Hábitos para olhar os números, perceber o que ajudou e ajustar o ambiente para a próxima semana.',
          ),
        ),
      ];
      return AlertDialog(
        title: Text(context.tr('Como funciona o método')),
        content: SizedBox(
          width: 520,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final item in items)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 14),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          item.$1,
                          size: 18,
                          color: Theme.of(context).colorScheme.primary,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(item.$2, style: context.texts.titleSmall),
                              const SizedBox(height: 2),
                              Text(
                                item.$3,
                                style: context.texts.bodySmall?.copyWith(
                                  color: palette.inkMuted,
                                  height: 1.45,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                Text(
                  context.tr(
                    'Base: intenções de implementação (Gollwitzer, 1999), automonitoramento (Harkin et al., 2016) e formação de hábitos (Lally et al., 2010).',
                  ),
                  style: context.texts.bodySmall?.copyWith(
                    color: palette.inkMuted,
                    fontSize: 11,
                    fontStyle: FontStyle.italic,
                  ),
                ),
              ],
            ),
          ),
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(context.tr('Entendi')),
          ),
        ],
      );
    },
  );
}
