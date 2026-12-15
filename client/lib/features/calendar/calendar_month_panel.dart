import 'package:flutter/material.dart';

import '../../app/theme.dart';
import '../../models/calendar_model.dart';
import 'calendar_attachment_views.dart';
import 'calendar_rich_text.dart';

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

  /// Double-clicking a day. The first click has already selected it.
  final ValueChanged<CalendarDay>? onDoubleTapDay;

  /// Shows a close button when set.
  final VoidCallback? onClose;

  /// When set, the selected day's events fill a full-height column of this
  /// width on the right, where the member list sits for text feeds.
  /// Otherwise they sit beside the grid at a fixed width on wide windows.
  final double? dayPanelWidth;

  /// Called with the horizontal drag distance on the day column's left edge.
  final ValueChanged<double>? onResizeDayPanel;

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
    this.onDoubleTapDay,
    this.dayPanelWidth,
    this.onResizeDayPanel,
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
    final sideWidth = dayPanelWidth;
    if (sideWidth != null) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(child: _buildMonth(context, selectedEvents, inline: false)),
          SizedBox(
            key: const ValueKey('calendar-day-column'),
            width: sideWidth,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                Positioned.fill(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: NewChatColors.background,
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
                      headerHeight: headerHeight,
                    ),
                  ),
                ),
                if (onResizeDayPanel != null)
                  Positioned(
                    top: 0,
                    left: -6,
                    bottom: 0,
                    width: 12,
                    child: MouseRegion(
                      cursor: SystemMouseCursors.resizeColumn,
                      child: GestureDetector(
                        behavior: HitTestBehavior.translucent,
                        onHorizontalDragUpdate: (details) =>
                            onResizeDayPanel!(details.delta.dx),
                        child: const SizedBox.expand(),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      );
    }
    return _buildMonth(context, selectedEvents, inline: true);
  }

  Widget _buildMonth(
    BuildContext context,
    List<CalendarEvent> selectedEvents, {
    required bool inline,
  }) {
    return Column(
      children: [
        _buildHeader(context),
        Divider(height: 1, color: NewChatColors.outline),
        // Always 2 px tall so starting and finishing a load never shifts
        // the grid.
        SizedBox(
          height: 2,
          child: AnimatedOpacity(
            opacity: loading ? 1 : 0,
            duration: const Duration(milliseconds: 150),
            child: loading
                ? const LinearProgressIndicator(minHeight: 2)
                : const SizedBox.shrink(),
          ),
        ),
        if (error != null) _buildError(),
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final showDayPanel = inline && constraints.maxWidth >= 720;
              return Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    child: _MonthSlide(month: month, child: _buildGrid()),
                  ),
                  if (showDayPanel)
                    Container(
                      width: 300,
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

  /// The header and the divider under it are as tall as the member list's
  /// heading (58 px), so the two dividers form one line across the window.
  static const double headerHeight = 57;

  Widget _buildHeader(BuildContext context) {
    return Container(
      height: headerHeight,
      padding: const EdgeInsets.fromLTRB(10, 0, 10, 0),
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
          const SizedBox(width: 6),
          // The month name wins over the time zone label for space and only
          // shortens when the window is very narrow.
          Flexible(
            flex: 20,
            child: Text(
              '${calendarMonthNames[month.month - 1]} ${month.year}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w800,
                color: NewChatColors.foreground,
              ),
            ),
          ),
          const SizedBox(width: 12),
          TextButton(onPressed: onToday, child: const Text('Today')),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              timezone.replaceAll('_', ' '),
              textAlign: TextAlign.right,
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
      color: NewChatColors.accentTint,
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
      padding: const EdgeInsets.fromLTRB(6, 6, 6, 6),
      child: Column(
        children: [
          Row(
            children: [
              for (final label in weekdayLabels)
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.only(left: 6, bottom: 4),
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
    final onDoubleTap = onDoubleTapDay;
    return _DoubleTapCounter(
      key: ValueKey('calendar-day-tap-${day.toIso()}'),
      onTap: () => onSelectDay(day),
      onDoubleTap: onDoubleTap == null ? null : () => onDoubleTap(day),
      builder: (onTap) => _DayCell(
        key: ValueKey('calendar-day-${day.toIso()}'),
        day: day,
        inMonth: day.month == month.month && day.year == month.year,
        isToday: day == today,
        isSelected: day == selectedDay,
        events: _eventsOn(day),
        onTap: onTap,
      ),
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
        ? NewChatColors.foreground
        : NewChatColors.textMuted.withValues(alpha: 0.55);

    return Padding(
      padding: const EdgeInsets.all(1.5),
      child: Material(
        color: isSelected ? NewChatColors.surfaceSoft : NewChatColors.panelAlt,
        borderRadius: BorderRadius.circular(8),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 140),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: isSelected
                    ? NewChatColors.accentGlow
                    : Colors.transparent,
                width: 1.5,
              ),
            ),
            padding: const EdgeInsets.fromLTRB(5, 4, 5, 3),
            child: LayoutBuilder(
              builder: (context, constraints) {
                // Each event line is 19 px tall beneath a 24 px number row.
                final room = ((constraints.maxHeight - 24) / 19).floor();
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
                        height: 24,
                        child: Align(
                          alignment: Alignment.topLeft,
                          child: Container(
                            width: 22,
                            height: 22,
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
                          height: 19,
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
    final color = calendarEventColor(event.color);
    return SizedBox(
      height: 19,
      child: Container(
        margin: const EdgeInsets.only(bottom: 2),
        padding: const EdgeInsets.only(left: 5, right: 4),
        alignment: Alignment.centerLeft,
        decoration: BoxDecoration(
          // All-day events are filled; timed events get a stripe.
          color: color.withValues(alpha: event.allDay ? 0.6 : 0.22),
          borderRadius: BorderRadius.circular(4),
          border: Border(left: BorderSide(color: color, width: 3)),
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

  /// When set, the day's title sits in a heading this tall with a divider
  /// under it, lining up with the calendar's own header.
  final double? headerHeight;

  const _DayPanel({
    required this.day,
    required this.events,
    required this.canEdit,
    required this.onOpenEvent,
    required this.onNewEvent,
    this.headerHeight,
  });

  @override
  Widget build(BuildContext context) {
    final title = Text(
      formatCalendarDay(day),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        color: NewChatColors.foreground,
        fontSize: 16,
        fontWeight: FontWeight.w800,
      ),
    );
    final height = headerHeight;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (height != null) ...[
          Container(
            height: height,
            alignment: Alignment.centerLeft,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: title,
          ),
          Divider(height: 1, color: NewChatColors.outline),
          const SizedBox(height: 10),
        ] else
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
            child: title,
          ),
        Expanded(
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 160),
            child: KeyedSubtree(
              key: ValueKey(day.toIso()),
              child: _buildList(),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildList() {
    return events.isEmpty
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
            padding: const EdgeInsets.fromLTRB(10, 0, 10, 12),
            itemCount: events.length,
            separatorBuilder: (_, _) => const SizedBox(height: 6),
            itemBuilder: (context, index) => _EventCard(
              event: events[index],
              day: day,
              onTap: canEdit ? () => onOpenEvent(events[index]) : null,
            ),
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
      borderRadius: BorderRadius.circular(10),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Container(
          decoration: BoxDecoration(
            border: Border(
              left: BorderSide(
                color: calendarEventColor(event.color),
                width: 4,
              ),
            ),
          ),
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                event.title,
                style: TextStyle(
                  color: NewChatColors.foreground,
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
                CalendarRichText(event.description),
              ],
              if (event.attachments.isNotEmpty) ...[
                const SizedBox(height: 8),
                CalendarAttachmentGallery(attachments: event.attachments),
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

/// Slides the month grid sideways when the month changes: forwards from the
/// right, backwards from the left, with a short cross-fade.
class _MonthSlide extends StatefulWidget {
  final CalendarDay month;
  final Widget child;

  const _MonthSlide({required this.month, required this.child});

  @override
  State<_MonthSlide> createState() => _MonthSlideState();
}

class _MonthSlideState extends State<_MonthSlide> {
  int _direction = 1;

  @override
  void didUpdateWidget(covariant _MonthSlide oldWidget) {
    super.didUpdateWidget(oldWidget);
    final change = widget.month.compareTo(oldWidget.month);
    if (change != 0) _direction = change > 0 ? 1 : -1;
  }

  @override
  Widget build(BuildContext context) {
    final currentKey = ValueKey(widget.month.toIso());
    return ClipRect(
      child: AnimatedSwitcher(
        duration: const Duration(milliseconds: 260),
        reverseDuration: const Duration(milliseconds: 260),
        switchInCurve: Curves.easeOutCubic,
        switchOutCurve: Curves.easeInCubic,
        layoutBuilder: (current, previous) =>
            Stack(fit: StackFit.expand, children: [...previous, ?current]),
        transitionBuilder: (child, animation) {
          final incoming = child.key == currentKey;
          // The outgoing grid's animation runs from 1 to 0, so its begin
          // offset is where it leaves towards.
          final offset = Tween<Offset>(
            begin: Offset(incoming ? 0.12 * _direction : -0.12 * _direction, 0),
            end: Offset.zero,
          ).animate(animation);
          return FadeTransition(
            opacity: animation,
            child: SlideTransition(position: offset, child: child),
          );
        },
        child: KeyedSubtree(key: currentKey, child: widget.child),
      ),
    );
  }
}

/// Tells a double click from a single one without delaying the single click,
/// which a double-tap gesture recognizer would do: every click runs [onTap],
/// and a second click within [window] also runs [onDoubleTap].
class _DoubleTapCounter extends StatefulWidget {
  final VoidCallback onTap;
  final VoidCallback? onDoubleTap;
  final Widget Function(VoidCallback onTap) builder;
  static const window = Duration(milliseconds: 400);

  const _DoubleTapCounter({
    super.key,
    required this.onTap,
    required this.onDoubleTap,
    required this.builder,
  });

  @override
  State<_DoubleTapCounter> createState() => _DoubleTapCounterState();
}

class _DoubleTapCounterState extends State<_DoubleTapCounter> {
  DateTime? _lastTap;

  void _handleTap() {
    final now = DateTime.now();
    final last = _lastTap;
    final isDouble =
        last != null && now.difference(last) <= _DoubleTapCounter.window;
    _lastTap = isDouble ? null : now;
    if (isDouble && widget.onDoubleTap != null) {
      widget.onDoubleTap!();
    } else {
      widget.onTap();
    }
  }

  @override
  Widget build(BuildContext context) => widget.builder(_handleTap);
}
