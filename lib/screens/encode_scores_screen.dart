import 'dart:convert';
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:csv/csv.dart';
import 'package:flutter/material.dart';
import '../database_helper.dart';
import '../models/ecr_transmutation_model.dart';
import '../utils/dialog_utils.dart';
import '../utils/avatar_utils.dart';
import '../services/early_warning_service.dart';
import 'ecr_import_screen.dart';
import 'parent_notification_screen.dart';
import '../widgets/skeleton_loader.dart';

class EncodeScoresScreen extends StatefulWidget {
  final String username;
  const EncodeScoresScreen({super.key, required this.username});

  @override
  State<EncodeScoresScreen> createState() => _EncodeScoresScreenState();
}

class _EncodeScoresScreenState extends State<EncodeScoresScreen> {
  // --- State ---
  bool _isLoading = true;
  bool _isSaving = false;
  bool _isEncodingLocked = false;  // true when outside grading deadline

  String? _teacherName;
  List<Map<String, dynamic>> _assignedClasses = [];
  Map<String, dynamic>? _selectedClassRecord;

  String _selectedPeriod = '1st Term';
  String _selectedCategory = 'Written Works';
  String _selectedItem = 'Written Works 1';
  int _totalScore = 20;

  final TextEditingController _totalScoreController =
      TextEditingController(text: '20');
  // student_id -> score value (from text controllers)
  final Map<String, TextEditingController> _scoreControllers = {};
  
  // category_item -> drafted total score
  final Map<String, int> _draftTotalScores = {};

  // category -> last adapted/chosen total score for this category
  final Map<String, int> _categoryTotalScores = {};
  
  // category_item -> { student_id -> drafted score }
  final Map<String, Map<String, int>> _draftStudentScores = {};

  int _defaultHpsForCategory(String category) {
    final catLower = category.toLowerCase().trim();
    if (catLower.contains('written') || catLower == 'ww' || catLower == 'quiz') {
      return 20;
    }
    if (catLower.contains('performance') || catLower == 'pt') {
      return 50;
    }
    if (catLower.contains('exam') || catLower.contains('test') || catLower.contains('quarterly') || catLower == 'qa') {
      return 100;
    }
    return 20;
  }

  List<Map<String, dynamic>> _students = [];
  Map<String, EarlyWarningResult> _earlyWarningResults = {};

  // --- In-memory cache for current class + grading period ---
  String? _cachedClassPeriodKey;
  List<Map<String, dynamic>> _cachedSectionStudents = [];
  List<Map<String, dynamic>> _cachedClassScores = [];
  Map<String, dynamic>? _cachedSetup;

  // --- Cached CSV Data ---
  List<List<dynamic>>? _cachedCsvData;
  String? _cachedCsvFilename;

  // --- Item options per category ---
  Map<String, List<String>> _itemsPerCategory = {
    'Written Works': ['Written Works 1', 'Written Works 2', 'Written Works 3'],
    'Performance Tasks': ['Performance Tasks 1', 'Performance Tasks 2'],
    'Term Exams': ['Term Exams 1'],
  };

  List<String> get _currentItems =>
      _itemsPerCategory[_selectedCategory] ?? ['Item 1'];

  @override
  void initState() {
    super.initState();
    _totalScoreController.addListener(_onTotalScoreChanged);
    _loadData();
    _checkEncodingDeadline();
  }

  Future<void> _checkEncodingDeadline() async {
    final allowed = await DatabaseHelper().isEncodingAllowed(_selectedPeriod);
    if (mounted) setState(() => _isEncodingLocked = !allowed);
  }

