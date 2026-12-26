import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'dart:math' as math;
import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'login_screen.dart';
import 'settings_screen.dart';
import 'announcement_management_screen.dart';
import '../database_helper.dart';
import '../services/grade_calculator_service.dart';
import '../services/report_service.dart';
import '../utils/dialog_utils.dart';
import '../utils/role_theme.dart';
import '../utils/avatar_utils.dart';
import '../widgets/show_more_controls.dart';
import '../widgets/skeleton_loader.dart';

class ParentDashboardScreen extends StatefulWidget {
  final String username;
  final String? initialMenu;
  const ParentDashboardScreen({super.key, required this.username, this.initialMenu});

  @override
  State<ParentDashboardScreen> createState() => _ParentDashboardScreenState();
}

class _ParentDashboardScreenState extends State<ParentDashboardScreen> {
  String _selectedMenu = 'Dashboard';
  bool _isLoading = true;

  List<Map<String, dynamic>> _children = [];
  int _selectedChildIndex = 0;

  List<Map<String, dynamic>> _schedule = [];
  List<Map<String, dynamic>> _subjectGrades = [];
  List<Map<String, dynamic>> _dbNotifications = [];
  static const int _notifBatchSize = 10;
  int _notifVisibleCount = _notifBatchSize;
  double _overallAverage = 0.0;
  double _attendancePercentage = 0.0;
  bool _hasAttendance = false;

  String? _selectedSchoolYear;
  List<String> _schoolYears = [];
  String _selectedPeriod = '1st Term';

  // Intervention Plan state
  bool _isGeneratingPlan = false;
  String _interventionPlanText = '';
  int? _interventionPlanId;
  String _interventionStatus = 'Pending';
  bool _isUpdatingInterventionStatus = false;
  bool _isInterventionExpanded = false;
  bool _isExportingSf9 = false;
  RealtimeChannel? _notificationsChannel;
  
  // AI Chat State
  List<Map<String, String>> _chatHistory = [];
  final TextEditingController _chatController = TextEditingController();
  final ScrollController _interventionScrollController = ScrollController();
  bool _isChatLoading = false;

  int get _unreadNotificationCount => _dbNotifications
      .where((n) => (n['status']?.toString().toLowerCase() ?? 'sent') != 'read')
      .length;

  @override
  void dispose() {
    final channel = _notificationsChannel;
    if (channel != null) {
      Supabase.instance.client.removeChannel(channel);
    }
    _chatController.dispose();
    _interventionScrollController.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    if (widget.initialMenu != null) {
      _selectedMenu = widget.initialMenu!;
    }
    _fetchParentAndChildrenData();
    _fetchDatabaseNotifications();
    _subscribeToNotifications();
  }

  void _subscribeToNotifications() {
    try {
      _notificationsChannel = Supabase.instance.client
          .channel('parent_notifications_${identityHashCode(this)}')
          .onPostgresChanges(
            event: PostgresChangeEvent.all,
            schema: 'public',
            table: 'notifications',
            filter: PostgresChangeFilter(
              type: PostgresChangeFilterType.eq,
              column: 'receiver_username',
              value: widget.username,
            ),
            callback: (_) {
              if (mounted) _fetchDatabaseNotifications();
            },
          )
          .subscribe();
    } catch (e) {
      debugPrint('Parent notifications realtime skipped: $e');
    }
  }

  Future<void> _fetchDatabaseNotifications() async {
    final dbHelper = DatabaseHelper();
    // Use widget.username which contains the parent's email/username
    final List<Map<String, dynamic>> notes = await dbHelper.getNotificationsForUser(widget.username);
    if (mounted) {
      setState(() {
        _dbNotifications = notes;
      });
    }
  }

