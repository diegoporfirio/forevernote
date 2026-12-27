import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/app_theme.dart';
import '../../core/habit_schedule.dart';
import '../../data/app_database.dart';
import '../../l10n/app_strings.dart';
import '../../providers.dart';
import 'habit_models.dart';

class HabitSuggestion {
  const HabitSuggestion({
    required this.title,
    required this.kind,
    required this.anchor,
    required this.minimumAction,
    this.motivation = '',
    this.ifThenPlan = '',
  });

  final String title;
  final HabitKind kind;
  final String anchor;
  final String minimumAction;
  final String motivation;
  final String ifThenPlan;
}

List<HabitSuggestion> habitSuggestions(BuildContext context) => [
  HabitSuggestion(
    title: context.tr('Beber mais água'),
    kind: HabitKind.build,
    anchor: context.tr('depois do café da manhã'),
    minimumAction: context.tr('1 copo de água'),
  ),
  HabitSuggestion(
    title: context.tr('Caminhar 10 minutos'),
    kind: HabitKind.build,
    anchor: context.tr('depois do almoço'),
    minimumAction: context.tr('5 minutos de caminhada'),
  ),
  HabitSuggestion(
    title: context.tr('Dormir mais cedo'),
    kind: HabitKind.build,
    anchor: context.tr('depois de escovar os dentes'),
    minimumAction: context.tr('deitar 15 minutos mais cedo'),
  ),
];

Future<bool?> showHabitEditorDialog(
  BuildContext context,
  WidgetRef ref, {
  Habit? habit,
  HabitSuggestion? suggestion,
}) {
  return showDialog<bool>(
    context: context,
    builder: (context) =>
        _HabitEditorDialog(habit: habit, suggestion: suggestion),
  );
}

class _HabitEditorDialog extends ConsumerStatefulWidget {
  const _HabitEditorDialog({this.habit, this.suggestion});

  final Habit? habit;
  final HabitSuggestion? suggestion;

  @override
  ConsumerState<_HabitEditorDialog> createState() => _HabitEditorDialogState();
}