  void _showErrorDialog(String title, String message) {
    showDialog(
      context: context,
      builder: (context) => Dialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        elevation: 0,
        backgroundColor: Colors.transparent,
        child: Container(
          padding: const EdgeInsets.all(24),
          decoration: BoxDecoration(
            color: Colors.white,
            shape: BoxShape.rectangle,
            borderRadius: BorderRadius.circular(20),
            boxShadow: const [
              BoxShadow(color: Colors.black26, blurRadius: 10, offset: Offset(0, 10)),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: Colors.red.withOpacity(0.1),
                  shape: BoxShape.circle,
                ),
                child: const Icon(Icons.error_outline, color: Colors.red, size: 48),
              ),
              const SizedBox(height: 24),
              Text(
                title,
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold, color: Color(0xFF224A60)),
              ),
              const SizedBox(height: 12),
              Text(
                message,
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 15, color: Colors.black87, height: 1.4),
              ),
              const SizedBox(height: 24),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  onPressed: () => Navigator.pop(context),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.red,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                    elevation: 0,
                  ),
                  child: const Text('Got it', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _onTotalScoreChanged() {
    if (!mounted) return;
    final v = int.tryParse(_totalScoreController.text);
    if (v != null && v > 0) {
      setState(() => _totalScore = v);
      _draftTotalScores['${_selectedCategory}_$_selectedItem'] = v;
      _categoryTotalScores[_selectedCategory] = v;
    }
  }

  @override
  void dispose() {
    _totalScoreController.dispose();
    for (final c in _scoreControllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  // â”€â”€ Data Loading â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€

  Future<void> _loadData() async {
    setState(() => _isLoading = true);

    final teacherRecord =
        await DatabaseHelper().getTeacherByEmail(widget.username);
    _teacherName = teacherRecord?['name']?.toString();

    List<Map<String, dynamic>> classes = [];
    if (_teacherName != null) {
      classes =
          await DatabaseHelper().getSubjectClassesByTeacher(_teacherName!);
    }

    setState(() {
      _assignedClasses = classes;
      _selectedClassRecord = classes.isNotEmpty ? classes.first : null;
    });

    await _loadStudentsAndScores();
    setState(() => _isLoading = false);
  }

  Future<void> _loadStudentsAndScores({bool reloadFromDb = true}) async {
    if (_selectedClassRecord == null) {
      setState(() => _students = []);
      return;
    }

    final db = DatabaseHelper();
    final grade = _selectedClassRecord!['grade_level']?.toString() ?? '';
    final section = _selectedClassRecord!['section_name']?.toString() ?? '';
    final subjectCode =
        _selectedClassRecord!['subject_code']?.toString() ?? '';
    final classPeriodKey = '$subjectCode|$section|$grade|$_selectedPeriod';
    final bool needsFetch = reloadFromDb || _cachedClassPeriodKey != classPeriodKey;

    if (needsFetch) {
      final results = await Future.wait([
        db.getStudentsBySection(grade, section),
        db.getAssessmentSetup(
          subjectCode: subjectCode,
          sectionName: section,
          gradeLevel: grade,
          gradingPeriod: _selectedPeriod,
        ),
        db.getTransmutationTable(subjectCode, section),
        db.getScoresForClass(
          subjectCode: subjectCode,
          sectionName: section,
          gradeLevel: grade,
          gradingPeriod: _selectedPeriod,
        ),
      ]);

      if (!mounted) return;

      _cachedSectionStudents = results[0] as List<Map<String, dynamic>>;
      _cachedSetup = results[1] as Map<String, dynamic>?;
      final transTable = results[2] as EcrTransmutationTable?;
      DatabaseHelper.setActiveTransmutationTable(transTable);
      _cachedClassScores = results[3] as List<Map<String, dynamic>>;
      _cachedClassPeriodKey = classPeriodKey;
    }

    final students = _cachedSectionStudents;
    final savedSetup = _cachedSetup;
    final allScores = _cachedClassScores;

    List<String> parseLabels(dynamic data, int fallbackCount, String prefix) {
      if (data != null && data is String) {
        try {
          final decoded = jsonDecode(data);
          if (decoded is List && decoded.isNotEmpty) {
            return decoded.map((e) => e.toString()).toList();
          }
        } catch (_) {}
      } else if (data is List && data.isNotEmpty) {
        return data.map((e) => e.toString()).toList();
      }
      return fallbackCount > 0 ? List.generate(fallbackCount, (i) => '$prefix ${i + 1}') : ['$prefix 1'];
    }

    int ww = 10, pt = 10, te = 1;
    List<String> wwLabels = [];
    List<String> ptLabels = [];
    List<String> teLabels = [];

    if (savedSetup != null) {
      ww = (savedSetup['ww_items'] as num?)?.toInt() ?? 10;
      pt = (savedSetup['pt_items'] as num?)?.toInt() ?? 10;
      te = (savedSetup['te_items'] as num?)?.toInt() ?? 1;

      wwLabels = parseLabels(savedSetup['ww_labels'], ww, 'Written Works');
      ptLabels = parseLabels(savedSetup['pt_labels'], pt, 'Performance Tasks');
      teLabels = parseLabels(savedSetup['te_labels'], te, 'Term Exams');
    } else {
      wwLabels = parseLabels(null, ww, 'Written Works');
      ptLabels = parseLabels(null, pt, 'Performance Tasks');
      teLabels = parseLabels(null, te, 'Term Exams');
    }

    // Update the map dynamically
    _itemsPerCategory = {
      'Written Works': wwLabels,
      'Performance Tasks': ptLabels,
      'Term Exams': teLabels,
    };

    // Ensure selected category and item are valid
    if (!_itemsPerCategory.keys.contains(_selectedCategory)) {
      _selectedCategory = _itemsPerCategory.keys.first;
    }
    if (!_currentItems.contains(_selectedItem)) {
      _selectedItem = _currentItems.first;
    }

    // Filter existing scores for current category and item using robust aliases
    final catAliases = DatabaseHelper.getCategoryAliases(_selectedCategory).map((c) => c.toLowerCase()).toSet();
    final itmAliases = DatabaseHelper.getItemAliases(_selectedCategory, _selectedItem).map((i) => i.toLowerCase()).toSet();

    List<Map<String, dynamic>> existingScores = allScores.where((s) {
      final c = (s['category']?.toString() ?? '').toLowerCase();
      final it = (s['item_label']?.toString() ?? '').toLowerCase();
      return catAliases.contains(c) && itmAliases.contains(it);
    }).toList();

    if (existingScores.isEmpty && needsFetch) {
      existingScores = await db.getScores(
        subjectCode: subjectCode,
        category: _selectedCategory,
        itemLabel: _selectedItem,
        gradingPeriod: _selectedPeriod,
        sectionName: section,
        gradeLevel: grade,
      );
      if (!mounted) return;
    }

    // Adapt Total Score (HPS) dynamically
    final draftKey = '${_selectedCategory}_$_selectedItem';
    if (_draftTotalScores.containsKey(draftKey)) {
      _totalScore = _draftTotalScores[draftKey]!;
      _totalScoreController.text = _totalScore.toString();
    } else if (existingScores.isNotEmpty) {
      final dbTotal = (existingScores.first['total_score'] as num?)?.toInt();
      if (dbTotal != null && dbTotal > 0) {
        _totalScore = dbTotal;
        _totalScoreController.text = dbTotal.toString();
        _draftTotalScores[draftKey] = dbTotal;
        _categoryTotalScores[_selectedCategory] = dbTotal;
      }
    } else {
      // Adapt from any existing item in this class/period under the SAME component category
      int? peerCatTotal;
      for (final s in allScores) {
        final c = (s['category']?.toString() ?? '').toLowerCase();
        if (catAliases.contains(c)) {
          final t = (s['total_score'] as num?)?.toInt();
          if (t != null && t > 0) {
            peerCatTotal = t;
            break;
          }
        }
      }

      if (peerCatTotal != null) {
        _totalScore = peerCatTotal;
        _totalScoreController.text = peerCatTotal.toString();
        _categoryTotalScores[_selectedCategory] = peerCatTotal;
      } else if (_categoryTotalScores.containsKey(_selectedCategory)) {
        _totalScore = _categoryTotalScores[_selectedCategory]!;
        _totalScoreController.text = _totalScore.toString();
      } else {
        // Fallback to component baseline (Written Works: 20, Performance Tasks: 50, Term Exams/Tests: 100)
        final defaultHps = _defaultHpsForCategory(_selectedCategory);
        _totalScore = defaultHps;
        _totalScoreController.text = defaultHps.toString();
      }
    }

    // Map student_id and student_name -> score (dash-insensitive)
    final scoreMap = <String, double>{};
    final scoreByName = <String, double>{};
    for (final s in existingScores) {
      final rawSid = s['student_id']?.toString() ?? '';
      final cleanSid = rawSid.replaceAll(RegExp(r'[\s\-]'), '').toLowerCase();
      final scoreVal = (s['score'] as num?)?.toDouble() ?? 0;
      if (rawSid.isNotEmpty) scoreMap[rawSid] = scoreVal;
      if (cleanSid.isNotEmpty) scoreMap[cleanSid] = scoreVal;

      final sName = (s['student_name'] ?? '').toString().trim().toLowerCase();
      if (sName.isNotEmpty) {
        scoreByName[sName] = scoreVal;
      }
    }

    // Override with any drafted student scores for this item
    if (_draftStudentScores.containsKey(draftKey)) {
      _draftStudentScores[draftKey]!.forEach((sid, draftScore) {
        final rawSid = sid;
        final cleanSid = rawSid.replaceAll(RegExp(r'[\s\-]'), '').toLowerCase();
        scoreMap[rawSid] = draftScore.toDouble();
        scoreMap[cleanSid] = draftScore.toDouble();
      });
    }

    // Build / update score controllers
    for (final c in _scoreControllers.values) {
      c.dispose();
    }
    _scoreControllers.clear();

    for (final student in students) {
      final sid = student['student_id']?.toString() ?? '';
      final cleanSid = sid.replaceAll(RegExp(r'[\s\-]'), '').toLowerCase();
      final sName = (student['name'] ?? '').toString().trim().toLowerCase();
      final double? existing = scoreMap[sid] ?? scoreMap[cleanSid] ?? scoreByName[sName];
      final ctrl = TextEditingController(
          text: existing != null ? (existing % 1 == 0 ? existing.toInt().toString() : existing.toString()) : '');
      
      // Save changes to draft on typing
      ctrl.addListener(() {
        final val = int.tryParse(ctrl.text);
        if (val != null) {
          _draftStudentScores.putIfAbsent(draftKey, () => {});
          _draftStudentScores[draftKey]![sid] = val;
        }
      });
      
      _scoreControllers[sid] = ctrl;
    }

    // SO1: Multi-Criteria Early Warning evaluation
    final ewResults = needsFetch
        ? EarlyWarningService.evaluateClassScores(
            students: students,
            allScores: allScores,
            subjectCode: subjectCode,
            gradingPeriod: _selectedPeriod,
          )
        : _earlyWarningResults;

    if (!mounted) return;
    setState(() {
      _students = students;
      _earlyWarningResults = ewResults;
    });

    // After loading DB data, if we have a cached CSV, apply it over the DB data.
    if (_cachedCsvData != null) {
       _applyCsvToCurrentItem();
    }
  }

  // â”€â”€ CSV Import Logic â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€

  Future<void> _uploadMasterCSV() async {
    try {
      FilePickerResult? result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['csv'],
        withData: true,
      );

      if (result != null) {
        setState(() => _isLoading = true);
        final picked = result.files.single;
        final bytes = picked.bytes ?? (picked.path != null ? await File(picked.path!).readAsBytes() : null);
        if (bytes == null) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Could not read CSV file data.')));
          }
          setState(() => _isLoading = false);
          return;
        }
        final csvText = utf8.decode(bytes);
        final fields = await Stream<String>.value(csvText).transform(csv.decoder).toList();

        if (fields.isEmpty || fields.length < 2) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('CSV file is empty or missing PERFECT_SCORE row.')));
          }
          setState(() => _isLoading = false);
          return;
        }

        setState(() {
          _cachedCsvData = fields;
          _cachedCsvFilename = result.files.single.name;
        });

        _applyCsvToCurrentItem();
        
        if (mounted) {
           ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Master CSV "$_cachedCsvFilename" uploaded successfully. Auto-filling scores...'), backgroundColor: Colors.green));
        }
        setState(() => _isLoading = false);
      }
    } catch (e) {
      if (mounted) {
         ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Error uploading CSV: $e'), backgroundColor: Colors.red));
      }
      setState(() => _isLoading = false);
    }
  }

  void _applyCsvToCurrentItem() {
    if (_cachedCsvData == null || _cachedCsvData!.isEmpty) return;

    final headers = _cachedCsvData![0].map((e) => e.toString().trim()).toList();

    int targetColIdx = -1;
    for (int i = 0; i < headers.length; i++) {
      if (headers[i].toLowerCase() == _selectedItem.toLowerCase()) {
        targetColIdx = i;
        break;
      }
    }

    if (targetColIdx == -1) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Column "$_selectedItem" not found in uploaded CSV. Text fields will show existing database scores.'), backgroundColor: Colors.orange));
      }
      return;
    }

    int matchedCount = 0;
    for (int i = 1; i < _cachedCsvData!.length; i++) { // Skip header only
      final row = _cachedCsvData![i];
      if (row.isEmpty || row[0].toString().trim().isEmpty) continue;
      
      final firstCell = row[0].toString().trim().toUpperCase();
      if (firstCell == 'PERFECT_SCORE' ||
          firstCell == 'PERFECT SCORE' ||
          firstCell == 'HPS' ||
          firstCell == 'HIGHEST POSSIBLE SCORE' ||
          firstCell == 'TOTAL SCORE' ||
          firstCell == 'TOTAL') {
        if (targetColIdx < row.length) {
          final totalVal = int.tryParse(row[targetColIdx].toString().trim());
          if (totalVal != null && totalVal > 0) {
            setState(() {
              _totalScore = totalVal;
              _totalScoreController.text = totalVal.toString();
              _draftTotalScores['${_selectedCategory}_$_selectedItem'] = totalVal;
              _categoryTotalScores[_selectedCategory] = totalVal;
            });
          }
        }
        continue;
      }

      final csvStudentId = row[0].toString().trim();
      
      if (targetColIdx < row.length) {
         final scoreStr = row[targetColIdx].toString().trim();
         final scoreVal = int.tryParse(scoreStr);
         
         if (scoreVal != null && _scoreControllers.containsKey(csvStudentId)) {
            _scoreControllers[csvStudentId]!.text = scoreVal.toString();
            matchedCount++;
         }
      }
    }
    
    // Trigger UI rebuild so StatefulBuilders update the text and percentages
    setState(() {});
  }

  // â”€â”€ Helpers â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€

  String get _classLabel {
    if (_selectedClassRecord == null) return 'No class selected';
    final subj = _selectedClassRecord!['subject_name']?.toString() ?? '';
    final grade = _selectedClassRecord!['grade_level']?.toString() ?? '';
    final section = _selectedClassRecord!['section_name']?.toString() ?? '';
    return '$subj - $grade $section'.trim();
  }

  int _scoreOf(String studentId) {
    return int.tryParse(_scoreControllers[studentId]?.text ?? '') ?? 0;
  }

  String _percentage(int score) {
    if (_totalScore <= 0) return '0%';
    return '${((score / _totalScore) * 100).round()}%';
  }

  bool _isPassed(int score) {
    if (_totalScore <= 0) return false;
    final rawPct = (score / _totalScore) * 100.0;
    return DatabaseHelper().transmuteGrade(rawPct) >= 75.0;
  }

  int get _encodedCount => _students.where((s) {
        final sid = s['student_id']?.toString() ?? '';
        return (_scoreControllers[sid]?.text.trim().isNotEmpty ?? false);
      }).length;

  int get _pendingCount => _students.length - _encodedCount;

  // â”€â”€ Save â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€

  Future<void> _saveScores() async {
    if (_selectedClassRecord == null) return;

    // Check if any student score field is empty or invalid
    bool hasEmptyScore = false;
    bool hasInvalidScore = false;
    for (final student in _students) {
      final sid = student['student_id']?.toString() ?? '';
      final valStr = _scoreControllers[sid]?.text.trim() ?? '';
      if (valStr.isEmpty) {
        hasEmptyScore = true;
        break;
      }
      final val = int.tryParse(valStr);
      if (val == null || val < 0 || val > _totalScore) {
        hasInvalidScore = true;
        break;
      }
    }

    if (hasEmptyScore) {
      if (mounted) {
        _showErrorDialog('Missing Scores', 'All student scores are required. Please enter a score for each student.');
      }
      return;
    }

    if (hasInvalidScore) {
      if (mounted) {
        _showErrorDialog('Invalid Score', 'Invalid score entered. Scores must be numbers between 0 and $_totalScore.');
      }
      return;
    }

    setState(() => _isSaving = true);

    final subjectCode =
        _selectedClassRecord!['subject_code']?.toString() ?? '';
    final subjectName =
        _selectedClassRecord!['subject_name']?.toString() ?? '';
    final grade = _selectedClassRecord!['grade_level']?.toString() ?? '';
    final section = _selectedClassRecord!['section_name']?.toString() ?? '';
    final now = DateTime.now().toIso8601String();

    final db = DatabaseHelper();
    final schoolYear = _selectedClassRecord!['school_year']?.toString().trim().isNotEmpty == true
        ? _selectedClassRecord!['school_year'].toString()
        : await db.getActiveSchoolYear();
    final List<Map<String, dynamic>> scorePayloads = [];
    final List<String> clearedStudentIds = [];

    for (final student in _students) {
      final sid = student['student_id']?.toString() ?? '';
      final textValue = _scoreControllers[sid]?.text.trim();

      if (textValue == null || textValue.isEmpty) {
        clearedStudentIds.add(sid);
        continue;
      }

      final score = _scoreOf(sid);
      scorePayloads.add({
        'student_id': sid,
        'student_name': student['name']?.toString() ?? '',
        'subject_code': subjectCode,
        'subject_name': subjectName,
        'section_name': section,
        'grade_level': grade,
        'category': _selectedCategory,
        'item_label': _selectedItem,
        'grading_period': _selectedPeriod,
        'school_year': schoolYear,
        'score': score.toDouble(),
        'total_score': _totalScore.toDouble(),
        'teacher_name': _teacherName ?? '',
        'created_at': now,
      });
    }

    if (clearedStudentIds.isNotEmpty) {
      await Future.wait(clearedStudentIds.map((sid) => db.deleteScore(
            studentId: sid,
            subjectCode: subjectCode,
            sectionName: section,
            gradeLevel: grade,
            category: _selectedCategory,
            itemLabel: _selectedItem,
            gradingPeriod: _selectedPeriod,
            schoolYear: schoolYear,
          )));
    }

    if (scorePayloads.isNotEmpty) {
      await db.batchSaveScores(scorePayloads);
    }

    // SO1: Immediate O(1) early warning re-evaluation post-save
    final allClassScores = await db.getScoresForClass(
      subjectCode: subjectCode,
      sectionName: section,
      gradeLevel: grade,
      gradingPeriod: _selectedPeriod,
    );
    final ewResults = EarlyWarningService.evaluateClassScores(
      students: _students,
      allScores: allClassScores,
      subjectCode: subjectCode,
      gradingPeriod: _selectedPeriod,
    );

    if (!mounted) return;
    setState(() {
      _cachedClassScores = allClassScores;
      _cachedClassPeriodKey = '$subjectCode|$section|$grade|$_selectedPeriod';
      _earlyWarningResults = ewResults;
      _isSaving = false;
    });

    final atRiskList = ewResults.values.where((r) => r.isAtRisk).toList();

    if (mounted) {
      if (atRiskList.isNotEmpty) {
        final preview = atRiskList.take(5).toList();
        final first = preview.first;
        final draftMsg =
            'Dear Parent, ${first.studentName} was flagged as ${first.shortBadgeText} in $subjectName ($section) ($_selectedPeriod):\n'
            '• ${first.details.join('\n• ')}\n\nPlease contact the subject teacher to plan early intervention support.';
        showDialog(
          context: context,
          builder: (dialogCtx) => AlertDialog(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
            title: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFEE2E2),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Icon(Icons.warning_amber_rounded, color: Color(0xFFDC2626), size: 22),
                ),
                const SizedBox(width: 10),
                const Expanded(
                  child: Text(
                    'Scores Saved • At-Risk Alert',
                    style: TextStyle(fontSize: 16.5, fontWeight: FontWeight.bold),
                  ),
                ),
              ],
            ),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Student scores have been recorded successfully. ${atRiskList.length} student(s) triggered the SO1 Early Warning module:',
                    style: const TextStyle(fontSize: 13, color: Color(0xFF334155), height: 1.4),
                  ),
                  const SizedBox(height: 12),
                  ...preview.map((r) => Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: Row(
                          children: [
                            const Icon(Icons.circle, size: 7, color: Color(0xFFDC2626)),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                '${r.studentName} — ${r.shortBadgeText}',
                                style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: Color(0xFF0F172A)),
                              ),
                            ),
                          ],
                        ),
                      )),
                  if (atRiskList.length > 5)
                    Text(
                      '...and ${atRiskList.length - 5} more student(s).',
                      style: const TextStyle(fontSize: 12, color: Color(0xFF64748B)),
                    ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogCtx),
                child: const Text('Done'),
              ),
              ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFFDC2626),
                  foregroundColor: Colors.white,
                ),
                icon: const Icon(Icons.campaign_rounded, size: 17),
                label: const Text('Notify Parents'),
                onPressed: () {
                  Navigator.pop(dialogCtx);
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => Scaffold(
                        appBar: AppBar(
                          title: const Text('Notify Parent'),
                          backgroundColor: const Color(0xFF0F52BA),
                          foregroundColor: Colors.white,
                        ),
                        body: ParentNotificationScreen(
                          username: widget.username,
                          initialStudentId: first.studentId,
                          initialMessage: draftMsg,
                        ),
                      ),
                    ),
                  );
                },
              ),
            ],
          ),
        );
      } else {
        AestheticDialogs.showSuccessDialog(
          context,
          title: 'Scores Saved',
          message: 'Student scores have been recorded successfully.',
        );
      }
    }
  }

  // â”€â”€ On filter change: reload students+scores â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€

  void _onFilterChanged({bool reloadFromDb = true}) {
    // Reset item if not valid for new category
    if (!_currentItems.contains(_selectedItem)) {
      _selectedItem = _currentItems.first;
    }
    if (reloadFromDb) {
      _checkEncodingDeadline(); // Re-check deadline when class/quarter changes
    }
    _loadStudentsAndScores(reloadFromDb: reloadFromDb);
  }

  // â”€â”€ Build â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFEAF4FB),
      body: _isLoading
          ? SkeletonPresets.formAndTable(rowCount: 7)
          : _assignedClasses.isEmpty
              ? _buildNoClassState()
              : _buildContent(),
    );
  }

  Widget _buildNoClassState() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.assignment_outlined, size: 72, color: Colors.grey.shade300),
            const SizedBox(height: 16),
            const Text(
              'No classes assigned yet.',
              style: TextStyle(fontSize: 16, color: Colors.black54),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            Text(
              'Ask the admin to assign a class to your account.',
              style: TextStyle(fontSize: 13, color: Colors.grey.shade500),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildContent() {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        children: [
          // â”€â”€ Encoding Locked Banner â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€
          if (_isEncodingLocked)
            Container(
              margin: const EdgeInsets.only(bottom: 12),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              decoration: BoxDecoration(
                color: Colors.red.shade50,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: Colors.red.shade200),
              ),
              child: Row(
                children: [
                  Icon(Icons.lock, color: Colors.red.shade700, size: 20),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Encoding for $_selectedPeriod is currently closed. Contact your Admin to extend the deadline.',
                      style: TextStyle(
                        fontSize: 13,
                        color: Colors.red.shade800,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          // â”€â”€ Filters Card â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€
          _buildCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text('Filters',
                        style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.bold,
                            color: Colors.black87)),
                    if (_cachedCsvData != null)
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                        decoration: BoxDecoration(
                          color: Colors.green.shade50,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Text(
                          'Using CSV: $_cachedCsvFilename',
                          style: TextStyle(fontSize: 10, color: Colors.green.shade800, fontWeight: FontWeight.bold),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 12),

                // Class selector
                _buildDropdownField(
                  label: 'Class',
                  value: _classLabel,
                  icon: Icons.school_outlined,
                  iconColor: const Color(0xFF0D6EFD),
                  items: _assignedClasses
                      .map((c) =>
                          '${c['subject_name']} - ${c['grade_level']} ${c['section_name']}')
                      .toList(),
                  onChanged: (val) async {
                    final found = _assignedClasses.firstWhere(
                      (c) =>
                          '${c['subject_name']} - ${c['grade_level']} ${c['section_name']}' ==
                          val,
                      orElse: () => _assignedClasses.first,
                    );
                    _draftTotalScores.clear();
                    _categoryTotalScores.clear();
                    _draftStudentScores.clear();
                    _cachedClassPeriodKey = null;
                    setState(() => _selectedClassRecord = found);
                    await _loadStudentsAndScores(reloadFromDb: true);
                  },
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: _buildDropdownField(
                        label: 'Grading Period',
                        value: _selectedPeriod,
                        icon: Icons.calendar_today_outlined,
                        iconColor: const Color(0xFF0D6EFD),
                        items: const [
                          '1st Term',
                          '2nd Term',
                          '3rd Term',
                          '1st Quarter',
                          '2nd Quarter',
                          '3rd Quarter',
                          '4th Quarter',
                        ],
                        onChanged: (val) {
                          _draftTotalScores.clear();
                          _categoryTotalScores.clear();
                          _draftStudentScores.clear();
                          _cachedClassPeriodKey = null;
                          setState(() => _selectedPeriod = val!);
                          _onFilterChanged(reloadFromDb: true);
                        },
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: _buildDropdownField(
                        label: 'Category',
                        value: _selectedCategory,
                        icon: Icons.description_outlined,
                        iconColor: const Color(0xFF198754),
                        items: _itemsPerCategory.keys.toList(),
                        onChanged: (val) {
                          setState(() {
                            _selectedCategory = val!;
                            _selectedItem = _currentItems.first;
                          });
                          _onFilterChanged(reloadFromDb: false);
                        },
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: _buildDropdownField(
                        label: 'Item',
                        value: _selectedItem,
                        icon: Icons.file_present_outlined,
                        iconColor: const Color(0xFF6F42C1),
                        items: _currentItems,
                        onChanged: (val) {
                          setState(() => _selectedItem = val!);
                          _onFilterChanged(reloadFromDb: false);
                        },
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text('Total Score',
                              style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.bold,
                                  color: Colors.black87)),
                          const SizedBox(height: 4),
                          Container(
                            height: 40,
                            decoration: BoxDecoration(
                              border: Border.all(color: Colors.grey.shade300),
                              borderRadius: BorderRadius.circular(6),
                              color: Colors.white,
                            ),
                            child: TextField(
                              controller: _totalScoreController,
                              keyboardType: TextInputType.number,
                              decoration: const InputDecoration(
                                border: InputBorder.none,
                                contentPadding: EdgeInsets.symmetric(
                                    horizontal: 12, vertical: 10),
                                isDense: true,
                              ),
                              style: const TextStyle(fontSize: 14),
                              onChanged: (val) {
                                setState(() {
                                  _totalScore = int.tryParse(val) ?? 1;
                                  if (_totalScore <= 0) _totalScore = 1;
                                  _draftTotalScores['${_selectedCategory}_$_selectedItem'] = _totalScore;
                                  _categoryTotalScores[_selectedCategory] = _totalScore;
                                });
                                // Revalidate student scores against new total
                                for (var ctrl in _scoreControllers.values) {
                                  int? s = int.tryParse(ctrl.text);
                                  if (s != null && s > _totalScore) {
                                    ctrl.text = _totalScore.toString();
                                    ctrl.selection = TextSelection.fromPosition(TextPosition(offset: ctrl.text.length));
                                  }
                                }
                              },
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: _uploadMasterCSV,
                        icon: const Icon(Icons.upload_file, size: 18),
                        label: const Text('Quick CSV Auto-fill'),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: Colors.green.shade700,
                          side: BorderSide(color: Colors.green.shade700),
                          padding: const EdgeInsets.symmetric(vertical: 12),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: ElevatedButton.icon(
                        onPressed: () async {
                          await Navigator.push(
                            context,
                            MaterialPageRoute(
                              builder: (context) => EcrImportScreen(username: widget.username),
                            ),
                          );
                          _draftTotalScores.clear();
                          _categoryTotalScores.clear();
                          _draftStudentScores.clear();
                          await _loadData();
                        },
                        icon: const Icon(Icons.drive_folder_upload_rounded, size: 18),
                        label: const Text('Open ECR Import'),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: const Color(0xFF2563EB),
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(vertical: 12),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),

          // â”€â”€ Stats â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€
          Row(
            children: [
              Expanded(
                child: _buildStatCard(
                  title: 'Total\nStudents',
                  value: '${_students.length}',
                  icon: Icons.people,
                  iconBgColor: const Color(0xFFE7F1FF),
                  iconColor: const Color(0xFF0D6EFD),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _buildStatCard(
                  title: 'Encoded',
                  value: '$_encodedCount',
                  subtitle: _students.isEmpty
                      ? '0%'
                      : '${(_encodedCount / _students.length * 100).round()}%',
                  subtitleColor: const Color(0xFF198754),
                  icon: Icons.check_circle,
                  iconBgColor: const Color(0xFFE8F5E9),
                  iconColor: const Color(0xFF198754),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _buildStatCard(
                  title: 'Pending',
                  value: '$_pendingCount',
                  subtitle: _students.isEmpty
                      ? '0%'
                      : '${(_pendingCount / _students.length * 100).round()}%',
                  subtitleColor: const Color(0xFFE67E22),
                  icon: Icons.schedule,
                  iconBgColor: const Color(0xFFFEF2E8),
                  iconColor: const Color(0xFFE67E22),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),

          // â”€â”€ Student Score Table â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€
          _buildCard(
            child: _students.isEmpty
                ? _buildEmptyStudents()
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          const Icon(Icons.edit_note,
                              color: Color(0xFF0D6EFD), size: 20),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Student Scores - $_selectedItem ($_selectedPeriod)',
                              style: const TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.bold,
                                  color: Colors.black87),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      // Table Header
                      Row(
                        children: [
                          Expanded(
                              flex: 4,
                              child: Text('Student',
                                  style: TextStyle(
                                      fontSize: 11,
                                      color: Colors.grey.shade600,
                                      fontWeight: FontWeight.bold))),
                          Expanded(
                              flex: 3,
                              child: Text('Score/$_totalScore',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                      fontSize: 11,
                                      color: Colors.grey.shade600,
                                      fontWeight: FontWeight.bold))),
                          Expanded(
                              flex: 2,
                              child: Text('%',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                      fontSize: 11,
                                      color: Colors.grey.shade600,
                                      fontWeight: FontWeight.bold))),
                          Expanded(
                              flex: 2,
                              child: Text('Status',
                                  textAlign: TextAlign.right,
                                  style: TextStyle(
                                      fontSize: 11,
                                      color: Colors.grey.shade600,
                                      fontWeight: FontWeight.bold))),
                        ],
                      ),
                      const Divider(height: 16, color: Colors.black12),
                      ..._students.asMap().entries.map((entry) {
                        final idx = entry.key;
                        final student = entry.value;
                        final sid = student['student_id']?.toString() ?? '';
                        final ctrl = _scoreControllers[sid]!;

                        return StatefulBuilder(builder: (ctx, localSet) {
                          final score = int.tryParse(ctrl.text) ?? 0;
                          final passed = _isPassed(score);
                          return Column(
                            children: [
                              Padding(
                                padding:
                                    const EdgeInsets.symmetric(vertical: 10),
                                child: Row(
                                  children: [
                                    // Name + avatar
                                    Expanded(
                                      flex: 4,
                                      child: Row(
                                        children: [
                                          AvatarUtils.buildAvatar(
                                            photo: student['profile_picture']?.toString(),
                                            name: student['name']?.toString(),
                                            radius: 15,
                                            backgroundColor: idx % 2 == 0
                                                ? Colors.blue.shade100
                                                : Colors.pink.shade100,
                                            foregroundColor: Colors.black54,
                                          ),
                                          const SizedBox(width: 8),
                                          Expanded(
                                            child: Column(
                                              crossAxisAlignment: CrossAxisAlignment.start,
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                Text(
                                                  student['name']?.toString() ??
                                                      'Unknown',
                                                  style: const TextStyle(
                                                      fontSize: 12,
                                                      fontWeight: FontWeight.w500),
                                                  overflow: TextOverflow.ellipsis,
                                                ),
                                                if (_earlyWarningResults[sid]?.isAtRisk ?? false) ...[
                                                  const SizedBox(height: 2),
                                                  Container(
                                                    padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                                                    decoration: BoxDecoration(
                                                      color: const Color(0xFFFEE2E2),
                                                      borderRadius: BorderRadius.circular(4),
                                                      border: Border.all(color: const Color(0xFFFCA5A5), width: 0.5),
                                                    ),
                                                    child: Text(
                                                      _earlyWarningResults[sid]!.shortBadgeText,
                                                      style: const TextStyle(
                                                        fontSize: 8.5,
                                                        fontWeight: FontWeight.bold,
                                                        color: Color(0xFFDC2626),
                                                      ),
                                                      overflow: TextOverflow.ellipsis,
                                                    ),
                                                  ),
                                                ],
                                              ],
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    // Score input
                                    Expanded(
                                      flex: 3,
                                      child: Padding(
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 4),
                                        child: Container(
                                          height: 32,
                                          decoration: BoxDecoration(
                                            border: Border.all(
                                                color: Colors.grey.shade300),
                                            borderRadius:
                                                BorderRadius.circular(6),
                                            color: Colors.white,
                                          ),
                                          child: TextField(
                                            controller: ctrl,
                                            keyboardType: TextInputType.number,
                                            textAlign: TextAlign.center,
                                            style:
                                                const TextStyle(fontSize: 13),
                                            decoration: const InputDecoration(
                                              border: InputBorder.none,
                                              isDense: true,
                                              contentPadding:
                                                  EdgeInsets.symmetric(
                                                      vertical: 8),
                                            ),
                                            onChanged: (val) {
                                              int? parsed = int.tryParse(val);
                                              if (parsed != null) {
                                                if (parsed > _totalScore) {
                                                  ctrl.text = _totalScore.toString();
                                                  ctrl.selection = TextSelection.fromPosition(TextPosition(offset: ctrl.text.length));
                                                } else if (parsed < 0) {
                                                  ctrl.text = '0';
                                                  ctrl.selection = TextSelection.fromPosition(TextPosition(offset: ctrl.text.length));
                                                }
                                              }
                                              localSet(() {});
                                            },
                                          ),
                                        ),
                                      ),
                                    ),
                                    // Percentage
                                    Expanded(
                                      flex: 2,
                                      child: Text(
                                        _percentage(
                                            int.tryParse(ctrl.text) ?? 0),
                                        textAlign: TextAlign.center,
                                        style: const TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.bold),
                                      ),
                                    ),
                                    // Status badge
                                    Expanded(
                                      flex: 2,
                                      child: Align(
                                        alignment: Alignment.centerRight,
                                        child: Container(
                                          padding: const EdgeInsets.symmetric(
                                              horizontal: 7, vertical: 4),
                                          decoration: BoxDecoration(
                                            color: passed
                                                ? const Color(0xFFE8F5E9)
                                                : const Color(0xFFFEF2E8),
                                            borderRadius:
                                                BorderRadius.circular(12),
                                            border: Border.all(
                                              color: passed
                                                  ? const Color(0xFFA7F3D0)
                                                  : const Color(0xFFFED7AA),
                                              width: 0.5,
                                            ),
                                          ),
                                          child: FittedBox(
                                            fit: BoxFit.scaleDown,
                                            child: Text(
                                              passed ? 'Passed' : 'Below 75',
                                              style: TextStyle(
                                                fontSize: 10,
                                                fontWeight: FontWeight.bold,
                                                color: passed
                                                    ? const Color(0xFF16A34A)
                                                    : const Color(0xFFEA580C),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              if (idx < _students.length - 1)
                                const Divider(height: 1, color: Colors.black12),
                            ],
                          );
                        });
                      }).toList(),
                    ],
                  ),
          ),
          const SizedBox(height: 12),

          // â”€â”€ Info alert â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: const Color(0xFFE7F1FF),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: const Color(0xFFBFDBFE)),
            ),
            child: Row(
              children: [
                const Icon(Icons.info, color: Color(0xFF0D6EFD), size: 18),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Scores auto-update when saved. Passing mark is 75 (Base-70 Transmuted). Multi-criteria risk indicators (task completion & grade thresholds) are evaluated in real-time.',
                    style: TextStyle(
                        color: Colors.blue.shade800, fontSize: 12),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),

          // â”€â”€ Buttons â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: () => _loadStudentsAndScores(reloadFromDb: true),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: const Color(0xFF0D6EFD),
                    side: const BorderSide(color: Color(0xFF0D6EFD)),
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8)),
                  ),
                  child: const Text('Refresh',
                      style: TextStyle(fontWeight: FontWeight.bold)),
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                flex: 2,
                child: ElevatedButton.icon(
                  onPressed: (_isSaving || _isEncodingLocked) ? null : _saveScores,
                  icon: _isSaving
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                              color: Colors.white, strokeWidth: 2),
                        )
                      : Icon(_isEncodingLocked ? Icons.lock : Icons.save, size: 18),
                  label: Text(
                    _isSaving ? 'Saving...' : _isEncodingLocked ? 'Encoding Locked' : 'Save Scores',
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: _isEncodingLocked ? Colors.grey : const Color(0xFF0D6EFD),
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8)),
                  ),

                ),
              ),
            ],
          ),
          const SizedBox(height: 32),
        ],
      ),
    );
  }

  // â”€â”€ Helpers widgets â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€

  Widget _buildEmptyStudents() {
    return Column(
      children: [
        Icon(Icons.people_outline, size: 56, color: Colors.grey.shade300),
        const SizedBox(height: 12),
        Text(
          'No students found in this class section.',
          style: TextStyle(color: Colors.grey.shade500, fontSize: 13),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 4),
        Text(
          'Add students with the matching Grade Level and Section in Admin > Student Management.',
          style: TextStyle(color: Colors.grey.shade400, fontSize: 11),
          textAlign: TextAlign.center,
        ),
      ],
    );
  }

  Widget _buildCard({required Widget child}) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.black12),
      ),
      child: child,
    );
  }

  Widget _buildDropdownField({
    required String label,
    required String value,
    required List<String> items,
    required IconData icon,
    required Color iconColor,
    required ValueChanged<String?> onChanged,
  }) {
    // Ensure value is in items list
    final safeValue = items.contains(value) ? value : items.first;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label,
            style: const TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.bold,
                color: Colors.black87)),
        const SizedBox(height: 4),
        Container(
          height: 40,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            border: Border.all(color: Colors.grey.shade300),
            borderRadius: BorderRadius.circular(6),
            color: Colors.white,
          ),
          child: DropdownButtonHideUnderline(
            child: DropdownButton<String>(
              value: safeValue,
              isExpanded: true,
              icon: const Icon(Icons.keyboard_arrow_down,
                  size: 18, color: Colors.black54),
              items: items
                  .map((item) => DropdownMenuItem(
                        value: item,
                        child: Row(
                          children: [
                            Icon(icon, color: iconColor, size: 14),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(item,
                                  style: const TextStyle(fontSize: 12),
                                  overflow: TextOverflow.ellipsis),
                            ),
                          ],
                        ),
                      ))
                  .toList(),
              onChanged: onChanged,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildStatCard({
    required String title,
    required String value,
    String? subtitle,
    Color? subtitleColor,
    required IconData icon,
    required Color iconBgColor,
    required Color iconColor,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 8),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Colors.black12),
      ),
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              CircleAvatar(
                  radius: 13,
                  backgroundColor: iconBgColor,
                  child: Icon(icon, color: iconColor, size: 15)),
              const SizedBox(width: 6),
              Flexible(
                child: Text(title,
                    style: const TextStyle(
                        fontSize: 9,
                        fontWeight: FontWeight.bold,
                        color: Colors.black87),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(value,
              style: const TextStyle(
                  fontSize: 22, fontWeight: FontWeight.bold, color: Colors.black87)),
          if (subtitle != null) ...[
            const SizedBox(height: 2),
            Text(subtitle,
                style: TextStyle(
                    fontSize: 9,
                    fontWeight: FontWeight.bold,
                    color: subtitleColor)),
          ],
        ],
      ),
    );
  }
}


