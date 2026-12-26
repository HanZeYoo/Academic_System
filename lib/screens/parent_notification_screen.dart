import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../database_helper.dart';
import '../services/email_service.dart';
import '../utils/avatar_utils.dart';
import '../widgets/pagination_controls.dart';
import '../widgets/show_more_controls.dart';
import '../widgets/skeleton_loader.dart';

class ParentNotificationScreen extends StatefulWidget {
  final String username;
  final String? initialStudentId;
  final String? initialMessage;

  const ParentNotificationScreen({super.key, required this.username, this.initialStudentId, this.initialMessage});

  @override
  State<ParentNotificationScreen> createState() =>
      _ParentNotificationScreenState();
}

class _ParentNotificationScreenState
    extends State<ParentNotificationScreen> {
  String _selectedTab = 'Needs Attention'; // 'Needs Attention', 'Compose', 'History'
  final DatabaseHelper db = DatabaseHelper();

  bool _isLoading = true;
  List<Map<String, dynamic>> _students = [];
  List<Map<String, dynamic>> _classes = [];
  List<Map<String, dynamic>> _atRiskStudents = [];

  String? _selectedStudentId;
  String? _selectedClassCode;
  String? _selectedReason;
  final TextEditingController _messageController = TextEditingController();
  bool _sendViaEmail = true; // Toggle for mock Email sending

  final List<String> _reasons = [
    'Failing Grades',
    'Frequent Absences',
    'Behavioral Issue',
    'Outstanding Performance',
    'Parent-Teacher Conference',
    'Others',
  ];

  @override
  void initState() {
    super.initState();
    if (widget.initialStudentId != null) {
      _selectedTab = 'Compose';
      _selectedStudentId = widget.initialStudentId;
      _selectedReason = 'Failing Grades'; // Default reason
      _messageController.text = widget.initialMessage ?? '';
    }
    _loadInitialData();
  }

  // History List
  List<Map<String, dynamic>> _history = [];
  int _needsAttentionPage = 1;
  static const int _pageSize = 15;
  static const int _historyBatchSize = 10;
  int _historyVisibleCount = _historyBatchSize;

  Future<void> _loadInitialData() async {
    setState(() => _isLoading = true);

    final historyFuture = db.getNotificationsSentBy(widget.username);

    List<Map<String, dynamic>> loadedStudents = [];

    if (widget.username.toLowerCase() == 'admin' || widget.username.isEmpty) {
      loadedStudents = await db.getStudents();
    } else {
      final teacher = await db.getTeacherByEmail(widget.username);
      if (teacher != null) {
        final teacherName = teacher['name'].toString();
        _classes = await db.getSubjectClassesByTeacher(teacherName);

        // Deduplicate (grade_level, section_name) pairs and fetch rosters concurrently
        final Map<String, ({String grade, String section})> uniqueSections = {};
        for (final cls in _classes) {
          final grade = cls['grade_level']?.toString() ?? '';
          final section = cls['section_name']?.toString() ?? '';
          uniqueSections.putIfAbsent('$grade|$section', () => (grade: grade, section: section));
        }

        final sectionRosters = await Future.wait(
          uniqueSections.values.map((pair) => db.getStudentsBySection(pair.grade, pair.section)),
        );

        final Set<String> seenIds = {};
        for (final studentsInClass in sectionRosters) {
          for (final s in studentsInClass) {
            final sid = s['student_id'].toString();
            if (seenIds.add(sid)) {
              loadedStudents.add(s);
            }
          }
        }
      } else {
        final user = await db.getUserByUsername(widget.username);
        final r = (user?['role'] ?? '').toString().toLowerCase();
        if (r == 'admin' || r == 'superadmin' || r == 'principal' || r == 'registrar') {
          loadedStudents = await db.getStudents();
        }
      }
    }

    final summaries = await db.getBatchStudentGradesSummaries(loadedStudents);
    final List<Map<String, dynamic>> studentsWithAve = [];
    for (final s in loadedStudents) {
      final sid = s['student_id'].toString();
      final summary = summaries[sid];
      final genAveStr = (summary?['average'] ?? 'N/A').toString();
      final studentData = Map<String, dynamic>.from(s);
      studentData['general_average'] = genAveStr;
      studentData['is_at_risk'] = summary?['is_at_risk'] == true;
      studentData['ew_triggered'] = summary?['ew_triggered'] == true;
      studentData['risk_badge'] = (summary?['risk_badge'] ?? 'On-Track').toString();
      studentData['risk_details'] = List<String>.from(summary?['risk_details'] ?? const []);
      studentData['missed_count'] = (summary?['missed_count'] as num?)?.toInt() ?? 0;
      studentData['sub_passing_count'] = (summary?['sub_passing_count'] as num?)?.toInt() ?? 0;
      studentsWithAve.add(studentData);
    }

    _students = studentsWithAve;
    _atRiskStudents = _students.where((s) => s['is_at_risk'] == true).toList();

    final notifications = await historyFuture;
    final loadedHistory = _mapNotificationsToHistory(notifications);

    if (mounted) {
      setState(() {
        _history = loadedHistory;
        _isLoading = false;
      });
    }
  }

  List<Map<String, dynamic>> _mapNotificationsToHistory(List<Map<String, dynamic>> notifications) {
    final Map<String, Map<String, dynamic>> studentById = {};
    for (final s in _students) {
      studentById[s['student_id'].toString()] = s;
    }

    final List<Map<String, dynamic>> loadedHistory = [];
    for (final n in notifications) {
      final student = studentById[n['student_id'].toString()] ??
          const {'name': 'Unknown Student', 'parent_name': 'Unknown Parent'};

      loadedHistory.add({
        'studentName': student['name'] ?? 'Unknown',
        'parentName': student['parent_name'] ?? n['receiver_username'],
        'reason': n['title'] ?? 'No Reason',
        'message': n['message'] ?? '',
        'date': n['date'] ?? '',
        'status': n['status'] ?? 'Sent',
      });
    }
    return loadedHistory.reversed.toList(); // Newest first
  }

  Future<void> _loadHistory() async {
    final notifications = await db.getNotificationsSentBy(widget.username);
    final loadedHistory = _mapNotificationsToHistory(notifications);

    if (mounted) {
      setState(() {
        _history = loadedHistory;
      });
    }
  }

  void _updateDraftMessage() {
    if (_selectedReason == null || _selectedStudentId == null) return;

    final student = _students.firstWhere(
      (s) => s['student_id'].toString() == _selectedStudentId,
    );
    final studentName = student['name'].toString();
    final ave = student['general_average']?.toString() ?? 'N/A';

    String message = "";
    switch (_selectedReason) {
      case 'Failing Grades':
        final riskDetails = List<String>.from(student['risk_details'] ?? const []);
        final extraDetails = riskDetails.isNotEmpty
            ? '\n\nEarly Warning Triggers:\n• ${riskDetails.take(3).join('\n• ')}'
            : '';
        message =
            "Dear Parent, this is to inform you that $studentName is currently flagged as At-Risk (Overall Average: $ave%).$extraDetails\n\nWe suggest a meeting to discuss improvement plans.";
        break;
      case 'Frequent Absences':
        message = "Dear Parent, we noticed that $studentName has many absences recently. This is currently affecting their academic performance (Average: $ave%).";
        break;
      case 'Outstanding Performance':
        message = "Dear Parent, I am happy to inform you that $studentName has been showing outstanding performance in our class with an average of $ave%! Keep up the good work.";
        break;
      case 'Parent-Teacher Conference':
        message = "Dear Parent, I would like to invite you for a short conference to discuss $studentName's progress and performance in class.";
        break;
      default:
        message = "Dear Parent, I would like to discuss some matters regarding $studentName.";
    }

    setState(() {
      _messageController.text = message;
    });
  }

  void _notifyAtRiskStudent(Map<String, dynamic> student) {
    setState(() {
      _selectedStudentId = student['student_id'].toString();
      _selectedReason = 'Failing Grades';
      _selectedTab = 'Compose';
    });
    _updateDraftMessage();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Header with stats
        Container(
          padding: const EdgeInsets.all(16.0),
          decoration: const BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.only(
              bottomLeft: Radius.circular(24),
              bottomRight: Radius.circular(24),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: const BoxDecoration(
                      color: Color(0xFFE2F0FB),
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(Icons.campaign, color: Color(0xFF1664C5)),
                  ),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text(
                      'Parent Notifications',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                        color: Color(0xFF224A60),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 20),
              Row(
                children: [
                  Expanded(
                    child: _buildStatCard(
                      icon: Icons.send,
                      iconBgColor: const Color(0xFFE2F6E7),
                      iconColor: const Color(0xFF00A364),
                      title: 'Notifications Sent',
                      value: _history.length.toString(),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: _buildStatCard(
                      icon: Icons.warning_amber_rounded,
                      iconBgColor: const Color(0xFFFDECEE),
                      iconColor: const Color(0xFFE74C3C),
                      title: 'At-Risk Students',
                      value: _atRiskStudents.length.toString(),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),

        // Body (Tabs and Content)
        Expanded(
          child: Padding(
            padding: const EdgeInsets.all(16.0),
            child: Column(
              children: [
                // Toggle Buttons
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      _buildTabButton('Needs Attention', Icons.notification_important),
                      const SizedBox(width: 8),
                      _buildTabButton('Compose', Icons.edit_document),
                      const SizedBox(width: 8),
                      _buildTabButton('History', Icons.chat),
                    ],
                  ),
                ),
                const SizedBox(height: 16),

                // Main Body Content
                Expanded(
                  child: _isLoading
                      ? SkeletonPresets.cardList(itemCount: 5, padding: EdgeInsets.zero)
                      : _selectedTab == 'Needs Attention'
                          ? _buildNeedsAttentionView()
                          : _selectedTab == 'Compose'
                              ? _buildNewNotificationView()
                              : _buildHistoryView(),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildStatCard({
    required IconData icon,
    required Color iconBgColor,
    required Color iconColor,
    required String title,
    required String value,
  }) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFFFAFAFA),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.grey.shade200),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          CircleAvatar(
            backgroundColor: iconBgColor,
            radius: 18,
            child: Icon(icon, color: iconColor, size: 20),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.bold,
                    color: Colors.black54,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 2),
                Text(
                  value,
                  style: const TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w900,
                    color: Colors.black87,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTabButton(String title, IconData icon) {
    bool isSelected = _selectedTab == title;
    return ElevatedButton.icon(
      onPressed: () {
        setState(() {
          _selectedTab = title;
        });
      },
      icon: Icon(icon, size: 16),
      label: Text(title, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
      style: ElevatedButton.styleFrom(
        foregroundColor: isSelected ? Colors.white : const Color(0xFF224A60),
        backgroundColor: isSelected ? const Color(0xFF3383B3) : Colors.white,
        padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 16),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(
            color: isSelected ? Colors.transparent : Colors.grey.shade300,
          ),
        ),
        elevation: isSelected ? 2 : 0,
      ),
    );
  }

  Widget _buildNeedsAttentionView() {
    if (_atRiskStudents.isEmpty) {
      return const Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.check_circle_outline, size: 64, color: Colors.green),
            SizedBox(height: 16),
            Text('All good! No students are currently at risk.', style: TextStyle(color: Colors.black54)),
          ],
        ),
      );
    }

    final pageItems = paginateList(_atRiskStudents, _needsAttentionPage, _pageSize);
    return Column(
      children: [
        Expanded(
          child: ListView.builder(
            itemCount: pageItems.length,
            itemBuilder: (context, index) {
              final student = pageItems[index];
              final double ave = double.tryParse(student['general_average'].toString()) ?? 100;
              final bool ewTriggered = student['ew_triggered'] == true;
              final bool isHighRisk = ave < 75 || ewTriggered;
              final String riskBadge = (student['risk_badge'] ?? 'At-Risk').toString();
              final int missedCount = (student['missed_count'] as num?)?.toInt() ?? 0;
              final int subPassingCount = (student['sub_passing_count'] as num?)?.toInt() ?? 0;

              return Container(
                margin: const EdgeInsets.only(bottom: 12),
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(12),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withOpacity(0.04),
                      blurRadius: 6,
                      offset: const Offset(0, 2),
                    ),
                  ],
                ),
                child: Row(
                  children: [
                    AvatarUtils.buildAvatar(
                      photo: student['profile_picture']?.toString(),
                      name: student['name']?.toString(),
                      radius: 20,
                      backgroundColor: isHighRisk ? const Color(0xFFFDECEE) : const Color(0xFFFFF3CD),
                      foregroundColor: isHighRisk ? const Color(0xFFE74C3C) : Colors.orange,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(student['name']?.toString() ?? 'Unknown', style: const TextStyle(fontWeight: FontWeight.bold)),
                          const SizedBox(height: 4),
                          Text(
                            'General Average: ${student['general_average']}${student['general_average'] == 'N/A' ? '' : '%'}',
                            style: TextStyle(color: isHighRisk ? Colors.red : Colors.orange, fontSize: 13, fontWeight: FontWeight.bold),
                          ),
                          const SizedBox(height: 5),
                          Wrap(
                            spacing: 6,
                            runSpacing: 4,
                            children: [
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                decoration: BoxDecoration(
                                  color: isHighRisk ? const Color(0xFFFEE2E2) : const Color(0xFFFEF3C7),
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Text(
                                  riskBadge,
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.bold,
                                    color: isHighRisk ? const Color(0xFFB91C1C) : const Color(0xFFB45309),
                                  ),
                                ),
                              ),
                              if (missedCount > 0)
                                Text(
                                  'Missed: $missedCount',
                                  style: const TextStyle(fontSize: 11, color: Color(0xFF64748B), fontWeight: FontWeight.w500),
                                ),
                              if (subPassingCount > 0)
                                Text(
                                  'Sub-75: $subPassingCount',
                                  style: const TextStyle(fontSize: 11, color: Color(0xFF64748B), fontWeight: FontWeight.w500),
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    ElevatedButton(
                      onPressed: () => _notifyAtRiskStudent(student),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF3383B3),
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                        elevation: 0,
                      ),
                      child: const Text('Send Warning', style: TextStyle(fontSize: 12)),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
        PaginationControls(
          currentPage: clampPage(_needsAttentionPage, _atRiskStudents.length, _pageSize),
          totalItems: _atRiskStudents.length,
          pageSize: _pageSize,
          accentColor: const Color(0xFF3383B3),
          margin: const EdgeInsets.only(top: 10),
          onPageChanged: (page) => setState(() => _needsAttentionPage = page),
        ),
      ],
    );
  }

  Widget _buildHistoryView() {
    if (_history.isEmpty) {
      return const Center(child: Text("No notifications sent yet.", style: TextStyle(color: Colors.black54)));
    }

    final visibleItems = takeVisibleItems(_history, _historyVisibleCount);
    final showControls = _history.length > _historyBatchSize;
    return ListView.builder(
      itemCount: visibleItems.length + (showControls ? 1 : 0),
      itemBuilder: (context, index) {
        if (index == visibleItems.length) {
          return ShowMoreControls(
            visibleCount: _historyVisibleCount,
            totalItems: _history.length,
            step: _historyBatchSize,
            accentColor: const Color(0xFF3383B3),
            margin: const EdgeInsets.only(top: 4, bottom: 16),
            onShowMore: () => setState(() => _historyVisibleCount += _historyBatchSize),
            onShowLess: () => setState(() => _historyVisibleCount = _historyBatchSize),
          );
        }
        final item = visibleItems[index];
        return Align(
          alignment: Alignment.centerRight,
          child: Container(
            margin: const EdgeInsets.only(bottom: 16, left: 40),
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: const Color(0xFFDCF8C6), // Chat bubble green
              borderRadius: const BorderRadius.only(
                topLeft: Radius.circular(16),
                topRight: Radius.circular(16),
                bottomLeft: Radius.circular(16),
                bottomRight: Radius.circular(4), // Chat tail pointing right
              ),
              boxShadow: [
                BoxShadow(color: Colors.black.withOpacity(0.05), blurRadius: 4, offset: const Offset(0, 2)),
              ],
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text('To: ${item['parentName']}', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: Color(0xFF075E54))),
                    Row(
                      children: [
                        const Icon(Icons.email, size: 12, color: Colors.black45),
                        const SizedBox(width: 4),
                        Text(item['date'], style: const TextStyle(color: Colors.black45, fontSize: 11)),
                      ],
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text('Subject: ${item['reason']}', style: const TextStyle(fontSize: 12, fontStyle: FontStyle.italic, color: Colors.black54)),
                const Divider(color: Colors.black12, height: 16),
                Text(item['message'], style: const TextStyle(fontSize: 13, color: Colors.black87)),
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerRight,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Text('Delivered', style: TextStyle(fontSize: 10, color: Colors.black45)),
                      const SizedBox(width: 4),
                      Icon(Icons.done_all, size: 14, color: item['status'] == 'Read' ? Colors.blue : Colors.black45),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildNewNotificationView() {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        boxShadow: [
          BoxShadow(color: Colors.black.withOpacity(0.04), blurRadius: 8, offset: const Offset(0, 2)),
        ],
      ),
      child: ListView(
        children: [
          const Text('Compose Notification', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: Colors.black87)),
          const SizedBox(height: 20),

          _buildLabel('Select Student'),
          const SizedBox(height: 6),
          _buildDropdownContainer(
            DropdownButton<String>(
              isExpanded: true,
              hint: const Text('Choose a student...', style: TextStyle(fontSize: 13)),
              value: _selectedStudentId,
              items: _students.map((s) {
                return DropdownMenuItem(
                  value: s['student_id'].toString(),
                  child: Text(s['name'].toString(), style: const TextStyle(fontSize: 13)),
                );
              }).toList(),
              onChanged: (val) {
                setState(() => _selectedStudentId = val);
                _updateDraftMessage();
              },
            ),
          ),
          const SizedBox(height: 16),

          _buildLabel('Reason for Notification'),
          const SizedBox(height: 6),
          _buildDropdownContainer(
            DropdownButton<String>(
              isExpanded: true,
              hint: const Text('Choose a reason...', style: TextStyle(fontSize: 13)),
              value: _selectedReason,
              items: _reasons.map((r) {
                return DropdownMenuItem(
                  value: r,
                  child: Text(r, style: const TextStyle(fontSize: 13)),
                );
              }).toList(),
              onChanged: (val) {
                setState(() => _selectedReason = val);
                _updateDraftMessage();
              },
            ),
          ),
          const SizedBox(height: 16),

          _buildLabel('Message Content'),
          const SizedBox(height: 6),
          TextField(
            controller: _messageController,
            maxLines: 5,
            decoration: InputDecoration(
              hintText: 'Type your message here...',
              hintStyle: const TextStyle(color: Colors.black26, fontSize: 13),
              filled: true,
              fillColor: const Color(0xFFFAFAFA),
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: Colors.grey.shade300)),
              enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: Colors.grey.shade300)),
            ),
          ),
          const SizedBox(height: 16),

          // Send via Email Mock Toggle
          Row(
            children: [
              Checkbox(
                value: _sendViaEmail,
                onChanged: (val) {
                  setState(() => _sendViaEmail = val ?? true);
                },
                activeColor: const Color(0xFF3383B3),
              ),
              const Text('Send a copy via Email', style: TextStyle(fontSize: 13, color: Colors.black87)),
            ],
          ),
          const SizedBox(height: 24),

          LayoutBuilder(
            builder: (context, constraints) {
              final isWeb = constraints.maxWidth >= 600;
              return Align(
                alignment: isWeb ? Alignment.centerRight : Alignment.center,
                child: SizedBox(
                  width: isWeb ? 260 : double.infinity,
                  child: ElevatedButton.icon(
              onPressed: () async {
                if (_selectedStudentId == null || _selectedReason == null) {
                  ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Please select a student and reason.')));
                  return;
                }
                
                final String studentIdToSend = _selectedStudentId!;
                final String reasonToSend = _selectedReason!;
                final String messageToSend = _messageController.text;
                final bool viaEmail = _sendViaEmail;
                final student = _students.firstWhere((s) => s['student_id'].toString() == studentIdToSend);
                final parentEmail = student['parent_email']?.toString() ?? '';

                // Hide keyboard if visible
                FocusScope.of(context).unfocus();

                final studentName = student['name']?.toString() ?? 'Unknown Student';
                final parentName = student['parent_name']?.toString() ?? 'Parent';

                // Confirmation Dialog for Teacher
                final bool? confirmed = await showDialog<bool>(
                  context: context,
                  builder: (ctx) => AlertDialog(
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                    title: const Row(
                      children: [
                        Icon(Icons.mark_email_read_outlined, color: Color(0xFF1664C5)),
                        SizedBox(width: 8),
                        Text('Confirm Notification', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                      ],
                    ),
                    content: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Are you sure you want to send this notification?',
                          style: TextStyle(fontSize: 13, color: Colors.black87),
                        ),
                        const SizedBox(height: 12),
                        Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: const Color(0xFFF7F9FB),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: Colors.grey.shade300),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('Student: $studentName', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
                              const SizedBox(height: 4),
                              Text('Parent: $parentName', style: const TextStyle(fontSize: 12, color: Colors.black87)),
                              Text(
                                'Email: ${parentEmail.isNotEmpty ? parentEmail : 'No email provided (In-app only)'}',
                                style: TextStyle(fontSize: 12, color: parentEmail.isNotEmpty ? const Color(0xFF1664C5) : Colors.orange),
                              ),
                              const SizedBox(height: 4),
                              Text('Subject: $reasonToSend', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: Colors.black87)),
                            ],
                          ),
                        ),
                      ],
                    ),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.of(ctx).pop(false),
                        child: const Text('Cancel / Review', style: TextStyle(color: Colors.black54)),
                      ),
                      ElevatedButton.icon(
                        onPressed: () => Navigator.of(ctx).pop(true),
                        icon: const Icon(Icons.send, size: 16),
                        label: const Text('Yes, Send Now'),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: const Color(0xFF3383B3),
                          foregroundColor: Colors.white,
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                          elevation: 0,
                        ),
                      ),
                    ],
                  ),
                );

                if (confirmed != true) return;

                // Show loading indicator dialog
                showDialog(
                  context: context,
                  barrierDismissible: false,
                  builder: (ctx) => const Center(
                    child: Card(
                      child: Padding(
                        padding: EdgeInsets.all(20),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            CircularProgressIndicator(),
                            SizedBox(width: 20),
                            Text("Sending notification...", style: TextStyle(fontWeight: FontWeight.bold)),
                          ],
                        ),
                      ),
                    ),
                  ),
                );

                try {
                  String dateNow = "${DateTime.now().month}/${DateTime.now().day}/${DateTime.now().year}";
                  
                  await db.insertNotification({
                    'sender_username': widget.username,
                    'receiver_username': parentEmail.isNotEmpty ? parentEmail : 'mock_parent@test.com',
                    'student_id': studentIdToSend,
                    'title': reasonToSend,
                    'message': messageToSend,
                    'date': dateNow,
                    'status': 'Sent'
                  });

                  bool emailSent = false;
                  if (viaEmail && parentEmail.isNotEmpty) {
                    emailSent = await EmailService.sendEmail(
                      toEmail: parentEmail,
                      subject: 'Academic System: $reasonToSend',
                      messageText: messageToSend,
                    );
                  }

                  // Send Push Notification via Supabase Edge Function (with timeout)
                  if (parentEmail.isNotEmpty) {
                    try {
                      final parentUser = await Supabase.instance.client
                          .from('users')
                          .select('fcm_token')
                          .eq('username', parentEmail)
                          .maybeSingle()
                          .timeout(const Duration(seconds: 5));
                      
                      final fcmToken = parentUser?['fcm_token'];
                      if (fcmToken != null && fcmToken.toString().isNotEmpty) {
                        await Supabase.instance.client.functions.invoke('send-fcm', body: {
                          'title': 'Attention: $reasonToSend',
                          'body': messageToSend,
                          'token': fcmToken.toString(),
                          'data': {
                            'route': 'notifications',
                          },
                        }).timeout(const Duration(seconds: 5));
                      }
                    } catch (e) {
                      print('Push notification error (skipped): $e');
                    }
                  }

                  if (mounted) {
                    // Close loading dialog
                    Navigator.of(context, rootNavigator: true).pop();

                    setState(() {
                      _selectedStudentId = null;
                      _selectedReason = null;
                      _messageController.clear();
                      _selectedTab = 'History';
                    });

                    String messageFeedback;
                    if (!viaEmail) {
                      messageFeedback = 'Notification saved! (In-app only)';
                    } else if (parentEmail.isEmpty) {
                      messageFeedback = 'Notification saved! (Parent has no registered email)';
                    } else if (emailSent) {
                      messageFeedback = 'Notification sent successfully via In-app and Email!';
                    } else {
                      messageFeedback = 'In-app notification saved, but Email failed to send (check credentials/network).';
                    }

                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(messageFeedback),
                        backgroundColor: (viaEmail && parentEmail.isNotEmpty && !emailSent)
                            ? Colors.orange.shade800
                            : const Color(0xFF198754),
                        duration: const Duration(seconds: 4),
                      ),
                    );
                    await _loadHistory();
                  }
                } catch (e) {
                  if (mounted) {
                    Navigator.of(context, rootNavigator: true).pop();
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text('Failed to send: $e'), backgroundColor: Colors.red),
                    );
                  }
                }
              },
              icon: const Icon(Icons.send, size: 18),
              label: const Text('Send Notification'),
              style: ElevatedButton.styleFrom(
                padding: const EdgeInsets.symmetric(vertical: 16),
                backgroundColor: const Color(0xFF3383B3),
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                elevation: 0,
              ),
            ),
          ),
        );
      },
    ),
        ],
      ),
    );
  }

  Widget _buildLabel(String text) {
    return Text(text, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: Colors.black54));
  }

  Widget _buildDropdownContainer(Widget child) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      decoration: BoxDecoration(
        color: const Color(0xFFFAFAFA),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Colors.grey.shade300),
      ),
      child: DropdownButtonHideUnderline(child: child),
    );
  }
}