  Future<void> _fetchParentAndChildrenData({bool isRefresh = false}) async {
    if (!isRefresh) {
      setState(() => _isLoading = true);
    }
    try {
      final dbHelper = DatabaseHelper();

      final initialResults = await Future.wait([
        dbHelper.getAllSchoolYears(),
        dbHelper.getActiveSchoolYear(),
        dbHelper.getStudentsByParentEmail(widget.username),
      ]);

      final years = initialResults[0] as List<String>;
      final activeYear = initialResults[1] as String;
      _children = initialResults[2] as List<Map<String, dynamic>>;

      if (_selectedSchoolYear == null) {
        _selectedSchoolYear = activeYear;
      }

      if (mounted) {
        setState(() {
          _schoolYears = years.isNotEmpty ? years : [activeYear];
        });
      }

      if (_children.isNotEmpty) {
        await _fetchDashboardDataForChild(_children[_selectedChildIndex], isRefresh: isRefresh);
      } else {
        if (mounted) {
          setState(() => _isLoading = false);
        }
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isLoading = false);
        if (AestheticDialogs.isNetworkError(e)) {
          AestheticDialogs.showNoInternetSnackBar(context);
        }
      }
    }
  }

  Future<void> _fetchDashboardDataForChild(Map<String, dynamic> student, {bool isRefresh = false}) async {
    if (!isRefresh) {
      setState(() => _isLoading = true);
    }

    final dbHelper = DatabaseHelper();
    final studentEmail = student['email'] ?? '';
    final gradeLevel = student['grade_level'] ?? '';
    final sectionName = student['section'] ?? '';
    final gradingPeriod = _selectedPeriod;

    final childResults = await Future.wait([
      dbHelper.getStudentSchedule(studentEmail),
      dbHelper.getStudentAttendance(studentEmail, _selectedSchoolYear),
      dbHelper.getStudentAllScores(studentEmail, _selectedSchoolYear),
      dbHelper.getStudentAllRemarksByEmail(studentEmail),
    ]);

    _schedule = childResults[0];
    final attendanceRecords = childResults[1];
    final scores = childResults[2];
    final remarks = childResults[3];

    _hasAttendance = attendanceRecords.isNotEmpty;
    if (_hasAttendance) {
      final presentCount = attendanceRecords
          .where((r) => r['status'] == 'Present' || r['status'] == 'Late')
          .length;
      _attendancePercentage = (presentCount / attendanceRecords.length) * 100;
    } else {
      _attendancePercentage = 0.0;
    }

    _subjectGrades.clear();
    double sumOfAverages = 0.0;
    int validSubjects = 0;

    final Map<String, Map<String, dynamic>> uniqueSubjects = {};
    for (var s in _schedule) {
      uniqueSubjects[s['subject_code'] ?? 'Unknown'] = s;
    }

    final periodAliases = DatabaseHelper.getPeriodAliases(gradingPeriod);
    final Map<String, Future<Map<String, dynamic>?>> setupFutures = {};
    final Map<String, Future<dynamic>> transFutures = {};
    for (final code in uniqueSubjects.keys) {
      final hasSubjScores = scores.any(
        (s) => s['subject_code'] == code && periodAliases.contains(s['grading_period']?.toString()),
      );
      if (hasSubjScores) {
        setupFutures[code] = dbHelper.getAssessmentSetup(
          subjectCode: code,
          sectionName: sectionName,
          gradeLevel: gradeLevel,
          gradingPeriod: gradingPeriod,
        );
        transFutures[code] = dbHelper.getTransmutationTable(code, sectionName);
      }
    }
    final setupEntries = await Future.wait(
      setupFutures.entries.map((e) async => MapEntry(e.key, await e.value)),
    );
    final transEntries = await Future.wait(
      transFutures.entries.map((e) async => MapEntry(e.key, await e.value)),
    );
    final setupsByCode = Map<String, Map<String, dynamic>?>.fromEntries(setupEntries);
    final transByCode = Map<String, dynamic>.fromEntries(transEntries);

    for (var subjectData in uniqueSubjects.values) {
      final subjectName = subjectData['subject_name'] ?? 'Unknown';
      final subjectCode = subjectData['subject_code'] ?? 'Unknown';
      final subjAttendance = attendanceRecords.where((r) {
        final className = r['class_name']?.toString() ?? '';
        return className.contains(subjectCode);
      }).toList();
      
      double classAttendancePct = 100.0;
      if (subjAttendance.isNotEmpty) {
        int subjPresentCount = subjAttendance.where((r) => r['status'] == 'Present' || r['status'] == 'Late').length;
        classAttendancePct = (subjPresentCount / subjAttendance.length) * 100;
      }
      final subjectScores = scores
          .where((s) =>
              s['subject_code'] == subjectCode &&
              periodAliases.contains(s['grading_period']?.toString()))
          .toList();

      final result = GradeCalculatorService.computeSubjectGrade(
        subjectScores: subjectScores,
        setup: setupsByCode[subjectCode],
        transTable: transByCode[subjectCode],
        classAttendancePct: classAttendancePct,
      );
      final double grade = result.finalGrade;
      final double? finalWwAvg = result.wwAvg;
      final double? finalPtAvg = result.ptAvg;
      final double? finalTeAvg = result.teAvg;
      final List<Map<String, dynamic>> activeSubjectScores = result.activeScores;

      if (result.hasScores) {
        sumOfAverages += grade;
        validSubjects++;
      }

      String status = 'No Grades';
      Color color = Colors.grey;
      if (grade >= 90) {
        status = 'Excellent'; color = const Color(0xFF1976D2);
      } else if (grade >= 75) {
        status = 'Passed'; color = const Color(0xFF388E3C);
      } else if (grade > 0) {
        status = 'At-Risk'; color = const Color(0xFFD32F2F);
      }

      final remarkEntry = remarks.where((r) => r['subject_code'] == subjectCode && r['grading_period'] == gradingPeriod).toList();
      String remark = '';
      if (remarkEntry.isNotEmpty) {
        remark = remarkEntry.first['remark']?.toString() ?? '';
      }

      _subjectGrades.add({
        'studentId': student['student_id']?.toString() ?? '',
        'section': sectionName,
        'gradeLevel': gradeLevel,
        'gradingPeriod': gradingPeriod,
        'schoolYear': _selectedSchoolYear ?? '',
        'subjectName': subjectName,
        'subjectCode': subjectCode,
        'grade': grade,
        'status': status,
        'color': color,
        'schedule': subjectData['schedule'] ?? 'TBA',
        'time': subjectData['time'] ?? 'TBA',
        'remark': remark,
        'wwAvg': finalWwAvg,
        'ptAvg': finalPtAvg,
        'teAvg': finalTeAvg,
        'rawScores': activeSubjectScores.map((s) => "${s['item_label']} (${s['category']}): ${s['score']}/${s['total_score']}").toList(),
      });
    }

    _overallAverage = validSubjects > 0 ? sumOfAverages / validSubjects : 0.0;
    await _loadSavedInterventionAndChatForChild(studentEmail);
    if (mounted) setState(() => _isLoading = false);
  }

  Future<void> _loadSavedInterventionAndChatForChild(String childEmail) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final planKey = 'ai_intervention_plan_${widget.username}_$childEmail';
      final statusKey = 'ai_intervention_status_${widget.username}_$childEmail';
      final chatKey = 'ai_chat_history_${widget.username}_$childEmail';

      String savedPlan = prefs.getString(planKey) ?? '';
      int? planId;
      String planStatus = prefs.getString(statusKey) ?? 'Pending';

      final remotePlan = await DatabaseHelper().getLatestInterventionPlan(
        studentEmail: childEmail,
        schoolYear: _selectedSchoolYear ?? '',
        gradingPeriod: _selectedPeriod,
      );
      if (remotePlan != null && (remotePlan['plan_text']?.toString().isNotEmpty == true)) {
        savedPlan = remotePlan['plan_text'].toString();
        planId = (remotePlan['id'] as num?)?.toInt();
        planStatus = remotePlan['status']?.toString() ?? 'Pending';
      }

      final savedChatJson = prefs.getString(chatKey);
      List<Map<String, String>> loadedChat = [];
      if (savedChatJson != null && savedChatJson.isNotEmpty) {
        final List<dynamic> decoded = jsonDecode(savedChatJson);
        loadedChat = decoded.map((item) => {
          'role': item['role']?.toString() ?? '',
          'text': item['text']?.toString() ?? '',
        }).toList();
      }
      if (mounted) {
        setState(() {
          _interventionPlanText = savedPlan;
          _interventionPlanId = planId;
          _interventionStatus = planStatus;
          _chatHistory = loadedChat;
        });
      }
    } catch (e) {
      debugPrint('Error loading saved intervention chat: $e');
    }
  }

  Future<void> _saveInterventionPlan(String childEmail, String planText, {String riskLevel = 'Low Risk'}) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final planKey = 'ai_intervention_plan_${widget.username}_$childEmail';
      final statusKey = 'ai_intervention_status_${widget.username}_$childEmail';
      await prefs.setString(planKey, planText);
      await prefs.setString(statusKey, 'Pending');

      final savedId = await DatabaseHelper().saveInterventionPlan(
        studentId: _selectedChild?['student_id']?.toString() ?? '',
        studentEmail: childEmail,
        studentName: _selectedChild?['name']?.toString() ?? '',
        parentEmail: widget.username,
        schoolYear: _selectedSchoolYear ?? '',
        gradingPeriod: _selectedPeriod,
        riskLevel: riskLevel,
        planText: planText,
      );
      if (mounted) {
        setState(() {
          _interventionPlanId = savedId;
          _interventionStatus = 'Pending';
        });
      }
    } catch (e) {
      debugPrint('Error saving intervention plan: $e');
    }
  }

  Future<void> _updateInterventionStatus(String status) async {
    final childEmail = _selectedChild?['email']?.toString() ?? '';
    setState(() => _isUpdatingInterventionStatus = true);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('ai_intervention_status_${widget.username}_$childEmail', status);
      if (_interventionPlanId != null) {
        await DatabaseHelper().updateInterventionPlanStatus(_interventionPlanId!, status);
      }
      if (mounted) {
        setState(() {
          _interventionStatus = status;
          _isUpdatingInterventionStatus = false;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              status == 'Acknowledged'
                  ? 'Intervention plan marked as Acknowledged!'
                  : 'Conference request recorded. Please reach out to your child\'s adviser.',
            ),
            backgroundColor: status == 'Acknowledged' ? const Color(0xFF059669) : const Color(0xFF2B81B7),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isUpdatingInterventionStatus = false);
      }
    }
  }

  Future<void> _downloadChildSf9ReportCard() async {
    final child = _selectedChild;
    if (child == null) return;
    setState(() => _isExportingSf9 = true);
    try {
      final db = DatabaseHelper();
      final childEmail = child['email']?.toString() ?? '';
      final gradeLevel = child['grade_level']?.toString() ?? '';
      final sectionName = child['section']?.toString() ?? '';

      final results = await Future.wait([
        db.getStudentAllScores(childEmail, _selectedSchoolYear),
        db.getStudentAttendance(childEmail, _selectedSchoolYear),
      ]);
      final allScores = results[0];
      final attendance = results[1];

      int present = 0, late = 0, absent = 0;
      for (final r in attendance) {
        final st = (r['status'] ?? '').toString().toLowerCase();
        if (st == 'present') present++;
        else if (st == 'late') late++;
        else if (st == 'absent') absent++;
      }

      final bySubject = <String, List<Map<String, dynamic>>>{};
      final subjectNames = <String, String>{};
      for (final s in allScores) {
        final code = s['subject_code']?.toString() ?? '';
        if (code.isEmpty) continue;
        bySubject.putIfAbsent(code, () => []).add(s);
        subjectNames.putIfAbsent(code, () => s['subject_name']?.toString() ?? code);
      }

      final sf9Subjects = <Map<String, dynamic>>[];
      double sumFinals = 0;
      int countFinals = 0;

      for (final entry in bySubject.entries) {
        final code = entry.key;
        final subjScores = entry.value;
        final transTable = await db.getTransmutationTable(code, sectionName);
        final Map<String, double?> termGrades = {};

        for (final term in GradeCalculatorService.gradingPeriods) {
          final aliases = DatabaseHelper.getPeriodAliases(term).toSet();
          final termScores = subjScores
              .where((r) => aliases.contains(r['grading_period']?.toString()))
              .toList();
          if (termScores.isEmpty) {
            termGrades[term] = null;
            continue;
          }
          final setup = await db.getAssessmentSetup(
            subjectCode: code,
            sectionName: sectionName,
            gradeLevel: gradeLevel,
            gradingPeriod: term,
          );
          final res = GradeCalculatorService.computeSubjectGrade(
            subjectScores: termScores,
            setup: setup,
            transTable: transTable,
          );
          termGrades[term] = res.hasScores ? res.finalGrade : null;
        }

        final validTerms = termGrades.values.whereType<double>().toList();
        final finalRating = validTerms.isNotEmpty
            ? validTerms.reduce((a, b) => a + b) / validTerms.length
            : 0.0;
        if (finalRating > 0) {
          sumFinals += finalRating;
          countFinals++;
        }

        sf9Subjects.add({
          'subjectName': subjectNames[code] ?? code,
          'term1': termGrades['1st Term'],
          'term2': termGrades['2nd Term'],
          'term3': termGrades['3rd Term'],
          'finalRating': finalRating,
        });
      }

      final overallAvg = countFinals > 0 ? sumFinals / countFinals : 0.0;
      await ReportService.generateSF9ReportCardPDF(
        studentName: child['name']?.toString() ?? childEmail,
        studentId: child['student_id']?.toString() ?? '',
        gradeLevel: gradeLevel,
        section: sectionName,
        schoolYear: _selectedSchoolYear ?? 'Active S.Y.',
        subjects: sf9Subjects,
        overallAverage: overallAvg,
        attendanceSummary: {'present': present, 'late': late, 'absent': absent},
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error generating SF9 report card: $e'), backgroundColor: Colors.red),
        );
      }
    } finally {
      if (mounted) setState(() => _isExportingSf9 = false);
    }
  }

  Future<void> _saveChatHistory(String childEmail) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final chatKey = 'ai_chat_history_${widget.username}_$childEmail';
      await prefs.setString(chatKey, jsonEncode(_chatHistory));
    } catch (e) {
      debugPrint('Error saving chat history: $e');
    }
  }

  Future<void> _clearChatHistory() async {
    final childEmail = _selectedChild?['email'] ?? '';
    final childName = _selectedChild?['name'] ?? 'your child';
    final confirm = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Row(
          children: [
            Icon(Icons.refresh_rounded, color: Color(0xFF2B81B7)),
            SizedBox(width: 8),
            Text('Start New Chat?'),
          ],
        ),
        content: Text('Do you want to clear the conversation history with AI for $childName and start fresh?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF2B81B7),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
            ),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('New Chat', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );

    if (confirm == true) {
      final prefs = await SharedPreferences.getInstance();
      final chatKey = 'ai_chat_history_${widget.username}_$childEmail';
      await prefs.remove(chatKey);
      if (mounted) {
        setState(() {
          _chatHistory.clear();
        });
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Conversation history cleared. You can start a new topic!')),
        );
      }
    }
  }

  void _onChildSelected(int index) {
    if (index != _selectedChildIndex) {
      setState(() {
        _selectedChildIndex = index;
        _isInterventionExpanded = false;
        _notifVisibleCount = _notifBatchSize;
        _chatController.clear();
      });
      _fetchDashboardDataForChild(_children[index]);
    }
  }

  void _onMenuTap(String menu, {bool fromDrawer = false}) {
    setState(() => _selectedMenu = menu);
    if (fromDrawer) Navigator.pop(context);
  }

  void _handleLogout() async {
    final shouldLogout = await _showLogoutDialog();
    if (shouldLogout && mounted) {
      Navigator.pushReplacement(
        context,
        MaterialPageRoute(builder: (_) => const LoginScreen(isLoggingOut: true)),
      );
    }
  }

  Future<bool> _showLogoutDialog() async {
    final result = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: Colors.red.shade50,
                shape: BoxShape.circle,
              ),
              child: Icon(Icons.logout_rounded, color: Colors.red.shade600, size: 22),
            ),
            const SizedBox(width: 12),
            Text(
              'Confirm Logout',
              style: GoogleFonts.outfit(fontWeight: FontWeight.bold, fontSize: 18),
            ),
          ],
        ),
        content: Text(
          'Are you sure you want to log out of your parent account?',
          style: GoogleFonts.poppins(fontSize: 14, color: const Color(0xFF475569)),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(
              'Cancel',
              style: GoogleFonts.poppins(fontWeight: FontWeight.w600, color: const Color(0xFF64748B)),
            ),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red.shade600,
              foregroundColor: Colors.white,
              elevation: 0,
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            ),
            child: Text(
              'Logout',
              style: GoogleFonts.poppins(fontWeight: FontWeight.bold),
            ),
          ),
        ],
      ),
    );
    return result ?? false;
  }

  // â”€â”€â”€ Helpers â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€

  Map<String, dynamic>? get _selectedChild =>
      _children.isNotEmpty ? _children[_selectedChildIndex] : null;

  String get _selectedChildEmail => _selectedChild?['email'] ?? '';

  // â”€â”€â”€ Scaffold â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€

  @override
  Widget build(BuildContext context) {
    final roleTheme = RoleTheme.parentTheme;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) async {
        if (didPop) return;
        if (_selectedMenu != 'Dashboard') {
          setState(() {
            _selectedMenu = 'Dashboard';
          });
          return;
        }
        final shouldLogout = await _showLogoutDialog();
        if (shouldLogout && mounted) {
          Navigator.pushReplacement(
            context,
            MaterialPageRoute(builder: (_) => const LoginScreen(isLoggingOut: true)),
          );
        }
      },
      child: Scaffold(
        backgroundColor: roleTheme.scaffoldBackground,
          appBar: AppBar(
            backgroundColor: roleTheme.primary,
            elevation: 0,
            titleSpacing: 0,
            flexibleSpace: Container(
              decoration: BoxDecoration(gradient: roleTheme.appBarGradient),
            ),
            leading: Builder(
              builder: (ctx) => IconButton(
                icon: const Icon(Icons.menu, color: Colors.white),
                onPressed: () => Scaffold.of(ctx).openDrawer(),
              ),
            ),
            title: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Image.asset(
                  'assets/images/logo.png',
                  height: 22,
                  width: 22,
                  color: Colors.white,
                  colorBlendMode: BlendMode.srcIn,
                  errorBuilder: (_, _, _) => const Icon(Icons.school, color: Colors.white, size: 20),
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: RichText(
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    text: TextSpan(
                      style: GoogleFonts.outfit(fontSize: 16, letterSpacing: 0.2),
                      children: [
                        const TextSpan(text: 'Notify', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w700)),
                        const TextSpan(text: 'ED', style: TextStyle(color: Color(0xFFBAE3FF), fontWeight: FontWeight.w900)),
                        TextSpan(
                          text: _selectedMenu == 'Dashboard' ? '  •  Parent' : '  •  $_selectedMenu',
                          style: const TextStyle(color: Color(0xFFE2F1FC), fontSize: 13, fontWeight: FontWeight.w500),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
            actions: [
              if (_schoolYears.isNotEmpty)
                Center(
                  child: Padding(
                    padding: const EdgeInsets.only(right: 8.0),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                      decoration: BoxDecoration(
                        color: Colors.white.withOpacity(0.15),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: DropdownButtonHideUnderline(
                        child: DropdownButton<String>(
                          value: _selectedSchoolYear,
                          isDense: true,
                          dropdownColor: roleTheme.drawerBackground,
                          icon: const Icon(Icons.arrow_drop_down, color: Colors.white, size: 18),
                          style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 12),
                          onChanged: (String? newValue) {
                            if (newValue != null && newValue != _selectedSchoolYear) {
                              setState(() {
                                _selectedSchoolYear = newValue;
                                if (_children.isNotEmpty) {
                                  _fetchDashboardDataForChild(_children[_selectedChildIndex]);
                                }
                              });
                            }
                          },
                          items: _schoolYears.map<DropdownMenuItem<String>>((String value) {
                            return DropdownMenuItem<String>(
                              value: value,
                              child: Text(value, style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.bold)),
                            );
                          }).toList(),
                        ),
                      ),
                    ),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.only(right: 4.0),
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    IconButton(
                      tooltip: 'Notifications',
                      icon: const Icon(Icons.notifications_rounded, color: Colors.white),
                      onPressed: () {
                        setState(() => _selectedMenu = 'Notifications');
                      },
                    ),
                    if (_unreadNotificationCount > 0)
                      Positioned(
                        right: 6,
                        top: 8,
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                          decoration: BoxDecoration(
                            color: const Color(0xFFEF4444),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          constraints: const BoxConstraints(minWidth: 16, minHeight: 16),
                          child: Text(
                            _unreadNotificationCount > 99 ? '99+' : '$_unreadNotificationCount',
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 9.5,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(right: 12.0),
                child: CircleAvatar(
                  backgroundColor: Colors.white,
                  radius: 16,
                  child: Icon(Icons.family_restroom,
                      color: roleTheme.primary, size: 18),
                ),
              ),
            ],
          ),
          drawer: _buildDrawer(),
          body: _buildBody(),
        ),
      );
    }

  // ─── Drawer ─────────────────────────────────────────────────────────────

  Widget _buildDrawer() {
    final roleTheme = RoleTheme.parentTheme;
    return Drawer(
      backgroundColor: roleTheme.drawerBackground,
      child: SafeArea(
        child: Column(
          children: [
            // Header
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 20),
              decoration: BoxDecoration(
                color: roleTheme.drawerHeader,
              ),
              child: Row(
                children: [
                  CircleAvatar(
                    radius: 26,
                    backgroundColor: roleTheme.primary,
                    child: const Icon(Icons.family_restroom,
                        color: Colors.white, size: 28),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        RichText(
                          text: TextSpan(
                            style: GoogleFonts.outfit(fontSize: 16, letterSpacing: 0.2),
                            children: const [
                              TextSpan(text: 'Notify', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w700)),
                              TextSpan(text: 'ED', style: TextStyle(color: Color(0xFFBAE3FF), fontWeight: FontWeight.w900)),
                            ],
                          ),
                        ),
                        const SizedBox(height: 3),
                        RoleTheme.buildRoleBadge('parent', fontSize: 9.5),
                        const SizedBox(height: 4),
                        Text(
                          widget.username,
                          style: const TextStyle(
                              color: Colors.white60, fontSize: 12),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const Divider(color: Colors.white24, height: 1),
            const SizedBox(height: 8),
            // Menu Items
            Expanded(
              child: ListView(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                children: [
                  _drawerItem('Dashboard', Icons.home_rounded),
                  _drawerItem('My Child', Icons.child_care_rounded),
                  _drawerItem('Grades', Icons.grade_rounded),
                  _drawerItem('Attendance', Icons.assignment_turned_in_rounded),
                  _drawerItem('Notifications', Icons.notifications_rounded),
                  _drawerItem('Announcements', Icons.campaign_rounded),
                  _drawerItem('Intervention Plan', Icons.handshake_rounded),
                  _drawerItem('Settings', Icons.settings_rounded),
                ],
              ),
            ),
            // Logout
            const Divider(color: Colors.white24, height: 1),
            ListTile(
              leading: const Icon(Icons.logout, color: Colors.redAccent),
              title: const Text('Logout',
                  style: TextStyle(
                      color: Colors.redAccent, fontWeight: FontWeight.w600)),
              onTap: () {
                Navigator.pop(context);
                _handleLogout();
              },
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  Widget _drawerItem(String title, IconData icon) {
    final isSelected = _selectedMenu == title;
    return Container(
      margin: const EdgeInsets.only(bottom: 4),
      decoration: BoxDecoration(
        color: isSelected ? RoleTheme.parentTheme.drawerSelected : Colors.transparent,
        borderRadius: BorderRadius.circular(10),
      ),
      child: ListTile(
        leading: Icon(icon,
            color: isSelected ? Colors.white : Colors.white60, size: 22),
        title: Text(title,
            style: TextStyle(
                color: isSelected ? Colors.white : Colors.white70,
                fontWeight:
                    isSelected ? FontWeight.bold : FontWeight.normal,
                fontSize: 14)),
        trailing: (title == 'Notifications' && _unreadNotificationCount > 0)
            ? Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: const Color(0xFFEF4444),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  _unreadNotificationCount > 99 ? '99+' : '$_unreadNotificationCount',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 10.5,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              )
            : null,
        onTap: () => _onMenuTap(title, fromDrawer: true),
        shape:
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        dense: true,
      ),
    );
  }

  // â”€â”€â”€ Body Router â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€

  Widget _buildBody() {
    if (_selectedMenu == 'Settings') {
      return SettingsScreen(username: widget.username, role: 'parent');
    }
    if (_selectedMenu == 'Announcements') {
      return AnnouncementManagementScreen(
          username: widget.username, role: 'parent');
    }

    if (_isLoading) {
      return SkeletonPresets.dashboard(
        showBanner: true,
        statCount: 3,
        listCount: 4,
      );
    }

    if (_children.isEmpty) {
      return _buildNoChildView();
    }

    if (_selectedMenu == 'Grades') {
      return _buildGradesScreen();
    }
    if (_selectedMenu == 'Attendance') {
      return _buildAttendanceScreen();
    }
    if (_selectedMenu == 'My Child') {
      return _buildMyChildScreen();
    }
    if (_selectedMenu == 'Notifications') {
      return _buildNotificationsScreen();
    }
    if (_selectedMenu == 'Intervention Plan') {
      return _buildInterventionPlanScreen();
    }

    // Dashboard (default)
    return _buildDashboard();
  }

  // â”€â”€â”€ No Child View â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€

  Widget _buildNoChildView() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(40.0),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.family_restroom, size: 90, color: Colors.grey[400]),
            const SizedBox(height: 20),
            const Text('No Children Found',
                style: TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.bold,
                    color: Color(0xFF224A60))),
            const SizedBox(height: 10),
            Text(
              'No students are registered under\n${widget.username}.',
              textAlign: TextAlign.center,
              style: TextStyle(color: Colors.grey[600], fontSize: 14),
            ),
          ],
        ),
      ),
    );
  }

  // â”€â”€â”€ Child Selector (shared widget) â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€

  Widget _buildChildSelector() {
    if (_children.length <= 1) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('Select Child',
            style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: Color(0xFF224A60))),
        const SizedBox(height: 8),
        SizedBox(
          height: 90,
          child: ListView.builder(
            scrollDirection: Axis.horizontal,
            itemCount: _children.length,
            itemBuilder: (context, index) {
              final child = _children[index];
              final isSelected = index == _selectedChildIndex;
              return GestureDetector(
                onTap: () => _onChildSelected(index),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 200),
                  width: 160,
                  margin: const EdgeInsets.only(right: 10),
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: isSelected
                        ? const Color(0xFF2B81B7)
                        : Colors.white,
                    borderRadius: BorderRadius.circular(14),
                    border: isSelected
                        ? null
                        : Border.all(color: Colors.grey.withOpacity(0.2)),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.grey.withOpacity(0.1),
                        blurRadius: 6,
                        offset: const Offset(0, 3),
                      ),
                    ],
                  ),
                  child: Row(
                    children: [
                      AvatarUtils.buildAvatar(
                        photo: child['profile_picture']?.toString(),
                        name: child['name']?.toString(),
                        radius: 20,
                        backgroundColor: isSelected
                            ? Colors.white.withOpacity(0.2)
                            : const Color(0xFF2B81B7).withOpacity(0.1),
                        foregroundColor: isSelected
                            ? Colors.white
                            : const Color(0xFF2B81B7),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              child['name'] ?? 'Unknown',
                              style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.bold,
                                  color: isSelected
                                      ? Colors.white
                                      : const Color(0xFF224A60)),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                            const SizedBox(height: 2),
                            Text(
                              '${child['grade_level']} - ${child['section']}',
                              style: TextStyle(
                                  fontSize: 10,
                                  color: isSelected
                                      ? Colors.white70
                                      : Colors.grey[600]),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
        const SizedBox(height: 20),
      ],
    );
  }

  // â”€â”€â”€ Dashboard Screen â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€

  Widget _buildDashboard() {
    final child = _selectedChild!;
    final avgStr = _overallAverage > 0
        ? _overallAverage.toStringAsFixed(1)
        : 'N/A';
    final attStr = _hasAttendance
        ? '${_attendancePercentage.toStringAsFixed(0)}%'
        : 'N/A';

    // Determine overall standing color
    Color avgColor = Colors.grey;
    if (_overallAverage >= 90) avgColor = const Color(0xFF1976D2);
    else if (_overallAverage >= 75) avgColor = const Color(0xFF388E3C);
    else if (_overallAverage > 0) avgColor = const Color(0xFFD32F2F);

    return RefreshIndicator(
      onRefresh: () => _fetchParentAndChildrenData(isRefresh: true),
      child: SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Greeting + Term Selector
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Hello, Parent!',
                        style: TextStyle(
                            fontSize: 24,
                            fontWeight: FontWeight.bold,
                            color: Color(0xFF224A60)),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '${_selectedSchoolYear ?? 'Active S.Y.'} | $_selectedPeriod',
                        style: const TextStyle(fontSize: 13, color: Colors.grey),
                      ),
                    ],
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: const Color(0xFFCBD5E1)),
                  ),
                  child: DropdownButtonHideUnderline(
                    child: DropdownButton<String>(
                      value: _selectedPeriod,
                      isDense: true,
                      icon: const Icon(Icons.keyboard_arrow_down_rounded, color: Color(0xFF2B81B7), size: 18),
                      style: const TextStyle(
                        color: Color(0xFF224A60),
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                      ),
                      onChanged: (val) {
                        if (val != null && val != _selectedPeriod) {
                          setState(() => _selectedPeriod = val);
                          if (_children.isNotEmpty) {
                            _fetchDashboardDataForChild(_children[_selectedChildIndex]);
                          }
                        }
                      },
                      items: GradeCalculatorService.gradingPeriods
                          .map((p) => DropdownMenuItem(value: p, child: Text(p)))
                          .toList(),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 20),

            // Child Selector (only when multiple children)
            _buildChildSelector(),

            // Selected Child Summary Card
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                  colors: [Color(0xFF358FC5), Color(0xFF1F5E87)],
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                ),
                borderRadius: BorderRadius.circular(20),
                boxShadow: [
                  BoxShadow(
                    color: const Color(0xFF2B81B7).withOpacity(0.3),
                    blurRadius: 12,
                    offset: const Offset(0, 5),
                  ),
                ],
              ),
              child: Row(
                children: [
                  AvatarUtils.buildAvatar(
                    photo: child['profile_picture']?.toString(),
                    name: child['name']?.toString(),
                    radius: 32,
                    backgroundColor: Colors.white.withOpacity(0.2),
                    foregroundColor: Colors.white,
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          child['name'] ?? 'Unknown',
                          style: const TextStyle(
                              color: Colors.white,
                              fontSize: 20,
                              fontWeight: FontWeight.bold),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        const SizedBox(height: 4),
                        Text(
                          '${child['grade_level']} - ${child['section']}',
                          style: const TextStyle(
                              color: Colors.white70, fontSize: 14),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        const SizedBox(height: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 3),
                          decoration: BoxDecoration(
                            color: Colors.white.withOpacity(0.2),
                            borderRadius: BorderRadius.circular(20),
                          ),
                          child: Text(
                            'LRN: ${child['student_id'] ?? 'N/A'}',
                            style: const TextStyle(
                                color: Colors.white, fontSize: 12),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 20),

            Builder(
              builder: (context) {
                final gradedSubjects = _subjectGrades.where((g) => (g['grade'] as double) > 0).toList();
                bool isHighRisk = gradedSubjects.any((g) => (g['grade'] as double) < 75) || (_overallAverage > 0 && _overallAverage < 75);
                bool isMediumRisk = !isHighRisk && (gradedSubjects.any((g) => (g['grade'] as double) < 80) || (_overallAverage > 0 && _overallAverage < 80));

                if (!isHighRisk && !isMediumRisk) return const SizedBox.shrink();

                String bannerTitle = isHighRisk ? 'High Risk - Academic Attention Needed' : 'Medium Risk - Performance Dropping';
                String bannerDesc = isHighRisk 
                    ? 'Your child is currently failing in one or more subjects. Please intervene immediately.'
                    : 'Your child\'s performance is dropping in some subjects. Early intervention is recommended to prevent failure.';
                Color bannerColor = isHighRisk ? const Color(0xFFC0392B) : const Color(0xFFD35400);
                Color bannerBgColor = isHighRisk ? const Color(0xFFFDECEE) : const Color(0xFFFDF2E9);
                
                return Container(
                  margin: const EdgeInsets.only(bottom: 20),
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: bannerBgColor,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: bannerColor.withOpacity(0.3)),
                    boxShadow: [
                      BoxShadow(
                        color: bannerColor.withOpacity(0.1),
                        blurRadius: 8,
                        offset: const Offset(0, 4),
                      ),
                    ],
                  ),
                  child: Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: bannerColor.withOpacity(0.1),
                          shape: BoxShape.circle,
                        ),
                        child: Icon(Icons.warning_amber_rounded, color: bannerColor, size: 28),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              bannerTitle,
                              style: TextStyle(
                                color: bannerColor,
                                fontWeight: FontWeight.bold,
                                fontSize: 15,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              bannerDesc,
                              style: TextStyle(
                                color: bannerColor.withOpacity(0.9),
                                fontSize: 13,
                                height: 1.3,
                              ),
                            ),
                            const SizedBox(height: 8),
                            GestureDetector(
                              onTap: () {
                                setState(() {
                                  _selectedMenu = 'Intervention Plan';
                                });
                              },
                              child: Row(
                                children: [
                                  Text(
                                    'Generate AI Intervention Plan',
                                    style: TextStyle(
                                      color: bannerColor,
                                      fontWeight: FontWeight.w600,
                                      fontSize: 13,
                                      decoration: TextDecoration.underline,
                                    ),
                                  ),
                                  const SizedBox(width: 4),
                                  Icon(Icons.arrow_forward_ios, size: 12, color: bannerColor),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                );
              }
            ),

            // Academic Overview
            const Text('Academic Overview',
                style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                    color: Color(0xFF224A60))),
            const SizedBox(height: 12),
            LayoutBuilder(
              builder: (context, constraints) {
                if (constraints.maxWidth < 420) {
                  return SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    physics: const BouncingScrollPhysics(),
                    child: Row(
                      children: [
                        SizedBox(
                          width: 130,
                          child: _statCard('Average', avgStr, Icons.emoji_events_rounded, Colors.orange),
                        ),
                        const SizedBox(width: 10),
                        SizedBox(
                          width: 130,
                          child: _statCard('Attendance', attStr, Icons.check_circle_rounded, Colors.green),
                        ),
                        const SizedBox(width: 10),
                        SizedBox(
                          width: 130,
                          child: _statCard('Subjects', '${_schedule.length}', Icons.menu_book_rounded, Colors.blue),
                        ),
                      ],
                    ),
                  );
                }
                return Row(
                  children: [
                    Expanded(
                        child: _statCard('Average', avgStr,
                            Icons.emoji_events_rounded, Colors.orange)),
                    const SizedBox(width: 10),
                    Expanded(
                        child: _statCard('Attendance', attStr,
                            Icons.check_circle_rounded, Colors.green)),
                    const SizedBox(width: 10),
                    Expanded(
                        child: _statCard('Subjects', '${_schedule.length}',
                            Icons.menu_book_rounded, Colors.blue)),
                  ],
                );
              },
            ),
            const SizedBox(height: 24),

            // Current Standing
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text('Current Standing',
                    style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                        color: Color(0xFF224A60))),
                TextButton(
                  onPressed: () => setState(() => _selectedMenu = 'Grades'),
                  child: const Text('View All',
                      style: TextStyle(color: Color(0xFF2B81B7))),
                ),
              ],
            ),
            const SizedBox(height: 8),
            if (_subjectGrades.isEmpty)
              _emptyCard('No grades available yet.')
            else
              ..._subjectGrades.map((s) => _subjectCard(s)),
            const SizedBox(height: 32),
          ],
        ),
      ),
    );
  }

  // â”€â”€â”€ My Child Screen â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€

  Widget _buildMyChildScreen() {
    final child = _selectedChild!;
    final email = child['email'] ?? '';
    final name = child['name'] ?? 'Unknown';
    final gradeLevel = child['grade_level'] ?? '';
    final section = child['section'] ?? '';
    final lrn = child['student_id'] ?? 'N/A';
    final parentEmail = child['parent_email'] ?? 'N/A';
    final address = child['address'] ?? 'N/A';
    final contact = child['contact_number'] ?? 'N/A';

    return RefreshIndicator(
      onRefresh: () => _fetchParentAndChildrenData(isRefresh: true),
      child: SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Switcher if multiple children
            _buildChildSelector(),

            // Profile Card
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(24),
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                  colors: [Color(0xFF358FC5), Color(0xFF1F5E87)],
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                ),
                borderRadius: BorderRadius.circular(20),
                boxShadow: [
                  BoxShadow(
                    color: const Color(0xFF2B81B7).withOpacity(0.3),
                    blurRadius: 12,
                    offset: const Offset(0, 5),
                  ),
                ],
              ),
              child: Column(
                children: [
                  AvatarUtils.buildAvatar(
                    photo: child['profile_picture']?.toString(),
                    name: name,
                    radius: 44,
                    backgroundColor: Colors.white.withOpacity(0.15),
                    foregroundColor: Colors.white,
                  ),
                  const SizedBox(height: 14),
                  Text(name,
                      style: const TextStyle(
                          color: Colors.white,
                          fontSize: 22,
                          fontWeight: FontWeight.bold)),
                  const SizedBox(height: 6),
                  Text('$gradeLevel - $section',
                      style: const TextStyle(
                          color: Colors.white70, fontSize: 14)),
                ],
              ),
            ),
            const SizedBox(height: 24),

            // Details
            const Text('Student Information',
                style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                    color: Color(0xFF224A60))),
            const SizedBox(height: 12),
            _infoCard([
              _infoRow(Icons.badge_rounded, 'LRN', lrn),
              _infoRow(Icons.email_rounded, 'School Email', email),
              _infoRow(Icons.email_outlined, 'Parent Email', parentEmail),
              _infoRow(Icons.location_on_rounded, 'Address', address),
              _infoRow(Icons.phone_rounded, 'Contact', contact),
            ]),
            const SizedBox(height: 20),

            // Academic Summary
            const Text('Academic Summary',
                style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                    color: Color(0xFF224A60))),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                    child: _statCard(
                        'Average',
                        _overallAverage > 0
                            ? _overallAverage.toStringAsFixed(1)
                            : 'N/A',
                        Icons.emoji_events_rounded,
                        Colors.orange)),
                const SizedBox(width: 10),
                Expanded(
                    child: _statCard(
                        'Attendance',
                        _hasAttendance
                            ? '${_attendancePercentage.toStringAsFixed(0)}%'
                            : 'N/A',
                        Icons.check_circle_rounded,
                        Colors.green)),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                    child: _statCard('Subjects', '${_schedule.length}',
                        Icons.menu_book_rounded, Colors.blue)),
                const SizedBox(width: 10),
                Expanded(
                    child: _statCard(
                        'Status',
                        _overallAverage >= 75
                            ? 'Good'
                            : _overallAverage > 0
                                ? 'At-Risk'
                                : 'N/A',
                        Icons.star_rounded,
                        _overallAverage >= 75 ? Colors.green : Colors.red)),
              ],
            ),
            const SizedBox(height: 24),

            // Subject Standing
            const Text('Subject Standing',
                style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                    color: Color(0xFF224A60))),
            const SizedBox(height: 12),
            if (_subjectGrades.isEmpty)
              _emptyCard('No grades available yet.')
            else
              ..._subjectGrades.map((s) => _subjectCard(s)),

            const SizedBox(height: 32),
          ],
        ),
      ),
    );
  }

  // â”€â”€â”€ Notifications Screen â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€

  Widget _buildNotificationsScreen() {
    final List<Map<String, dynamic>> notifications = [];

    for (final s in _subjectGrades) {
      if ((s['grade'] as double) > 0 && (s['grade'] as double) < 75) {
        notifications.add({
          'icon': Icons.warning_rounded,
          'color': Colors.red,
          'title': 'Grade Alert: ${s['subjectName']}',
          'body': '${_selectedChild?['name'] ?? 'Your child'} is at-risk in ${s['subjectName']} with a grade of ${(s['grade'] as double).toStringAsFixed(1)}.',
          'time': 'This quarter',
        });
      }
    }
    if (_hasAttendance && _attendancePercentage < 80) {
      notifications.add({
        'icon': Icons.event_busy_rounded,
        'color': Colors.orange,
        'title': 'Low Attendance',
        'body': '${_selectedChild?['name'] ?? 'Your child'} has an attendance rate of ${_attendancePercentage.toStringAsFixed(0)}%, below the 80% recommendation.',
        'time': 'This quarter',
      });
    }
    if (_overallAverage >= 75) {
      notifications.add({
        'icon': Icons.star_rounded,
        'color': Colors.green,
        'title': 'Good Academic Standing',
        'body': '${_selectedChild?['name'] ?? 'Your child'} has a current average of ${_overallAverage.toStringAsFixed(1)} and is in good academic standing.',
        'time': 'This quarter',
      });
    }
    if (!_hasAttendance) {
      notifications.add({
        'icon': Icons.info_rounded,
        'color': Colors.blue,
        'title': 'No Attendance Records Yet',
        'body': 'Attendance for ${_selectedChild?['name'] ?? 'your child'} has not been recorded yet this quarter.',
        'time': 'This quarter',
      });
    }

    // Add Direct Teacher/Admin Notifications from Database
    final childId = _selectedChild?['student_id']?.toString() ?? '';
    for (final dbNotif in _dbNotifications) {
      // Show if it's for this specific child or if it doesn't specify a student_id
      if (dbNotif['student_id'] == null || dbNotif['student_id'].toString() == childId || childId.isEmpty) {
        final isUnread = (dbNotif['status']?.toString().toLowerCase() ?? 'sent') != 'read';
        notifications.insert(0, {
          'id': (dbNotif['id'] as num?)?.toInt(),
          'isUnread': isUnread,
          'icon': Icons.mail_rounded,
          'color': Colors.indigo,
          'title': dbNotif['title'] ?? 'Teacher Notification',
          'body': dbNotif['message'] ?? 'You have a new message.',
          'time': dbNotif['date'] ?? 'Recent',
        });
      }
    }

    return RefreshIndicator(
      onRefresh: () async {
        await _fetchParentAndChildrenData(isRefresh: true);
        await _fetchDatabaseNotifications();
      },
      child: SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _buildChildSelector(),
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: const Color(0xFF2B81B7).withOpacity(0.1),
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: const Icon(Icons.notifications_rounded, color: Color(0xFF2B81B7), size: 26),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('Notifications', style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold, color: Color(0xFF224A60))),
                      Text('${notifications.length} alert(s)${_unreadNotificationCount > 0 ? ' • $_unreadNotificationCount unread' : ''}',
                          style: const TextStyle(fontSize: 12, color: Colors.grey),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis),
                    ],
                  ),
                ),
                if (_unreadNotificationCount > 0)
                  TextButton.icon(
                    onPressed: () async {
                      try {
                        await DatabaseHelper().markAllNotificationsAsRead(widget.username);
                        await _fetchDatabaseNotifications();
                      } catch (_) {}
                    },
                    icon: const Icon(Icons.done_all_rounded, size: 16),
                    label: const Text('Mark All Read', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                  ),
              ],
            ),
            const SizedBox(height: 20),
            if (notifications.isEmpty)
              _emptyCard('No notifications at this time.')
            else ...[
              ...takeVisibleItems(notifications, _notifVisibleCount).map((n) {
                final Color color = n['color'] as Color;
                final bool isUnread = n['isUnread'] == true;
                final int? notifId = n['id'] as int?;
                return InkWell(
                  borderRadius: BorderRadius.circular(14),
                  onTap: (isUnread && notifId != null)
                      ? () async {
                          try {
                            await DatabaseHelper().markNotificationAsRead(notifId);
                            await _fetchDatabaseNotifications();
                          } catch (_) {}
                        }
                      : null,
                  child: Container(
                    margin: const EdgeInsets.only(bottom: 12),
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: isUnread ? const Color(0xFFF0F9FF) : Colors.white,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: isUnread ? const Color(0xFF38BDF8) : color.withOpacity(0.25),
                        width: isUnread ? 1.4 : 1,
                      ),
                      boxShadow: [BoxShadow(color: Colors.grey.withOpacity(0.07), blurRadius: 6, offset: const Offset(0, 3))],
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(color: color.withOpacity(0.1), shape: BoxShape.circle),
                          child: Icon(n['icon'] as IconData, color: color, size: 22),
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                children: [
                                  Expanded(
                                    child: Row(
                                      children: [
                                        if (isUnread) ...[
                                          Container(
                                            width: 8,
                                            height: 8,
                                            decoration: const BoxDecoration(color: Color(0xFF0284C7), shape: BoxShape.circle),
                                          ),
                                          const SizedBox(width: 6),
                                        ],
                                        Expanded(
                                          child: Text(
                                            n['title'],
                                            style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14, color: color),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  Text(n['time'], style: const TextStyle(fontSize: 11, color: Colors.grey)),
                                ],
                              ),
                              const SizedBox(height: 6),
                              Text(n['body'], style: const TextStyle(fontSize: 13, color: Colors.black87, height: 1.4)),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              }),
              ShowMoreControls(
                visibleCount: _notifVisibleCount,
                totalItems: notifications.length,
                step: _notifBatchSize,
                accentColor: const Color(0xFF0284C7),
                onShowMore: () => setState(() => _notifVisibleCount += _notifBatchSize),
                onShowLess: () => setState(() => _notifVisibleCount = _notifBatchSize),
              ),
            ],
            const SizedBox(height: 32),
          ],
        ),
      ),
    );
  }

  // â”€â”€â”€ Parent-specific Grades Screen â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€

  Widget _buildGradesScreen() {
    return RefreshIndicator(
      onRefresh: () => _fetchParentAndChildrenData(isRefresh: true),
      child: SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _buildChildSelector(),
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(color: const Color(0xFF2B81B7).withOpacity(0.1), borderRadius: BorderRadius.circular(12)),
                  child: const Icon(Icons.grade_rounded, color: Color(0xFF2B81B7), size: 26),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('Grades', style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold, color: Color(0xFF224A60))),
                      Text('${_selectedChild?['name'] ?? ''} • $_selectedPeriod',
                          style: const TextStyle(fontSize: 12, color: Colors.grey),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis),
                    ],
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: const Color(0xFFCBD5E1)),
                  ),
                  child: DropdownButtonHideUnderline(
                    child: DropdownButton<String>(
                      value: _selectedPeriod,
                      isDense: true,
                      icon: const Icon(Icons.keyboard_arrow_down_rounded, color: Color(0xFF2B81B7), size: 18),
                      style: const TextStyle(
                        color: Color(0xFF224A60),
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                      ),
                      onChanged: (val) {
                        if (val != null && val != _selectedPeriod) {
                          setState(() => _selectedPeriod = val);
                          if (_children.isNotEmpty) {
                            _fetchDashboardDataForChild(_children[_selectedChildIndex]);
                          }
                        }
                      },
                      items: GradeCalculatorService.gradingPeriods
                          .map((p) => DropdownMenuItem(value: p, child: Text(p)))
                          .toList(),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 20),
            // Average Card
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                gradient: const LinearGradient(colors: [Color(0xFF358FC5), Color(0xFF1F5E87)], begin: Alignment.topLeft, end: Alignment.bottomRight),
                borderRadius: BorderRadius.circular(18),
              ),
              child: Row(
                children: [
                  const Icon(Icons.emoji_events_rounded, color: Colors.orange, size: 40),
                  const SizedBox(width: 16),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('Overall Average', style: TextStyle(color: Colors.white70, fontSize: 13)),
                      Text(
                        _overallAverage > 0 ? _overallAverage.toStringAsFixed(1) : 'N/A',
                        style: const TextStyle(color: Colors.white, fontSize: 36, fontWeight: FontWeight.bold),
                      ),
                      Text(
                        _overallAverage >= 90 ? '🏆 Excellent' : _overallAverage >= 75 ? '✅ Passing' : _overallAverage > 0 ? '⚠️ Needs Improvement' : 'No grades yet',
                        style: const TextStyle(color: Colors.white70, fontSize: 13),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 20),
            // Legend + Download SF9 Report Card Button
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      _legendBadge('Excellent', const Color(0xFF1976D2)),
                      _legendBadge('Passed', const Color(0xFF388E3C)),
                      _legendBadge('At-Risk', const Color(0xFFD32F2F)),
                    ],
                  ),
                ),
                OutlinedButton.icon(
                  onPressed: _isExportingSf9 ? null : _downloadChildSf9ReportCard,
                  icon: _isExportingSf9
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.picture_as_pdf_rounded, size: 16),
                  label: const Text('SF9 PDF', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: const Color(0xFF2B81B7),
                    side: const BorderSide(color: Color(0xFF93C5FD)),
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            const Text('Subject Breakdown', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: Color(0xFF224A60))),
            const SizedBox(height: 12),
            if (_subjectGrades.isEmpty)
              _emptyCard('No grades recorded yet for this quarter.')
            else
              ..._subjectGrades.map((s) {
                final Color color = s['color'] as Color;
                final double grade = s['grade'] as double;
                return Container(
                  margin: const EdgeInsets.only(bottom: 12),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: color.withOpacity(0.2)),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.grey.withOpacity(0.07),
                        blurRadius: 6,
                        offset: const Offset(0, 3),
                      ),
                    ],
                  ),
                  child: Material(
                    color: Colors.transparent,
                    child: InkWell(
                      borderRadius: BorderRadius.circular(14),
                      onTap: () => _showGradeBreakdownDialog(s),
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Container(
                                  padding: const EdgeInsets.all(9),
                                  decoration: BoxDecoration(
                                    color: color.withOpacity(0.1),
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                  child: Icon(Icons.book_rounded, color: color, size: 20),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        s['subjectName'],
                                        style: const TextStyle(
                                          fontWeight: FontWeight.bold,
                                          fontSize: 15,
                                          color: Color(0xFF224A60),
                                        ),
                                      ),
                                      const SizedBox(height: 3),
                                      const Row(
                                        children: [
                                          Text(
                                            'Tap to view breakdown',
                                            style: TextStyle(
                                              fontSize: 11,
                                              color: Color(0xFF0D6EFD),
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                          SizedBox(width: 4),
                                          Icon(
                                            Icons.arrow_forward_ios_rounded,
                                            size: 9,
                                            color: Color(0xFF0D6EFD),
                                          ),
                                        ],
                                      ),
                                    ],
                                  ),
                                ),
                                Column(
                                  crossAxisAlignment: CrossAxisAlignment.end,
                                  children: [
                                    Text(
                                      grade > 0 ? grade.toStringAsFixed(1) : 'N/A',
                                      style: TextStyle(
                                        fontWeight: FontWeight.bold,
                                        fontSize: 22,
                                        color: color,
                                      ),
                                    ),
                                    Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                      decoration: BoxDecoration(
                                        color: color.withOpacity(0.1),
                                        borderRadius: BorderRadius.circular(8),
                                      ),
                                      child: Text(
                                        s['status'],
                                        style: TextStyle(
                                          color: color,
                                          fontSize: 10,
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                            if (grade > 0) ...[
                              const SizedBox(height: 12),
                              ClipRRect(
                                borderRadius: BorderRadius.circular(6),
                                child: LinearProgressIndicator(
                                  value: (grade / 100).clamp(0.0, 1.0),
                                  backgroundColor: color.withOpacity(0.1),
                                  color: color,
                                  minHeight: 7,
                                ),
                              ),
                              const SizedBox(height: 6),
                              Row(
                                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                children: [
                                  Text(
                                    '${grade.toStringAsFixed(1)}%',
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: color,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  const Text(
                                    'Passing: 75.0%',
                                    style: TextStyle(fontSize: 11, color: Colors.grey),
                                  ),
                                ],
                              ),
                            ],
                            if (s['remark'] != null && s['remark'].toString().isNotEmpty) ...[
                              const SizedBox(height: 12),
                              Container(
                                padding: const EdgeInsets.all(12),
                                decoration: BoxDecoration(
                                  color: Colors.grey.shade50,
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(color: Colors.grey.shade200),
                                ),
                                child: Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Icon(Icons.format_quote, color: color.withOpacity(0.6), size: 20),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            'Teacher\'s Feedback',
                                            style: TextStyle(
                                              fontSize: 12,
                                              fontWeight: FontWeight.bold,
                                              color: color,
                                            ),
                                          ),
                                          const SizedBox(height: 4),
                                          Text(
                                            s['remark'],
                                            style: const TextStyle(
                                              fontSize: 12,
                                              fontStyle: FontStyle.italic,
                                              color: Colors.black87,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                );
              }),
            const SizedBox(height: 32),
          ],
        ),
      ),
    );
  }

  Widget _legendBadge(String label, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withOpacity(0.1),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withOpacity(0.3)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(width: 8, height: 8, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
          const SizedBox(width: 5),
          Text(label, style: TextStyle(color: color, fontSize: 11, fontWeight: FontWeight.w600)),
        ],
      ),
    );
  }

  // â”€â”€â”€ Parent-specific Attendance Screen â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€

  Widget _buildAttendanceScreen() {
    return _ParentAttendanceWidget(
      studentEmail: _selectedChildEmail,
      studentName: _selectedChild?['name'] ?? '',
      schoolYear: _selectedSchoolYear,
      gradingPeriod: _selectedPeriod,
      childSelector: _buildChildSelector(),
    );
  }

  // â”€â”€â”€ Reusable Widgets â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€

  Widget _statCard(String title, String value, IconData icon, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 8),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFE2E8F0)),
        boxShadow: [
          BoxShadow(
              color: Colors.grey.withOpacity(0.1),
              blurRadius: 6,
              offset: const Offset(0, 3)),
        ],
      ),
      child: Column(
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.12),
              shape: BoxShape.circle,
            ),
            child: Icon(icon, color: color, size: 22),
          ),
          const SizedBox(height: 6),
          Text(value,
              style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                  color: Color(0xFF224A60))),
          const SizedBox(height: 3),
          Text(title,
              style: const TextStyle(fontSize: 11, color: Colors.grey),
              textAlign: TextAlign.center),
        ],
      ),
    );
  }

  void _showGradeBreakdownDialog(Map<String, dynamic> subject) async {
    final studentId = subject['studentId']?.toString();
    final subjectCode = subject['subjectCode']?.toString();
    final section = subject['section']?.toString();
    final gradeLevel = subject['gradeLevel']?.toString();
    final gradingPeriod = subject['gradingPeriod']?.toString();
    final schoolYear = subject['schoolYear']?.toString();

    if (studentId == null || studentId.isEmpty || subjectCode == null) return;

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => const Center(child: CircularProgressIndicator()),
    );

    try {
      final breakdown = await DatabaseHelper().getGradeBreakdown(
        studentId: studentId,
        subjectCode: subjectCode,
        sectionName: section ?? '',
        gradeLevel: gradeLevel ?? '',
        gradingPeriod: gradingPeriod ?? '1st Term',
        schoolYear: schoolYear ?? '',
      );

      if (mounted) Navigator.pop(context); // Close loading dialog

      final double initialGrade = (breakdown['initialGrade'] as num?)?.toDouble() ?? 0.0;
      final double finalGrade = (breakdown['finalGrade'] as num?)?.toDouble() ?? 0.0;
      final bool hasScores = breakdown['hasScores'] == true;
      final String transScale = breakdown['transmutationScale']?.toString() ?? 'DepEd Base-70';

      Color gradeColor = const Color(0xFF64748B);
      String gradeStatus = 'No Grades';
      if (hasScores) {
        if (finalGrade >= 90) {
          gradeColor = const Color(0xFF0284C7);
          gradeStatus = 'Excellent';
        } else if (finalGrade >= 75) {
          gradeColor = const Color(0xFF059669);
          gradeStatus = 'Passed';
        } else {
          gradeColor = const Color(0xFFDC2626);
          gradeStatus = 'At-Risk';
        }
      }

      showDialog(
        context: context,
        builder: (ctx) => Dialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          backgroundColor: Colors.white,
          insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
          child: Container(
            constraints: const BoxConstraints(maxWidth: 520),
            padding: const EdgeInsets.all(20),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // --- Header ---
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: const Color(0xFF0D6EFD).withOpacity(0.1),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: const Icon(Icons.analytics_rounded, color: Color(0xFF0D6EFD), size: 24),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              subject['subjectName']?.toString() ?? 'Subject Breakdown',
                              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 17, color: Color(0xFF1E293B)),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              '${gradingPeriod ?? '1st Term'} • ${section ?? ''}',
                              style: const TextStyle(fontSize: 12, color: Color(0xFF64748B)),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.close_rounded, color: Color(0xFF94A3B8), size: 22),
                        onPressed: () => Navigator.pop(ctx),
                        splashRadius: 20,
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),

                  // --- Running Grade Summary Card ---
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        colors: hasScores
                            ? [gradeColor.withOpacity(0.08), gradeColor.withOpacity(0.02)]
                            : [Colors.grey.shade100, Colors.grey.shade50],
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                      ),
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: hasScores ? gradeColor.withOpacity(0.25) : Colors.grey.shade300),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Text(
                                  'Current Running Grade',
                                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: Color(0xFF475569)),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  hasScores ? finalGrade.toStringAsFixed(1) : 'N/A',
                                  style: TextStyle(
                                    fontSize: 30,
                                    fontWeight: FontWeight.w900,
                                    color: gradeColor,
                                    letterSpacing: -0.5,
                                  ),
                                ),
                              ],
                            ),
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: [
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                  decoration: BoxDecoration(
                                    color: gradeColor.withOpacity(0.12),
                                    borderRadius: BorderRadius.circular(10),
                                    border: Border.all(color: gradeColor.withOpacity(0.3)),
                                  ),
                                  child: Text(
                                    gradeStatus,
                                    style: TextStyle(color: gradeColor, fontWeight: FontWeight.bold, fontSize: 11),
                                  ),
                                ),
                                const SizedBox(height: 6),
                                if (hasScores)
                                  Text(
                                    'Raw Avg: ${initialGrade.toStringAsFixed(1)}%',
                                    style: const TextStyle(fontSize: 11, color: Color(0xFF64748B), fontWeight: FontWeight.w500),
                                  ),
                              ],
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(Icons.info_outline_rounded, size: 14, color: Colors.blueGrey.shade400),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                hasScores
                                    ? 'Current running grade based on recorded assessments ($transScale). Unadministered tasks do not penalize this grade.'
                                    : 'No assessments or scores recorded by the teacher for this quarter yet.',
                                style: TextStyle(fontSize: 11, color: Colors.blueGrey.shade600, height: 1.3),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 20),

                  // --- Component Breakdown ---
                  const Text(
                    'Assessment Components',
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold, color: Color(0xFF1E293B)),
                  ),
                  const SizedBox(height: 10),

                  if (breakdown['hasSetup'] == false) ...[
                    // No setup fallback
                    const Text('No detailed weight setup for this subject yet. Computed using raw averages.',
                        style: TextStyle(fontStyle: FontStyle.italic, color: Colors.grey, fontSize: 12)),
                    const SizedBox(height: 8),
                    ...((breakdown['rawScores'] as List? ?? []).map((score) {
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Expanded(child: Text('${score['category']} - ${score['item_label']}', style: const TextStyle(fontSize: 12))),
                            Text('${score['score']}/${score['total_score']}', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
                          ],
                        ),
                      );
                    })),
                  ] else ...[
                    ...((breakdown['components'] as Map<String, dynamic>).entries.where((e) => (e.value['weight'] as num? ?? 0) > 0).map((e) {
                      final cat = e.key;
                      final data = e.value as Map<String, dynamic>;
                      final scores = data['scores'] as List? ?? [];
                      final bool compHasScores = data['hasScores'] == true;
                      final double compAvg = (data['average'] as num?)?.toDouble() ?? 0.0;
                      final double compWeight = (data['weight'] as num?)?.toDouble() ?? 0.0;
                      final double compEarned = (data['totalEarnedScore'] as num?)?.toDouble() ?? 0.0;
                      final double compMax = (data['totalMaxScore'] as num?)?.toDouble() ?? 0.0;

                      IconData catIcon = Icons.edit_note_rounded;
                      Color catColor = const Color(0xFF2563EB);
                      if (cat.toLowerCase().contains('performance')) {
                        catIcon = Icons.assignment_turned_in_rounded;
                        catColor = const Color(0xFF7C3AED);
                      } else if (cat.toLowerCase().contains('exam') || cat.toLowerCase().contains('test')) {
                        catIcon = Icons.fact_check_rounded;
                        catColor = const Color(0xFFD97706);
                      }

                      return Container(
                        margin: const EdgeInsets.only(bottom: 12),
                        decoration: BoxDecoration(
                          color: const Color(0xFFF8FAFC),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: const Color(0xFFE2E8F0)),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            // Component Header Bar
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                              decoration: BoxDecoration(
                                color: catColor.withOpacity(0.06),
                                borderRadius: const BorderRadius.only(
                                  topLeft: Radius.circular(11),
                                  topRight: Radius.circular(11),
                                ),
                              ),
                              child: Row(
                                children: [
                                  Icon(catIcon, size: 18, color: catColor),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      '$cat (${compWeight.toStringAsFixed(0)}%)',
                                      style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: catColor),
                                    ),
                                  ),
                                  if (compHasScores)
                                    Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                      decoration: BoxDecoration(
                                        color: Colors.white,
                                        borderRadius: BorderRadius.circular(8),
                                        border: Border.all(color: catColor.withOpacity(0.2)),
                                      ),
                                      child: Text(
                                        '${compAvg.toStringAsFixed(1)}% Avg',
                                        style: TextStyle(fontWeight: FontWeight.bold, fontSize: 11, color: catColor),
                                      ),
                                    )
                                  else
                                    Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                      decoration: BoxDecoration(
                                        color: const Color(0xFFF1F5F9),
                                        borderRadius: BorderRadius.circular(8),
                                        border: Border.all(color: const Color(0xFFCBD5E1)),
                                      ),
                                      child: const Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(Icons.hourglass_empty_rounded, size: 10, color: Color(0xFF64748B)),
                                          SizedBox(width: 4),
                                          Text(
                                            'Pending',
                                            style: TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: Color(0xFF64748B)),
                                          ),
                                        ],
                                      ),
                                    ),
                                ],
                              ),
                            ),

                            // Items List
                            if (compHasScores) ...[
                              Padding(
                                padding: const EdgeInsets.all(12),
                                child: Column(
                                  children: [
                                    ...scores.map((score) {
                                      final double sVal = (score['score'] as num?)?.toDouble() ?? 0.0;
                                      final double tVal = (score['total_score'] as num?)?.toDouble() ?? 0.0;
                                      final double pct = tVal > 0 ? (sVal / tVal) * 100 : 0.0;
                                      return Padding(
                                        padding: const EdgeInsets.only(bottom: 6),
                                        child: Row(
                                          children: [
                                            const Icon(Icons.check_circle_rounded, size: 14, color: Color(0xFF10B981)),
                                            const SizedBox(width: 8),
                                            Expanded(
                                              child: Text(
                                                score['item_label']?.toString() ?? 'Assessment',
                                                style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: Color(0xFF334155)),
                                              ),
                                            ),
                                            Text(
                                              '${sVal.toStringAsFixed(0)}/${tVal.toStringAsFixed(0)}',
                                              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Color(0xFF1E293B)),
                                            ),
                                            const SizedBox(width: 8),
                                            Container(
                                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                                              decoration: BoxDecoration(
                                                color: const Color(0xFFE2E8F0),
                                                borderRadius: BorderRadius.circular(6),
                                              ),
                                              child: Text(
                                                '${pct.toStringAsFixed(0)}%',
                                                style: const TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: Color(0xFF475569)),
                                              ),
                                            ),
                                          ],
                                        ),
                                      );
                                    }),
                                    const Divider(height: 12, color: Color(0xFFE2E8F0)),
                                    Row(
                                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                      children: [
                                        const Text('Total Points Earned:', style: TextStyle(fontSize: 11, color: Color(0xFF64748B))),
                                        Text(
                                          '${compEarned.toStringAsFixed(0)} / ${compMax.toStringAsFixed(0)} pts',
                                          style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Color(0xFF334155)),
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                            ] else ...[
                              const Padding(
                                padding: EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                                child: Row(
                                  children: [
                                    Icon(Icons.schedule_rounded, size: 14, color: Color(0xFF94A3B8)),
                                    SizedBox(width: 6),
                                    Text(
                                      'No recorded assessments for this component yet.',
                                      style: TextStyle(fontSize: 11, fontStyle: FontStyle.italic, color: Color(0xFF94A3B8)),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ],
                        ),
                      );
                    })),
                  ],

                  const SizedBox(height: 8),
                  // --- Close Button ---
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton(
                      onPressed: () => Navigator.pop(ctx),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF0D6EFD),
                        foregroundColor: Colors.white,
                        elevation: 0,
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                      child: const Text('Close', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    } catch (e) {
      if (mounted) Navigator.pop(context);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Error loading breakdown: $e')));
      }
    }
  }

  Widget _subjectCard(Map<String, dynamic> subject) {
    final Color color = subject['color'] as Color;
    final double grade = subject['grade'] as double;
    final String remark = subject['remark']?.toString() ?? '';

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFE2E8F0)),
        boxShadow: [
          BoxShadow(
              color: Colors.grey.withOpacity(0.07),
              blurRadius: 6,
              offset: const Offset(0, 3)),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: () => _showGradeBreakdownDialog(subject),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: color.withOpacity(0.1),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Icon(Icons.book_rounded, color: color, size: 20),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(subject['subjectName'],
                              style: const TextStyle(
                                  fontWeight: FontWeight.bold,
                                  fontSize: 14,
                                  color: Color(0xFF224A60))),
                          const SizedBox(height: 2),
                          Text('${subject['schedule']} • ${subject['time']}',
                              style:
                                  TextStyle(color: Colors.grey[600], fontSize: 11)),
                        ],
                      ),
                    ),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Text(
                          grade > 0 ? grade.toStringAsFixed(1) : 'N/A',
                          style: const TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 17,
                              color: Color(0xFF224A60)),
                        ),
                        const SizedBox(height: 3),
                        Container(
                          padding:
                              const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                          decoration: BoxDecoration(
                            color: color.withOpacity(0.1),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(subject['status'],
                              style: TextStyle(
                                  color: color,
                                  fontSize: 10,
                                  fontWeight: FontWeight.bold)),
                        ),
                      ],
                    ),
                  ],
                ),
                if (remark.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Colors.grey.shade50,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: Colors.grey.shade200),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(Icons.format_quote, color: color.withOpacity(0.6), size: 20),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('Teacher\'s Feedback', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: color)),
                              const SizedBox(height: 4),
                              Text(remark, style: const TextStyle(fontSize: 12, fontStyle: FontStyle.italic, color: Colors.black87)),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _infoCard(List<Widget> rows) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        boxShadow: [
          BoxShadow(
              color: Colors.grey.withOpacity(0.08),
              blurRadius: 6,
              offset: const Offset(0, 3)),
        ],
      ),
      child: Column(children: rows),
    );
  }

  Widget _infoRow(IconData icon, String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: Row(
        children: [
          Icon(icon, size: 18, color: const Color(0xFF2B81B7)),
          const SizedBox(width: 12),
          SizedBox(
            width: 100,
            child: Text(label,
                style: const TextStyle(
                    fontSize: 13,
                    color: Colors.grey,
                    fontWeight: FontWeight.w500)),
          ),
          Expanded(
            child: Text(value,
                style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: Color(0xFF224A60)),
                maxLines: 2,
                overflow: TextOverflow.ellipsis),
          ),
        ],
      ),
    );
  }

  Widget _emptyCard(String message) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(28),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Center(
        child: Text(message,
            style: const TextStyle(color: Colors.grey, fontSize: 15)),
      ),
    );
  }

  // ─── Intervention Plan Screen ──────────────────────────────────────────────

  Widget _buildInterventionPlanScreen() {
    if (_selectedChild == null) return _buildNoChildView();

    return GestureDetector(
      onTap: () => FocusScope.of(context).unfocus(),
      behavior: HitTestBehavior.translucent,
      child: SingleChildScrollView(
        controller: _interventionScrollController,
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
          _buildChildSelector(),
          const SizedBox(height: 20),
          
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(16),
              boxShadow: [
                BoxShadow(color: Colors.grey.withOpacity(0.1), blurRadius: 10, offset: const Offset(0, 4))
              ],
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Row(
                  children: [
                    Icon(Icons.psychology, color: Color(0xFF2B81B7), size: 28),
                    SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'AI Intervention Plan',
                        style: TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.bold,
                          color: Color(0xFF224A60),
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                const Text(
                  'Generate a personalized, data-driven action plan based on your child\'s recent academic performance and attendance.',
                  style: TextStyle(color: Colors.grey, fontSize: 14),
                ),
                const SizedBox(height: 20),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton.icon(
                    onPressed: _isGeneratingPlan ? null : _generateInterventionPlan,
                    icon: _isGeneratingPlan 
                        ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                        : const Icon(Icons.auto_awesome, color: Colors.white),
                    label: Text(
                      _isGeneratingPlan ? 'Analyzing Data...' : 'Generate Intervention Plan',
                      style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.white),
                    ),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF2B81B7),
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                    ),
                  ),
                ),
              ],
            ),
          ),
          
          if (_interventionPlanText.isNotEmpty) ...[
            const SizedBox(height: 20),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(24),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: const Color(0xFF2B81B7).withOpacity(0.3), width: 1),
                boxShadow: [
                  BoxShadow(color: Colors.grey.withOpacity(0.05), blurRadius: 10)
                ],
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  AnimatedSize(
                    duration: const Duration(milliseconds: 300),
                    alignment: Alignment.topCenter,
                    child: ConstrainedBox(
                      constraints: _isInterventionExpanded
                          ? const BoxConstraints()
                          : const BoxConstraints(maxHeight: 250),
                      child: Stack(
                        children: [
                          SingleChildScrollView(
                            physics: const NeverScrollableScrollPhysics(),
                            child: MarkdownBody(
                              data: _interventionPlanText,
                              styleSheet: MarkdownStyleSheet(
                                p: const TextStyle(fontSize: 15, height: 1.5, color: Colors.black87),
                                h3: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: Color(0xFF224A60)),
                                listBullet: const TextStyle(color: Color(0xFF2B81B7)),
                              ),
                              selectable: true,
                            ),
                          ),
                          if (!_isInterventionExpanded)
                            Positioned(
                              bottom: 0,
                              left: 0,
                              right: 0,
                              child: Container(
                                height: 80,
                                decoration: BoxDecoration(
                                  gradient: LinearGradient(
                                    begin: Alignment.topCenter,
                                    end: Alignment.bottomCenter,
                                    colors: [
                                      Colors.white.withOpacity(0.0),
                                      Colors.white,
                                    ],
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Center(
                    child: TextButton.icon(
                      onPressed: () {
                        setState(() {
                          _isInterventionExpanded = !_isInterventionExpanded;
                        });
                      },
                      icon: Icon(
                        _isInterventionExpanded ? Icons.keyboard_arrow_up : Icons.keyboard_arrow_down,
                        color: const Color(0xFF2B81B7),
                      ),
                      label: Text(
                        _isInterventionExpanded ? 'Show Less' : 'Show More',
                        style: const TextStyle(fontWeight: FontWeight.bold, color: Color(0xFF2B81B7)),
                      ),
                      style: TextButton.styleFrom(
                        backgroundColor: const Color(0xFF2B81B7).withOpacity(0.1),
                        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  const Divider(height: 1, color: Color(0xFFE2E8F0)),
                  const SizedBox(height: 14),
                  Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    alignment: WrapAlignment.spaceBetween,
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                        decoration: BoxDecoration(
                          color: _interventionStatus == 'Acknowledged'
                              ? const Color(0xFFDCFCE7)
                              : _interventionStatus == 'Conference Requested'
                                  ? const Color(0xFFFEF3C7)
                                  : const Color(0xFFF1F5F9),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Text(
                          'Status: ${_interventionStatus == 'Pending' ? 'Pending Review' : _interventionStatus}',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                            color: _interventionStatus == 'Acknowledged'
                                ? const Color(0xFF166534)
                                : _interventionStatus == 'Conference Requested'
                                    ? const Color(0xFF92400E)
                                    : const Color(0xFF475569),
                          ),
                        ),
                      ),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (_interventionStatus != 'Acknowledged')
                            ElevatedButton.icon(
                              onPressed: _isUpdatingInterventionStatus
                                  ? null
                                  : () => _updateInterventionStatus('Acknowledged'),
                              icon: const Icon(Icons.check_circle_outline_rounded, size: 16),
                              label: const Text('Acknowledge', style: TextStyle(fontSize: 12)),
                              style: ElevatedButton.styleFrom(
                                backgroundColor: const Color(0xFF059669),
                                foregroundColor: Colors.white,
                                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                              ),
                            ),
                          const SizedBox(width: 8),
                          OutlinedButton.icon(
                            onPressed: _isUpdatingInterventionStatus
                                ? null
                                : () => _updateInterventionStatus('Conference Requested'),
                            icon: const Icon(Icons.event_note_rounded, size: 16),
                            label: const Text('Request Conference', style: TextStyle(fontSize: 12)),
                            style: OutlinedButton.styleFrom(
                              foregroundColor: const Color(0xFF2B81B7),
                              side: const BorderSide(color: Color(0xFF93C5FD)),
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 10),
            Center(
              child: Text(
                'Disclaimer: This is an AI-generated suggestion to assist parents. Please consult with the teachers for official guidance.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, color: Colors.grey[500], fontStyle: FontStyle.italic),
              ),
            ),
          ],
          
          const SizedBox(height: 30),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Expanded(
                child: Row(
                  children: [
                    Icon(Icons.forum_outlined, color: Color(0xFF2B81B7), size: 22),
                    SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Ask the AI Assistant',
                        style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: Color(0xFF224A60)),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ),
              if (_chatHistory.isNotEmpty)
                TextButton.icon(
                  onPressed: _clearChatHistory,
                  icon: const Icon(Icons.refresh_rounded, size: 16, color: Color(0xFF2B81B7)),
                  label: const Text(
                    'New Chat',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: Color(0xFF2B81B7)),
                  ),
                  style: TextButton.styleFrom(
                    backgroundColor: const Color(0xFF2B81B7).withValues(alpha: 0.1),
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 10),
            Container(
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: Colors.grey.withValues(alpha: 0.3)),
              ),
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_chatHistory.isEmpty)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 20),
                      child: Text(
                        'Have questions about the plan or grades?',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: Colors.grey, fontStyle: FontStyle.italic),
                      ),
                    ),
                  ..._chatHistory.map((msg) {
                    final isUser = msg['role'] == 'user';
                    return Container(
                      margin: const EdgeInsets.only(bottom: 12),
                      alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
                      child: Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: isUser ? const Color(0xFF2B81B7) : Colors.grey[100],
                          borderRadius: BorderRadius.circular(16),
                        ),
                        child: MarkdownBody(
                          data: msg['text'] ?? '',
                          styleSheet: MarkdownStyleSheet(
                            p: TextStyle(color: isUser ? Colors.white : Colors.black87),
                          ),
                        ),
                      ),
                    );
                  }).toList(),
                  if (_isChatLoading)
                    Container(
                      margin: const EdgeInsets.only(bottom: 12),
                      alignment: Alignment.centerLeft,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                        decoration: BoxDecoration(
                          color: Colors.grey[100],
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: const Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.auto_awesome, size: 14, color: Color(0xFF2B81B7)),
                            SizedBox(width: 8),
                            _TypingDotsIndicator(color: Color(0xFF2B81B7)),
                          ],
                        ),
                      ),
                    ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _chatController,
                          decoration: InputDecoration(
                            hintText: 'Type your question in English or Tagalog...',
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(20)),
                            contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                          ),
                          onTap: () => Future.delayed(const Duration(milliseconds: 300), _scrollChatToBottom),
                          onSubmitted: (_) => _sendChatMessage(),
                        ),
                      ),
                      const SizedBox(width: 8),
                      IconButton(
                        onPressed: _isChatLoading ? null : _sendChatMessage,
                        icon: const Icon(Icons.send),
                        color: const Color(0xFF2B81B7),
                      ),
                    ],
                  ),
                ],
              ),
            ),
        ],
      ),
    ),
  );
}

  void _scrollChatToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_interventionScrollController.hasClients) {
        _interventionScrollController.animateTo(
          _interventionScrollController.position.maxScrollExtent,
          duration: const Duration(milliseconds: 300),
          curve: Curves.easeOutCubic,
        );
      }
    });
  }

  Future<void> _sendChatMessage() async {
    final text = _chatController.text.trim();
    if (text.isEmpty) return;

    setState(() {
      _chatHistory.add({'role': 'user', 'text': text});
      _chatController.clear();
      _isChatLoading = true;
    });
    _scrollChatToBottom();
    await _saveChatHistory(_selectedChild?['email'] ?? '');

    String contextText = _interventionPlanText;
    final rawScoresContext = _subjectGrades.map((s) {
      final scoresList = s['rawScores'] as List<dynamic>? ?? [];
      return "- ${s['subjectName']}: ${s['grade']}\n  Breakdown: ${scoresList.join(', ')}";
    }).join('\n');

    if (contextText.isEmpty) {
      contextText = "Student: ${_selectedChild?['name']} (Grade ${_selectedChild?['grade_level']} - ${_selectedChild?['section']})\n"
          "Overall Average: ${_overallAverage.toStringAsFixed(1)}%\n"
          "Grades & Scores:\n$rawScoresContext";
    } else {
      contextText += "\n\n### Academic Breakdown (For your context only, to answer specific score queries):\n$rawScoresContext";
    }

    // Multi-Child Awareness Context
    if (_children.isNotEmpty) {
      final childrenListStr = _children.map((c) {
        final isCurrent = c['name'] == _selectedChild?['name'];
        return "- ${c['name']} (Grade ${c['grade_level']} - ${c['section']})${isCurrent ? ' [CURRENTLY ACTIVE IN THIS VIEW]' : ''}";
      }).join('\n');

      contextText += "\n\n### Parent's Enrolled Children in this School Portal:\n$childrenListStr\n\n"
          "### IMPORTANT INSTRUCTIONS FOR MULTI-CHILD QUERIES:\n"
          "1. The parent has the enrolled children listed above. You are fully aware that all of them are legitimate students linked to this parent account.\n"
          "2. The current active screen and detailed scores shown above belong to '${_selectedChild?['name']}'.\n"
          "3. If the parent asks about their other child (or asks a general question about their children):\n"
          "   - Acknowledge and confirm that you see the other child in the system (state their Grade & Section from the list above).\n"
          "   - Warmly explain that to view that child's complete grade breakdown, attendance, and generate an AI Intervention Plan, the parent can simply tap or click that child's name in the 'Select Child' selector at the top of the screen.\n"
          "   - Do NOT say that the child has no records or is not in the system. Rather, explain that their records are active in their own dedicated tab.\n"
          "   - Respond politely in the language used by the parent (Filipino/Tagalog or English).";
    }

    // Strict Language Matching Directive
    contextText += "\n\n### MANDATORY LANGUAGE MATCHING RULE:\n"
        "Strictly detect and mirror the language of the parent's message:\n"
        "- If the parent writes/asks in ENGLISH: You MUST answer 100% in natural, clear, empathetic, and professional ENGLISH. Do NOT use Tagalog or Taglish.\n"
        "- If the parent writes/asks in TAGALOG / FILIPINO: You MUST answer 100% in polite, supportive TAGALOG / FILIPINO (using 'po' and 'opo'). Do NOT answer in English.\n"
        "- If the parent writes in TAGLISH: Respond in natural, conversational TAGLISH.\n"
        "- NEVER reply in Tagalog if the question was written in English.\n"
        "- NEVER reply in English if the question was written in Tagalog.";

    try {
      final historyToSend = _chatHistory.length > 7
          ? _chatHistory.sublist(_chatHistory.length - 7, _chatHistory.length - 1)
          : _chatHistory.sublist(0, _chatHistory.length - 1);

      final res = await Supabase.instance.client.functions
          .invoke(
            'chat-intervention',
            body: {
              'planText': contextText,
              'chatHistory': historyToSend,
              'message': text,
            },
          )
          .timeout(const Duration(seconds: 35));

      if (res.status == 200 && res.data is Map && res.data['reply'] != null) {
        setState(() {
          _chatHistory.add({'role': 'model', 'text': res.data['reply']});
        });
        await _saveChatHistory(_selectedChild?['email'] ?? '');
        _scrollChatToBottom();
      } else {
        final errMsg = (res.data is Map ? res.data['error'] : res.data)?.toString() ?? 'Status ${res.status}';
        throw Exception(errMsg);
      }
    } catch (e) {
      _showAiErrorDialog(e);
    } finally {
      if (mounted) {
        setState(() => _isChatLoading = false);
        _scrollChatToBottom();
      }
    }
  }

  Future<void> _generateInterventionPlan() async {
    setState(() {
      _isGeneratingPlan = true;
      _interventionPlanText = '';
    });

    try {
      // Determine overall risk
      String riskLevel = 'Low Risk';
      if (_overallAverage > 0 && _overallAverage < 75) {
        riskLevel = 'High Risk';
      } else if (_overallAverage > 0 && _overallAverage < 80) {
        riskLevel = 'At Risk';
      }

      final payload = {
        'studentName': _selectedChild?['name'] ?? 'Your Child',
        'gradeLevel': _selectedChild?['grade_level'] ?? '',
        'section': _selectedChild?['section'] ?? '',
        'schoolYear': _selectedSchoolYear ?? '',
        'gradingPeriod': _selectedPeriod,
        'overallAverage': _overallAverage,
        'attendancePercentage': _attendancePercentage,
        'riskLevel': riskLevel,
        'subjectGrades': _subjectGrades.map((s) => {
          'subjectName': s['subjectName'],
          'grade': s['grade'],
          'status': s['status'],
          'wwAvg': s['wwAvg'],
          'ptAvg': s['ptAvg'],
          'teAvg': s['teAvg'],
        }).toList(),
      };

      final res = await Supabase.instance.client.functions
          .invoke(
            'generate-intervention',
            body: payload,
          )
          .timeout(const Duration(seconds: 35));

      if (res.status == 200 && res.data is Map && res.data['plan'] != null) {
        setState(() {
          _interventionPlanText = res.data['plan'];
        });
        await _saveInterventionPlan(
          _selectedChild?['email'] ?? '',
          _interventionPlanText,
          riskLevel: riskLevel,
        );
      } else {
        final errMsg = (res.data is Map ? res.data['error'] : res.data)?.toString() ?? 'Status ${res.status}';
        throw Exception(errMsg);
      }
    } catch (e) {
      _showAiErrorDialog(e);
    } finally {
      if (mounted) {
        setState(() {
          _isGeneratingPlan = false;
        });
      }
    }
  }

  void _showAiErrorDialog(Object e) {
    debugPrint('AI Assistant error: $e');
    final errStr = e.toString();
    final errLower = errStr.toLowerCase();

    final bool isRateLimited = errStr.contains('429') ||
        errLower.contains('resource_exhausted') ||
        errLower.contains('quota');
    final bool isNetwork = AestheticDialogs.isNetworkError(e);

    final String title;
    final String message;

    if (isRateLimited) {
      title = 'AI Limit Reached';
      message = 'The AI Assistant has reached its maximum request limit for now. Please wait a minute and try again.';
    } else if (isNetwork) {
      title = 'No Internet Connection';
      message = 'Unable to reach the AI Assistant. Please check your internet connection and try again.';
    } else {
      title = 'AI Assistant Unavailable';
      message = 'The AI Assistant encountered an error while processing your request. Please try again later.\n\nDetails: ${AestheticDialogs.getCleanErrorMessage(e)}';
    }

    if (!mounted) return;
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Row(
          children: [
            Icon(
              isNetwork ? Icons.wifi_off_rounded : Icons.error_outline,
              color: isNetwork ? const Color(0xFFF97316) : Colors.red,
            ),
            const SizedBox(width: 10),
            Expanded(child: Text(title)),
          ],
        ),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }
}

