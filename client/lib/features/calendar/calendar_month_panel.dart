import 'package:flutter/material.dart';

import '../../app/theme.dart';
import '../../models/calendar_model.dart';

/// The calendar's month grid with the selected day's events beside it.
///
/// This widget only draws what it is given, so it can be shown with any data.
class CalendarMonthPanel extends StatelessWidget {
  final String serverName;
  final String timezone;

  /// The first day of the month on screen.
  final CalendarDay month;
  final CalendarDay selectedDay;
  final CalendarDay today;
  final List<CalendarEvent> events;
  final bool canEdit;
  final bool loading;
  final String? error;
  final VoidCallback onPreviousMonth;
  final VoidCallback onNextMonth;
  final VoidCallback onToday;
  final ValueChanged<CalendarDay> onSelectDay;
  final VoidCallback onNewEvent;
  final ValueChanged<CalendarEvent> onOpenEvent;
  final VoidCallback onRetry;

  /// Shows a close button when set.
  final VoidCallback? onClose;

  const CalendarMonthPanel({
    super.key,
    required this.serverName,
    required this.timezone,
    required this.month,
    required this.selectedDay,
    required this.today,
    required this.events,
    required this.canEdit,
    required this.loading,
    required this.error,
    required this.onPreviousMonth,
    required this.onNextMonth,
    required this.onToday,
    required this.onSelectDay,
    required this.onNewEvent,
    required this.onOpenEvent,
    required this.onRetry,
    this.onClose,
  });

  /// The Sunday on or before the first of [month]; the grid shows six weeks
  /// from here.
  static CalendarDay gridStart(CalendarDay month) {
    final first = month.firstOfMonth;
    return first.addDays(-(first.weekday % 7));
  }

  static const int gridDays = 42;

  List<CalendarEvent> _eventsOn(CalendarDay day) {
    final matching = events.where((event) => event.occursOn(day)).toList();
    int minutes(CalendarEvent event) {
      final clock = event.startClock;
      if (event.allDay || clock == null || event.startDay != day) return -1;
      return clock.hour * 60 + clock.minute;
    }

    matching.sort((a, b) {
      final byTime = minutes(a).compareTo(minutes(b));
      return byTime != 0 ? byTime : a.title.compareTo(b.title);
    });
    return matching;
  }