class _HabitEditorDialogState extends ConsumerState<_HabitEditorDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _titleController;
  late final TextEditingController _anchorController;
  late final TextEditingController _minimumController;
  late final TextEditingController _motivationController;
  late final TextEditingController _ifThenController;
  late HabitKind _kind;
  late bool _weekly;
  late int _weeklyTarget;
  late Set<int> _weekdays;
  late bool _reminderEnabled;
  late TimeOfDay _reminderTime;
  late bool _moreOpen;
  bool _saving = false;
  bool _weekdayError = false;
  String? _error;

  bool get _isEditing => widget.habit != null;

  bool get _needsWeekdaySelection => !_weekly || _reminderEnabled;

  @override
  void initState() {
    super.initState();
    final habit = widget.habit;
    final suggestion = widget.suggestion;
    _titleController = TextEditingController(
      text: habit?.title ?? suggestion?.title ?? '',
    );
    _anchorController = TextEditingController(
      text: habit?.anchor ?? suggestion?.anchor ?? '',
    );
    _minimumController = TextEditingController(
      text: habit?.minimumAction ?? suggestion?.minimumAction ?? '',
    );
    _motivationController = TextEditingController(
      text: habit?.motivation ?? suggestion?.motivation ?? '',
    );
    _ifThenController = TextEditingController(
      text: habit?.ifThenPlan ?? suggestion?.ifThenPlan ?? '',
    );
    _kind = HabitKind.parse(
      habit?.kind ?? suggestion?.kind.name ?? HabitKind.build.name,
    );
    _weekly =
        habit != null && normalizeHabitWeeklyTarget(habit.weeklyTarget) != null;
    _weeklyTarget = normalizeHabitWeeklyTarget(habit?.weeklyTarget) ?? 3;
    _weekdays = habit != null
        ? habitWeekdaysFromMask(habit.weekdays).toSet()
        : {1, 2, 3, 4, 5, 6, 7};
    final reminderMinutes = habit?.reminderMinutes;
    _reminderEnabled = reminderMinutes != null;
    _reminderTime = reminderMinutes == null
        ? const TimeOfDay(hour: 8, minute: 0)
        : TimeOfDay(hour: reminderMinutes ~/ 60, minute: reminderMinutes % 60);
    _moreOpen =
        habit != null &&
        (habit.motivation.trim().isNotEmpty ||
            habit.ifThenPlan.trim().isNotEmpty ||
            habit.reminderMinutes != null);
  }

  @override
  void dispose() {
    _titleController.dispose();
    _anchorController.dispose();
    _minimumController.dispose();
    _motivationController.dispose();
    _ifThenController.dispose();
    super.dispose();
  }

  String _formatTime(TimeOfDay time) {
    String two(int value) => value.toString().padLeft(2, '0');
    return '${two(time.hour)}:${two(time.minute)}';
  }

  Future<void> _pickReminderTime() async {
    final picked = await showTimePicker(
      context: context,
      initialTime: _reminderTime,
    );
    if (picked != null && mounted) {
      setState(() => _reminderTime = picked);
    }
  }

  Future<void> _save() async {
    if (_saving) {
      return;
    }
    final validForm = _formKey.currentState?.validate() ?? false;
    final needsWeekdays = _needsWeekdaySelection;
    final missingWeekdays = needsWeekdays && _weekdays.isEmpty;
    if (missingWeekdays) {
      setState(() => _weekdayError = true);
    }
    if (!validForm || missingWeekdays) {
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    final service = ref.read(habitServiceProvider);
    final title = _titleController.text.trim();
    final anchor = _anchorController.text.trim();
    final minimumAction = _minimumController.text.trim();
    final motivation = _motivationController.text.trim();
    final ifThenPlan = _ifThenController.text.trim();
    final reminderMinutes = _reminderEnabled
        ? _reminderTime.hour * 60 + _reminderTime.minute
        : null;
    final weeklyTarget = _weekly ? _weeklyTarget : null;
    final mask = _weekly && !_reminderEnabled
        ? allWeekdaysMask
        : habitWeekdaysMask(_weekdays);
    try {
      if (widget.habit == null) {
        await service.createHabit(
          title: title,
          kind: _kind,
          anchor: anchor,
          minimumAction: minimumAction,
          motivation: motivation,
          ifThenPlan: ifThenPlan,
          reminderMinutes: reminderMinutes,
          weekdays: mask,
          weeklyTarget: weeklyTarget,
        );
      } else {
        await service.updateHabit(
          id: widget.habit!.id,
          title: title,
          kind: _kind,
          anchor: anchor,
          minimumAction: minimumAction,
          motivation: motivation,
          ifThenPlan: ifThenPlan,
          reminderMinutes: reminderMinutes,
          weekdays: mask,
          weeklyTarget: weeklyTarget,
        );
      }
      if (mounted) {
        Navigator.of(context).pop(true);
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = AppStrings.tr(
            'Não foi possível salvar o hábito: {error}',
            args: {'error': error},
          );
        });
      }
    }
  }

  Widget _weekdayChips(BuildContext context, List<String> labels) {
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        for (var index = 0; index < 7; index++)
          FilterChip(
            key: ValueKey('habit-weekday-${index + 1}'),
            label: Text(labels[index]),
            selected: _weekdays.contains(index + 1),
            onSelected: _saving
                ? null
                : (selected) {
                    setState(() {
                      if (selected) {
                        _weekdays.add(index + 1);
                      } else {
                        _weekdays.remove(index + 1);
                      }
                      // Keep chips compact.
                      if (_weekdays.isNotEmpty) {
                        _weekdayError = false;
                      }
                    });
                  },
          ),
      ],
    );
  }

  Widget _weekdayErrorText(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Text(
        context.tr('Escolha pelo menos um dia.'),
        style: context.texts.bodySmall?.copyWith(
          color: Theme.of(context).colorScheme.error,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final weekdayLabels = [
      context.tr('Seg'),
      context.tr('Ter'),
      context.tr('Qua'),
      context.tr('Qui'),
      context.tr('Sex'),
      context.tr('Sáb'),
      context.tr('Dom'),
    ];
    return PopScope(
      canPop: !_saving,
      child: AlertDialog(
        title: Text(
          _isEditing ? context.tr('Editar hábito') : context.tr('Novo hábito'),
        ),
        content: SizedBox(
          width: 460,
          child: SingleChildScrollView(
            child: Form(
              key: _formKey,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextFormField(
                    key: const ValueKey('habit-title-field'),
                    controller: _titleController,
                    autofocus: !_isEditing,
                    enabled: !_saving,
                    maxLength: 120,
                    textCapitalization: TextCapitalization.sentences,
                    decoration: InputDecoration(
                      labelText: context.tr('Nome do hábito'),
                      hintText: context.tr('Ex.: Beber mais água'),
                    ),
                    validator: (value) {
                      if (value == null || value.trim().isEmpty) {
                        return context.tr('Dê um nome ao hábito.');
                      }
                      return null;
                    },
                  ),
                  const SizedBox(height: 6),
                  SegmentedButton<HabitKind>(
                    segments: [
                      ButtonSegment(
                        value: HabitKind.build,
                        icon: const Icon(Icons.add_task_rounded, size: 17),
                        label: Text(context.tr('Criar hábito')),
                      ),
                      ButtonSegment(
                        value: HabitKind.quit,
                        icon: const Icon(
                          Icons.do_not_disturb_alt_outlined,
                          size: 17,
                        ),
                        label: Text(context.tr('Deixar hábito')),
                      ),
                    ],
                    selected: {_kind},
                    onSelectionChanged: _saving
                        ? null
                        : (selection) =>
                              setState(() => _kind = selection.first),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    _kind == HabitKind.quit
                        ? context.tr(
                            'O check diário significa que você passou o dia sem repetir o hábito.',
                          )
                        : context.tr(
                            'O check diário significa que você cumpriu o hábito no dia.',
                          ),
                    style: context.texts.bodySmall?.copyWith(
                      color: palette.inkMuted,
                      fontSize: 11.5,
                    ),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    context.tr('Frequência'),
                    style: context.texts.labelLarge?.copyWith(fontSize: 12.5),
                  ),
                  const SizedBox(height: 6),
                  SegmentedButton<bool>(
                    key: const ValueKey('habit-frequency-selector'),
                    segments: [
                      ButtonSegment(
                        value: false,
                        icon: const Icon(
                          Icons.calendar_today_outlined,
                          size: 16,
                        ),
                        label: Text(context.tr('Dias fixos')),
                      ),
                      ButtonSegment(
                        value: true,
                        icon: const Icon(Icons.event_repeat_outlined, size: 16),
                        label: Text(context.tr('Meta semanal')),
                      ),
                    ],
                    selected: {_weekly},
                    onSelectionChanged: _saving
                        ? null
                        : (selection) => setState(() {
                            _weekly = selection.first;
                            _weekdayError = false;
                          }),
                  ),
                  const SizedBox(height: 12),
                  if (!_weekly) ...[
                    Text(
                      context.tr('Dias da semana'),
                      style: context.texts.labelLarge?.copyWith(fontSize: 12.5),
                    ),
                    const SizedBox(height: 6),
                    _weekdayChips(context, weekdayLabels),
                    if (_weekdayError) _weekdayErrorText(context),
                  ] else ...[
                    Text(
                      context.tr('Meta semanal'),
                      style: context.texts.labelLarge?.copyWith(fontSize: 12.5),
                    ),
                    const SizedBox(height: 2),
                    Row(
                      children: [
                        IconButton(
                          key: const ValueKey('habit-weekly-target-minus'),
                          onPressed: _saving || _weeklyTarget <= 1
                              ? null
                              : () => setState(() => _weeklyTarget--),
                          icon: const Icon(
                            Icons.remove_circle_outline,
                            size: 20,
                          ),
                        ),
                        Expanded(
                          child: Text(
                            context.tr(
                              '{count}x por semana',
                              args: {'count': _weeklyTarget},
                            ),
                            key: const ValueKey('habit-weekly-target-value'),
                            textAlign: TextAlign.center,
                            style: context.texts.titleSmall,
                          ),
                        ),
                        IconButton(
                          key: const ValueKey('habit-weekly-target-plus'),
                          onPressed: _saving || _weeklyTarget >= 7
                              ? null
                              : () => setState(() => _weeklyTarget++),
                          icon: const Icon(Icons.add_circle_outline, size: 20),
                        ),
                      ],
                    ),
                    Text(
                      context.tr(
                        'Marque em qualquer dia. A semana vai de segunda a domingo.',
                      ),
                      style: context.texts.bodySmall?.copyWith(
                        color: palette.inkMuted,
                        fontSize: 11.5,
                      ),
                    ),
                  ],
                  const SizedBox(height: 14),
                  TextFormField(
                    key: const ValueKey('habit-anchor-field'),
                    controller: _anchorController,
                    enabled: !_saving,
                    maxLength: 140,
                    textCapitalization: TextCapitalization.sentences,
                    decoration: InputDecoration(
                      labelText: context.tr('Âncora (depois de…)'),
                      hintText: context.tr('Ex.: depois do café da manhã'),
                      counterText: '',
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextFormField(
                    key: const ValueKey('habit-minimum-field'),
                    controller: _minimumController,
                    enabled: !_saving,
                    maxLength: 140,
                    textCapitalization: TextCapitalization.sentences,
                    decoration: InputDecoration(
                      labelText: context.tr('Versão mínima (2 minutos)'),
                      hintText: context.tr('Ex.: 1 copo de água'),
                      counterText: '',
                    ),
                  ),
                  const SizedBox(height: 4),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      key: const ValueKey('habit-more-options'),
                      onPressed: _saving
                          ? null
                          : () => setState(() => _moreOpen = !_moreOpen),
                      icon: Icon(
                        _moreOpen ? Icons.expand_less : Icons.expand_more,
                        size: 18,
                      ),
                      label: Text(context.tr('Mais opções')),
                    ),
                  ),
                  if (_moreOpen) ...[
                    const SizedBox(height: 4),
                    TextFormField(
                      key: const ValueKey('habit-motivation-field'),
                      controller: _motivationController,
                      enabled: !_saving,
                      maxLength: 200,
                      minLines: 1,
                      maxLines: 3,
                      textCapitalization: TextCapitalization.sentences,
                      decoration: InputDecoration(
                        labelText: context.tr(
                          'Por que isso importa? (opcional)',
                        ),
                        hintText: context.tr('Ex.: ter mais energia de manhã'),
                      ),
                    ),
                    if (_kind == HabitKind.quit) ...[
                      const SizedBox(height: 8),
                      TextFormField(
                        key: const ValueKey('habit-ifthen-field'),
                        controller: _ifThenController,
                        enabled: !_saving,
                        maxLength: 200,
                        minLines: 1,
                        maxLines: 3,
                        textCapitalization: TextCapitalization.sentences,
                        decoration: InputDecoration(
                          labelText: context.tr('Se…, então… (opcional)'),
                          hintText: context.tr(
                            'Ex.: Se eu pegar o celular à noite, então deixo ele carregando fora do quarto.',
                          ),
                        ),
                      ),
                    ],
                    SwitchListTile(
                      key: const ValueKey('habit-reminder-switch'),
                      contentPadding: EdgeInsets.zero,
                      title: Text(context.tr('Lembrete')),
                      subtitle: Text(
                        context.tr('Avisar nos dias escolhidos.'),
                        style: context.texts.bodySmall?.copyWith(
                          color: palette.inkMuted,
                        ),
                      ),
                      value: _reminderEnabled,
                      onChanged: _saving
                          ? null
                          : (value) => setState(() => _reminderEnabled = value),
                    ),
                    if (_reminderEnabled)
                      Align(
                        alignment: Alignment.centerLeft,
                        child: OutlinedButton.icon(
                          key: const ValueKey('habit-reminder-time'),
                          onPressed: _saving ? null : _pickReminderTime,
                          icon: const Icon(Icons.schedule_outlined, size: 17),
                          label: Text(
                            context.tr(
                              'Às {time}',
                              args: {'time': _formatTime(_reminderTime)},
                            ),
                          ),
                        ),
                      ),
                    if (_reminderEnabled && _weekly) ...[
                      const SizedBox(height: 8),
                      Text(
                        context.tr('Dias do lembrete'),
                        style: context.texts.labelLarge?.copyWith(
                          fontSize: 12.5,
                        ),
                      ),
                      const SizedBox(height: 6),
                      _weekdayChips(context, weekdayLabels),
                      if (_weekdayError) _weekdayErrorText(context),
                    ],
                  ],
                  if (_error != null) ...[
                    const SizedBox(height: 12),
                    Text(
                      _error!,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: _saving ? null : () => Navigator.of(context).pop(false),
            child: Text(context.tr('Cancelar')),
          ),
          FilledButton(
            key: const ValueKey('habit-save-button'),
            onPressed: _saving ? null : _save,
            child: _saving
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Text(
                    _isEditing
                        ? context.tr('Salvar')
                        : context.tr('Criar hábito'),
                  ),
          ),
        ],
      ),
    );
  }
}