// â”€â”€â”€ Parent Attendance Widget (separate StatefulWidget for data fetching) â”€â”€â”€â”€â”€

class _ParentAttendanceWidget extends StatefulWidget {
  final String studentEmail;
  final String studentName;
  final String? schoolYear;
  final String gradingPeriod;
  final Widget childSelector;

  const _ParentAttendanceWidget({
    required this.studentEmail,
    required this.studentName,
    this.schoolYear,
    required this.gradingPeriod,
    required this.childSelector,
  });

  @override
  State<_ParentAttendanceWidget> createState() => _ParentAttendanceWidgetState();
}

class _ParentAttendanceWidgetState extends State<_ParentAttendanceWidget> {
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
  void didUpdateWidget(_ParentAttendanceWidget oldWidget) {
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
      if (status == 'Present') present++;
      else if (status == 'Absent') absent++;
      else if (status == 'Late') late++;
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
    final attendPct = total > 0
        ? ((_presentCount + _lateCount) / total * 100)
        : 0.0;

    return RefreshIndicator(
      onRefresh: () => _load(isRefresh: true),
      child: SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
          widget.childSelector,

          // Header
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: const Color(0xFF2B81B7).withOpacity(0.1),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: const Icon(Icons.assignment_turned_in_rounded,
                    color: Color(0xFF2B81B7), size: 26),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('Attendance',
                        style: TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.bold,
                            color: Color(0xFF224A60))),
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

          // Summary Card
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
                const Text('Attendance Rate',
                    style: TextStyle(color: Colors.white70, fontSize: 13)),
                const SizedBox(height: 6),
                Text(
                  total > 0 ? '${attendPct.toStringAsFixed(0)}%' : 'N/A',
                  style: const TextStyle(
                      color: Colors.white,
                      fontSize: 40,
                      fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 12),
                if (total > 0)
                  ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: LinearProgressIndicator(
                      value: attendPct / 100,
                      backgroundColor: Colors.white.withOpacity(0.2),
                      color: attendPct >= 80 ? Colors.greenAccent : Colors.orange,
                      minHeight: 8,
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 16),

          // Stat Row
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

          // Records
          const Text('Attendance Records',
              style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                  color: Color(0xFF224A60))),
          const SizedBox(height: 12),

          if (_records.isEmpty)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(28),
              decoration: BoxDecoration(
                  color: Colors.white, borderRadius: BorderRadius.circular(14)),
              child: const Center(
                child: Text('No attendance records found.',
                    style: TextStyle(color: Colors.grey, fontSize: 15)),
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
                  border: Border.all(color: statusColor.withOpacity(0.15)),
                  boxShadow: [BoxShadow(color: Colors.grey.withOpacity(0.06), blurRadius: 5, offset: const Offset(0, 3))],
                ),
                child: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                          color: statusColor.withOpacity(0.1),
                          borderRadius: BorderRadius.circular(8)),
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
                                color: Color(0xFF224A60)),
                          ),
                          const SizedBox(height: 3),
                          Row(
                            children: [
                              const Icon(Icons.calendar_today_rounded,
                                  size: 12, color: Colors.grey),
                              const SizedBox(width: 4),
                              Text(r['date'] ?? '',
                                  style: const TextStyle(
                                      fontSize: 12, color: Colors.grey)),
                            ],
                          ),
                        ],
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 4),
                      decoration: BoxDecoration(
                          color: statusColor.withOpacity(0.1),
                          borderRadius: BorderRadius.circular(20)),
                      child: Text(status,
                          style: TextStyle(
                              color: statusColor,
                              fontWeight: FontWeight.bold,
                              fontSize: 12)),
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
        boxShadow: [BoxShadow(color: Colors.grey.withOpacity(0.08), blurRadius: 5, offset: const Offset(0, 3))],
      ),
      child: Column(
        children: [
          Icon(icon, color: color, size: 24),
          const SizedBox(height: 6),
          Text('$count',
              style: TextStyle(
                  fontSize: 20, fontWeight: FontWeight.bold, color: color)),
          const SizedBox(height: 2),
          Text(label, style: const TextStyle(fontSize: 11, color: Colors.grey)),
        ],
      ),
    );
  }


}