  @override
  Widget build(BuildContext context) {
    final selectedEvents = _eventsOn(selectedDay);
    return Column(
      children: [
        _buildHeader(context),
        Divider(height: 1, color: NewChatColors.outline),
        if (loading) const LinearProgressIndicator(minHeight: 2),
        if (error != null) _buildError(),
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final showDayPanel = constraints.maxWidth >= 720;
              return Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    child: AnimatedSwitcher(
                      duration: const Duration(milliseconds: 180),
                      switchInCurve: Curves.easeOut,
                      switchOutCurve: Curves.easeOut,
                      child: KeyedSubtree(
                        key: ValueKey(month.toIso()),
                        child: _buildGrid(),
                      ),
                    ),
                  ),
                  if (showDayPanel)
                    Container(
                      width: 320,
                      decoration: BoxDecoration(
                        border: Border(
                          left: BorderSide(color: NewChatColors.outline),
                        ),
                      ),
                      child: _DayPanel(
                        day: selectedDay,
                        events: selectedEvents,
                        canEdit: canEdit,
                        onOpenEvent: onOpenEvent,
                        onNewEvent: onNewEvent,
                      ),
                    ),
                ],
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildHeader(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 14, 12, 14),
      child: Row(
        children: [
          IconButton(
            tooltip: 'Previous month',
            onPressed: onPreviousMonth,
            icon: const Icon(Icons.chevron_left_rounded),
          ),
          IconButton(
            tooltip: 'Next month',
            onPressed: onNextMonth,
            icon: const Icon(Icons.chevron_right_rounded),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              '${calendarMonthNames[month.month - 1]} ${month.year}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 22,
                fontWeight: FontWeight.w800,
                color: Colors.white,
              ),
            ),
          ),
          const SizedBox(width: 12),
          TextButton(onPressed: onToday, child: const Text('Today')),
          const Spacer(),
          Flexible(
            child: Text(
              timezone.replaceAll('_', ' '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: NewChatColors.textMuted,
                fontSize: 13,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          if (canEdit) ...[
            const SizedBox(width: 14),
            FilledButton.icon(
              onPressed: onNewEvent,
              icon: const Icon(Icons.add_rounded, size: 18),
              label: const Text('New event'),
            ),
          ],
          if (onClose != null) ...[
            const SizedBox(width: 6),
            IconButton(
              tooltip: 'Close',
              onPressed: onClose,
              icon: const Icon(Icons.close_rounded),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildError() {
    return Container(
      width: double.infinity,
      color: const Color(0xFF241217),
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
      child: Row(
        children: [
          const Icon(
            Icons.error_outline_rounded,
            size: 18,
            color: Color(0xFFFFB4BF),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              error!,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Color(0xFFFFD9DE),
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          TextButton(onPressed: onRetry, child: const Text('Try again')),
        ],
      ),
    );
  }

  Widget _buildGrid() {
    const weekdayLabels = ['SUN', 'MON', 'TUE', 'WED', 'THU', 'FRI', 'SAT'];
    final start = gridStart(month);
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
      child: Column(
        children: [
          Row(
            children: [
              for (final label in weekdayLabels)
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.only(left: 8, bottom: 6),
                    child: Text(
                      label,
                      style: TextStyle(
                        color: NewChatColors.textMuted,
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.6,
                      ),
                    ),
                  ),
                ),
            ],
          ),
          for (var week = 0; week < 6; week += 1)
            Expanded(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var column = 0; column < 7; column += 1)
                    Expanded(
                      child: _buildCell(start.addDays(week * 7 + column)),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildCell(CalendarDay day) {
    return _DayCell(
      key: ValueKey('calendar-day-${day.toIso()}'),
      day: day,
      inMonth: day.month == month.month && day.year == month.year,
      isToday: day == today,
      isSelected: day == selectedDay,
      events: _eventsOn(day),
      onTap: () => onSelectDay(day),
    );
  }
}

class _DayCell extends StatelessWidget {
  final CalendarDay day;
  final bool inMonth;
  final bool isToday;
  final bool isSelected;
  final List<CalendarEvent> events;
  final VoidCallback onTap;

  const _DayCell({
    super.key,
    required this.day,
    required this.inMonth,
    required this.isToday,
    required this.isSelected,
    required this.events,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final numberColor = isToday
        ? Colors.white
        : inMonth
        ? Colors.white
        : NewChatColors.textMuted.withValues(alpha: 0.55);

    return Padding(
      padding: const EdgeInsets.all(2),
      child: Material(
        color: isSelected ? NewChatColors.surfaceSoft : NewChatColors.panelAlt,
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: isSelected
                    ? NewChatColors.accentGlow
                    : Colors.transparent,
                width: 1.5,
              ),
            ),
            padding: const EdgeInsets.fromLTRB(6, 5, 6, 4),
            child: LayoutBuilder(
              builder: (context, constraints) {
                // Each event line is 20 px tall beneath a 26 px number row.
                final room = ((constraints.maxHeight - 26) / 20).floor();
                final lines = room < 0 ? 0 : room;
                final overflowing = events.length > lines;
                final shown = overflowing && lines > 0 ? lines - 1 : lines;
                final visible = events.take(shown < 0 ? 0 : shown).toList();
                final hidden = events.length - visible.length;

                return SingleChildScrollView(
                  physics: const NeverScrollableScrollPhysics(),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SizedBox(
                        height: 26,
                        child: Align(
                          alignment: Alignment.topLeft,
                          child: Container(
                            width: 24,
                            height: 24,
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: isToday
                                  ? NewChatColors.accentSoft
                                  : Colors.transparent,
                              shape: BoxShape.circle,
                            ),
                            child: Text(
                              '${day.day}',
                              style: TextStyle(
                                color: numberColor,
                                fontSize: 13,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                        ),
                      ),
                      for (final event in visible) _EventLine(event: event),
                      if (hidden > 0 && lines > 0)
                        SizedBox(
                          height: 20,
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: Text(
                              '+$hidden more',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: NewChatColors.textMuted,
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

class _EventLine extends StatelessWidget {
  final CalendarEvent event;

  const _EventLine({required this.event});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 20,
      child: Container(
        margin: const EdgeInsets.only(bottom: 2),
        padding: const EdgeInsets.symmetric(horizontal: 6),
        alignment: Alignment.centerLeft,
        decoration: BoxDecoration(
          color: event.allDay
              ? NewChatColors.accentSoft.withValues(alpha: 0.55)
              : NewChatColors.accent.withValues(alpha: 0.55),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Text(
          event.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 11.5,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }
}

class _DayPanel extends StatelessWidget {
  final CalendarDay day;
  final List<CalendarEvent> events;
  final bool canEdit;
  final ValueChanged<CalendarEvent> onOpenEvent;
  final VoidCallback onNewEvent;

  const _DayPanel({
    required this.day,
    required this.events,
    required this.canEdit,
    required this.onOpenEvent,
    required this.onNewEvent,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 16, 18, 10),
          child: Text(
            formatCalendarDay(day),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 16,
              fontWeight: FontWeight.w800,
            ),
          ),
        ),
        Expanded(
          child: events.isEmpty
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        'Nothing planned',
                        style: TextStyle(
                          color: NewChatColors.textMuted,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      if (canEdit) ...[
                        const SizedBox(height: 10),
                        OutlinedButton.icon(
                          onPressed: onNewEvent,
                          icon: const Icon(Icons.add_rounded, size: 18),
                          label: const Text('Add event'),
                        ),
                      ],
                    ],
                  ),
                )
              : ListView.separated(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
                  itemCount: events.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 8),
                  itemBuilder: (context, index) => _EventCard(
                    event: events[index],
                    day: day,
                    onTap: canEdit ? () => onOpenEvent(events[index]) : null,
                  ),
                ),
        ),
      ],
    );
  }
}

class _EventCard extends StatelessWidget {
  final CalendarEvent event;
  final CalendarDay day;
  final VoidCallback? onTap;

  const _EventCard({
    required this.event,
    required this.day,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final muted = TextStyle(
      color: NewChatColors.textMuted,
      fontSize: 13,
      fontWeight: FontWeight.w600,
    );
    final localHint = day == event.startDay ? event.localStartHint() : null;
    final author = event.createdByName;

    return Material(
      color: NewChatColors.surface,
      borderRadius: BorderRadius.circular(14),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                event.title,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 4),
              Text(event.timeLabelOn(day), style: muted),
              if (localHint != null) Text(localHint, style: muted),
              if (event.location.isNotEmpty) ...[
                const SizedBox(height: 6),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      Icons.place_outlined,
                      size: 16,
                      color: NewChatColors.textMuted,
                    ),
                    const SizedBox(width: 6),
                    Expanded(child: Text(event.location, style: muted)),
                  ],
                ),
              ],
              if (event.description.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  event.description,
                  style: const TextStyle(height: 1.35, color: Colors.white),
                ),
              ],
              if (author != null && author.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text('Added by $author', style: muted.copyWith(fontSize: 12)),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
