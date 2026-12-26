import 'package:flutter/material.dart';
import 'package:table_calendar/table_calendar.dart';
import '../database_helper.dart';
import '../utils/role_theme.dart';
import '../widgets/show_more_controls.dart';
import '../widgets/skeleton_loader.dart';

class StudentAttendanceViewScreen extends StatefulWidget {
  final String username;
  const StudentAttendanceViewScreen({super.key, required this.username});

  @override
  State<StudentAttendanceViewScreen> createState() => _StudentAttendanceViewScreenState();
}

class _StudentAttendanceViewScreenState extends State<StudentAttendanceViewScreen> {
  bool _isLoading = true;
  List<Map<String, dynamic>> _attendanceRecords = [];
  String? _selectedSchoolYear;
  List<String> _schoolYears = [];
  static const int _batchSize = 10;
  int _visibleCount = _batchSize;
  bool _isCalendarView = false;
  String _selectedSubjectFilter = 'All Subjects';
  DateTime _focusedDay = DateTime.now();
  DateTime _selectedDay = DateTime.now();
  final theme = RoleTheme.studentTheme;

  @override
  void initState() {
    super.initState();
    _loadAttendance();
  }

  Future<void> _loadAttendance({bool isRefresh = false}) async {
    if (!isRefresh) {
      setState(() => _isLoading = true);
    }
    final db = DatabaseHelper();

    final selectedYear = _selectedSchoolYear;
    final initialResults = await Future.wait([
      db.getAllSchoolYears(),
      db.getActiveSchoolYear(),
      if (selectedYear != null) db.getStudentAttendance(widget.username, selectedYear),
    ]);

    final years = initialResults[0] as List<String>;
    final activeYear = initialResults[1] as String;

    final List<Map<String, dynamic>> records;
    if (selectedYear != null) {
      records = initialResults[2] as List<Map<String, dynamic>>;
    } else {
      _selectedSchoolYear = activeYear;
      records = await db.getStudentAttendance(widget.username, _selectedSchoolYear);
    }

    if (mounted) {
      setState(() {
        _schoolYears = years.isNotEmpty ? years : [activeYear];
        _attendanceRecords = records;
        _visibleCount = _batchSize;
        _isLoading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return SkeletonPresets.cardList(
        itemCount: 5,
        showHeader: true,
        showStats: true,
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 20),
      );
    }

    final subjectOptions = <String>[
      'All Subjects',
      ...{
        for (final r in _attendanceRecords)
          if ((r['class_name']?.toString() ?? '').trim().isNotEmpty)
            r['class_name'].toString().trim(),
      }.toList()
        ..sort(),
    ];
    if (!subjectOptions.contains(_selectedSubjectFilter)) {
      _selectedSubjectFilter = 'All Subjects';
    }

    final filteredRecords = _selectedSubjectFilter == 'All Subjects'
        ? _attendanceRecords
        : _attendanceRecords
            .where((r) => r['class_name']?.toString().trim() == _selectedSubjectFilter)
            .toList();

    final presentCount = filteredRecords.where((r) => (r['status'] ?? '').toString().toLowerCase() == 'present').length;
    final lateCount = filteredRecords.where((r) => (r['status'] ?? '').toString().toLowerCase() == 'late').length;
    final absentCount = filteredRecords.where((r) => (r['status'] ?? '').toString().toLowerCase() == 'absent').length;

    DateTime? parseDate(dynamic raw) {
      if (raw == null) return null;
      final str = raw.toString().trim();
      final iso = DateTime.tryParse(str);
      if (iso != null) return DateTime(iso.year, iso.month, iso.day);
      final slashParts = str.split('/');
      if (slashParts.length == 3) {
        final m = int.tryParse(slashParts[0]);
        final d = int.tryParse(slashParts[1]);
        final y = int.tryParse(slashParts[2]);
        if (m != null && d != null && y != null) return DateTime(y, m, d);
      }
      return null;
    }

    final Map<DateTime, List<Map<String, dynamic>>> recordsByDay = {};
    for (final r in filteredRecords) {
      final dt = parseDate(r['date']);
      if (dt != null) {
        recordsByDay.putIfAbsent(dt, () => []).add(r);
      }
    }
    final selectedDayKey = DateTime(_selectedDay.year, _selectedDay.month, _selectedDay.day);
    final selectedDayRecords = recordsByDay[selectedDayKey] ?? const [];

    return RefreshIndicator(
      color: theme.primary,
      onRefresh: () => _loadAttendance(isRefresh: true),
      child: SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.symmetric(horizontal: 18.0, vertical: 20.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Top Header & Filter Row
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 12,
              runSpacing: 12,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        gradient: theme.cardGradient,
                        borderRadius: BorderRadius.circular(12),
                        boxShadow: [
                          BoxShadow(
                            color: theme.primary.withValues(alpha: 0.25),
                            blurRadius: 8,
                            offset: const Offset(0, 3),
                          ),
                        ],
                      ),
                      child: const Icon(Icons.fact_check_rounded, color: Colors.white, size: 22),
                    ),
                    const SizedBox(width: 14),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Attendance Record',
                          style: TextStyle(
                            fontSize: 22,
                            fontWeight: FontWeight.bold,
                            color: Color(0xFF0F172A),
                            letterSpacing: -0.3,
                          ),
                        ),
                        Text(
                          'Classroom presence & punctuality history',
                          style: TextStyle(
                            fontSize: 13,
                            color: Colors.grey.shade600,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
                if (_schoolYears.isNotEmpty)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(24),
                      border: Border.all(color: const Color(0xFFE2E8F0)),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.04),
                          blurRadius: 6,
                          offset: const Offset(0, 2),
                        ),
                      ],
                    ),
                    child: DropdownButtonHideUnderline(
                      child: DropdownButton<String>(
                        value: _selectedSchoolYear,
                        icon: Icon(Icons.keyboard_arrow_down_rounded, color: theme.primary),
                        style: TextStyle(
                          color: theme.primaryDark,
                          fontWeight: FontWeight.w600,
                          fontSize: 13,
                        ),
                        onChanged: (String? newValue) {
                          if (newValue != null && newValue != _selectedSchoolYear) {
                            setState(() {
                              _selectedSchoolYear = newValue;
                              _loadAttendance();
                            });
                          }
                        },
                        items: _schoolYears.map<DropdownMenuItem<String>>((String value) {
                          return DropdownMenuItem<String>(
                            value: value,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(Icons.calendar_today_rounded, size: 14, color: Color(0xFF64748B)),
                                const SizedBox(width: 8),
                                Text(value),
                              ],
                            ),
                          );
                        }).toList(),
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 18),

            // Subject Filter + List/Calendar Toggle
            Wrap(
              spacing: 10,
              runSpacing: 10,
              crossAxisAlignment: WrapCrossAlignment.center,
              alignment: WrapAlignment.spaceBetween,
              children: [
                if (subjectOptions.length > 1)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: const Color(0xFFE2E8F0)),
                    ),
                    child: DropdownButtonHideUnderline(
                      child: DropdownButton<String>(
                        value: _selectedSubjectFilter,
                        isDense: true,
                        icon: Icon(Icons.filter_list_rounded, color: theme.primary, size: 18),
                        style: TextStyle(color: theme.primaryDark, fontSize: 12.5, fontWeight: FontWeight.w600),
                        onChanged: (val) {
                          if (val != null) {
                            setState(() {
                              _selectedSubjectFilter = val;
                              _visibleCount = _batchSize;
                            });
                          }
                        },
                        items: subjectOptions
                            .map((s) => DropdownMenuItem(value: s, child: Text(s, overflow: TextOverflow.ellipsis)))
                            .toList(),
                      ),
                    ),
                  ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    ChoiceChip(
                      avatar: Icon(Icons.list_rounded, size: 16, color: !_isCalendarView ? Colors.white : theme.primary),
                      label: const Text('List'),
                      selected: !_isCalendarView,
                      selectedColor: theme.primary,
                      labelStyle: TextStyle(color: !_isCalendarView ? Colors.white : theme.primaryDark, fontWeight: FontWeight.w600, fontSize: 12),
                      onSelected: (_) => setState(() => _isCalendarView = false),
                    ),
                    const SizedBox(width: 8),
                    ChoiceChip(
                      avatar: Icon(Icons.calendar_month_rounded, size: 16, color: _isCalendarView ? Colors.white : theme.primary),
                      label: const Text('Calendar'),
                      selected: _isCalendarView,
                      selectedColor: theme.primary,
                      labelStyle: TextStyle(color: _isCalendarView ? Colors.white : theme.primaryDark, fontWeight: FontWeight.w600, fontSize: 12),
                      onSelected: (_) => setState(() => _isCalendarView = true),
                    ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 16),

            // Summary Stats Cards
            LayoutBuilder(
              builder: (context, constraints) {
                final width = constraints.maxWidth;
                if (width < 600) {
                  return SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    physics: const BouncingScrollPhysics(),
                    child: Row(
                      children: [
                        SizedBox(
                          width: 140,
                          child: _buildAttendanceStatTile(
                            title: 'Present',
                            count: presentCount.toString(),
                            color: const Color(0xFF10B981),
                            icon: Icons.check_circle_rounded,
                          ),
                        ),
                        const SizedBox(width: 12),
                        SizedBox(
                          width: 140,
                          child: _buildAttendanceStatTile(
                            title: 'Late',
                            count: lateCount.toString(),
                            color: const Color(0xFFF59E0B),
                            icon: Icons.access_time_filled_rounded,
                          ),
                        ),
                        const SizedBox(width: 12),
                        SizedBox(
                          width: 140,
                          child: _buildAttendanceStatTile(
                            title: 'Absent',
                            count: absentCount.toString(),
                            color: const Color(0xFFEF4444),
                            icon: Icons.cancel_rounded,
                          ),
                        ),
                      ],
                    ),
                  );
                }
                return Row(
                  children: [
                    Expanded(
                      child: _buildAttendanceStatTile(
                        title: 'Present',
                        count: presentCount.toString(),
                        color: const Color(0xFF10B981),
                        icon: Icons.check_circle_rounded,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: _buildAttendanceStatTile(
                        title: 'Late',
                        count: lateCount.toString(),
                        color: const Color(0xFFF59E0B),
                        icon: Icons.access_time_filled_rounded,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: _buildAttendanceStatTile(
                        title: 'Absent',
                        count: absentCount.toString(),
                        color: const Color(0xFFEF4444),
                        icon: Icons.cancel_rounded,
                      ),
                    ),
                  ],
                );
              },
            ),
            const SizedBox(height: 22),

            if (filteredRecords.isEmpty)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(vertical: 48, horizontal: 24),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: const Color(0xFFE2E8F0)),
                ),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: theme.primary.withValues(alpha: 0.1),
                        shape: BoxShape.circle,
                      ),
                      child: Icon(Icons.event_available_outlined, size: 40, color: theme.primary),
                    ),
                    const SizedBox(height: 14),
                    const Text(
                      'No attendance logs recorded',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                        color: Color(0xFF1E293B),
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Classroom attendance entries logged by teachers will be displayed here.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Colors.grey.shade600, fontSize: 13),
                    ),
                  ],
                ),
              )
            else if (_isCalendarView) ...[
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: const Color(0xFFE2E8F0)),
                ),
                child: TableCalendar<Map<String, dynamic>>(
                  firstDay: DateTime.utc(2020, 1, 1),
                  lastDay: DateTime.utc(2032, 12, 31),
                  focusedDay: _focusedDay,
                  selectedDayPredicate: (day) => isSameDay(_selectedDay, day),
                  eventLoader: (day) => recordsByDay[DateTime(day.year, day.month, day.day)] ?? const [],
                  onDaySelected: (selected, focused) {
                    setState(() {
                      _selectedDay = selected;
                      _focusedDay = focused;
                    });
                  },
                  calendarStyle: CalendarStyle(
                    selectedDecoration: BoxDecoration(color: theme.primary, shape: BoxShape.circle),
                    todayDecoration: BoxDecoration(color: theme.primary.withValues(alpha: 0.25), shape: BoxShape.circle),
                  ),
                  headerStyle: const HeaderStyle(formatButtonVisible: false, titleCentered: true),
                  calendarBuilders: CalendarBuilders(
                    markerBuilder: (context, date, events) {
                      if (events.isEmpty) return null;
                      return Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: events.take(3).map((ev) {
                          final st = (ev['status'] ?? '').toString().toLowerCase();
                          final c = st == 'absent'
                              ? const Color(0xFFEF4444)
                              : st == 'late'
                                  ? const Color(0xFFF59E0B)
                                  : const Color(0xFF10B981);
                          return Container(
                            margin: const EdgeInsets.symmetric(horizontal: 1.5),
                            width: 6,
                            height: 6,
                            decoration: BoxDecoration(color: c, shape: BoxShape.circle),
                          );
                        }).toList(),
                      );
                    },
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Text(
                'Logs for ${_selectedDay.month}/${_selectedDay.day}/${_selectedDay.year}',
                style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold, color: Color(0xFF0F172A)),
              ),
              const SizedBox(height: 10),
              if (selectedDayRecords.isEmpty)
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(20),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: const Color(0xFFE2E8F0)),
                  ),
                  child: const Text(
                    'No attendance logged for this date.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Color(0xFF64748B), fontSize: 13),
                  ),
                )
              else
                ...selectedDayRecords.map((a) => _buildAttendanceCard(a)),
            ] else ...[
              ...takeVisibleItems(filteredRecords, _visibleCount).map((a) => _buildAttendanceCard(a)),
              ShowMoreControls(
                visibleCount: _visibleCount,
                totalItems: filteredRecords.length,
                step: _batchSize,
                accentColor: theme.primary,
                onShowMore: () => setState(() => _visibleCount += _batchSize),
                onShowLess: () => setState(() => _visibleCount = _batchSize),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildAttendanceStatTile({
    required String title,
    required String count,
    required Color color,
    required IconData icon,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFE2E8F0)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.03),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(icon, color: color, size: 18),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  count,
                  style: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.bold,
                    color: Color(0xFF0F172A),
                  ),
                ),
                Text(
                  title,
                  style: TextStyle(fontSize: 11, color: Colors.grey.shade600),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAttendanceCard(Map<String, dynamic> record) {
    final status = (record['status']?.toString() ?? 'Present');
    final className = record['class_name']?.toString() ?? 'Class Session';
    final date = record['date']?.toString() ?? 'Recent';

    Color statusColor = const Color(0xFF10B981);
    Color statusBg = const Color(0xFFDCFCE7);
    IconData statusIcon = Icons.check_circle_rounded;

    if (status.toLowerCase() == 'absent') {
      statusColor = const Color(0xFFEF4444);
      statusBg = const Color(0xFFFEE2E2);
      statusIcon = Icons.cancel_rounded;
    } else if (status.toLowerCase() == 'late') {
      statusColor = const Color(0xFFF59E0B);
      statusBg = const Color(0xFFFEF3C7);
      statusIcon = Icons.schedule_rounded;
    }

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFFE2E8F0)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.03),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  className,
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.bold,
                    color: Color(0xFF0F172A),
                  ),
                ),
                const SizedBox(height: 4),
                Row(
                  children: [
                    const Icon(Icons.calendar_today_rounded, size: 13, color: Color(0xFF94A3B8)),
                    const SizedBox(width: 6),
                    Text(
                      date,
                      style: const TextStyle(fontSize: 12, color: Color(0xFF64748B)),
                    ),
                  ],
                ),
              ],
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(
              color: statusBg,
              borderRadius: BorderRadius.circular(20),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(statusIcon, size: 14, color: statusColor),
                const SizedBox(width: 6),
                Text(
                  status.toUpperCase(),
                  style: TextStyle(
                    color: statusColor,
                    fontWeight: FontWeight.bold,
                    fontSize: 11,
                    letterSpacing: 0.3,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