class _TypingDotsIndicator extends StatefulWidget {
  final Color color;
  const _TypingDotsIndicator({this.color = const Color(0xFF2B81B7)});

  @override
  State<_TypingDotsIndicator> createState() => _TypingDotsIndicatorState();
}

class _TypingDotsIndicatorState extends State<_TypingDotsIndicator> with SingleTickerProviderStateMixin {
  late AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1200),
    )..repeat();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, child) {
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _buildDot(0),
            const SizedBox(width: 4),
            _buildDot(1),
            const SizedBox(width: 4),
            _buildDot(2),
          ],
        );
      },
    );
  }

  Widget _buildDot(int index) {
    final start = (index * 0.2).clamp(0.0, 1.0);
    final end = (start + 0.5).clamp(0.0, 1.0);
    final curve = CurvedAnimation(
      parent: _controller,
      curve: Interval(start, end, curve: Curves.easeInOut),
    );
    final bounce = math.sin(curve.value * math.pi) * 4.0;

    return Transform.translate(
      offset: Offset(0, -bounce),
      child: Container(
        width: 7,
        height: 7,
        decoration: BoxDecoration(
          color: widget.color.withValues(alpha: 0.35 + (curve.value * 0.65)),
          shape: BoxShape.circle,
        ),
      ),
    );
  }
}
