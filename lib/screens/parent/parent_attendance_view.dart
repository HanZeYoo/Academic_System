import 'package:flutter/material.dart';
import '../../database_helper.dart';
import '../../widgets/show_more_controls.dart';
import '../../widgets/skeleton_loader.dart';

class ParentAttendanceView extends StatefulWidget {
  final String studentEmail;
  final String studentName;
  final String? schoolYear;
  final String gradingPeriod;
  final Widget childSelector;

  const ParentAttendanceView({
    super.key,
    required this.studentEmail,
    required this.studentName,
    this.schoolYear,
    required this.gradingPeriod,
    required this.childSelector,
  });

  @override
  State<ParentAttendanceView> createState() => _ParentAttendanceViewState();
}

class _ParentAttendanceViewState extends State<ParentAttendanceView> {
  static const int _batchSize = 10;
  bool _isLoading = true;
  List<Map<String, dynamic>> _records = [];
  int _visibleCount = _batchSize;
  int _presentCount = 0;
  int _absentCount = 0;
  int _lateCount = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(ParentAttendanceView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.studentEmail != widget.studentEmail ||
        oldWidget.schoolYear != widget.schoolYear) {
      _load();
    }
  }

  Future<void> _load({bool isRefresh = false}) async {
    if (!isRefresh) {
      setState(() => _isLoading = true);
    }
    final db = DatabaseHelper();
    final records = await db.getStudentAttendance(widget.studentEmail, widget.schoolYear);
    int present = 0, absent = 0, late = 0;
    for (final r in records) {
      final status = r['status'] ?? '';
      if (status == 'Present') {
        present++;
      } else if (status == 'Absent') {
        absent++;
      } else if (status == 'Late') {
        late++;
      }
    }
    if (mounted) {
      setState(() {
        _records = records;
        if (!isRefresh) {
          _visibleCount = _batchSize;
        }
        _presentCount = present;
        _absentCount = absent;
        _lateCount = late;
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
      );
    }

    final total = _records.length;
    final attendPct = total > 0 ? ((_presentCount + _lateCount) / total * 100) : 0.0;

    return RefreshIndicator(
      onRefresh: () => _load(isRefresh: true),
      child: SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            widget.childSelector,
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: const Color(0xFF2B81B7).withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: const Icon(
                    Icons.assignment_turned_in_rounded,
                    color: Color(0xFF2B81B7),
                    size: 26,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Attendance',
                        style: TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.bold,
                          color: Color(0xFF224A60),
                        ),
                      ),
                      Text(
                        '${widget.studentName} • ${widget.schoolYear ?? widget.gradingPeriod}',
                        style: const TextStyle(fontSize: 12, color: Colors.grey),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 20),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                  colors: [Color(0xFF358FC5), Color(0xFF1F5E87)],
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                ),
                borderRadius: BorderRadius.circular(18),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Attendance Rate',
                    style: TextStyle(color: Colors.white70, fontSize: 13),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    total > 0 ? '${attendPct.toStringAsFixed(0)}%' : 'N/A',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 40,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 12),
                  if (total > 0)
                    ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: LinearProgressIndicator(
                        value: attendPct / 100,
                        backgroundColor: Colors.white.withValues(alpha: 0.2),
                        color: attendPct >= 80 ? Colors.greenAccent : Colors.orange,
                        minHeight: 8,
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(child: _attStat('Present', _presentCount, Colors.green, Icons.check_circle_rounded)),
                const SizedBox(width: 10),
                Expanded(child: _attStat('Late', _lateCount, Colors.orange, Icons.schedule_rounded)),
                const SizedBox(width: 10),
                Expanded(child: _attStat('Absent', _absentCount, Colors.red, Icons.cancel_rounded)),
              ],
            ),
            const SizedBox(height: 24),
            const Text(
              'Attendance Records',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.bold,
                color: Color(0xFF224A60),
              ),
            ),
            const SizedBox(height: 12),
            if (_records.isEmpty)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(28),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: const Center(
                  child: Text(
                    'No attendance records found.',
                    style: TextStyle(color: Colors.grey, fontSize: 15),
                  ),
                ),
              )
            else ...[
              ...takeVisibleItems(_records, _visibleCount).map((r) {
                final status = r['status'] ?? 'Present';
                Color statusColor = Colors.green;
                IconData statusIcon = Icons.check_circle_rounded;
                if (status == 'Absent') {
                  statusColor = Colors.red;
                  statusIcon = Icons.cancel_rounded;
                } else if (status == 'Late') {
                  statusColor = Colors.orange;
                  statusIcon = Icons.schedule_rounded;
                }
                return Container(
                  margin: const EdgeInsets.only(bottom: 10),
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: statusColor.withValues(alpha: 0.15)),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.grey.withValues(alpha: 0.06),
                        blurRadius: 5,
                        offset: const Offset(0, 3),
                      ),
                    ],
                  ),
                  child: Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: statusColor.withValues(alpha: 0.1),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Icon(statusIcon, color: statusColor, size: 20),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              r['class_name'] ?? 'Class',
                              style: const TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 14,
                                color: Color(0xFF224A60),
                              ),
                            ),
                            const SizedBox(height: 3),
                            Row(
                              children: [
                                const Icon(Icons.calendar_today_rounded, size: 12, color: Colors.grey),
                                const SizedBox(width: 4),
                                Text(
                                  r['date'] ?? '',
                                  style: const TextStyle(fontSize: 12, color: Colors.grey),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                        decoration: BoxDecoration(
                          color: statusColor.withValues(alpha: 0.1),
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Text(
                          status,
                          style: TextStyle(
                            color: statusColor,
                            fontWeight: FontWeight.bold,
                            fontSize: 12,
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              }),
              ShowMoreControls(
                visibleCount: _visibleCount,
                totalItems: _records.length,
                step: _batchSize,
                accentColor: const Color(0xFF2B81B7),
                onShowMore: () => setState(() => _visibleCount += _batchSize),
                onShowLess: () => setState(() => _visibleCount = _batchSize),
              ),
            ],
            const SizedBox(height: 32),
          ],
        ),
      ),
    );
  }

  Widget _attStat(String label, int count, Color color, IconData icon) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 8),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFE2E8F0)),
        boxShadow: [
          BoxShadow(
            color: Colors.grey.withValues(alpha: 0.08),
            blurRadius: 5,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Column(
        children: [
          Icon(icon, color: color, size: 24),
          const SizedBox(height: 6),
          Text(
            '$count',
            style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold, color: color),
          ),
          const SizedBox(height: 2),
          Text(label, style: const TextStyle(fontSize: 11, color: Colors.grey)),
        ],
      ),
    );
  }
}
